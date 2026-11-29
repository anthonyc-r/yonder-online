-- Historical catch-up must not expose partial weather to ecology readers.
-- Publish the existing fields atomically only when reconstruction is complete.
ALTER TABLE yonder_environment_pages
 ADD COLUMN catchup_ms bigint,
 ADD COLUMN catchup_cells bytea,
 ADD COLUMN catchup_moisture bytea,
 ADD CONSTRAINT yonder_environment_checkpoint_complete CHECK (
   (catchup_ms IS NULL AND catchup_cells IS NULL AND catchup_moisture IS NULL) OR
   (catchup_ms IS NOT NULL AND catchup_ms >= settled_ms AND
    catchup_cells IS NOT NULL AND octet_length(catchup_cells)=4096 AND
    catchup_moisture IS NOT NULL AND octet_length(catchup_moisture)=2048)
 );
