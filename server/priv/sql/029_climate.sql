-- Environmental state is separate from physical corners and authored ecology.
CREATE TABLE yonder_climate_worlds (
 world_id uuid PRIMARY KEY REFERENCES yonder_worlds(id),
 started_ms bigint NOT NULL, climate_seed bytea NOT NULL, model_version integer NOT NULL DEFAULT 1
);
CREATE TABLE yonder_environment_pages (
 world_id uuid NOT NULL REFERENCES yonder_worlds(id), x integer NOT NULL, y integer NOT NULL,
 revision bigint NOT NULL DEFAULT 1, settled_ms bigint NOT NULL,
 cells bytea NOT NULL CHECK (octet_length(cells)=4096),
 moisture bytea NOT NULL CHECK (octet_length(moisture)=2048),
 break_times bytea NOT NULL CHECK (octet_length(break_times)=8192),
 PRIMARY KEY(world_id,x,y), FOREIGN KEY(world_id,x,y) REFERENCES yonder_chunks(world_id,x,y)
);

-- Guard remains species 6; new wildlife occupies 7--9.
ALTER TABLE yonder_animals DROP CONSTRAINT yonder_animals_species_check;
ALTER TABLE yonder_animals ADD CONSTRAINT yonder_animals_species_check CHECK(species BETWEEN 0 AND 9);

CREATE OR REPLACE FUNCTION yonder_ecology_refresh_grazers(w uuid,tx integer,ty integer) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE cx integer:=tx/32; cy integer:=ty/32; i integer:=(ty%32)*32+tx%32;
        b integer:=i/8; bit integer:=1<<(i%8); mask bytea; occupied boolean;
        minute bigint:=floor(extract(epoch from clock_timestamp())/60); nextmask bytea;
BEGIN
    SELECT grazers INTO mask FROM yonder_ecology_pages WHERE world_id=w AND x=cx AND y=cy FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    occupied:=EXISTS(SELECT 1 FROM yonder_animals a JOIN yonder_entities e
        ON e.world_id=a.world_id AND e.id=a.entity_id
        WHERE a.world_id=w AND a.region_x=tx/256 AND a.region_y=ty/256
        AND a.tile_x=tx AND a.tile_y=ty AND a.species IN (0,1,2,7,8,9)
        AND e.container_id IS NULL AND NOT e.deleted);
    nextmask:=set_byte(mask,b,CASE WHEN occupied THEN get_byte(mask,b)|bit ELSE get_byte(mask,b)&(255#bit) END);
    IF nextmask=mask THEN RETURN; END IF;
    UPDATE yonder_ecology_pages SET grazers=nextmask,revision=revision+1,occupancy_revision=occupancy_revision+1
        WHERE world_id=w AND x=cx AND y=cy;
    mask:=set_byte(decode(repeat('00',128),'hex'),b,bit);
    INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)
        VALUES(w,cx,cy,minute,minute,mask)
        ON CONFLICT(world_id,x,y) DO UPDATE SET due_minute=least(yonder_ecology_due.due_minute,EXCLUDED.due_minute),
            oldest_minute=least(yonder_ecology_due.oldest_minute,EXCLUDED.oldest_minute),cursor=0,
            candidates=set_byte(yonder_ecology_due.candidates,b,get_byte(yonder_ecology_due.candidates,b)|bit);
END $$;
