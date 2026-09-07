-- Durable reservations with bounded expiry. A sequence prevents ABA when an
-- expired tile row is removed and later created again.
CREATE SEQUENCE yonder_cooldown_revision AS bigint MINVALUE 1;
CREATE TABLE yonder_tile_cooldowns (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    kind text NOT NULL CHECK (kind = 'forage'),
    x integer NOT NULL CHECK (x >= 0),
    y integer NOT NULL CHECK (y >= 0),
    revision bigint NOT NULL CHECK (revision >= 0),
    until_ms bigint NOT NULL CHECK (until_ms >= 0),
    PRIMARY KEY (world_id,kind,x,y)
);
CREATE INDEX yonder_cooldown_expiry ON yonder_tile_cooldowns(world_id,until_ms,kind,x,y);
