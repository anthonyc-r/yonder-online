-- Explicit migration only. Existing unkeyed entities remain readable.
ALTER TABLE yonder_entities ADD COLUMN spatial_key text;
ALTER TABLE yonder_entities ADD CONSTRAINT yonder_spatial_key_shape CHECK (
    spatial_key IS NULL OR
    (kind = 3 AND container_id IS NULL AND octet_length(spatial_key) <= 64
     AND spatial_key ~ '^wall:[hv]:[0-9]{1,5}:[0-9]{1,5}$')
);
-- Independent owners may allocate different IDs for the same wall edge.
-- Only one live owner can occupy it; tombstones release the edge.
CREATE UNIQUE INDEX yonder_entity_spatial_key
    ON yonder_entities(world_id,spatial_key)
    WHERE spatial_key IS NOT NULL AND NOT deleted;
