-- A checkpoint from before an economic action must not undo its saved condition
-- benefit/cost. Legacy checkpoints remain present but do not match player rows.
ALTER TABLE yonder_checkpoints ADD COLUMN entity_revision bigint NOT NULL DEFAULT 0
    CHECK (entity_revision >= 0);
