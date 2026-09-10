-- Empty ocean/rock chunks must not consume spawn searches or index scans.
CREATE INDEX yonder_animal_habitat_suitable_due
    ON yonder_animal_habitat(world_id,next_ms,chunk_x,chunk_y)
    WHERE suitable > 0;
