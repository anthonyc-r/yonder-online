-- Sleeping chunks retain their deadlines. Runtime work starts from a bounded
-- set of current player subscriptions, not the world's oldest overdue rows.
CREATE INDEX yonder_animal_feeders_chunk
    ON yonder_animal_feeders(world_id,(tile_x/32),(tile_y/32),entity_id);
CREATE INDEX yonder_animal_environment_chunk
    ON yonder_animal_environment_events(world_id,(tile_x/32),(tile_y/32),pending,at_ms,tile_x,tile_y);
CREATE INDEX yonder_animals_ground_chunk
    ON yonder_entities(world_id,chunk_x,chunk_y,id)
    WHERE kind=5 AND container_id IS NULL AND NOT deleted AND NOT buried;
-- Law and upkeep retain global deadlines. Physical sites and deployments use
-- current local interest so sleeping garrisons cannot block an active one.
CREATE INDEX yonder_civic_global_due
    ON yonder_civic_records(world_id,priority,due_ms,kind,id)
    WHERE kind NOT IN (2,10,11);
CREATE INDEX yonder_civic_site_chunk_due
    ON yonder_civic_records(world_id,(floor(x/32)::integer),(floor(y/32)::integer),priority,due_ms,kind,id)
    WHERE kind IN (2,10);
CREATE INDEX yonder_civic_deployment_target_due
    ON yonder_civic_records(world_id,(floor(x/32)::integer),(floor(y/32)::integer),due_ms,id)
    WHERE kind=11;
