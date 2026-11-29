-- Additive, offline migration. Freeze the current bedrock, including overlays.
ALTER TABLE yonder_worlds ADD COLUMN geology_seed uuid NOT NULL DEFAULT gen_random_uuid();
ALTER TABLE yonder_worlds ADD COLUMN geology_version integer NOT NULL DEFAULT 1 CHECK (geology_version = 1);
CREATE TABLE yonder_geology_reference (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    x integer NOT NULL, y integer NOT NULL, snapshot bytea NOT NULL,
    PRIMARY KEY(world_id,x,y),
    CHECK (octet_length(snapshot)<=9801 AND octet_length(snapshot)%9=0)
);
INSERT INTO yonder_geology_reference(world_id,x,y,snapshot)
SELECT c.world_id,c.x,c.y,
    (SELECT string_agg(coalesce(o.value,substring(c.snapshot FROM n.i*9+1 FOR 9)),''::bytea ORDER BY n.i)
     FROM generate_series(0,octet_length(c.snapshot)/9-1) AS n(i)
     LEFT JOIN yonder_corner_overlays o ON o.world_id=c.world_id AND o.chunk_x=c.x
        AND o.chunk_y=c.y AND o.corner_index=n.i)
FROM yonder_chunks c;
-- Newly prepared worlds freeze their imported terrain once. Later consolidation
-- and terrain editing must never change this reference.
CREATE FUNCTION yonder_capture_geology() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO yonder_geology_reference(world_id,x,y,snapshot)
    VALUES(NEW.world_id,NEW.x,NEW.y,NEW.snapshot) ON CONFLICT DO NOTHING;
    RETURN NEW;
END $$;
CREATE TRIGGER yonder_capture_geology AFTER INSERT ON yonder_chunks
    FOR EACH ROW EXECUTE FUNCTION yonder_capture_geology();
