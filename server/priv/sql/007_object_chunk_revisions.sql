-- Object-page revisions are independent of terrain revisions. A chunk with
-- imported static objects starts at revision zero until its first mutation.
CREATE TABLE yonder_object_chunks (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    x integer NOT NULL CHECK (x >= 0),
    y integer NOT NULL CHECK (y >= 0),
    revision bigint NOT NULL DEFAULT 0 CHECK (revision >= 0),
    PRIMARY KEY(world_id,x,y)
);
