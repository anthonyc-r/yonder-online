-- Canonical history is installed only by offline map preparation. Runtime
-- entities may change, but their original shared history remains immutable.
CREATE TABLE yonder_world_history (
    world_id uuid PRIMARY KEY REFERENCES yonder_worlds(id),
    schema_version integer NOT NULL CHECK(schema_version=1),
    seed bigint NOT NULL CHECK(seed BETWEEN 0 AND 4294967295),
    present_year integer NOT NULL CHECK(present_year=2000),
    sha256 bytea NOT NULL CHECK(octet_length(sha256)=32),
    canonical bytea NOT NULL CHECK(octet_length(canonical)<=67108864),
    sites integer NOT NULL CHECK(sites BETWEEN 0 AND 8192),
    relics integer NOT NULL CHECK(relics BETWEEN 0 AND 24576),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE FUNCTION yonder_history_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'Canonical world history is immutable; prepare a replacement world';
END $$;
CREATE TRIGGER yonder_history_immutable BEFORE UPDATE OR DELETE ON yonder_world_history
    FOR EACH ROW EXECUTE FUNCTION yonder_history_immutable();
