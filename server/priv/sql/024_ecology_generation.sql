-- Metadata for explicit future-map imports; no current world is converted.
ALTER TABLE yonder_ecology_worlds ADD COLUMN generation_version bigint NOT NULL
    DEFAULT 1 CHECK (generation_version BETWEEN 1 AND 4294967295);
