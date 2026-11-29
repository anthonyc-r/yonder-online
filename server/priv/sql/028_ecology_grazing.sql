-- Future opt-in pages only. Existing animals/worlds are not backfilled.
ALTER TABLE yonder_ecology_pages ADD COLUMN grazers bytea NOT NULL
    DEFAULT decode(repeat('00',128),'hex') CHECK (octet_length(grazers)=128);
ALTER TABLE yonder_animal_environment_events ADD COLUMN grazing_percent smallint NOT NULL
    DEFAULT 100 CHECK (grazing_percent BETWEEN 0 AND 100);

CREATE FUNCTION yonder_ecology_refresh_grazers(w uuid,tx integer,ty integer) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE cx integer:=tx/32; cy integer:=ty/32; i integer:=(ty%32)*32+tx%32;
        b integer:=i/8; bit integer:=1<<(i%8); mask bytea; occupied boolean;
        minute bigint:=floor(extract(epoch from clock_timestamp())/60); nextmask bytea;
BEGIN
    SELECT grazers INTO mask FROM yonder_ecology_pages WHERE world_id=w AND x=cx AND y=cy FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    occupied:=EXISTS(SELECT 1 FROM yonder_animals a JOIN yonder_entities e
        ON e.world_id=a.world_id AND e.id=a.entity_id
        WHERE a.world_id=w AND a.region_x=tx/256 AND a.region_y=ty/256
        AND a.tile_x=tx AND a.tile_y=ty AND a.species BETWEEN 0 AND 2
        AND e.container_id IS NULL AND NOT e.deleted);
    nextmask:=set_byte(mask,b,CASE WHEN occupied THEN get_byte(mask,b)|bit ELSE get_byte(mask,b)&(255#bit) END);
    IF nextmask=mask THEN RETURN; END IF;
    UPDATE yonder_ecology_pages SET grazers=nextmask,revision=revision+1,occupancy_revision=occupancy_revision+1
        WHERE world_id=w AND x=cx AND y=cy;
    mask:=set_byte(decode(repeat('00',128),'hex'),b,bit);
    INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)
        VALUES(w,cx,cy,minute,minute,mask)
        ON CONFLICT(world_id,x,y) DO UPDATE SET due_minute=least(yonder_ecology_due.due_minute,EXCLUDED.due_minute),
            oldest_minute=least(yonder_ecology_due.oldest_minute,EXCLUDED.oldest_minute),cursor=0,
            candidates=set_byte(yonder_ecology_due.candidates,b,get_byte(yonder_ecology_due.candidates,b)|bit);
END $$;

CREATE FUNCTION yonder_ecology_animal_occupancy() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE w uuid; tx integer; ty integer;
BEGIN
    IF TG_OP='UPDATE' AND (OLD.tile_x,OLD.tile_y,OLD.species)=(NEW.tile_x,NEW.tile_y,NEW.species) THEN RETURN NEW; END IF;
    w:=CASE WHEN TG_OP='DELETE' THEN OLD.world_id ELSE NEW.world_id END;
    -- The caller already follows entity -> page ordering. Sort both locations
    -- for crossings; never activate regions or load neighbouring animals.
    IF TG_OP='INSERT' THEN PERFORM yonder_ecology_refresh_grazers(w,NEW.tile_x,NEW.tile_y);
    ELSIF TG_OP='DELETE' THEN PERFORM yonder_ecology_refresh_grazers(w,OLD.tile_x,OLD.tile_y);
    ELSE
        FOR tx,ty IN SELECT x,y FROM (SELECT DISTINCT x,y FROM (VALUES(OLD.tile_x,OLD.tile_y),(NEW.tile_x,NEW.tile_y)) p(x,y)) q ORDER BY x/32,y/32,x,y
        LOOP PERFORM yonder_ecology_refresh_grazers(w,tx,ty); END LOOP;
    END IF;
    RETURN COALESCE(NEW,OLD);
END $$;
CREATE TRIGGER yonder_ecology_animal_occupancy AFTER INSERT OR UPDATE OR DELETE ON yonder_animals
    FOR EACH ROW EXECUTE FUNCTION yonder_ecology_animal_occupancy();

-- Boarding/landing can change containment without changing projected tile
-- coordinates. Refresh that one tile after the canonical entity row changes.
CREATE FUNCTION yonder_ecology_animal_containment() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE tx integer; ty integer;
BEGIN
    IF NEW.kind<>5 OR (OLD.container_id,OLD.deleted) IS NOT DISTINCT FROM (NEW.container_id,NEW.deleted) THEN RETURN NEW; END IF;
    SELECT tile_x,tile_y INTO tx,ty FROM yonder_animals WHERE world_id=NEW.world_id AND entity_id=NEW.id;
    IF FOUND THEN PERFORM yonder_ecology_refresh_grazers(NEW.world_id,tx,ty); END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER yonder_ecology_animal_containment AFTER UPDATE OF container_id,deleted ON yonder_entities
    FOR EACH ROW WHEN (NEW.kind=5 AND (OLD.container_id IS DISTINCT FROM NEW.container_id OR OLD.deleted IS DISTINCT FROM NEW.deleted))
    EXECUTE FUNCTION yonder_ecology_animal_containment();
