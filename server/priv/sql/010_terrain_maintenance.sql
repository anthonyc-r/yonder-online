-- Durable work survives cache eviction and runtime restart. One row per chunk.
CREATE TABLE yonder_terrain_maintenance (
    world_id uuid NOT NULL,
    x integer NOT NULL,
    y integer NOT NULL,
    revision bigint NOT NULL,
    queued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (world_id,x,y),
    FOREIGN KEY (world_id,x,y) REFERENCES yonder_chunks(world_id,x,y) ON DELETE CASCADE
);
CREATE INDEX yonder_terrain_maintenance_due ON yonder_terrain_maintenance(queued_at);
INSERT INTO yonder_terrain_maintenance(world_id,x,y,revision)
SELECT world_id,x,y,revision FROM yonder_chunks WHERE snapshot_revision<revision;
