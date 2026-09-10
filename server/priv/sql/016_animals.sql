-- Persistent indexes are independent of terrain/region residency.
CREATE TABLE yonder_animals (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    entity_id bigint NOT NULL,
    species smallint NOT NULL CHECK(species BETWEEN 0 AND 5),
    region_x integer NOT NULL, region_y integer NOT NULL,
    tile_x integer NOT NULL, tile_y integer NOT NULL,
    owner_id bigint NOT NULL DEFAULT 0,
    due_ms bigint NOT NULL,
    PRIMARY KEY(world_id,entity_id),
    FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
CREATE INDEX yonder_animals_due ON yonder_animals(world_id,due_ms,entity_id);
CREATE INDEX yonder_animals_location ON yonder_animals(world_id,region_x,region_y,tile_x,tile_y,entity_id);
CREATE INDEX yonder_animals_owner ON yonder_animals(world_id,owner_id,entity_id) WHERE owner_id<>0;
CREATE TABLE yonder_animal_population (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    region_x integer NOT NULL, region_y integer NOT NULL,
    species smallint NOT NULL, population bigint NOT NULL DEFAULT 0 CHECK(population>=0),
    PRIMARY KEY(world_id,region_x,region_y,species)
);
CREATE FUNCTION yonder_animal_count() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='UPDATE' AND (OLD.region_x,OLD.region_y,OLD.species)=(NEW.region_x,NEW.region_y,NEW.species) THEN RETURN NEW; END IF;
    IF TG_OP<>'INSERT' THEN
        UPDATE yonder_animal_population SET population=population-1
        WHERE world_id=OLD.world_id AND region_x=OLD.region_x AND region_y=OLD.region_y AND species=OLD.species;
    END IF;
    IF TG_OP<>'DELETE' THEN
        INSERT INTO yonder_animal_population VALUES(NEW.world_id,NEW.region_x,NEW.region_y,NEW.species,1)
        ON CONFLICT(world_id,region_x,region_y,species) DO UPDATE SET population=yonder_animal_population.population+1;
        RETURN NEW;
    END IF;
    RETURN OLD;
END $$;
CREATE TRIGGER yonder_animal_population_change AFTER INSERT OR UPDATE OR DELETE ON yonder_animals
    FOR EACH ROW EXECUTE FUNCTION yonder_animal_count();
CREATE TABLE yonder_animal_habitat (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    chunk_x integer NOT NULL, chunk_y integer NOT NULL,
    suitable integer NOT NULL DEFAULT 0, grass integer NOT NULL DEFAULT 0,
    candidates bytea NOT NULL DEFAULT '\x', revision bigint NOT NULL DEFAULT 0,
    next_ms bigint NOT NULL DEFAULT 0,
    PRIMARY KEY(world_id,chunk_x,chunk_y)
);
CREATE INDEX yonder_animal_habitat_due ON yonder_animal_habitat(world_id,next_ms,chunk_x,chunk_y);
CREATE TABLE yonder_animal_habitat_dirty (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id), x integer NOT NULL, y integer NOT NULL,
    PRIMARY KEY(world_id,x,y)
);
INSERT INTO yonder_animal_habitat_dirty SELECT world_id,x,y FROM yonder_chunks;
CREATE FUNCTION yonder_animal_terrain_dirty() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE wx integer; wy integer; cx integer; cy integer;
BEGIN
    IF TG_TABLE_NAME='yonder_corner_overlays' THEN cx=NEW.chunk_x; cy=NEW.chunk_y;
    ELSE cx=NEW.x; cy=NEW.y; END IF;
    FOR wx IN GREATEST(0,cx-1)..cx LOOP
        FOR wy IN GREATEST(0,cy-1)..cy LOOP
            INSERT INTO yonder_animal_habitat_dirty VALUES(NEW.world_id,wx,wy) ON CONFLICT DO NOTHING;
        END LOOP;
    END LOOP;
    RETURN NEW;
END $$;
CREATE TRIGGER yonder_animal_chunk_dirty AFTER INSERT OR UPDATE OF snapshot ON yonder_chunks
    FOR EACH ROW EXECUTE FUNCTION yonder_animal_terrain_dirty();
CREATE TRIGGER yonder_animal_corner_dirty AFTER INSERT OR UPDATE ON yonder_corner_overlays
    FOR EACH ROW EXECUTE FUNCTION yonder_animal_terrain_dirty();

-- Aggregates have one row per 16x16 regions (at most 256 rows at u16 map size).
-- Dirty keys coalesce changes; foreground mutations never lock a world counter.
CREATE TABLE yonder_animal_totals (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id), x integer NOT NULL, y integer NOT NULL,
    population bigint NOT NULL DEFAULT 0, suitable bigint NOT NULL DEFAULT 0,
    PRIMARY KEY(world_id,x,y)
);
CREATE TABLE yonder_animal_totals_dirty (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id), x integer NOT NULL, y integer NOT NULL,
    PRIMARY KEY(world_id,x,y)
);
CREATE FUNCTION yonder_animal_totals_changed() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_TABLE_NAME='yonder_animal_habitat' THEN
        INSERT INTO yonder_animal_totals_dirty VALUES(NEW.world_id,NEW.chunk_x/128,NEW.chunk_y/128) ON CONFLICT DO NOTHING;
    ELSE
        INSERT INTO yonder_animal_totals_dirty VALUES(NEW.world_id,NEW.region_x/16,NEW.region_y/16) ON CONFLICT DO NOTHING;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER yonder_animal_population_dirty AFTER INSERT OR UPDATE ON yonder_animal_population
    FOR EACH ROW EXECUTE FUNCTION yonder_animal_totals_changed();
