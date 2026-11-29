-module(yonder_mining_config).
-export([get/1, defaults/0, generation/1, starter_generation/1]).

%% All balancing knobs live here. Geometry and generation versions are immutable
%% for an existing world; changing defaults must not reroll its deposits.
defaults() -> #{enabled=>true, generation_version=>1, neighbourhood=>64,
    depth_band=>32, rich_depth=>128, yield_kg=>20, rock_swings=>20,
    swing_min_ms=>7500, swing_max_ms=>15000, prospect_ms=>15000,
    prospect_radius=>32, support_life_ms=>90*86400000,
    support_warning_ms=>30*86400000, unsupported_life_ms=>3*86400000, collapse_warning_ms=>600000,
    clear_pick_ms=>120000, clear_hand_ms=>600000, underground_ambient=>50.0}.
get(K) -> maps:get(K, application:get_env(yonder,mining,#{}), maps:get(K,defaults())).

%% Versioned generation parameters are intentionally not runtime overrides:
%% changing them requires a new generator version for newly prepared worlds.
generation(1)->#{neighbourhood=>64,depth_band=>32,rich_depth=>128,
    near_cells_min=>4,near_cells_max=>12,deep_cells_min=>8,deep_cells_max=>24,
    near_reserve_min=>800,near_reserve_max=>1600,deep_reserve_min=>1600,deep_reserve_max=>3200,
    near_quality_exponent=>3.0,deep_quality_exponent=>1.0}.

%% Additive starter deposits have their own immutable version. Keep the base
%% generator frozen; existing excavations always retain their stored mineral.
starter_generation(1)->#{radius=>256,neighbourhood=>8,depth_band=>16,bands=>4,
    iron_cells_min=>10,iron_cells_max=>16,other_cells_min=>6,other_cells_max=>10}.
