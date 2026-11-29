-- Regional restarts keep the VM runtime alive. Fence player recovery and
-- unfinished command records to the individual simulation incarnation.
ALTER TABLE yonder_entities ADD COLUMN simulation_owner bytea
    CHECK (simulation_owner IS NULL OR (kind=1 AND octet_length(simulation_owner)=32));
ALTER TABLE yonder_commands ADD COLUMN simulation_owner bytea
    CHECK (simulation_owner IS NULL OR octet_length(simulation_owner)=32);
