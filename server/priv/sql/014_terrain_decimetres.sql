-- Stop game servers before applying. Preserve world elevations and bedrock:
-- signed 16-bit half-metres become signed 32-bit decimetres (5 -> 9 bytes).
ALTER TABLE yonder_chunks DROP CONSTRAINT yonder_chunks_snapshot_check;
ALTER TABLE yonder_corner_overlays DROP CONSTRAINT yonder_corner_overlays_value_check;
CREATE FUNCTION yonder_upgrade_terrain(old bytea) RETURNS bytea LANGUAGE plpgsql AS $$
DECLARE
    result bytea := ''::bytea;
    i integer;
    h integer;
    r integer;
BEGIN
    IF octet_length(old) % 5 <> 0 THEN RAISE EXCEPTION 'Invalid legacy terrain'; END IF;
    FOR i IN 0..octet_length(old)/5-1 LOOP
        h := get_byte(old,i*5) + (get_byte(old,i*5+1)<<8);
        r := get_byte(old,i*5+3) + (get_byte(old,i*5+4)<<8);
        IF h >= 32768 THEN h := h - 65536; END IF;
        IF r >= 32768 THEN r := r - 65536; END IF;
        h := h * 5; r := r * 5;
        result := result || set_byte(set_byte(set_byte(set_byte(decode('00000000','hex'),
            0,h&255),1,(h>>8)&255),2,(h>>16)&255),3,(h>>24)&255)
            || substring(old from i*5+3 for 1)
            || set_byte(set_byte(set_byte(set_byte(decode('00000000','hex'),
            0,r&255),1,(r>>8)&255),2,(r>>16)&255),3,(r>>24)&255);
    END LOOP;
    RETURN result;
END $$;
UPDATE yonder_chunks SET snapshot = yonder_upgrade_terrain(snapshot);
UPDATE yonder_corner_overlays SET value = yonder_upgrade_terrain(value);
DROP FUNCTION yonder_upgrade_terrain(bytea);
ALTER TABLE yonder_chunks ADD CONSTRAINT yonder_chunks_snapshot_check
    CHECK (octet_length(snapshot) <= 9801 AND octet_length(snapshot) % 9 = 0);
ALTER TABLE yonder_corner_overlays ADD CONSTRAINT yonder_corner_overlays_value_check
    CHECK (octet_length(value) = 9);
