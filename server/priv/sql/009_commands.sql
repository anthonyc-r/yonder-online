-- Durable command identities survive session and world-process restarts.
CREATE TABLE yonder_commands (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    actor_id bigint NOT NULL,
    command_id uuid NOT NULL,
    request_hash bytea NOT NULL CHECK (octet_length(request_hash) = 32),
    runtime_epoch bigint NOT NULL,
    status smallint NOT NULL DEFAULT 0 CHECK (status BETWEEN 0 AND 3),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (world_id, actor_id, command_id)
);
CREATE INDEX yonder_pending_commands ON yonder_commands(world_id, actor_id) WHERE status = 0;
