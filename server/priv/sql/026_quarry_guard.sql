-- Bounded column lookup for terrain/mine-cover validation. No terrain or
-- ecological state is populated or changed by this additive migration.
CREATE INDEX yonder_mine_claim_column ON yonder_construction_claims
    (world_id, (split_part(slot,':',2)), (split_part(slot,':',3)), entity_id)
    WHERE slot LIKE 'mine:%';
