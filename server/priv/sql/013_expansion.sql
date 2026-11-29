-- Footprints reserve construction tiles/edges atomically and let large plans
-- participate in every intersected chunk without duplicating their identity.
CREATE TABLE yonder_construction_claims (
 world_id uuid NOT NULL, slot text NOT NULL, entity_id bigint NOT NULL,
 PRIMARY KEY(world_id,slot),
 FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
CREATE INDEX yonder_construction_owner ON yonder_construction_claims(world_id,entity_id);
INSERT INTO yonder_construction_claims(world_id,slot,entity_id)
 SELECT world_id,spatial_key,id FROM yonder_entities WHERE kind=3 AND NOT deleted AND spatial_key IS NOT NULL;
CREATE TABLE yonder_object_footprints (
 world_id uuid NOT NULL, entity_id bigint NOT NULL, x integer NOT NULL, y integer NOT NULL,
 PRIMARY KEY(world_id,entity_id,x,y),
 FOREIGN KEY(world_id,entity_id) REFERENCES yonder_entities(world_id,id)
);
CREATE INDEX yonder_object_footprint_chunk ON yonder_object_footprints(world_id,x,y,entity_id);
