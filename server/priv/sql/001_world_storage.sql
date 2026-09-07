-- Applied explicitly by the administrator, in a transaction. Never on login.
CREATE TABLE yonder_schema (
    version integer PRIMARY KEY,
    checksum bytea NOT NULL,
    applied_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE SEQUENCE yonder_entity_sequence AS bigint MINVALUE 1 MAXVALUE 72057594037927935;
CREATE TABLE yonder_worlds (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    generation bigint NOT NULL DEFAULT 1 CHECK (generation > 0),
    width integer NOT NULL CHECK (width BETWEEN 1 AND 65535),
    height integer NOT NULL CHECK (height BETWEEN 1 AND 65535),
    map_sha256 bytea NOT NULL CHECK (octet_length(map_sha256) = 32),
    active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE UNIQUE INDEX yonder_world_active_name ON yonder_worlds(name) WHERE active;
CREATE TABLE yonder_accounts (
    username text PRIMARY KEY CHECK (length(username) BETWEEN 1 AND 16),
    salt bytea NOT NULL,
    password_hash bytea NOT NULL
);
CREATE TABLE yonder_entities (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    id bigint NOT NULL CHECK (id > 0),
    kind smallint NOT NULL CHECK (kind BETWEEN 1 AND 5 AND id >> 56 = kind),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    owner_epoch bigint NOT NULL DEFAULT 1 CHECK (owner_epoch > 0),
    region_x integer NOT NULL CHECK (region_x >= 0),
    region_y integer NOT NULL CHECK (region_y >= 0),
    chunk_x integer NOT NULL CHECK (chunk_x >= 0),
    chunk_y integer NOT NULL CHECK (chunk_y >= 0),
    container_id bigint,
    payload_version integer NOT NULL DEFAULT 1 CHECK (payload_version > 0),
    payload bytea NOT NULL CHECK (octet_length(payload) <= 65536),
    deleted boolean NOT NULL DEFAULT false,
    PRIMARY KEY (world_id,id),
    FOREIGN KEY (world_id,container_id) REFERENCES yonder_entities(world_id,id)
        DEFERRABLE INITIALLY DEFERRED,
    CHECK (container_id IS NULL OR container_id <> id)
);
CREATE INDEX yonder_entity_chunk ON yonder_entities(world_id,chunk_x,chunk_y,id)
    WHERE container_id IS NULL AND NOT deleted;
CREATE INDEX yonder_entity_container ON yonder_entities(world_id,container_id,id)
    WHERE container_id IS NOT NULL AND NOT deleted;
CREATE INDEX yonder_entity_region ON yonder_entities(world_id,region_x,region_y,id)
    WHERE NOT deleted;
CREATE TABLE yonder_player_identity (
    world_id uuid NOT NULL,
    username text NOT NULL REFERENCES yonder_accounts(username),
    entity_id bigint NOT NULL,
    PRIMARY KEY (world_id,username),
    UNIQUE (world_id,entity_id),
    FOREIGN KEY (world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
-- Checkpoints never overwrite revisioned economic or lifecycle payloads.
CREATE TABLE yonder_checkpoints (
    world_id uuid NOT NULL,
    entity_id bigint NOT NULL,
    generation bigint NOT NULL,
    owner_epoch bigint NOT NULL,
    sequence bigint NOT NULL,
    recorded_at timestamptz NOT NULL,
    payload bytea NOT NULL CHECK (octet_length(payload) <= 8192),
    PRIMARY KEY (world_id,entity_id),
    FOREIGN KEY (world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
CREATE TABLE yonder_operations (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    actor_id bigint NOT NULL,
    operation_id uuid NOT NULL,
    request_hash bytea NOT NULL CHECK (octet_length(request_hash) = 32),
    result bytea,
    committed_at timestamptz,
    PRIMARY KEY (world_id,actor_id,operation_id)
);
CREATE TABLE yonder_chunks (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    x integer NOT NULL CHECK (x >= 0),
    y integer NOT NULL CHECK (y >= 0),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    snapshot_revision bigint NOT NULL DEFAULT 1 CHECK (snapshot_revision > 0),
    snapshot bytea NOT NULL CHECK (octet_length(snapshot) <= 5445),
    PRIMARY KEY (world_id,x,y),
    CHECK (snapshot_revision <= revision)
);
CREATE TABLE yonder_corner_overlays (
    world_id uuid NOT NULL,
    chunk_x integer NOT NULL,
    chunk_y integer NOT NULL,
    corner_index integer NOT NULL CHECK (corner_index BETWEEN 0 AND 1088),
    revision bigint NOT NULL CHECK (revision > 0),
    value bytea NOT NULL CHECK (octet_length(value) = 5),
    PRIMARY KEY (world_id,chunk_x,chunk_y,corner_index),
    FOREIGN KEY (world_id,chunk_x,chunk_y) REFERENCES yonder_chunks(world_id,x,y)
);
CREATE TABLE yonder_lifecycle_jobs (
    world_id uuid NOT NULL,
    entity_id bigint NOT NULL,
    kind smallint NOT NULL,
    due_at timestamptz NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    payload bytea NOT NULL CHECK (octet_length(payload) <= 8192),
    PRIMARY KEY (world_id,entity_id,kind),
    FOREIGN KEY (world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
CREATE INDEX yonder_lifecycle_due ON yonder_lifecycle_jobs(world_id,due_at,entity_id,kind);
