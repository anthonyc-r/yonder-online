-- Opt-in only. Deliberately no INSERT ... SELECT from existing worlds/chunks.
-- Physical terrain revision/snapshot columns are neither altered nor populated.
CREATE TABLE yonder_ecology_worlds (
    world_id uuid PRIMARY KEY REFERENCES yonder_worlds(id),
    format_version smallint NOT NULL CHECK (format_version = 1),
    generation_seed bytea NOT NULL CHECK (octet_length(generation_seed) = 32)
);
CREATE TABLE yonder_ecology_pages (
    world_id uuid NOT NULL REFERENCES yonder_ecology_worlds(world_id),
    x integer NOT NULL, y integer NOT NULL,
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    surface_revision bigint NOT NULL DEFAULT 1 CHECK (surface_revision > 0),
    baseline bytea NOT NULL CHECK (octet_length(baseline) = 8192),
    state bytea NOT NULL CHECK (octet_length(state) = 24576),
    surface bytea NOT NULL DEFAULT decode(repeat('00',1024),'hex') CHECK (octet_length(surface) = 1024),
    protected bytea NOT NULL CHECK (octet_length(protected) = 128),
    borders bytea NOT NULL CHECK (octet_length(borders) = 128),
    tree_capacity smallint NOT NULL CHECK (tree_capacity BETWEEN 0 AND 256),
    occupancy_revision bigint NOT NULL DEFAULT 1 CHECK (occupancy_revision > 0),
    trees bytea NOT NULL DEFAULT decode(repeat('00',8192),'hex') CHECK (octet_length(trees) = 8192),
    tree_borders bytea NOT NULL DEFAULT decode(repeat('00',512),'hex') CHECK (octet_length(tree_borders) = 512),
    natural_trees smallint NOT NULL DEFAULT 0 CHECK (natural_trees BETWEEN 0 AND 256),
    PRIMARY KEY (world_id,x,y),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_chunks(world_id,x,y)
);
CREATE TABLE yonder_ecology_due (
    world_id uuid NOT NULL, x integer NOT NULL, y integer NOT NULL,
    due_minute bigint NOT NULL CHECK (due_minute >= 0),
    oldest_minute bigint NOT NULL CHECK (oldest_minute >= 0),
    candidates bytea NOT NULL CHECK (octet_length(candidates) = 128),
    cursor smallint NOT NULL DEFAULT 0 CHECK (cursor BETWEEN 0 AND 1024),
    next_minute bigint CHECK (next_minute >= 0),
    PRIMARY KEY (world_id,x,y),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_ecology_pages(world_id,x,y)
);
CREATE INDEX yonder_ecology_oldest_due ON yonder_ecology_due(world_id,oldest_minute);
CREATE INDEX yonder_ecology_due_time ON yonder_ecology_due(world_id,due_minute,x,y);
-- One identity per establishment event, including after felling. Retries can
-- never recreate a harvested tree. These rows are durable, not resident cache.
CREATE TABLE yonder_ecology_establishments (
    world_id uuid NOT NULL, x integer NOT NULL, y integer NOT NULL,
    cell smallint NOT NULL CHECK (cell BETWEEN 0 AND 1023),
    event_minute bigint NOT NULL,
    entity_id bigint NOT NULL,
    PRIMARY KEY (world_id,x,y,cell,event_minute),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_ecology_pages(world_id,x,y),
    FOREIGN KEY (world_id,entity_id) REFERENCES yonder_entities(world_id,id)
        DEFERRABLE INITIALLY DEFERRED
);
-- Exact live occupancy permits bounded removals without decoding entity pages.
CREATE TABLE yonder_ecology_tree_cells (
    world_id uuid NOT NULL, entity_id bigint NOT NULL,
    x integer NOT NULL, y integer NOT NULL, cell smallint NOT NULL,
    is_natural boolean NOT NULL,
    PRIMARY KEY (world_id,entity_id), UNIQUE(world_id,x,y,cell),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_ecology_pages(world_id,x,y),
    FOREIGN KEY (world_id,entity_id) REFERENCES yonder_entities(world_id,id),
    CHECK (cell BETWEEN 0 AND 1023)
);
-- One coalesced notice per page survives a crash between commit and publication.
-- The notice stores only revisions and changed surface entries, never geometry.
CREATE TABLE yonder_ecology_notices (
    world_id uuid NOT NULL, x integer NOT NULL, y integer NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    packet bytea NOT NULL CHECK (octet_length(packet) <= 1034),
    oldest_minute bigint NOT NULL DEFAULT floor(extract(epoch from clock_timestamp())/60),
    PRIMARY KEY (world_id,x,y),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_ecology_pages(world_id,x,y)
);
CREATE INDEX yonder_ecology_notice_age ON yonder_ecology_notices(world_id,oldest_minute);

