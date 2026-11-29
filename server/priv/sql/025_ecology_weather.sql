-- Only explicitly opted-in future worlds may acquire regional weather state.
-- NULL is the generated climate baseline; migration does not seed any world.
ALTER TABLE yonder_ecology_worlds ADD COLUMN weather bytea
    CHECK (weather IS NULL OR octet_length(weather) = 3080);
-- One compact origin per sampler/runtime, not a history of observations.
ALTER TABLE yonder_ecology_worlds ADD COLUMN weather_origin bytea
    CHECK (weather_origin IS NULL OR octet_length(weather_origin) = 3080);
ALTER TABLE yonder_ecology_worlds ADD COLUMN weather_origin_epoch bigint
    CHECK (weather_origin_epoch >= 0);
ALTER TABLE yonder_ecology_worlds ADD CONSTRAINT yonder_weather_origin_complete
    CHECK ((weather IS NULL AND weather_origin IS NULL AND weather_origin_epoch IS NULL)
        OR (weather IS NOT NULL AND weather_origin IS NOT NULL AND weather_origin_epoch IS NOT NULL));
