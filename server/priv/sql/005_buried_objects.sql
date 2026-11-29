-- Root location is queryable without decoding opaque item payloads.
ALTER TABLE yonder_entities ADD COLUMN buried boolean NOT NULL DEFAULT false;
ALTER TABLE yonder_entities ADD CONSTRAINT yonder_buried_root
    CHECK (NOT buried OR (kind=2 AND container_id IS NULL));
DROP INDEX yonder_entity_chunk;
CREATE INDEX yonder_entity_chunk ON yonder_entities(world_id,chunk_x,chunk_y,id)
    WHERE container_id IS NULL AND NOT deleted AND NOT buried;
CREATE INDEX yonder_entity_buried ON yonder_entities(world_id,chunk_x,chunk_y,id)
    WHERE buried AND NOT deleted;