-- Only identities are retained. Delivery rereads at most two current trees
-- after taking resident-owner revision stamps, so felling can supersede a
-- queued maturation without an obsolete spawn resurrecting the tree.
CREATE TABLE yonder_ecology_tree_notices (
    world_id uuid NOT NULL, entity_id bigint NOT NULL,
    x integer NOT NULL, y integer NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    oldest_minute bigint NOT NULL DEFAULT floor(extract(epoch from clock_timestamp())/60),
    PRIMARY KEY (world_id,entity_id),
    FOREIGN KEY (world_id,entity_id) REFERENCES yonder_entities(world_id,id),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_ecology_pages(world_id,x,y)
);
CREATE INDEX yonder_ecology_tree_notice_chunk ON yonder_ecology_tree_notices(world_id,x,y,entity_id);
CREATE INDEX yonder_ecology_tree_notice_age ON yonder_ecology_tree_notices(world_id,oldest_minute);

-- Building reservations and their removal update compact protection in the
-- same transaction as construction. Ordinary land claims do not use this key.
-- The UPDATE is a no-op in legacy worlds; it never creates an ecology page.
CREATE FUNCTION yonder_ecology_building_protection() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE s text; w uuid; tx integer; ty integer; cx integer; cy integer;
        i integer; b integer; bit integer; mask bytea; at_minute bigint; clocks bytea;
BEGIN
    IF TG_OP = 'DELETE' THEN s := OLD.slot; w := OLD.world_id;
    ELSE s := NEW.slot; w := NEW.world_id; END IF;
    IF s NOT LIKE 'building:%' THEN RETURN NULL; END IF;
    tx := split_part(s,':',2)::integer; ty := split_part(s,':',3)::integer;
    cx := tx/32; cy := ty/32; i := (ty%32)*32+tx%32; b := i/8; bit := 1<<(i%8);
    at_minute:=floor(extract(epoch from clock_timestamp())/60);
    -- Format 1 has little-endian maintained/suitable_since at offsets 12/16.
    -- Reset synchronously: a building may come and go while succession is
    -- suspended, and must still interrupt the sustained-suitability clock.
    clocks:=decode(repeat('00',8),'hex');
    clocks:=set_byte(set_byte(set_byte(set_byte(clocks,0,(at_minute&255)::integer),
        1,((at_minute>>8)&255)::integer),2,((at_minute>>16)&255)::integer),
        3,((at_minute>>24)&255)::integer);
    UPDATE yonder_ecology_pages SET occupancy_revision=occupancy_revision+1,
        revision=revision+1,state=overlay(state placing clocks from i*24+13 for 8),
        protected=set_byte(protected,b,CASE WHEN TG_OP='DELETE'
            THEN get_byte(protected,b)&(255#bit) ELSE get_byte(protected,b)|bit END)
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
    RETURN NULL;
END $$;
CREATE TRIGGER yonder_ecology_building_protection AFTER INSERT OR DELETE
ON yonder_construction_claims FOR EACH ROW EXECUTE FUNCTION yonder_ecology_building_protection();