CREATE TRIGGER yonder_animal_habitat_totals AFTER INSERT OR UPDATE OF suitable ON yonder_animal_habitat
    FOR EACH ROW EXECUTE FUNCTION yonder_animal_totals_changed();

ALTER TABLE yonder_animals ADD COLUMN feeder_id bigint NOT NULL DEFAULT 0;
ALTER TABLE yonder_animals ADD COLUMN wake_ms bigint;
CREATE INDEX yonder_animals_feeder ON yonder_animals(world_id,feeder_id,entity_id) WHERE feeder_id<>0;
-- Stock changes fan out in bounded pages. Admission time prevents a new ration
-- from being consumed retroactively during recovery of an offline interval.
CREATE TABLE yonder_animal_stock (
    world_id uuid NOT NULL, entity_id bigint NOT NULL, container_id bigint NOT NULL,
    available_ms bigint NOT NULL, PRIMARY KEY(world_id,entity_id)
);
CREATE TABLE yonder_animal_feed_events (
    world_id uuid NOT NULL, feeder_id bigint NOT NULL, at_ms bigint NOT NULL,
    after_id bigint NOT NULL DEFAULT 0, PRIMARY KEY(world_id,feeder_id)
);
-- Local discovery must work before an active animal has selected a feeder.
CREATE TABLE yonder_animal_feeders (
    world_id uuid NOT NULL, entity_id bigint NOT NULL,
    region_x integer NOT NULL, region_y integer NOT NULL,
    tile_x integer NOT NULL, tile_y integer NOT NULL,
    pos_x double precision NOT NULL, pos_y double precision NOT NULL,
    available_ms bigint NOT NULL,
    PRIMARY KEY(world_id,entity_id),
    FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
CREATE INDEX yonder_animal_feeder_location ON yonder_animal_feeders(world_id,region_x,region_y,tile_x,tile_y,entity_id);
-- One effective time per economic transaction, chosen after its entity locks.
CREATE FUNCTION yonder_animal_effective_ms() RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE stamp text;
BEGIN
    stamp=current_setting('yonder.animal_effective_ms',true);
    IF stamp IS NULL OR stamp='' THEN
        stamp=((extract(epoch FROM clock_timestamp())*1000)::bigint)::text;
        PERFORM set_config('yonder.animal_effective_ms',stamp,true);
    END IF;
    RETURN stamp::bigint;
END $$;
CREATE FUNCTION yonder_animal_stock_changed() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE at_ms bigint;
BEGIN
    IF TG_OP='UPDATE' AND NEW.container_id IS NOT DISTINCT FROM OLD.container_id AND NOT NEW.deleted THEN RETURN NEW; END IF;
    DELETE FROM yonder_animal_stock WHERE world_id=NEW.world_id AND entity_id=NEW.id;
    IF NEW.container_id IS NOT NULL AND NOT NEW.deleted THEN
        at_ms=yonder_animal_effective_ms();
        INSERT INTO yonder_animal_stock VALUES(NEW.world_id,NEW.id,NEW.container_id,at_ms);
        IF EXISTS(SELECT 1 FROM yonder_animal_feeders WHERE world_id=NEW.world_id AND entity_id=NEW.container_id) THEN
            INSERT INTO yonder_animal_feed_events VALUES(NEW.world_id,NEW.container_id,at_ms,0)
            ON CONFLICT(world_id,feeder_id) DO UPDATE SET at_ms=least(yonder_animal_feed_events.at_ms,EXCLUDED.at_ms),after_id=0;
        END IF;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER yonder_animal_stock_change AFTER INSERT OR UPDATE OF container_id,deleted ON yonder_entities
    FOR EACH ROW EXECUTE FUNCTION yonder_animal_stock_changed();

-- Commit-before-publication survives a worker crash or a lost commit reply.
CREATE SEQUENCE yonder_animal_notice_sequence;
CREATE TABLE yonder_animal_notices (
    world_id uuid NOT NULL, resource bytea NOT NULL,
    revision bigint NOT NULL DEFAULT nextval('yonder_animal_notice_sequence'),
    PRIMARY KEY(world_id,resource)
);

ALTER TABLE yonder_animals ADD COLUMN settled_ms bigint NOT NULL DEFAULT 0;
CREATE TABLE yonder_animal_environment_events (
    world_id uuid NOT NULL, tile_x integer NOT NULL, tile_y integer NOT NULL,
    at_ms bigint NOT NULL, grazing boolean NOT NULL, after_id bigint NOT NULL DEFAULT 0,
    pending boolean NOT NULL DEFAULT true,
    PRIMARY KEY(world_id,tile_x,tile_y,at_ms)
);
CREATE INDEX yonder_animal_environment_pending ON yonder_animal_environment_events(world_id,at_ms,tile_x,tile_y) WHERE pending;

-- Bounded keyset scan for explicit conversion of legacy live animal items.
CREATE INDEX yonder_legacy_animal_migration ON yonder_entities(world_id,id)
    WHERE kind=2 AND NOT deleted AND container_id IS NULL;
DELETE FROM yonder_construction_claims WHERE slot LIKE 'wildlife:%';

CREATE INDEX yonder_animals_feeder_due ON yonder_animals(world_id,feeder_id,due_ms) WHERE feeder_id<>0;

-- Density validation includes buried roots. The surface-only chunk index does
-- not cover that predicate; without this index PostgreSQL scans every entity
-- for each local animal write once a world contains millions of records.
CREATE INDEX yonder_entity_density_chunk ON yonder_entities(world_id,chunk_x,chunk_y)
    WHERE container_id IS NULL AND NOT deleted;
