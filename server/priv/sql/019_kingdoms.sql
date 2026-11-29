-- Civic records do not own characters or inventory. Economic changes and civic
-- effects share the existing operation receipt and transaction.
CREATE TABLE yonder_civic_records (
 world_id uuid NOT NULL REFERENCES yonder_worlds(id),
 kind smallint NOT NULL CHECK(kind BETWEEN 1 AND 8),
 id bigint NOT NULL, parent_id bigint NOT NULL DEFAULT 0,
 revision bigint NOT NULL DEFAULT 1,
 x double precision NOT NULL DEFAULT 0, y double precision NOT NULL DEFAULT 0,
 radius double precision NOT NULL DEFAULT 0,
 area box GENERATED ALWAYS AS (box(point(x-radius,y-radius),point(x+radius,y+radius))) STORED,
 due_ms bigint NOT NULL DEFAULT 9223372036854775807,
 payload bytea NOT NULL CHECK(octet_length(payload)<=65536),
 PRIMARY KEY(world_id,kind,id)
);
CREATE INDEX yonder_civic_parent ON yonder_civic_records(world_id,kind,parent_id,id);
CREATE INDEX yonder_civic_due ON yonder_civic_records(world_id,due_ms,kind,id);
CREATE INDEX yonder_civic_area ON yonder_civic_records USING gist(area);
CREATE TABLE yonder_civic_events (
 sequence bigserial PRIMARY KEY, world_id uuid NOT NULL REFERENCES yonder_worlds(id),
 actor_id bigint NOT NULL, operation_id bytea NOT NULL, event_key bytea NOT NULL,
 subject_id bigint NOT NULL, at_ms bigint NOT NULL, kind text NOT NULL,
 points integer NOT NULL DEFAULT 0, payload bytea NOT NULL,
 UNIQUE(world_id,actor_id,operation_id,event_key)
);
CREATE INDEX yonder_civic_history ON yonder_civic_events(world_id,subject_id,sequence DESC);
CREATE TABLE yonder_civic_dirty (
 world_id uuid NOT NULL REFERENCES yonder_worlds(id), kind smallint NOT NULL,
 id bigint NOT NULL, revision bigint NOT NULL,
 PRIMARY KEY(world_id,kind,id)
);
ALTER TABLE yonder_animals DROP CONSTRAINT yonder_animals_species_check;
ALTER TABLE yonder_animals ADD CONSTRAINT yonder_animals_species_check CHECK(species BETWEEN 0 AND 6);
