-- Vessel roots remain item entities; passengers retain their player identities.
CREATE TABLE yonder_vessels (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    entity_id bigint NOT NULL,
    region_x integer NOT NULL, region_y integer NOT NULL,
    pos_x double precision NOT NULL, pos_y double precision NOT NULL,
    yaw double precision NOT NULL,
    launched boolean NOT NULL DEFAULT false,
    helm_id bigint NOT NULL DEFAULT 0,
    revision bigint NOT NULL,
    PRIMARY KEY(world_id,entity_id),
    FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id) DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX yonder_vessels_region ON yonder_vessels(world_id,region_x,region_y,entity_id);
CREATE TABLE yonder_vessel_members (
    world_id uuid NOT NULL,
    entity_id bigint NOT NULL,
    vessel_id bigint NOT NULL,
    kind smallint NOT NULL CHECK(kind BETWEEN 0 AND 3),
    berth integer NOT NULL,
    local_x double precision NOT NULL,
    local_y double precision NOT NULL,
    local_z double precision NOT NULL,
    PRIMARY KEY(world_id,entity_id),
    UNIQUE(world_id,vessel_id,kind,berth),
    FOREIGN KEY(world_id,vessel_id) REFERENCES yonder_vessels(world_id,entity_id) ON DELETE CASCADE,
    FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id) DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX yonder_vessel_members_root ON yonder_vessel_members(world_id,vessel_id,entity_id);
