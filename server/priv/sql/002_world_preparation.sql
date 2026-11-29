-- A world is published only after bounded import has completed successfully.
CREATE TABLE yonder_world_imports (
    world_id uuid PRIMARY KEY REFERENCES yonder_worlds(id),
    complete boolean NOT NULL DEFAULT false,
    spawn_x real NOT NULL,
    spawn_y real NOT NULL,
    spawn_yaw real NOT NULL,
    chunks bigint NOT NULL DEFAULT 0,
    trees bigint NOT NULL DEFAULT 0,
    finished_at timestamptz
);
