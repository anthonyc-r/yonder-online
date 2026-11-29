-- Rebuild outdated summaries only when their bounded habitat batch is visited.
ALTER TABLE yonder_animal_habitat ADD COLUMN model_version smallint NOT NULL DEFAULT 0;
CREATE INDEX yonder_animal_habitat_stale
    ON yonder_animal_habitat(world_id,chunk_x,chunk_y) WHERE model_version < 1;

-- The offline density aggregates now count wildlife only, excluding guards.
INSERT INTO yonder_animal_totals_dirty(world_id,x,y)
    SELECT world_id,x,y FROM yonder_animal_totals ON CONFLICT DO NOTHING;
