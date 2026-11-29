-- Only future opt-in ecological pages can acquire these compact occupants.
-- Existing worlds and underground tunnel interiors are not backfilled.
CREATE TABLE yonder_ecology_mine_cells (
    world_id uuid NOT NULL,
    entity_id bigint NOT NULL,
    x integer NOT NULL, y integer NOT NULL,
    cell integer NOT NULL CHECK (cell>=0 AND cell<1024),
    PRIMARY KEY(world_id,entity_id),
    FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id),
    FOREIGN KEY(world_id,x,y) REFERENCES yonder_ecology_pages(world_id,x,y)
);
CREATE INDEX yonder_ecology_mine_cell ON yonder_ecology_mine_cells(world_id,x,y,cell);

CREATE FUNCTION yonder_ecology_refresh_protection(w uuid,tx integer,ty integer) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE cx integer:=tx/32; cy integer:=ty/32; i integer:=(ty%32)*32+tx%32;
        b integer:=i/8; bit integer:=1<<(i%8); mask bytea; clocks bytea;
        at_minute bigint:=floor(extract(epoch from clock_timestamp())/60); occupied boolean;
BEGIN
    occupied:=EXISTS(SELECT 1 FROM yonder_construction_claims
        WHERE world_id=w AND slot='building:'||tx||':'||ty)
        OR EXISTS(SELECT 1 FROM yonder_ecology_mine_cells
            WHERE world_id=w AND x=cx AND y=cy AND cell=i);
    clocks:=decode(repeat('00',8),'hex');
    clocks:=set_byte(set_byte(set_byte(set_byte(clocks,0,(at_minute&255)::integer),
        1,((at_minute>>8)&255)::integer),2,((at_minute>>16)&255)::integer),
        3,((at_minute>>24)&255)::integer);
    UPDATE yonder_ecology_pages SET occupancy_revision=occupancy_revision+1,
        revision=revision+1,state=overlay(state placing clocks from i*24+13 for 8),
        protected=set_byte(protected,b,CASE WHEN occupied
            THEN get_byte(protected,b)|bit ELSE get_byte(protected,b)&(255#bit) END)
        WHERE world_id=w AND x=cx AND y=cy;
    IF FOUND THEN
        mask:=set_byte(decode(repeat('00',128),'hex'),b,bit);
        INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)
            VALUES(w,cx,cy,at_minute,at_minute,mask)
            ON CONFLICT(world_id,x,y) DO UPDATE SET cursor=0,next_minute=NULL,
                due_minute=least(yonder_ecology_due.due_minute,EXCLUDED.due_minute),
                oldest_minute=least(yonder_ecology_due.oldest_minute,EXCLUDED.oldest_minute),
                candidates=set_byte(yonder_ecology_due.candidates,b,get_byte(yonder_ecology_due.candidates,b)|bit);
    END IF;
END $$;

CREATE OR REPLACE FUNCTION yonder_ecology_building_protection() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE s text; w uuid;
BEGIN
    IF TG_OP='DELETE' THEN s:=OLD.slot; w:=OLD.world_id; ELSE s:=NEW.slot; w:=NEW.world_id; END IF;
    IF s LIKE 'building:%' THEN
        PERFORM yonder_ecology_refresh_protection(w,split_part(s,':',2)::integer,split_part(s,':',3)::integer);
    END IF;
    RETURN NULL;
END $$;
CREATE FUNCTION yonder_ecology_mine_protection() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='DELETE' THEN
        PERFORM yonder_ecology_refresh_protection(OLD.world_id,OLD.x*32+OLD.cell%32,OLD.y*32+OLD.cell/32);
    ELSE
        PERFORM yonder_ecology_refresh_protection(NEW.world_id,NEW.x*32+NEW.cell%32,NEW.y*32+NEW.cell/32);
    END IF;
    RETURN NULL;
END $$;
CREATE TRIGGER yonder_ecology_mine_protection AFTER INSERT OR DELETE
ON yonder_ecology_mine_cells FOR EACH ROW EXECUTE FUNCTION yonder_ecology_mine_protection();

-- Entity deletion already holds the old footprint and ecological page locks.
-- Keep cleanup inside PostgreSQL instead of adding a driver round trip to
-- every ordinary item consumption/removal.
CREATE FUNCTION yonder_ecology_deleted_mine() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    DELETE FROM yonder_ecology_mine_cells WHERE world_id=NEW.world_id AND entity_id=NEW.id;
    RETURN NULL;
END $$;
CREATE TRIGGER yonder_ecology_deleted_mine AFTER UPDATE OF deleted ON yonder_entities
FOR EACH ROW WHEN (NEW.kind=2 AND NEW.deleted AND NOT OLD.deleted)
EXECUTE FUNCTION yonder_ecology_deleted_mine();
