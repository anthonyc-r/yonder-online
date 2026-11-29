-- Immutable generated data is separate from mutable, visited chunks. Import
-- never creates ecology work or millions of natural entities for unseen land.
CREATE TABLE yonder_world_baselines (
    world_id uuid PRIMARY KEY REFERENCES yonder_worlds(id),
    overview bytea NOT NULL CHECK (octet_length(overview) BETWEEN 6 AND 2631696)
);
ALTER TABLE yonder_world_baselines ALTER COLUMN overview SET STORAGE EXTERNAL;
CREATE TABLE yonder_baseline_chunks (
    world_id uuid NOT NULL REFERENCES yonder_world_baselines(world_id),
    x integer NOT NULL CHECK (x BETWEEN 0 AND 2047),
    y integer NOT NULL CHECK (y BETWEEN 0 AND 2047),
    raw_size integer NOT NULL CHECK (raw_size BETWEEN 1 AND 32768),
    payload bytea NOT NULL CHECK (octet_length(payload) BETWEEN 1 AND 32768),
    PRIMARY KEY (world_id,x,y)
);
-- Payloads already use the map codec's compression.
ALTER TABLE yonder_baseline_chunks ALTER COLUMN payload SET STORAGE EXTERNAL;

-- Neighbouring terrain seams affect already visited habitat. An absent compact
-- chunk must not get background habitat or animals before its first visit.
CREATE OR REPLACE FUNCTION yonder_animal_terrain_dirty() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE wx integer; wy integer; cx integer; cy integer; compact boolean;
BEGIN
    IF TG_TABLE_NAME='yonder_corner_overlays' THEN cx=NEW.chunk_x; cy=NEW.chunk_y;
    ELSE cx=NEW.x; cy=NEW.y; END IF;
    compact:=EXISTS(SELECT 1 FROM yonder_world_baselines WHERE world_id=NEW.world_id);
    FOR wx IN GREATEST(0,cx-1)..cx LOOP
        FOR wy IN GREATEST(0,cy-1)..cy LOOP
            IF NOT compact OR EXISTS(SELECT 1 FROM yonder_chunks WHERE world_id=NEW.world_id AND x=wx AND y=wy) THEN
                INSERT INTO yonder_animal_habitat_dirty VALUES(NEW.world_id,wx,wy) ON CONFLICT DO NOTHING;
            END IF;
        END LOOP;
    END LOOP;
    RETURN NEW;
END $$;
