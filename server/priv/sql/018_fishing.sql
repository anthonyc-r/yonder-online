-- Static habitat only: no fish entities, simulation or periodic writes.
ALTER TABLE yonder_chunks ADD COLUMN fishing_habitat bytea NOT NULL DEFAULT decode(repeat('00',256),'hex') CHECK (octet_length(fishing_habitat)=256);
