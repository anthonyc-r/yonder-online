-- Existing opaque civic payloads are upgraded lazily from authoritative items.
ALTER TABLE yonder_civic_records DROP CONSTRAINT yonder_civic_records_kind_check;
ALTER TABLE yonder_civic_records ADD CONSTRAINT yonder_civic_records_kind_check
 CHECK(kind BETWEEN 1 AND 8 OR kind IN (10,11));
CREATE TABLE yonder_civic_contributions (
 world_id uuid NOT NULL REFERENCES yonder_worlds(id),
 structure_id bigint NOT NULL, settlement_id bigint NOT NULL,
 actor_id bigint NOT NULL, day bigint NOT NULL, completed boolean NOT NULL DEFAULT false,
 PRIMARY KEY(world_id,structure_id,actor_id,day)
);
CREATE INDEX yonder_civic_contribution_days
 ON yonder_civic_contributions(world_id,settlement_id,day) WHERE completed;
-- One site per world, including a durable pending-bootstrap marker.
CREATE TABLE yonder_civic_refuges (
 world_id uuid PRIMARY KEY REFERENCES yonder_worlds(id),
 site_id bigint, error text
);
CREATE TABLE yonder_civic_markers (
 world_id uuid NOT NULL REFERENCES yonder_worlds(id),
 item_id bigint NOT NULL, settlement_id bigint NOT NULL,
 PRIMARY KEY(world_id,item_id)
);

ALTER TABLE yonder_civic_records ADD COLUMN priority smallint NOT NULL DEFAULT 2 CHECK(priority BETWEEN 0 AND 2);
CREATE INDEX yonder_civic_work_priority ON yonder_civic_records(world_id,priority,due_ms,kind,id);
