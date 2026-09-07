-- Runtime restarts fence in-flight writes independently of durable world identity.
ALTER TABLE yonder_worlds ADD COLUMN runtime_epoch bigint NOT NULL DEFAULT 0 CHECK (runtime_epoch >= 0);
