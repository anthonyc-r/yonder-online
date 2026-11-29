-- Sparse ownership directory: one row per activated 256-tile region (8x8 chunks).
-- Runtime restarts invalidate the entire directory without scanning/updating it.
CREATE TABLE yonder_region_owners (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    x integer NOT NULL CHECK (x BETWEEN 0 AND 255),
    y integer NOT NULL CHECK (y BETWEEN 0 AND 255),
    generation bigint NOT NULL CHECK (generation > 0),
    runtime_epoch bigint NOT NULL CHECK (runtime_epoch > 0),
    owner_token bytea NOT NULL CHECK (octet_length(owner_token) = 32),
    epoch bigint NOT NULL CHECK (epoch > 0),
    PRIMARY KEY (world_id,x,y)
);
