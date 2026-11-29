-module(yonder_tests).
-include_lib("eunit/include/eunit.hrl").

majority_uniform_test() ->
    C = corners(dirt, dirt, dirt, dirt),
    ?assertEqual(dirt, yonder_map:face_material(C, 0, 0)).

majority_three_to_one_test() ->
    C = corners(grass, grass, grass, dirt),
    ?assertEqual(grass, yonder_map:face_material(C, 0, 0)).

majority_tie_uses_northwest_test() ->
    %% SW=dirt, SE=dirt, NW=sand, NE=sand — 2-2, north-west (sand) wins.
    C = #{
        {0, 0} => {100, dirt},
        {1, 0} => {100, dirt},
        {0, 1} => {100, sand},
        {1, 1} => {100, sand}
    },
    ?assertEqual(sand, yonder_map:face_material(C, 0, 0)).

dig_lowers_correct_corner_test() ->
    Corners = #{
        {5, 7} => {120, grass, 90},
        {4, 7} => {120, dirt, 90}
    },
    {NewH, NewMat, ItemType, Corners1} = yonder_map:apply_dig(Corners, 5, 7),
    ?assertEqual(119, NewH),
    ?assertEqual(dirt, NewMat),
    ?assertEqual(dirt, ItemType),
    ?assertEqual({119, dirt, 90}, maps:get({5, 7}, Corners1)),
    ?assertEqual({120, dirt, 90}, maps:get({4, 7}, Corners1)).

dig_snaps_to_rock_layer_test() ->
    Corners = #{
        {5, 7} => {101, dirt, 100},
        {6, 7} => {120, grass, 90},
        {5, 8} => {120, grass, 90},
        {6, 8} => {120, grass, 90}
    },
    {NewH, NewMat, ItemType, Corners1} = yonder_map:apply_dig(Corners, 5, 7),
    ?assertEqual(100, NewH),
    ?assertEqual(rock, NewMat),
    ?assertEqual(dirt, ItemType),
    ?assertEqual({100, rock, 100}, maps:get({5, 7}, Corners1)),
    ?assertEqual(none, yonder_map:open_dig_corner(Corners1, 5.1, 7.1, 5, 7)),
    ?assertEqual({ok, {6, 7}}, yonder_map:open_dig_corner(Corners1, 5.9, 7.1, 5, 7)).

fill_on_rock_then_dig_returns_to_rock_test() ->
    Corners = #{{5, 7} => {100, rock, 100}},
    {101, dirt, Filled} = yonder_map:apply_fill(Corners, 5, 7, dirt, 1),
    ?assertEqual({101, dirt, 100}, maps:get({5, 7}, Filled)),
    {NewH, NewMat, dirt, Dug} = yonder_map:apply_dig(Filled, 5, 7),
    ?assertEqual(100, NewH),
    ?assertEqual(rock, NewMat),
    ?assertEqual({100, rock, 100}, maps:get({5, 7}, Dug)).

generate_soil_cap_test() ->
    maps:foreach(
        fun(_XY, Corner) ->
            H = yonder_map:corner_height(Corner),
            M = yonder_map:corner_material(Corner),
            R = yonder_map:corner_rock(Corner),
            ?assert(H >= R),
            case M of
                rock ->
                    ?assertEqual(H, R);
                _ ->
                    Soil = H - R,
                    ?assert(Soil >= 20),
                    ?assert(Soil =< 60)
            end
        end,
        yonder_map:generate(32, 32)
    ).

fill_raises_and_sets_material_test() ->
    Corners = #{{5, 7} => {100, grass, 80}},
    {NewH, NewMat, Corners1} = yonder_map:apply_fill(Corners, 5, 7, dirt, 1),
    ?assertEqual(101, NewH),
    ?assertEqual(dirt, NewMat),
    ?assertEqual({101, dirt, 80}, maps:get({5, 7}, Corners1)),
    {NewH2, peat, _} = yonder_map:apply_fill(Corners, 5, 7, peat, 2),
    ?assertEqual(102, NewH2).

tile_nearest_corner_test() ->
    ?assertEqual({16, 16}, yonder_map:tile_nearest_corner(16.2, 16.2, 16, 16)),
    ?assertEqual({17, 17}, yonder_map:tile_nearest_corner(16.8, 16.8, 16, 16)),
    ?assertEqual({17, 16}, yonder_map:tile_nearest_corner(16.9, 16.1, 16, 16)).

open_dig_corner_uses_nearest_only_test() ->
    C = #{
        {16, 16} => {100, rock},
        {17, 16} => {100, grass},
        {16, 17} => {100, grass},
        {17, 17} => {100, grass}
    },
    ?assertEqual(none, yonder_map:open_dig_corner(C, 16.1, 16.1, 16, 16)),
    ?assertEqual({ok, {17, 16}}, yonder_map:open_dig_corner(C, 16.9, 16.1, 16, 16)).

fill_units_test() ->
    ?assertEqual(20.0, yonder_map:dig_kg()),
    ?assertEqual(1, yonder_map:fill_units(20.0, 100)),
    ?assertEqual(2, yonder_map:fill_units(40.0, 100)),
    ?assertEqual(0, yonder_map:fill_units(15.0, 100)),
    ?assertEqual(0, yonder_map:fill_units(20.0, yonder_map:max_height())),
    ?assertEqual(1, yonder_map:fill_units(20.0, yonder_map:max_height() - 1)).

underwater_strictly_below_sea_level_test() ->
    W = yonder_map:water_height(),
    ?assertEqual(0, W),
    ?assertNot(yonder_map:underwater(W)),
    ?assert(yonder_map:underwater(W - 1)),
    ?assertNot(yonder_map:underwater(W + 1)).

surface_z_floats_on_water_test() ->
    Dry = #{
        {0, 0} => {20, dirt}, {1, 0} => {20, dirt},
        {0, 1} => {20, dirt}, {1, 1} => {20, dirt}
    },
    Wade = #{
        {0, 0} => {-5, dirt}, {1, 0} => {-5, dirt},
        {0, 1} => {-5, dirt}, {1, 1} => {-5, dirt}
    },
    Swim = #{
        {0, 0} => {-20, dirt}, {1, 0} => {-20, dirt},
        {0, 1} => {-20, dirt}, {1, 1} => {-20, dirt}
    },
    ?assertNot(yonder_map:in_water(Dry, 0.5, 0.5, 1, 1)),
    ?assertNot(yonder_map:swimming(Dry, 0.5, 0.5, 1, 1)),
    ?assert(yonder_map:in_water(Wade, 0.5, 0.5, 1, 1)),
    ?assertNot(yonder_map:swimming(Wade, 0.5, 0.5, 1, 1)),
    ?assert(yonder_map:swimming(Swim, 0.5, 0.5, 1, 1)),
    ?assertEqual(1.0, yonder_map:swim_depth()),
    ?assert(abs(yonder_map:surface_z(Dry, 0.5, 0.5, 1, 1) - 2.05) < 1.0e-6),
    ?assert(abs(yonder_map:surface_z(Wade, 0.5, 0.5, 1, 1) - (-0.45)) < 1.0e-6),
    ?assert(abs(yonder_map:surface_z(Swim, 0.5, 0.5, 1, 1) - 0.05) < 1.0e-6).

protocol_version_test() ->
    ?assertEqual(74, yonder_proto:protocol_version()).

diggable_not_rock_test() ->
    ?assert(yonder_map:diggable(grass)),
    ?assert(yonder_map:diggable(dirt)),
    ?assert(yonder_map:diggable(sand)),
    ?assert(yonder_map:diggable(peat)),
    ?assertNot(yonder_map:diggable(rock)),
    ?assert(yonder_map:fillable(dirt)),
    ?assert(yonder_map:fillable(peat)),
    ?assert(yonder_map:fillable(sand)),
    ?assertNot(yonder_map:fillable(rock)).

quality_bounds_test() ->
    lists:foreach(
        fun(_) ->
            Q = yonder_craft:roll_quality(40.0, 80.0),
            ?assert(Q >= 1.0),
            ?assert(Q =< 100.0),
            ?assert(Q =< 40.0)
        end,
        lists:seq(1, 50)
    ),
    QLow = yonder_craft:roll_quality(1.0, 100.0),
    ?assertEqual(1.0, QLow).

craft_wall_consumes_five_sticks_test() ->
    Sticks = [
        #{id => I, type => stick, quality => 10.0 + I}
     || I <- lists:seq(1, 6)
    ],
    Player = #{
        inventory => Sticks,
        skills => #{carpentry => 20.0, foraging => 1.0, digging => 1.0}
    },
    {ok, WallQl, Remaining, Carp1, WallW} = yonder_craft:craft_wall(Player),
    ?assert(WallQl >= 1.0),
    ?assert(WallQl =< 20.0),
    ?assertEqual(1, length(Remaining)),
    ?assertEqual(6, maps:get(id, hd(Remaining))),
    ?assertEqual(1500, yonder_item:kg_to_u16(WallW)),
    ?assert(Carp1 > 20.0).

craft_wall_needs_five_test() ->
    Player = #{
        inventory => [#{id => 1, type => stick, quality => 10.0}],
        skills => #{carpentry => 10.0}
    },
    {error, _} = yonder_craft:craft_wall(Player).

wall_rejects_occupied_edge_test() ->
    Walls = #{{h, 3, 4} => {wooden_wall, 12.0}},
    ?assertNot(yonder_map:can_place(Walls, {h, 3, 4}, 512, 512)),
    ?assert(yonder_map:can_place(Walls, {h, 3, 5}, 512, 512)),
    ?assertNot(yonder_map:can_place(Walls, {h, 512, 0}, 512, 512)).

enclosed_one_by_one_test() ->
    Walls = #{
        {h, 5, 5} => {wooden_wall, 10.0},
        {h, 5, 6} => {wooden_wall, 10.0},
        {v, 5, 5} => {wooden_wall, 10.0},
        {v, 6, 5} => {wooden_wall, 10.0}
    },
    ?assert(yonder_map:is_enclosed(Walls, 5, 5, 512, 512)),
    ?assertNot(yonder_map:is_enclosed(Walls, 4, 5, 512, 512)).

proto_client_roundtrip_test() ->
    Bin = yonder_proto:encode_client({login, <<"alice">>, <<"secret">>}),
    {ok, [{login, <<"alice">>, <<"secret">>}], <<>>} = yonder_proto:decode_frames(Bin),
    Place = yonder_proto:encode_client({place_wall, {v, 4, 8}}),
    {ok, [{command,_,0,{place_wall, {v, 4, 8}}}], <<>>} = yonder_proto:decode_frames(Place),
    Chat = yonder_proto:encode_client({chat, <<"hello there">>}),
    {ok, [{chat, <<"hello there">>}], <<>>} = yonder_proto:decode_frames(Chat),
    Q = yonder_proto:encode_client({context_query, 7, {1, 16, 16, 0, 0}}),
    {ok, [{context_query, 7, {1, 16, 16, 0, 0}}], <<>>} = yonder_proto:decode_frames(Q),
    Act = yonder_proto:encode_client({context_act, 4, {1, 16, 16, 0, 0}}),
    {ok, [{command,_,0,{context_act, 4, {1, 16, 16, 0, 0}}}], <<>>} = yonder_proto:decode_frames(Act),
    Stop = yonder_proto:encode_client({context_act, 0, {1, 0, 0, 0, 0}}),
    {ok, [{context_act, 0, {1, 0, 0, 0, 0}}], <<>>} = yonder_proto:decode_frames(Stop),
    InvQ = yonder_proto:encode_client({context_query, 3, {6, 0, 0, 0, 9}}),
    {ok, [{context_query, 3, {6, 0, 0, 0, 9}}], <<>>} = yonder_proto:decode_frames(InvQ),
    TreeQ = yonder_proto:encode_client({context_query, 1, {7, 4, 5, 0, 9}}),
    {ok, [{context_query, 1, {7, 4, 5, 0, 9}}], <<>>} = yonder_proto:decode_frames(TreeQ),
    WoundQ = yonder_proto:encode_client({context_query, 4, {8, 6, 0, 0, 1}}),
    {ok, [{context_query, 4, {8, 6, 0, 0, 1}}], <<>>} = yonder_proto:decode_frames(WoundQ).

action_duration_test() ->
    ?assertEqual(0, yonder_context:duration_ms(1)),
    ?assertEqual(0, yonder_context:duration_ms(2)),
    ?assertEqual(0, yonder_context:duration_ms(3)),
    ?assertEqual(<<"Combine">>, yonder_context:action_label(3)),
    ?assertEqual(5000, yonder_context:duration_ms(4)),
    ?assertEqual(<<"Forage">>, yonder_context:action_label(4)),
    ?assertEqual(5000, yonder_context:duration_ms(9)),
    ?assertEqual(<<"Dig">>, yonder_context:action_label(9)),
    ?assertEqual(0, yonder_context:duration_ms(10)),
    ?assertEqual(<<"Eat">>, yonder_context:action_label(10)),
    ?assertEqual(0, yonder_context:duration_ms(11)),
    ?assertEqual(<<"Drink">>, yonder_context:action_label(11)),
    ?assertEqual(2000, yonder_context:duration_ms(20)),
    ?assertEqual(<<"Craft shaft">>, yonder_context:action_label(20)),
    ?assertEqual(2000, yonder_context:duration_ms(21)),
    ?assertEqual(<<"Craft handle">>, yonder_context:action_label(21)),
    ?assertEqual(2000, yonder_context:duration_ms(22)),
    ?assertEqual(<<"Knap shovel head">>, yonder_context:action_label(22)),
    ?assertEqual(2000, yonder_context:duration_ms(23)),
    ?assertEqual(<<"Create shovel">>, yonder_context:action_label(23)),
    ?assertEqual(2000, yonder_context:duration_ms(25)),
    ?assertEqual(<<"Knap hatchet head">>, yonder_context:action_label(25)),
    ?assertEqual(2000, yonder_context:duration_ms(26)),
    ?assertEqual(<<"Create hatchet">>, yonder_context:action_label(26)),
    ?assertEqual(5000, yonder_context:duration_ms(13)),
    ?assertEqual(<<"Chop">>, yonder_context:action_label(13)),
    ?assert(yonder_craft:is_create(20)),
    ?assert(yonder_craft:is_create(23)),
    ?assertNot(yonder_craft:is_create(8)).

action_started_encodes_test() ->
    Bin = yonder_proto:encode({action_started, 4, 5000, <<"Forage">>}),
    <<Len:32/little, Body:Len/binary>> = Bin,
    <<119:16/little, 4:16/little, 5000:32/little, Rest/binary>> = Body,
    {<<"Forage">>, <<>>} = yonder:decode_string(Rest).

context_menu_create_group_test() ->
    Bin = yonder_proto:encode(
        {context_menu, 3, [{1, <<"Examine">>}, {20, <<"Shaft">>}, {23, <<"Shovel">>}]}
    ),
    <<Len:32/little, Body:Len/binary>> = Bin,
    <<116:16/little, 3:32/little, 3:8, Rest/binary>> = Body,
    <<1:16/little, 0:8, Rest1/binary>> = Rest,
    {<<"Examine">>, Rest2} = yonder:decode_string(Rest1),
    <<20:16/little, 1:8, Rest3/binary>> = Rest2,
    {<<"Shaft">>, Rest4} = yonder:decode_string(Rest3),
    <<23:16/little, 2:8, Rest5/binary>> = Rest4,
    {<<"Shovel">>, <<>>} = yonder:decode_string(Rest5),
    ?assertEqual(1, yonder_craft:action_group(20)),
    ?assertEqual(1, yonder_craft:action_group(21)),
    ?assertEqual(1, yonder_craft:action_group(22)),
    ?assertEqual(2, yonder_craft:action_group(23)),
    ?assertEqual(2, yonder_craft:action_group(24)),
    ?assertEqual(0, yonder_craft:action_group(1)).

action_done_encodes_test() ->
    Bin = yonder_proto:encode({action_done, 4, 1}),
    <<Len:32/little, Body:Len/binary>> = Bin,
    <<120:16/little, 4:16/little, 1:8>> = Body.

proto_snapshot_and_chunk_roundtrip_test() ->
    Snap = #{
        width => 512,
        height => 512,
        chunk_size => 32,
        water_height => 0,
        players => [#{id => 1, name => <<"pat">>, x => 256.0, y => 256.0, z => 1.2, yaw => 0.0}]
    },
    {ok, [{zone_snapshot, DecSnap}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({zone_snapshot, Snap})
    ),
    ?assertEqual(512, maps:get(width, DecSnap)),
    ?assertEqual(32, maps:get(chunk_size, DecSnap)),
    ?assertEqual(0, maps:get(water_height, DecSnap)),
    [P] = maps:get(players, DecSnap),
    ?assertEqual(1, maps:get(id, P)),
    ?assertEqual(<<"pat">>, maps:get(name, P)),
    Corners = #{
        {0, 0} => {100, grass},
        {1, 0} => {110, dirt},
        {0, 1} => {120, sand},
        {1, 1} => {130, rock}
    },
    Chunk = #{
        x => 0, y => 0, tw => 1, th => 1,
        corners => yonder_map:chunk_corners(Corners, 0, 0, 1, 1),
        walls => [{{h, 0, 0}, {wooden_wall, 12.0}}],
        items => [(yonder_item:new(9, stick, 8.0))#{tile_x => 0, tile_y => 0, ox => 0.25, oy => 0.5}]
    },
    {ok, [{chunk_data, DecChunk}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({chunk_data, Chunk})
    ),
    PackedChunk = Chunk#{corners=>yonder_proto:encode_corner_list(maps:get(corners,Chunk))},
    ?assertEqual(yonder_proto:encode({chunk_data,Chunk}),yonder_proto:encode({chunk_data,PackedChunk})),
    ?assertError({badmatch,false},yonder_proto:encode({chunk_data,PackedChunk#{corners=><<>>}})),
    ?assertEqual(0, maps:get(x, DecChunk)),
    ?assertEqual(1, maps:get(tw, DecChunk)),
    ?assertEqual(4, length(maps:get(corners, DecChunk))),
    ?assertEqual([{{h, 0, 0}, {wooden_wall, 12.0}}], maps:get(walls, DecChunk)),
    ?assertEqual([], maps:get(trees, DecChunk)),
    Tree = #{
        id => 4, type => 0, stage => 3, tile_x => 0, tile_y => 0,
        ox => 0.25, oy => 0.5, yaw => 40, scale => 128
    },
    ChunkT = Chunk#{trees => [Tree]},
    {ok, [{chunk_data, DecT}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({chunk_data, ChunkT})
    ),
    [GotT] = maps:get(trees, DecT),
    ?assertEqual(4, maps:get(id, GotT)),
    ?assertEqual(3, maps:get(stage, GotT)),
    {ok, [{tree_spawned, Spawned}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({tree_spawned, Tree})
    ),
    ?assertEqual(4, maps:get(id, Spawned)),
    {ok, [{tree_updated, Updated}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({tree_updated, Tree#{stage => 2}})
    ),
    ?assertEqual(2, maps:get(stage, Updated)),
    {ok, [{tree_removed, 4}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({tree_removed, 4})
    ),
    Unload = yonder_proto:encode({chunk_unload, 3, 4}),
    {ok, [{chunk_unload, 3, 4}], <<>>} = yonder_proto:decode_frames(Unload).

distant_sample_coords_test() ->
    S = yonder_map:distant_stride(),
    ?assertEqual(16, S),
    ?assertEqual([0, 16, 32, 40], yonder_map:distant_sample_coords(40, S)),
    ?assertEqual([0, 16, 32, 48, 64], yonder_map:distant_sample_coords(64, S)),
    Xs512 = yonder_map:distant_sample_coords(512, S),
    Ys512 = yonder_map:distant_sample_coords(512, S),
    ?assertEqual(33, length(Xs512)),
    ?assertEqual(33, length(Ys512)),
    ?assertEqual(0, hd(Xs512)),
    ?assertEqual(512, lists:last(Xs512)),
    ?assertEqual(512, lists:last(Ys512)).

distant_grid_nonsquare_and_roundtrip_test() ->
    W = 40,
    H = 64,
    Corners = yonder_map:generate(W, H),
    Grid = yonder_map:distant_grid(Corners, W, H),
    ?assertEqual(16, maps:get(stride, Grid)),
    ?assertEqual(4, maps:get(sx, Grid)),
    ?assertEqual(5, maps:get(sy, Grid)),
    ?assertEqual(20, length(maps:get(corners, Grid))),
    %% Last sample is the map-edge corner, not a stride past it.
    Last = lists:last(maps:get(corners, Grid)),
    Edge = maps:get({W, H}, Corners),
    ?assertEqual(
        {yonder_map:corner_height(Edge), yonder_map:corner_material(Edge)},
        Last
    ),
    {ok, [{distant_terrain, Dec}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({distant_terrain, Grid})
    ),
    ?assertEqual(maps:get(stride, Grid), maps:get(stride, Dec)),
    ?assertEqual(maps:get(corners, Grid), maps:get(corners, Dec)),
    ?assertEqual(
        lists:duplicate(maps:get(sx, Grid) * maps:get(sy, Grid), 0),
        maps:get(tree_occupancy, Dec)
    ).

climate_day_length_test() ->
    ?assertEqual(21600000, yonder_climate:day_length_ms()),
    ?assertEqual(5000, yonder_climate:tick_ms()).

climate_sample_falloff_test() ->
    Rain = #{
        kind => rain, intensity => 255, x => 10.0, y => 10.0,
        radius => 20.0, vx => 0.0, vy => 0.0
    },
    Inside = yonder_climate:sample([Rain], 10.0, 10.0),
    ?assertEqual(1.0, maps:get(rain, Inside)),
    ?assert(maps:get(fog, Inside) > 0.3),
    ?assert(maps:get(wind, Inside) > 0.2),
    Edge = yonder_climate:sample([Rain], 30.0, 10.0),
    ?assertEqual(0.0, maps:get(rain, Edge)),
    Fog = #{
        kind => fog, intensity => 255, x => 0.0, y => 0.0,
        radius => 8.0, vx => 0.0, vy => 0.0
    },
    FogHit = yonder_climate:sample([Fog], 0.0, 0.0),
    ?assertEqual(0.0, maps:get(rain, FogHit)),
    ?assertEqual(1.0, maps:get(fog, FogHit)).

climate_sample_wind_test() ->
    Wind = #{
        kind => wind, intensity => 255, x => 0.0, y => 0.0,
        radius => 8.0, vx => 2.0, vy => -0.5
    },
    Hit = yonder_climate:sample([Wind], 0.0, 0.0),
    ?assertEqual(0.0, maps:get(rain, Hit)),
    ?assertEqual(0.0, maps:get(fog, Hit)),
    ?assertEqual(1.0, maps:get(wind, Hit)),
    ?assert(maps:get(wx, Hit) > 1.0).

climate_restart_schedule_test() ->
    Now=1780000000000,
    A=yonder_climate:at(yonder_climate:new(100,100,42),Now),
    B=yonder_climate:at(yonder_climate:new(100,100,42),Now),
    ?assertEqual(maps:get(systems,A),maps:get(systems,B)),
    ?assertEqual(8,length(maps:get(systems,A))).

climate_set_weather_test() ->
    C0 = yonder_climate:new(64, 64),
    Clear = yonder_climate:set_weather(C0, clear),
    ?assertEqual([], maps:get(systems, Clear)),
    ?assert(maps:get(locked, Clear)),
    Rain = yonder_climate:set_weather(C0, rain),
    [S] = maps:get(systems, Rain),
    ?assertEqual(rain, maps:get(kind, S)),
    Sample = yonder_climate:sample(Rain, 32.0, 32.0),
    ?assert(maps:get(rain, Sample) > 0.65),
    Locked = yonder_climate:tick(Rain, 5000),
    ?assertEqual(maps:get(systems, Rain), maps:get(systems, Locked)).

climate_put_front_local_test() ->
    C0 = (yonder_climate:set_weather(yonder_climate:new(64, 64), clear))#{temperature_override=>50.0},
    C1 = yonder_climate:put_front(C0, rain, 10.0, 10.0, 16.0),
    Inside = yonder_climate:sample(C1, 10.0, 10.0),
    Outside = yonder_climate:sample(C1, 50.0, 50.0),
    ?assert(maps:get(rain, Inside) > 0.65),
    ?assertEqual(0.0, maps:get(rain, Outside)),
    Natural = yonder_climate:set_weather(C1, natural),
    ?assertNot(maps:get(locked, Natural)),
    ?assert(length(maps:get(systems, Natural)) > 0).

climate_put_front_intensity_test() ->
    C0 = (yonder_climate:set_weather(yonder_climate:new(64, 64), clear))#{temperature_override=>50.0},
    Light = yonder_climate:put_front(C0, rain, 10.0, 10.0, 16.0, 40),
    Heavy = yonder_climate:put_front(C0, rain, 10.0, 10.0, 16.0, 255),
    ?assert(maps:get(rain, yonder_climate:sample(Light, 10.0, 10.0)) < 0.25),
    ?assertEqual(1.0, maps:get(rain, yonder_climate:sample(Heavy, 10.0, 10.0))),
    Wind = yonder_climate:put_front(C0, wind, 10.0, 10.0, 16.0, 200),
    ?assert(maps:get(wind, yonder_climate:sample(Wind, 10.0, 10.0)) > 0.7).

climate_ambient_temperature_test() ->
    Clear = yonder_climate:set_weather(yonder_climate:new(64, 64), clear),
    Afternoon = yonder_climate:set_hour(Clear, 15),
    Night = yonder_climate:set_hour(Clear, 3),
    Morning = yonder_climate:set_hour(Clear, 9),
    Ta = yonder_climate:ambient_temperature(Afternoon, 32.0, 32.0),
    Tn = yonder_climate:ambient_temperature(Night, 32.0, 32.0),
    Tm = yonder_climate:ambient_temperature(Morning, 32.0, 32.0),
    ?assert(abs(Tm - 92.0) < 0.01),
    ?assert(Ta > 96.0),
    ?assert(Tn < 88.0),
    Storm = yonder_climate:set_weather(Afternoon, rain, 255),
    Tr = yonder_climate:ambient_temperature(Storm, 32.0, 32.0),
    ?assert(Tr < Ta - 4.0),
    Gale = yonder_climate:set_weather(Afternoon, wind, 255),
    Tw = yonder_climate:ambient_temperature(Gale, 32.0, 32.0),
    ?assert(Tw < Ta),
    ?assert(Tw > Tr).

climate_temperature_sampling_equivalence_test() ->
    C0=yonder_climate:set_weather(yonder_climate:new(64,64),natural),
    C=yonder_climate:set_hour(C0,15),
    yonder_climate:with_temperature_clock(fun()->
        T=get({yonder_climate,temperature_clock}),D=yonder_climate:day_length_ms(),
        A=T+maps:get(offset_ms,C),Hour=((A rem D)+D) rem D / D*24.0,
        Day=(A-1767225600000) div D,
        [begin S=yonder_climate:sample(maps:get(systems,C),X,Y),
            Expected=yonder_climate:temperature(Y/64,0.0,Day,Hour,4.0*maps:get(rain,S)+3.0*maps:get(wind,S)+maps:get(fog,S)),
            ?assert(abs(Expected-yonder_climate:ambient_temperature(C,X,Y))<1.0e-10)
        end||X<-lists:seq(0,64,4),Y<-lists:seq(0,64,4)]
    end),
    ?assertEqual(undefined,get({yonder_climate,temperature_clock})),
    ?assertThrow(abort,yonder_climate:with_temperature_clock(fun()->throw(abort) end)),
    ?assertEqual(undefined,get({yonder_climate,temperature_clock})).

climate_proto_roundtrip_test() ->
    Msg = {climate, #{
        time_of_day_ms => 720000,
        day_length_ms => 21600000,
        calendar_day => 12, world_height=>256, temperature_override=>-1.0,
        systems => [#{
            kind => rain, intensity => 180,
            x => 12.5, y => 40.0, radius => 32.0,
            vx => 0.5, vy => -0.25
        }, #{
            kind => wind, intensity => 90,
            x => 8.0, y => 8.0, radius => 24.0,
            vx => 2.0, vy => 0.5
        }]
    }},
    {ok, [Dec], <<>>} = yonder_proto:decode_frames(yonder_proto:encode(Msg)),
    ?assertEqual(Msg, Dec).

climate_set_hour_mod_test() ->
    C0 = yonder_climate:new(32, 32),
    C1 = yonder_climate:set_hour(C0, 12),
    {climate, Wire} = yonder_climate:msg(C1),
    Tod = maps:get(time_of_day_ms, Wire),
    Day = maps:get(day_length_ms, Wire),
    %% Noon is half the day, allow 2 s of clock skew around the call.
    ?assert(abs(Tod - Day div 2) < 2000).

climate_calendar_moon_test() ->
    ?assertEqual(24, yonder_climate:days_per_month()),
    ?assertEqual(8, yonder_climate:months_per_year()),
    {0, 1, 1, PhaseNew} = yonder_climate:calendar(#{offset_ms => calendar_offset(0)}),
    ?assertEqual(0.0, PhaseNew),
    ?assertEqual(0.0, yonder_climate:moon_illumination(PhaseNew)),
    {0, 1, 13, PhaseFull} = yonder_climate:calendar(#{offset_ms => calendar_offset(12)}),
    ?assertEqual(0.5, PhaseFull),
    ?assert(abs(yonder_climate:moon_illumination(PhaseFull) - 1.0) < 1.0e-6),
    {0, 2, 1, _} = yonder_climate:calendar(#{offset_ms => calendar_offset(24)}),
    {1, 1, 1, _} = yonder_climate:calendar(#{offset_ms => calendar_offset(192)}).

fictional_date_boundaries_test() ->
    Epoch=1767225600000,Day=yonder_climate:day_length_ms(),
    ?assertEqual(<<"1 Thaw, 0 CE">>,yonder_climate:format_date(Epoch)),
    ?assertEqual(<<"1 Thaw, 0 CE 12:00">>,yonder_climate:format_datetime(Epoch+Day div 2)),
    ?assertEqual(<<"24 Thaw, 0 CE 23:59">>,yonder_climate:format_datetime(Epoch+24*Day-1)),
    ?assertEqual(<<"1 Seed, 0 CE">>,yonder_climate:format_date(Epoch+24*Day)),
    ?assertEqual(<<"24 Turning, 0 CE">>,yonder_climate:format_date(Epoch+192*Day-1)),
    ?assertEqual(<<"1 Thaw, 1 CE">>,yonder_climate:format_date(Epoch+192*Day)),
    ?assertEqual(<<"24 Turning, 1 BCE 23:59">>,yonder_climate:format_datetime(Epoch-1)),
    Zero=yonder_climate:set_date(yonder_climate:new(32,32),0,1,1),
    ?assertMatch({0,1,1,_},yonder_climate:calendar(Zero)).

climate_set_moon_keeps_month_test() ->
    C0 = yonder_climate:set_date(yonder_climate:new(32, 32), 3, 4, 2),
    Full = yonder_climate:set_moon(C0, full),
    {3, 4, 13, 0.5} = yonder_climate:calendar(Full),
    New = yonder_climate:set_moon(Full, new),
    {3, 4, 1, +0.0} = yonder_climate:calendar(New),
    Noon = yonder_climate:set_hour(New, 12),
    {3, 4, 1, +0.0} = yonder_climate:calendar(Noon),
    {climate, Wire} = yonder_climate:msg(Noon),
    Day = maps:get(day_length_ms, Wire),
    ?assert(abs(maps:get(time_of_day_ms, Wire) - Day div 2) < 2000).

calendar_offset(DayIndex) ->
    Epoch = 1767225600000,
    DayMs = 21600000,
    Epoch + DayIndex * DayMs - erlang:system_time(millisecond).

distant_grid_512_size_test() ->
    S = yonder_map:distant_stride(),
    Xs = yonder_map:distant_sample_coords(512, S),
    Ys = yonder_map:distant_sample_coords(512, S),
    ?assertEqual(33, length(Xs)),
    ?assertEqual(33, length(Ys)),
    %% Sparse lattice only — do not build a 512² test map.
    Corners = maps:from_list([
        {{X, Y}, {X + Y, grass, 0}}
     || Y <- Ys, X <- Xs
    ]),
    Grid = yonder_map:distant_grid(Corners, 512, 512),
    ?assertEqual(33, maps:get(sx, Grid)),
    ?assertEqual(33, maps:get(sy, Grid)),
    ?assertEqual(33 * 33, length(maps:get(corners, Grid))),
    ?assertEqual({0, grass}, hd(maps:get(corners, Grid))),
    ?assertEqual({1024, grass}, lists:last(maps:get(corners, Grid))).

tile_reach_is_one_tile_test() ->
    ?assert(yonder_map:tile_reach(16.4, 16.4, 16, 16, 64, 64)),
    ?assert(yonder_map:tile_reach(16.4, 16.4, 17, 16, 64, 64)),
    ?assert(yonder_map:tile_reach(16.4, 16.4, 15, 15, 64, 64)),
    ?assertNot(yonder_map:tile_reach(16.4, 16.4, 18, 16, 64, 64)),
    ?assertNot(yonder_map:tile_reach(16.4, 16.4, 16, 18, 64, 64)).

local_range_is_25_tiles_test() ->
    ?assertEqual(25.0, yonder_map:local_range()),
    ?assert(yonder_map:in_range({0.0, 0.0}, {25.0, 0.0}, yonder_map:local_range())),
    ?assertNot(yonder_map:in_range({0.0, 0.0}, {25.1, 0.0}, yonder_map:local_range())),
    %% Diagonal just inside / outside the Euclidean circle.
    ?assert(yonder_map:in_range({0.0, 0.0}, {17.0, 17.0}, yonder_map:local_range())),
    ?assertNot(yonder_map:in_range({0.0, 0.0}, {18.0, 18.0}, yonder_map:local_range())).

context_hand_on_nearby_grass_offers_forage_test() ->
    World = grass_tile_world(16, 16),
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

context_adjacent_grass_offers_forage_test() ->
    World = grass_tile_world(17, 16),
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 17, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

context_shovel_on_grass_offers_dig_test() ->
    World = grass_tile_world(16, 16),
    Player = digger(20.0, 16.2, 16.2),
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}, {9, <<"Dig">>}], Acts).

context_shovel_on_rock_hides_dig_test() ->
    World = rock_tile_world(16, 16),
    Player = digger(20.0, 16.2, 16.2),
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

context_shovel_nearest_rock_hides_dig_test() ->
    World = mixed_rock_tile_world(16, 16),
    Player = digger(20.0, 16.1, 16.1),
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

context_shovel_nearest_soil_offers_dig_test() ->
    World = mixed_rock_tile_world(16, 16),
    Player = digger(20.0, 16.9, 16.1),
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}, {9, <<"Dig">>}], Acts).

context_hand_on_grass_hides_dig_test() ->
    World = grass_tile_world(16, 16),
    Player = (yonder_player:new(<<"pat">>))#{x => 16.2, y => 16.2},
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

context_shovel_far_tile_hides_dig_test() ->
    World = grass_tile_world(20, 20),
    Player = digger(20.0, 16.2, 16.2),
    Acts = yonder_context:actions(World, Player, {tile, 20, 20}),
    ?assertEqual([{1, <<"Examine">>}], Acts).

dig_duration_scales_with_skill_and_ql_test() ->
    Low = digger(1.0, 16.2, 16.2),
    High0 = digger(50.0, 16.2, 16.2),
    High = High0#{skills := #{foraging => 1.0, carpentry => 1.0, digging => 50.0}},
    ?assertEqual(5000, yonder_context:duration_ms(9, Low)),
    HighMs = yonder_context:duration_ms(9, High),
    ?assert(HighMs < 5000),
    ?assert(HighMs >= 1000).

context_selected_item_keeps_forage_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    P1 = yonder_player:select(yonder_player:add_item(P0, #{id => 1, type => stick, quality => 5.0}), 0),
    Acts = yonder_context:actions(World, P1, {tile, 16, 16}),
    ?assert(lists:keymember(4,1,Acts)).

context_far_grass_has_no_forage_test() ->
    World = grass_tile_world(20, 20),
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 20, 20}),
    ?assertEqual([{1, <<"Examine">>}], Acts),
    ?assertEqual(error, yonder_context:forage_tile(World, Player, {tile, 20, 20})),
    ?assertEqual({ok, 20, 20}, yonder_context:primary_tile({tile, 20, 20})).

context_examine_requires_tile_reach_test() ->
    World0 = grass_tile_world(16, 16),
    Near = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Far = Near#{x => 20.4, y => 20.4},
    ?assert(yonder_context:can_examine(World0, Near, {tile, 16, 16})),
    ?assert(yonder_context:can_examine(World0, Near, {tile, 17, 16})),
    ?assertNot(yonder_context:can_examine(World0, Near, {tile, 18, 16})),
    ?assertNot(yonder_context:can_examine(World0, Far, {tile, 16, 16})),
    Item = (yonder_item:new(3, stick, 8.0))#{tile_x => 16, tile_y => 16, ox => 0.5, oy => 0.5},
    World = World0#{items := #{3 => Item}},
    Other = #{id => 9, username => <<"sam">>, x => 16.6, y => 16.6},
    WorldP = World#{players := #{9 => Other}},
    ?assert(yonder_context:can_examine(World, Near, {item, 3})),
    ?assertNot(yonder_context:can_examine(World, Far, {item, 3})),
    ?assertEqual([{1, <<"Examine">>}], yonder_context:actions(World, Far, {item, 3})),
    ?assert(yonder_context:can_examine(WorldP, Near, {player, 9})),
    ?assertNot(yonder_context:can_examine(WorldP, Far, {player, 9})),
    Inv = yonder_player:add_item(Far, yonder_item:new(4, stick, 8.0)),
    ?assert(yonder_context:can_examine(World, Inv, {inv, 4})),
    ?assertEqual(
        [{1, <<"Examine">>}, {2, <<"Drop">>}],
        yonder_context:actions(World, Inv, {inv, 4})
    ).

context_exhausted_tile_hides_forage_test() ->
    Until = erlang:system_time(millisecond) + 60000,
    World = #{
        corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
        width => 64, height => 64,
        forage_until => #{{16, 16} => Until}
    },
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}], Acts),
    ?assert(yonder_context:exhausted(World, 16, 16)).

context_expired_exhaust_offers_forage_test() ->
    World = #{
        corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
        width => 64, height => 64,
        forage_until => #{{16, 16} => 1}
    },
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

forage_exhaust_ms_default_test() ->
    ?assertEqual(1800000, yonder_context:exhaust_ms()).

context_wall_in_hand_on_edge_offers_place_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    P1 = yonder_player:select(
        yonder_player:add_item(P0, #{id => 2, type => wooden_wall, quality => 12.0}),
        0
    ),
    Acts = yonder_context:actions(World, P1, {edge, h, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}, {7, <<"Place wall">>}], Acts).

forageable_resource_terrain_test() ->
    ?assert(yonder_map:forageable(grass)),
    ?assert(yonder_map:forageable(dirt)),
    ?assert(yonder_map:forageable(rock)).

forage_find_outcomes_test() ->
    Found = [yonder_craft:forage_find() || _ <- lists:seq(1, 250)],
    ?assert(lists:all(fun(T) -> lists:member(T, [stick, rock, blackberry, fibre]) end, Found)),
    ?assert(lists:member(stick, Found)),
    ?assert(lists:member(rock, Found)),
    ?assert(lists:member(blackberry, Found)),
    ?assertNot(lists:member(empty, Found)).

hand_stays_selected_until_activated_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, #{id => 1, type => stick, quality => 5.0}),
    ?assertEqual(none, maps:get(selected, P1)),
    P2 = yonder_player:select(P1, 0),
    ?assertEqual(0, maps:get(selected, P2)),
    P3 = yonder_player:select(P2, 255),
    ?assertEqual(none, maps:get(selected, P3)).

item_starts_undamaged_test() ->
    I = yonder_item:new(3, stick, 12.5),
    ?assertEqual(0, yonder_item:damage(I)),
    ?assertEqual(0.3, yonder_item:weight(I)),
    ?assertEqual(none, yonder_item:material(I)),
    ?assertEqual(0.2, yonder_item:weight(#{id => 1, type => rock, quality => 4.0})),
    ?assertEqual(stone, yonder_item:material(#{id => 1, type => rock, quality => 4.0})),
    ?assertEqual(0, yonder_item:damage(#{id => 1, type => rock, quality => 4.0})).

crude_knife_defaults_to_stone_test() ->
    Knife = yonder_item:new(8, crude_knife, 9.0),
    ?assertEqual(stone, yonder_item:material(Knife)),
    ?assertEqual(<<"stone crude knife">>, yonder_item:display_name(Knife)).

item_damage_vanishes_when_perishable_test() ->
    I0 = #{id => 1, type => stick, quality => 10.0, damage => 40},
    {ok, I1} = yonder_item:apply_damage(I0, 59),
    ?assertEqual(99, yonder_item:damage(I1)),
    gone = yonder_item:apply_damage(I1, 1).

item_load_drops_broken_perishables_test() ->
    Settled = yonder_item:settle_list([
        #{id => 1, type => stick, quality => 8.0, damage => 100},
        #{id => 2, type => scrap, quality => 3.0, damage => 100},
        #{id => 3, type => rock, quality => 5.0}
    ]),
    ?assertEqual(1, length(Settled)),
    [A] = Settled,
    ?assertEqual(rock, maps:get(type, A)),
    ?assertEqual(0, yonder_item:damage(A)).

inventory_damage_vanishes_perishable_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:select(
        yonder_player:add_item(P0, #{id => 1, type => rock, quality => 8.0, damage => 90}),
        0
    ),
    {ok, Text, P2} = yonder_player:apply_damage(P1, 0, 10),
    ?assertEqual([], maps:get(inventory, P2)),
    ?assertEqual(none, maps:get(selected, P2)),
    ?assertEqual(<<"Your stone rock falls apart.">>, Text).

inventory_scraps_vanish_at_100_test() ->
    P0 = yonder_player:add_item(
        yonder_player:new(<<"pat">>),
        #{id => 1, type => scrap, quality => 5.0, damage => 99}
    ),
    {ok, Text, P1} = yonder_player:apply_damage(P0, 0, 5),
    ?assertEqual([], maps:get(inventory, P1)),
    ?assertEqual(none, maps:get(selected, P1)),
    ?assertEqual(<<"Your scraps crumble to nothing.">>, Text).

inventory_encodes_damage_test() ->
    Player = #{
        inventory => [#{id => 7, type => stick, quality => 10.0, damage => 42}],
        selected => 0
    },
    <<Len:32/little, Body:Len/binary>> = yonder_proto:encode({inventory, Player}),
    <<111:16/little, Rest/binary>> = Body,
    <<0:8, 1:16/little, 7:64/little, 0:16/little, 255:8, Ql:16/little, 42:8, Wg:32/little,0:32,0:128>> = Rest,
    ?assertEqual(1000, Ql),
    ?assertEqual(300, Wg).

inventory_encodes_item_material_test() ->
    Player = #{
        inventory => [yonder_item:new(7, crude_knife, 10.0)],
        selected => 0
    },
    <<Len:32/little, Body:Len/binary>> = yonder_proto:encode({inventory, Player}),
    <<111:16/little, Rest/binary>> = Body,
    <<0:8, 1:16/little, 7:64/little, 7:16/little, 0:8, _Ql:16/little, 0:8, _Wg:32/little,0:32,0:128>> = Rest.

context_inventory_offers_examine_and_drop_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, #{id => 4, type => stick, quality => 8.0}),
    Acts = yonder_context:actions(World, P1, {inv, 4}),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}], Acts).

context_rock_on_rock_offers_knife_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, #{id => 1, type => rock, quality => 10.0}),
    P2 = yonder_player:add_item(P1, #{id => 2, type => rock, quality => 12.0}),
    P3 = yonder_player:select(P2, 0),
    Acts = yonder_context:actions(World, P3, {inv, 2}),
    ?assertEqual(
        [{1, <<"Examine">>}, {2, <<"Drop">>}, {3, <<"Combine">>}, {8, <<"Create crude knife">>}],
        [A||{Id,_}=A<-Acts,Id<20]
    ),
    Same = yonder_context:actions(World, P3, {inv, 1}),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}], Same).

context_stick_on_stick_hides_combine_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, stick, 10.0, 0.3)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, stick, 12.0, 0.3)),
    P3 = yonder_player:select(P2, 0),
    Acts = yonder_context:actions(World, P3, {inv, 2}),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}], Acts).

context_log_on_log_hides_combine_test() ->
    Logs=[yonder_item:new(1,log,10.0,20.0),yonder_item:new(2,log,12.0,20.0)],
    P=(yonder_player:new(<<"pat">>))#{inventory=>Logs,selected=>0},
    ?assertNot(lists:keymember(3,1,yonder_context:actions(#{},P,{inv,2}))).

combine_rocks_sums_weight_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, rock, 10.0, 0.2)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, rock, 30.0, 0.4)),
    P3 = yonder_player:select(P2, 0),
    {ok, Keep} = yonder_player:selected_item(P3),
    {ok, Add} = yonder_player:item_by_id(P3, 2),
    {ok, Merged} = yonder_item:combine(Keep, Add),
    {ok, _, P4} = yonder_player:take_id(P3, 2),
    {ok, P5} = yonder_player:replace_id(P4, 1, Merged),
    {ok, Rock} = yonder_player:item_by_id(P5, 1),
    ?assertEqual(none, yonder_player:item_by_id(P5, 2)),
    ?assertEqual(0.6, yonder_item:weight(Rock)),
    ?assertEqual(rock, maps:get(type, Rock)),
    ?assertEqual(stone, yonder_item:material(Rock)),
    %% (10*0.2 + 30*0.4) / 0.6 = 23.333...
    ?assert(abs(maps:get(quality, Rock) - (10.0 * 0.2 + 30.0 * 0.4) / 0.6) < 1.0e-6),
    {ok, Still} = yonder_player:selected_item(P5),
    ?assertEqual(1, maps:get(id, Still)).

combine_rocks_averages_damage_test() ->
    A = (yonder_item:new(1, rock, 20.0, 0.2))#{damage => 10},
    B = (yonder_item:new(2, rock, 20.0, 0.6))#{damage => 30},
    {ok, Merged} = yonder_item:combine(A, B),
    ?assertEqual(0.8, yonder_item:weight(Merged)),
    %% (10*0.2 + 30*0.6) / 0.8 = 25
    ?assertEqual(25, yonder_item:damage(Merged)).

combine_rejects_different_types_test() ->
    A = yonder_item:new(1, rock, 10.0, 0.2),
    B = yonder_item:new(2, stick, 10.0, 0.3),
    ?assertEqual(false, yonder_item:can_combine(A, B)),
    {error, <<"Those cannot be combined">>} = yonder_item:combine(A, B).

combine_dirt_sums_weight_test() ->
    A = yonder_item:new(1, dirt, 10.0, 20.0),
    B = yonder_item:new(2, dirt, 30.0, 20.0),
    {ok, Merged} = yonder_item:combine(A, B),
    ?assertEqual(40.0, yonder_item:weight(Merged)),
    ?assertEqual(dirt, maps:get(type, Merged)),
    ?assert(abs(maps:get(quality, Merged) - 20.0) < 1.0e-6),
    Peat = yonder_item:new(3, peat, 12.0, 20.0),
    ?assertEqual(false, yonder_item:can_combine(A, Peat)).

knap_knife_makes_knife_and_wears_tool_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, #{id => 1, type => rock, quality => 20.0}),
    P2 = yonder_player:add_item(P1, #{id => 2, type => rock, quality => 18.0}),
    P3 = yonder_player:select(P2, 0),
    {ok, Ql, Forage1} = yonder_craft:knap_knife(P3, 2),
    ?assert(Ql >= 1.0),
    ?assert(Forage1 > 1.0),
    {ok, Taken, P4} = yonder_player:take_id(P3, 2),
    ?assertEqual(rock, maps:get(type, Taken)),
    Knife = yonder_item:new(3, crude_knife, Ql),
    P5 = yonder_player:add_item(P4, Knife),
    {ok, _, P6} = yonder_player:apply_damage_id(P5, 1, 10),
    Types = [maps:get(type, I) || I <- maps:get(inventory, P6)],
    ?assertEqual([rock, crude_knife], Types),
    {ok, Tool} = yonder_player:item_by_id(P6, 1),
    ?assertEqual(10, yonder_item:damage(Tool)),
    ?assertEqual(stone, yonder_item:material(Knife)),
    ?assertEqual(0.15, yonder_item:weight(Knife)).

take_id_shifts_selected_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, #{id => 1, type => stick, quality => 5.0}),
    P2 = yonder_player:add_item(P1, #{id => 2, type => rock, quality => 5.0}),
    P3 = yonder_player:select(P2, 1),
    {ok, _, P4} = yonder_player:take_id(P3, 1),
    ?assertEqual(0, maps:get(selected, P4)),
    {ok, Rock} = yonder_player:selected_item(P4),
    ?assertEqual(2, maps:get(id, Rock)).

skill_tick_shrinks_test() ->
    A = yonder_craft:tick_skill(1.0),
    B = yonder_craft:tick_skill(90.0),
    ?assert(A > 1.0),
    ?assert(B > 90.0),
    ?assert((A - 1.0) > (B - 90.0)).

shaft_defaults_test() ->
    S = yonder_item:new(9, shaft, 12.0),
    ?assertEqual(0.2, yonder_item:weight(S)),
    ?assertEqual(none, yonder_item:material(S)),
    ?assertEqual(<<"shaft">>, yonder_item:display_name(S)),
    ?assertEqual(8, yonder:item_type_id(shaft)).

handle_defaults_test() ->
    H = yonder_item:new(10, handle, 12.0),
    ?assertEqual(0.1, yonder_item:weight(H)),
    ?assertEqual(none, yonder_item:material(H)),
    ?assertEqual(<<"handle">>, yonder_item:display_name(H)),
    ?assertEqual(9, yonder:item_type_id(handle)).

shovel_head_defaults_test() ->
    H = yonder_item:new(11, shovel_head, 12.0),
    ?assertEqual(1.0, yonder_item:weight(H)),
    ?assertEqual(stone, yonder_item:material(H)),
    ?assertEqual(<<"stone shovel head">>, yonder_item:display_name(H)),
    ?assertEqual(10, yonder:item_type_id(shovel_head)).

shovel_defaults_test() ->
    S = yonder_item:new(12, shovel, 12.0),
    ?assertEqual(1.2, yonder_item:weight(S)),
    ?assertEqual(stone, yonder_item:material(S)),
    ?assertEqual(<<"stone shovel">>, yonder_item:display_name(S)),
    ?assertEqual(11, yonder:item_type_id(shovel)).

hatchet_defaults_test() ->
    H = yonder_item:new(13, hatchet, 12.0),
    ?assertEqual(1.1, yonder_item:weight(H)),
    ?assertEqual(stone, yonder_item:material(H)),
    ?assertEqual(<<"stone hatchet">>, yonder_item:display_name(H)),
    ?assertEqual(20, yonder:item_type_id(hatchet)),
    Head = yonder_item:new(14, hatchet_head, 12.0),
    ?assertEqual(1.0, yonder_item:weight(Head)),
    ?assertEqual(19, yonder:item_type_id(hatchet_head)),
    ?assertEqual(21, yonder:item_type_id(log)),
    ?assertEqual(22, yonder:item_type_id(felled_tree)),
    Log = yonder_item:new(15, log, 20.0, 12.0),
    ?assertEqual(pine, yonder_item:material(Log)),
    ?assertEqual(<<"pine log">>, yonder_item:display_name(Log)),
    Felled = yonder_item:new(16, felled_tree, 20.0, 80.0),
    ?assertEqual(pine, yonder_item:material(Felled)),
    ?assertEqual(<<"felled pine tree">>, yonder_item:display_name(Felled)).

food_item_types_test() ->
    ?assertEqual(12, yonder:item_type_id(blackberry)),
    ?assertEqual(13, yonder:item_type_id(bread)),
    ?assertEqual(14, yonder:item_type_id(cooked_meat)),
    ?assertEqual(15, yonder:item_type_id(stew)),
    ?assertEqual(16, yonder:item_type_id(water)),
    ?assertEqual(blackberry, yonder:item_type_from_id(12)),
    ?assertEqual(<<"blackberries">>, yonder:item_name(blackberry)),
    B = yonder_item:new(1, blackberry, 10.0),
    ?assertEqual(0.05, yonder_item:weight(B)).

context_knife_on_stick_offers_shaft_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    Player = carver(20.0, 40.0, 0.3),
    Acts = yonder_context:actions(World, Player, {inv, 2}),
    Shaft = <<"Shaft  75%">>,
    Handle = <<"Handle  75%">>,
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}, {20, Shaft}, {21, Handle}], Acts).

context_light_stick_still_shows_shaft_chance_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    Player = carver(20.0, 40.0, 0.1),
    Acts = yonder_context:actions(World, Player, {inv, 2}),
    Shaft = <<"Shaft  75%">>,
    Handle = <<"Handle  75%">>,
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}, {20, Shaft}, {21, Handle}], Acts).

context_hand_on_stick_hides_shaft_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(2, stick, 40.0, 0.3)),
    Acts = yonder_context:actions(World, P1, {inv, 2}),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}], Acts).

context_rock_on_light_rock_shows_shovel_head_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    Player = knapper(20.0, 40.0, 0.2),
    Acts = yonder_context:actions(World, Player, {inv, 2}),
    Head = chance_lbl(<<"Shovel head">>, 12.0, 40.0),
    HatchetHead = chance_lbl(<<"Hatchet head">>, 12.0, 40.0),
    PickaxeHead = chance_lbl(<<"Pickaxe head">>, 12.0, 40.0),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}, {22, Head}, {25, HatchetHead}, {28, PickaxeHead}], [A||{Id,_}=A<-Acts,Id=/=8,Id=/=3]).

context_head_on_shaft_offers_create_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    Player = assembler(40.0, 40.0),
    Acts = yonder_context:actions(World, Player, {inv, 2}),
    Shovel = chance_lbl(<<"Shovel">>, 8.0, 40.0),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}, {23, Shovel}], Acts).

context_shaft_on_head_offers_create_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = assembler(40.0, 40.0),
    Player = yonder_player:select(P0, 1),
    Acts = yonder_context:actions(World, Player, {inv, 1}),
    Shovel = chance_lbl(<<"Shovel">>, 8.0, 40.0),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}, {24, Shovel}], Acts).

craft_shaft_success_leaves_excess_test() ->
    P0 = carver(20.0, 40.0, 0.3),
    {ok, success, P1, Product, Meta} = yonder_craft:try_craft(P0, 20, 2, success),
    ?assertEqual(shaft, maps:get(type, Product)),
    ?assertEqual(0.2, maps:get(weight, Product)),
    ?assert(maps:get(quality, Product) >= 1.0),
    ?assert(maps:get(chance, Meta) >= 5.0),
    {ok, Stick} = yonder_player:item_by_id(P1, 2),
    ?assertEqual(stick, maps:get(type, Stick)),
    ?assertEqual(0.1, yonder_item:weight(Stick)),
    ?assertEqual(40.0, maps:get(quality, Stick)),
    {ok, Knife} = yonder_player:item_by_id(P1, 1),
    ?assertEqual(crude_knife, maps:get(type, Knife)),
    ?assert(maps:get(carpentry, maps:get(skills, P1)) > 1.0).

craft_shaft_exact_weight_consumes_stick_test() ->
    P0 = carver(20.0, 40.0, 0.2),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 20, 2, success),
    ?assertEqual(0.2, maps:get(weight, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 2)),
    {ok, Knife} = yonder_player:item_by_id(P1, 1),
    ?assertEqual(1, maps:get(id, Knife)).

craft_shaft_fail_damages_and_preserves_weight_test() ->
    P0 = carver(20.0, 40.0, 0.3),
    {ok, fail, P1, Meta} = yonder_craft:try_craft(P0, 20, 2, fail),
    ?assertEqual(false, maps:get(ruined, Meta)),
    {ok, Stick} = yonder_player:item_by_id(P1, 2),
    ?assertEqual(stick, maps:get(type, Stick)),
    ?assertEqual(15, yonder_item:damage(Stick)),
    ?assertEqual(0.3, yonder_item:weight(Stick)),
    Types = [maps:get(type, I) || I <- maps:get(inventory, P1)],
    ?assertEqual([crude_knife, stick], Types).

craft_fail_allows_exact_weight_retry_test() ->
    lists:foreach(fun({Act, P0, Weight}) ->
        {ok, fail, P1, _} = yonder_craft:try_craft(P0, Act, 2, fail),
        {ok, Material} = yonder_player:item_by_id(P1, 2),
        ?assertEqual(Weight, yonder_item:weight(Material)),
        ?assertEqual(15, yonder_item:damage(Material)),
        ?assertEqual(ok, yonder_craft:can_craft(P1, Act, 2)),
        {ok, success, P2, Product, _} = yonder_craft:try_craft(P1, Act, 2, success),
        ?assertEqual(Weight, maps:get(weight, Product)),
        ?assertEqual(none, yonder_player:item_by_id(P2, 2))
    end, [{20, carver(20.0, 40.0, 0.2), 0.2},
          {21, carver(20.0, 40.0, 0.1), 0.1},
          {22, knapper(20.0, 40.0, 1.0), 1.0},
          {25, knapper(20.0, 40.0, 1.0), 1.0}]).

craft_failure_still_destroys_fully_damaged_material_test() ->
    P0 = carver(20.0, 40.0, 0.2),
    {ok, Stick} = yonder_player:item_by_id(P0, 2),
    {ok, P1} = yonder_player:replace_id(P0, 2, Stick#{damage => 85}),
    {ok, fail, P2, Meta} = yonder_craft:try_craft(P1, 20, 2, fail),
    ?assertEqual(true, maps:get(ruined, Meta)),
    ?assertEqual(none, yonder_player:item_by_id(P2, 2)),
    ?assertMatch({ok, #{type := crude_knife}}, yonder_player:item_by_id(P2, 1)).

craft_shaft_too_light_errors_test() ->
    P0 = carver(20.0, 40.0, 0.1),
    {error, Reason} = yonder_craft:try_craft(P0, 20, 2, success),
    ?assertEqual(<<"Need at least 0.20 kg of stick">>, Reason).

craft_handle_success_leaves_excess_test() ->
    P0 = carver(20.0, 40.0, 0.2),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 21, 2, success),
    ?assertEqual(handle, maps:get(type, Product)),
    ?assertEqual(0.1, maps:get(weight, Product)),
    {ok, Stick} = yonder_player:item_by_id(P1, 2),
    ?assertEqual(stick, maps:get(type, Stick)),
    ?assertEqual(0.1, yonder_item:weight(Stick)),
    {ok, Knife} = yonder_player:item_by_id(P1, 1),
    ?assertEqual(crude_knife, maps:get(type, Knife)).

craft_shovel_head_success_consumes_rock_test() ->
    P0 = knapper(20.0, 40.0, 1.0),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 22, 2, success),
    ?assertEqual(shovel_head, maps:get(type, Product)),
    ?assertEqual(1.0, maps:get(weight, Product)),
    ?assertEqual(stone, maps:get(material, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 2)),
    {ok, Knife} = yonder_player:item_by_id(P1, 1),
    ?assertEqual(rock, maps:get(type, Knife)).

craft_shovel_head_too_light_errors_test() ->
    P0 = knapper(20.0, 40.0, 0.2),
    {error, Reason} = yonder_craft:try_craft(P0, 22, 2, success),
    ?assertEqual(<<"Need at least 1.00 kg of rock">>, Reason).

create_shovel_success_consumes_both_test() ->
    P0 = assembler(40.0, 40.0),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 23, 2, success),
    ?assertEqual(shovel, maps:get(type, Product)),
    ?assertEqual(1.2, maps:get(weight, Product)),
    ?assertEqual(stone, maps:get(material, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 1)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 2)).

create_shovel_reverse_success_test() ->
    P0 = yonder_player:select(assembler(30.0, 50.0), 1),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 24, 1, success),
    ?assertEqual(shovel, maps:get(type, Product)),
    ?assertEqual(1.2, maps:get(weight, Product)),
    ?assertEqual(stone, maps:get(material, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 1)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 2)).

create_shovel_fail_damages_target_test() ->
    P0 = assembler(40.0, 40.0),
    {ok, fail, P1, Meta} = yonder_craft:try_craft(P0, 23, 2, fail),
    ?assertEqual(false, maps:get(ruined, Meta)),
    {ok, Shaft} = yonder_player:item_by_id(P1, 2),
    ?assertEqual(shaft, maps:get(type, Shaft)),
    ?assertEqual(12, yonder_item:damage(Shaft)),
    ?assertEqual(0.2, yonder_item:weight(Shaft)),
    {ok, Head} = yonder_player:item_by_id(P1, 1),
    ?assertEqual(shovel_head, maps:get(type, Head)),
    ?assertEqual(0, yonder_item:damage(Head)),
    ?assertEqual(1.0, yonder_item:weight(Head)),
    {ok, success, P2, Product, _} = yonder_craft:try_craft(P1, 23, 2, success),
    ?assertEqual(1.2, maps:get(weight, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P2, 1)),
    ?assertEqual(none, yonder_player:item_by_id(P2, 2)).

craft_success_chance_scales_test() ->
    Low = yonder_craft:success_chance(1.0, 5.0, 20.0),
    Mid = yonder_craft:success_chance(5.0, 5.0, 50.0),
    High = yonder_craft:success_chance(50.0, 5.0, 90.0),
    QlLow = yonder_craft:success_chance(10.0, 5.0, 10.0),
    QlHigh = yonder_craft:success_chance(10.0, 5.0, 90.0),
    ?assert(Low < Mid),
    ?assert(Mid < High),
    ?assert(QlLow < QlHigh),
    ?assert(Low >= 5.0),
    ?assert(High =< 95.0).

replace_id_keeps_slot_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, stick, 10.0, 0.3)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, rock, 8.0)),
    P3 = yonder_player:select(P2, 1),
    {ok, P4} = yonder_player:replace_id(P3, 1, yonder_item:new(1, stick, 10.0, 0.1)),
    [Stick, Rock] = maps:get(inventory, P4),
    ?assertEqual(0.1, yonder_item:weight(Stick)),
    ?assertEqual(2, maps:get(id, Rock)),
    ?assertEqual(1, maps:get(selected, P4)).

aoi_cell_size_preserves_local_range_test() ->
    ?assertEqual(25.0,yonder_map:local_range()),
    ?assert(yonder_map:aoi_cell_size()<yonder_map:local_range()).

aoi_cell_origin_and_boundary_test() ->
    S=yonder_map:aoi_cell_size(),
    ?assertEqual({0, 0}, yonder_map:aoi_cell(0.05, 0.05)),
    ?assertEqual({0, 0}, yonder_map:aoi_cell(S-0.1, S-0.1)),
    ?assertEqual({1, 0}, yonder_map:aoi_cell(S, 0.5)),
    ?assertEqual({1, 1}, yonder_map:aoi_cell(S, S)).

aoi_cells_near_clamps_to_map_test() ->
    Origin = yonder_map:aoi_cells_near(0.1, 0.1, 512, 512),
    ?assertEqual(lists:sort(Origin), lists:usort(Origin)),
    ?assert(lists:all(fun({X, Y}) -> X >= 0 andalso Y >= 0 end, Origin)),
    ?assert(lists:member({0, 0}, Origin)),
    ?assert(lists:member({1, 0}, Origin)),
    ?assert(lists:member({0, 1}, Origin)).

aoi_circle_cells_cover_small_rectangular_maps_test()->
    [begin
        S=yonder_map:aoi_cell_size(),Cells=yonder_map:aoi_cells_near(X,Y,W,H,R),
        ?assert(lists:all(fun({Cx,Cy})->Cx>=0 andalso Cy>=0 andalso Cx*S<W andalso Cy*S<H end,Cells)),
        [case yonder_map:in_range({X,Y},{Px,Py},R) of
            true->?assert(lists:member(yonder_map:aoi_cell(Px,Py),Cells));false->ok end
            ||Px<-lists:seq(0,W-1),Py<-lists:seq(0,H-1)]
    end||{W,H}<-[{1,1},{7,39},{49,13}],{X,Y}<-[{0.0,0.0},{0.5,0.5}],R<-[0.1,6,25,64]],
    %% The old surrounding square included buckets wholly outside the circle.
    ?assertNot(lists:member({2,2},yonder_map:aoi_cells_near(0.1,0.1,512,512,25))).

aoi_grid_ignores_distant_players_test() ->
    G0 = yonder_aoi:new(),
    G1 = yonder_aoi:insert(G0, 1, 10.0, 10.0),
    G2 = yonder_aoi:insert(G1, 2, 12.0, 11.0),
    G3 = yonder_aoi:insert(G2, 3, 400.0, 400.0),
    Near = lists:sort(yonder_aoi:occupants_near(G3, 10.0, 10.0, 1, 512, 512)),
    ?assertEqual([2], Near),
    Far = yonder_aoi:occupants_near(G3, 400.0, 400.0, 3, 512, 512),
    ?assertEqual([], Far).

aoi_grid_move_changes_cell_test() ->
    G0 = yonder_aoi:insert(yonder_aoi:new(), 1, 10.0, 10.0),
    G1 = yonder_aoi:move(G0, 1, 10.0, 10.0, 80.0, 80.0),
    ?assertEqual([], yonder_aoi:occupants_near(G1, 10.0, 10.0, 512, 512)),
    ?assertEqual([1], yonder_aoi:occupants_near(G1, 80.0, 80.0, 512, 512)).

aoi_grid_delete_test() ->
    G0 = yonder_aoi:insert(yonder_aoi:new(), 1, 10.0, 10.0),
    G1 = yonder_aoi:delete(G0, 1, 10.0, 10.0),
    ?assertEqual([], yonder_aoi:occupants_near(G1, 10.0, 10.0, 512, 512)).

aoi_cells_cover_euclidean_range_test() ->
    R = yonder_map:local_range(),
    Max = 512.0 - 0.1,
    Observers = [{0.1, 0.1}, {25.0, 25.0}, {256.0, 256.0}, {500.0, 10.0}, {511.0, 511.0}],
    Deltas = [{R, 0.0}, {0.0, R}, {-R, 0.0}, {0.0, -R}, {R * 0.7, R * 0.7}],
    lists:foreach(
        fun({Ox, Oy}) ->
            Cells = yonder_map:aoi_cells_near(Ox, Oy, 512, 512),
            lists:foreach(
                fun({Dx, Dy}) ->
                    X = max(0.05, min(Max, Ox + Dx)),
                    Y = max(0.05, min(Max, Oy + Dy)),
                    case yonder_map:in_range({Ox, Oy}, {X, Y}, R) of
                        true ->
                            ?assert(lists:member(yonder_map:aoi_cell(X, Y), Cells));
                        false ->
                            ok
                    end
                end,
                Deltas
            )
        end,
        Observers
    ).

new_player_spawns_at_file_point_test() ->
    P = yonder_player:new(<<"alice">>, {40.0, 12.5}),
    Q = yonder_player:new(<<"bob">>, {40.0, 12.5}),
    ?assertEqual(40.0, maps:get(x, P)),
    ?assertEqual(12.5, maps:get(y, P)),
    ?assertEqual(40.0, maps:get(x, Q)),
    ?assertEqual(12.5, maps:get(y, Q)).

player_moving_flag_starts_false_and_can_update_test() ->
    P0 = yonder_player:new(<<"pat">>),
    ?assertEqual(false, maps:get(moving, P0)),
    %% Must use => so the key can be written on a player loaded before this field existed.
    P1 = P0#{x := 1.0, y := 1.0, yaw := 0.0, last_move_us := 1, moving => true},
    ?assertEqual(true, maps:get(moving, P1)),
    P2 = maps:remove(moving, P0),
    P3 = P2#{moving => false},
    ?assertEqual(false, maps:get(moving, P3)).

map_path_resolves_string_and_binary_test() ->
    application:load(yonder),
    Prev = application:get_env(yonder, map_file),
    try
        application:set_env(yonder, map_file, "priv/maps/default.ymap"),
        Path1 = yonder_map:map_path(),
        ?assert(is_list(Path1)),
        ?assert(length(Path1) > 0),
        application:set_env(yonder, map_file, <<"priv/maps/default.ymap">>),
        Path2 = yonder_map:map_path(),
        ?assert(is_list(Path2)),
        ?assertEqual(Path1, Path2)
    after
        case Prev of
            undefined -> application:unset_env(yonder, map_file);
            {ok, V} -> application:set_env(yonder, map_file, V)
        end
    end.

ymap_roundtrip_nonsquare_test() ->
    W = 64,
    H = 32,
    Corners = yonder_map:generate(W, H),
    Map = #{width => W, height => H, spawn => {10.0, 20.0, 1.5}, corners => Corners},
    Path = tmp_ymap(),
    ok = yonder_map:save(Path, Map),
    {ok, Loaded} = yonder_map:load(Path),
    file:delete(Path),
    ?assertEqual(W, maps:get(width, Loaded)),
    ?assertEqual(H, maps:get(height, Loaded)),
    ?assertEqual(maps:get({3, 4}, Corners), maps:get({3, 4}, maps:get(corners, Loaded))),
    ?assertEqual(maps:get({64, 32}, Corners), maps:get({64, 32}, maps:get(corners, Loaded))),
    {Sx, Sy, Yaw} = maps:get(spawn, Loaded),
    ?assertEqual(10.0, Sx),
    ?assertEqual(20.0, Sy),
    ?assertEqual(1.5, Yaw).

ymap_skips_unknown_section_test() ->
    W = 8,
    H = 8,
    Corners = yonder_map:generate(W, H),
    Path = tmp_ymap(),
    ok = yonder_map:save(Path, #{width => W, height => H, spawn => {4.0, 4.0, 0.0}, corners => Corners}),
    {ok, Bin} = file:read_file(Path),
    <<"YMAP", Ver:16/little, Ww:16/little, Hh:16/little,
      Sx:32/little-float, Sy:32/little-float, Yaw:32/little-float,
      1:32/little, Rest/binary>> = Bin,
    Dummy = <<"hello">>,
    Out = <<
        "YMAP", Ver:16/little, Ww:16/little, Hh:16/little,
        Sx:32/little-float, Sy:32/little-float, Yaw:32/little-float,
        2:32/little,
        99:32/little, (byte_size(Dummy)):32/little, Dummy/binary,
        Rest/binary
    >>,
    ok = file:write_file(Path, Out),
    {ok, Loaded} = yonder_map:load(Path),
    file:delete(Path),
    ?assertEqual(maps:get({1, 1}, Corners), maps:get({1, 1}, maps:get(corners, Loaded))).

ymap_rejects_bad_files_test() ->
    Path = tmp_ymap(),
    ?assertEqual({error, enoent}, yonder_map:load(Path)),
    ok = file:write_file(Path, <<"NOPE">>),
    ?assertEqual({error, bad_magic}, yonder_map:load(Path)),
    file:delete(Path),
    Zero = <<
        "YMAP", 1:16/little, 0:16/little, 8:16/little,
        1.0:32/little-float, 1.0:32/little-float, 0.0:32/little-float,
        0:32/little
    >>,
    ok = file:write_file(Path, Zero),
    ?assertEqual({error, bad_size}, yonder_map:load(Path)),
    file:delete(Path).

ymap_clamps_spawn_test() ->
    W = 16,
    H = 8,
    Corners = yonder_map:generate(W, H),
    Path = tmp_ymap(),
    ok = yonder_map:save(Path, #{
        width => W, height => H, spawn => {-10.0, 1000.0, 0.0}, corners => Corners
    }),
    {ok, Loaded} = yonder_map:load(Path),
    file:delete(Path),
    {Sx, Sy, _} = maps:get(spawn, Loaded),
    ?assertEqual(0.05, Sx),
    ?assertEqual(float(H) - 0.05, Sy).

nonsquare_chunk_and_clamp_test() ->
    ?assertEqual({0, 0, 32, 32}, yonder_map:chunk_rect(0, 0, 64, 40)),
    ?assertEqual({32, 0, 32, 32}, yonder_map:chunk_rect(1, 0, 64, 40)),
    ?assertEqual({0, 32, 32, 8}, yonder_map:chunk_rect(0, 1, 64, 40)),
    ?assertEqual({63.95, 31.95}, yonder_map:clamp_pos(100.0, 100.0, 64, 32)),
    ?assertEqual({0.05, 0.05}, yonder_map:clamp_pos(-1.0, -1.0, 64, 32)),
    Chunks = yonder_map:interest_chunks(1.0, 1.0, 64, 40),
    ?assert(lists:member({0, 0}, Chunks)),
    ?assert(lists:member({1, 1}, Chunks)).

chunk_corners_is_local_rect_test() ->
    Full = #{
        {0, 0} => {1, grass}, {1, 0} => {2, dirt}, {2, 0} => {3, sand},
        {0, 1} => {4, peat}, {1, 1} => {5, rock}, {2, 1} => {6, grass},
        {0, 2} => {7, dirt}, {1, 2} => {8, sand}, {2, 2} => {9, peat}
    },
    ?assertEqual(
        [{5, rock}, {6, grass}, {8, sand}, {9, peat}],
        yonder_map:chunk_corners(Full, 1, 1, 1, 1)
    ).

interest_chunks_inland_window_is_81_test() ->
    %% 4-chunk radius is 9×9 when it is not clipped by the map edge.
    C128 = yonder_map:interest_chunks(64.0, 64.0, 128, 128),
    C512 = yonder_map:interest_chunks(256.0, 256.0, 512, 512),
    ?assertEqual(16, length(C128)),
    ?assertEqual(81, length(C512)).

ymap_trees_roundtrip_test() ->
    W = 16,
    H = 8,
    Corners = yonder_map:generate(W, H),
    Tree = #{
        id => 1, type => 0, stage => 3, tile_x => 3, tile_y => 2,
        ox => 0.25, oy => 0.5, yaw => 40, scale => 140, planted_ms => 0
    },
    Path = tmp_ymap(),
    ok = yonder_map:save(Path, #{
        width => W, height => H, spawn => {4.0, 4.0, 0.0},
        corners => Corners, trees => #{1 => Tree}
    }),
    {ok, Loaded} = yonder_map:load(Path),
    file:delete(Path),
    Got = maps:get(1, maps:get(trees, Loaded)),
    ?assertEqual(1, maps:get(id, Got)),
    ?assertEqual(3, maps:get(tile_x, Got)),
    ?assertEqual(2, maps:get(tile_y, Got)),
    ?assert(abs(maps:get(ox, Got) - 0.25) < 0.001),
    ?assertEqual(40, maps:get(yaw, Got)).

ymap_rejects_two_trees_on_one_tile_test() ->
    W = 16,
    H = 8,
    Corners = yonder_map:generate(W, H),
    T = #{type => 0, stage => 3, tile_x => 3, tile_y => 2,
          ox => 0.25, oy => 0.5, yaw => 40, scale => 128, planted_ms => 0},
    Path = tmp_ymap(),
    ok = yonder_map:save(Path, #{
        width => W, height => H, spawn => {4.0, 4.0, 0.0},
        corners => Corners, trees => #{1 => T#{id => 1}, 2 => T#{id => 2}}
    }),
    ?assertEqual({error, duplicate_tree_tile}, yonder_map:load(Path)),
    file:delete(Path).

can_plant_tree_one_per_tile_test() ->
    TreeAt = yonder_map:index_trees_by_tile(#{
        1 => #{tile_x => 3, tile_y => 2}
    }),
    ?assertEqual(#{ {3, 2} => 1 }, TreeAt),
    ?assertNot(yonder_map:can_plant_tree(TreeAt, 3, 2, 16, 8)),
    ?assert(yonder_map:can_plant_tree(TreeAt, 4, 2, 16, 8)),
    ?assertNot(yonder_map:can_plant_tree(TreeAt, -1, 0, 16, 8)),
    ?assertNot(yonder_map:can_plant_tree(TreeAt, 16, 0, 16, 8)).

chunk_trees_stay_in_own_chunk_test() ->
    ?assertEqual([{0, 0}], yonder_map:chunks_for_item(1, 1)),
    ?assertEqual([{1, 0}], yonder_map:chunks_for_item(40, 1)),
    A = #{
        id => 1, type => 0, stage => 3, tile_x => 1, tile_y => 1,
        ox => 0.5, oy => 0.5, yaw => 0, scale => 128
    },
    B = #{
        id => 2, type => 0, stage => 3, tile_x => 40, tile_y => 1,
        ox => 0.5, oy => 0.5, yaw => 0, scale => 128
    },
    Pad = lists:duplicate(33 * 33, {0, grass}),
    ChunkA = #{
        x => 0, y => 0, tw => 32, th => 32, corners => Pad,
        walls => [], items => [], trees => [A]
    },
    ChunkB = #{
        x => 1, y => 0, tw => 32, th => 32, corners => Pad,
        walls => [], items => [], trees => [B]
    },
    {ok, [{chunk_data, DA}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({chunk_data, ChunkA})
    ),
    {ok, [{chunk_data, DB}], <<>>} = yonder_proto:decode_frames(
        yonder_proto:encode({chunk_data, ChunkB})
    ),
    ?assertEqual([1], [maps:get(id, T) || T <- maps:get(trees, DA)]),
    ?assertEqual([2], [maps:get(id, T) || T <- maps:get(trees, DB)]).

tree_occupancy_indexes_chunk_cell_test() ->
    Trees = #{
        1 => #{tile_x => 1, tile_y => 1},
        2 => #{tile_x => 17, tile_y => 1},
        3 => #{tile_x => 2, tile_y => 1}
    },
    Occ = yonder_map:tree_occupancy(Trees, 32, 32),
    Sx = length(yonder_map:distant_sample_coords(32, 16)),
    ?assertEqual(2, lists:nth(1, Occ)),
    ?assertEqual(1, lists:nth(2, Occ)),
    ?assertEqual(0, lists:nth(Sx + 1, Occ)).

tree_context_examine_test() ->
    Tree = #{
        id => 9, type => 0, stage => 3, tile_x => 4, tile_y => 5,
        ox => 0.5, oy => 0.5, yaw => 0, scale => 128
    },
    World = #{trees => #{9 => Tree}, width => 16, height => 16, corners => #{},
              walls => #{}, items => #{}, players => #{}, forage_until => #{}},
    Player = #{selected => none, x => 4.2, y => 5.2},
    ?assertEqual({tree, 9}, yonder_context:decode_target({7, 0, 0, 0, 9})),
    ?assertEqual([{1, <<"Examine">>}], yonder_context:actions(World, Player, {tree, 9})),
    ?assertEqual([], yonder_context:actions(World, Player, {tree, 8})),
    ?assertEqual(
        <<"You examine a pine tree.">>,
        yonder_context:examine(World, Player, {tree, 9})
    ),
    ?assertEqual(<<"You see nothing of interest.">>, yonder_context:examine(World, Player, {tree, 8})).

context_wound_examine_test() ->
    C0 = yonder_condition:new(),
    {ok, C1} = yonder_condition:apply_damage(C0, left_leg, 2.0, #{}),
    {ok, C2} = yonder_condition:apply_damage(C1, left_leg, 20.0, #{type => wound}),
    {ok, C3} = yonder_condition:apply_damage(C2, left_leg, 8.0, #{type => bite}),
    Player = (yonder_player:new(<<"pat">>))#{condition => C3},
    ?assertEqual({wound, 6, 1}, yonder_context:decode_target({8, 6, 0, 0, 1})),
    ?assertEqual([{1, <<"Examine">>}], yonder_context:actions(#{}, Player, {wound, 6, 0})),
    ?assertEqual([{1, <<"Examine">>}], yonder_context:actions(#{}, Player, {wound, 6, 2})),
    ?assertEqual([], yonder_context:actions(#{}, Player, {wound, 6, 3})),
    ?assertEqual([], yonder_context:actions(#{}, Player, {wound, 0, 0})),
    ?assertEqual(
        <<"You examine a scratch on your left leg.">>,
        yonder_context:examine(#{}, Player, {wound, 6, 0})
    ),
    ?assertEqual(
        <<"You examine a wound on your left leg.">>,
        yonder_context:examine(#{}, Player, {wound, 6, 1})
    ),
    ?assertEqual(
        <<"You examine a bite on your left leg.">>,
        yonder_context:examine(#{}, Player, {wound, 6, 2})
    ),
    ?assertEqual(
        <<"You see nothing of interest.">>,
        yonder_context:examine(#{}, Player, {wound, 6, 3})
    ).

tmp_ymap() ->
    filename:join(
        os:getenv("TMPDIR", "/tmp"),
        "yonder_" ++ integer_to_list(erlang:unique_integer([positive])) ++ ".ymap"
    ).

carver(KnifeQl, StickQl, StickW) ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, crude_knife, KnifeQl)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, stick, StickQl, StickW)),
    yonder_player:select(P2, 0).

knapper(KnifeQl, RockQl, RockW) ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, rock, KnifeQl)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, rock, RockQl, RockW)),
    yonder_player:select(P2, 0).

assembler(HeadQl, ShaftQl) ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, shovel_head, HeadQl, 1.0)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, shaft, ShaftQl, 0.2)),
    yonder_player:select(P2, 0).

digger(ShovelQl, X, Y) ->
    P0 = (yonder_player:new(<<"pat">>))#{x => X, y => Y},
    P1 = yonder_player:add_item(P0, yonder_item:new(1, shovel, ShovelQl)),
    yonder_player:select(P1, 0).

grass_tile_world(Tx, Ty) ->
    tile_world(Tx, Ty, grass).

rock_tile_world(Tx, Ty) ->
    tile_world(Tx, Ty, rock).

mixed_rock_tile_world(Tx, Ty) ->
    #{
        corners => #{
            {Tx, Ty} => {100, rock},
            {Tx + 1, Ty} => {100, grass},
            {Tx, Ty + 1} => {100, grass},
            {Tx + 1, Ty + 1} => {100, grass}
        },
        walls => #{},
        items => #{},
        players => #{},
        width => 64,
        height => 64
    }.

tile_world(Tx, Ty, Mat) ->
    #{
        corners => #{
            {Tx, Ty} => {100, Mat},
            {Tx + 1, Ty} => {100, Mat},
            {Tx, Ty + 1} => {100, Mat},
            {Tx + 1, Ty + 1} => {100, Mat}
        },
        walls => #{},
        items => #{},
        players => #{},
        width => 64,
        height => 64
    }.

chance_lbl(Name, Diff, Ql) ->
    Chance = yonder_craft:success_chance(1.0, Diff, Ql),
    iolist_to_binary(io_lib:format("~s  ~B%", [Name, round(Chance)])).

corners(NW, NE, SW, SE) ->
    #{
        {0, 0} => {100, NW},
        {1, 0} => {100, NE},
        {0, 1} => {100, SW},
        {1, 1} => {100, SE}
    }.

condition_modifier_table_test() ->
    Quad = fun(C, Pen) -> 1.0 - Pen * (C / 100.0) * (C / 100.0) end,
    ?assertEqual(1.0, Quad(0, 0.30)),
    ?assert(abs(Quad(25, 0.30) - 0.98125) < 0.0001),
    ?assert(abs(Quad(50, 0.30) - 0.925) < 0.0001),
    ?assert(abs(Quad(75, 0.30) - 0.83125) < 0.0001),
    ?assertEqual(0.70, Quad(100, 0.30)),
    ?assertEqual(0.60, Quad(100, 0.40)),
    C = (yonder_condition:new())#{hunger := 100.0, thirst := 100.0, malnutrition := 100.0},
    Worst = yonder_condition:hunger_modifier(C) *
        yonder_condition:thirst_modifier(C) *
        yonder_condition:malnutrition_modifier(C),
    ?assert(abs(Worst - 0.252) < 0.0001),
    ?assert(Worst > 0.0).

condition_clamps_test() ->
    C = yonder_condition:advance(
        (yonder_condition:new())#{hunger := 99.0, thirst := 99.0},
        100000.0
    ),
    ?assertEqual(100.0, maps:get(hunger, C)),
    ?assertEqual(100.0, maps:get(thirst, C)),
    C2 = yonder_condition:consume_stamina(yonder_condition:new(), 1000.0),
    ?assertEqual(0.0, maps:get(stamina, C2)).

condition_eat_drink_test() ->
    C0 = (yonder_condition:new())#{hunger := 50.0, thirst := 40.0, nutrition_reserve := 0.0},
    {ok, C1} = yonder_condition:eat(C0, bread),
    ?assertEqual(25.0, maps:get(hunger, C1)),
    ?assertEqual(40.0, maps:get(thirst, C1)),
    ?assertEqual(6.0, maps:get(nutrition_reserve, C1)),
    {ok, C2} = yonder_condition:eat(C1, water),
    ?assertEqual(0.0, maps:get(thirst, C2)),
    {error, _} = yonder_condition:eat(C2, stick).

condition_consume_plan_test() ->
    Thirsty = (yonder_condition:new())#{thirst := 40.0},
    {ok, Plan, Ms} = yonder_condition:consume_plan(Thirsty, water),
    ?assertEqual(item, maps:get(kind, Plan)),
    ?assertEqual(0.3, maps:get(mass_left, Plan)),
    ?assertEqual(12000, Ms),
    FullThirst = (yonder_condition:new())#{thirst := 100.0},
    {ok, TilePlan, TileMs} = yonder_condition:consume_plan(FullThirst, tile_water),
    ?assertEqual(tile, maps:get(kind, TilePlan)),
    ?assertEqual(30000, TileMs),
    {error, <<"You're not thirsty">>} = yonder_condition:consume_plan(
        yonder_condition:new(), water
    ),
    {error, <<"You're not hungry">>} = yonder_condition:consume_plan(
        yonder_condition:new(), bread
    ),
    Hungry = (yonder_condition:new())#{hunger := 10.0},
    {ok, BreadPlan, BreadMs} = yonder_condition:consume_plan(Hungry, bread),
    ?assertEqual(0.2, maps:get(mass_left, BreadPlan)),
    ?assertEqual(3000, BreadMs).

condition_food_leftover_mass_test() ->
    C0 = (yonder_condition:new())#{hunger := 8.0},
    {ok, Plan, Ms} = yonder_condition:consume_plan(C0, stew, 0.5),
    ?assertEqual(2400, Ms),
    {C1, Plan1} = yonder_condition:sip(C0, Plan, 10.0),
    ?assertEqual(0.0, maps:get(hunger, C1)),
    ?assert(abs(maps:get(mass_left, Plan1) - 0.4) < 0.001),
    ?assert(yonder_condition:consume_done(C1, Plan1)).

condition_sip_partial_test() ->
    C0 = (yonder_condition:new())#{hunger := 50.0, thirst := 40.0, nutrition_reserve := 0.0},
    {ok, Plan, _Ms} = yonder_condition:consume_plan(C0, stew),
    {C1, Plan1} = yonder_condition:sip(C0, Plan, 1.0),
    ?assert(maps:get(hunger, C1) < 50.0),
    ?assert(maps:get(thirst, C1) < 40.0),
    ?assert(maps:get(nutrition_reserve, C1) > 0.0),
    ?assertNot(yonder_condition:consume_done(C1, Plan1)),
    Left = maps:get(mass_left, Plan1),
    ?assert(Left < 0.5),
    {C2, Plan2} = yonder_condition:sip(C1, Plan1, 0.0),
    ?assertEqual(maps:get(hunger, C1), maps:get(hunger, C2)),
    ?assertEqual(Left, maps:get(mass_left, Plan2)).

condition_sip_satiates_test() ->
    C0 = (yonder_condition:new())#{thirst := 10.0},
    {ok, Plan, _Ms} = yonder_condition:consume_plan(C0, tile_water),
    {C1, Plan1} = yonder_condition:sip(C0, Plan, 4.0),
    ?assertEqual(0.0, maps:get(thirst, C1)),
    ?assertEqual(0.0, maps:get(malnutrition, C1)),
    ?assert(yonder_condition:consume_done(C1, Plan1)).

condition_food_quality_tends_malnutrition_test() ->
    Healthy = (yonder_condition:new())#{hunger := 40.0, malnutrition := 0.0},
    {ok, Q30, _} = yonder_condition:consume_plan(Healthy, stew, 0.5, 30.0),
    {C30, _} = yonder_condition:sip(Healthy, Q30, 30.0),
    {ok, Q80, _} = yonder_condition:consume_plan(Healthy, stew, 0.5, 80.0),
    {C80, _} = yonder_condition:sip(Healthy, Q80, 30.0),
    {ok, Q100, _} = yonder_condition:consume_plan(Healthy, stew, 0.5, 100.0),
    {C100, _} = yonder_condition:sip(Healthy, Q100, 30.0),
    ?assert(abs(maps:get(malnutrition, C30) - 70.0) < 0.01),
    ?assert(abs(maps:get(malnutrition, C80) - 20.0) < 0.01),
    ?assert(abs(maps:get(malnutrition, C100) - 0.0) < 0.01),
    Starved = Healthy#{malnutrition := 90.0},
    {ok, Rescue, _} = yonder_condition:consume_plan(Starved, stew, 0.5, 30.0),
    {CRescue, _} = yonder_condition:sip(Starved, Rescue, 30.0),
    ?assert(abs(maps:get(malnutrition, CRescue) - 70.0) < 0.01),
    ?assert(maps:get(malnutrition, CRescue) < 90.0),
    Nibble = (yonder_condition:new())#{hunger := 8.0, malnutrition := 0.0},
    {ok, PlanN, _} = yonder_condition:consume_plan(Nibble, stew, 0.5, 30.0),
    {CN, _} = yonder_condition:sip(Nibble, PlanN, 30.0),
    ?assert(abs(maps:get(malnutrition, CN) - 14.0) < 0.01).

condition_nutrition_reserve_cap_test() ->
    Max = yonder_condition:cfg(max_nutrition_reserve),
    C0 = (yonder_condition:new())#{nutrition_reserve := Max - 1.0},
    {ok, C1} = yonder_condition:eat(C0, stew),
    ?assertEqual(Max, maps:get(nutrition_reserve, C1)).

condition_malnutrition_rise_fall_test() ->
    Empty = (yonder_condition:new())#{nutrition_reserve := 0.0, malnutrition := 0.0},
    Up = yonder_condition:advance(Empty, 21600.0),
    ?assert(maps:get(malnutrition, Up) > 90.0),
    Fed = (yonder_condition:new())#{nutrition_reserve := 80.0, malnutrition := 50.0},
    Down = yonder_condition:advance(Fed, 10.0),
    ?assert(maps:get(malnutrition, Down) < 50.0),
    ?assert(maps:get(nutrition_reserve, Down) > 0.0).

condition_elapsed_catchup_test() ->
    C0 = yonder_condition:new(),
    C1 = yonder_condition:advance(C0, 10.0),
    ?assert(maps:get(hunger, C1) > maps:get(hunger, C0)),
    ?assert(maps:get(thirst, C1) > maps:get(thirst, C0)),
    ?assert(maps:get(thirst, C1) > maps:get(hunger, C1)).

condition_hunger_rate_malnutrition_and_stamina_test() ->
    Idle = fun(Mal) ->
        maps:get(hunger, yonder_condition:advance(
            (yonder_condition:new())#{malnutrition := Mal, hunger := 0.0},
            1.0
        ))
    end,
    Regen = fun(Mal) ->
        maps:get(hunger, yonder_condition:advance(
            (yonder_condition:new())#{
                malnutrition := Mal,
                hunger := 0.0,
                stamina := 0.0
            },
            1.0
        ))
    end,
    ?assert(abs(Idle(50.0) - 100.0 / 36000.0) < 1.0e-4),
    ?assert(abs(Regen(50.0) - 100.0 / 9000.0) < 1.0e-3),
    ?assert(abs(Idle(0.0) - Idle(50.0) * 0.5) < 1.0e-4),
    ?assert(abs(Regen(0.0) - Regen(50.0) * 0.5) < 1.0e-3),
    ?assert(abs(Idle(100.0) - Idle(50.0) * 2.0) < 1.0e-3),
    ?assert(abs(Regen(100.0) - Regen(50.0) * 2.0) < 1.0e-3),
    Blocked = maps:get(hunger, yonder_condition:advance(
        (yonder_condition:new())#{
            malnutrition := 50.0,
            hunger := 0.0,
            stamina_blocked := true
        },
        1.0
    )),
    ?assert(abs(Blocked - Regen(50.0)) < 1.0e-3).

condition_thirst_rate_temperature_and_stamina_test() ->
    Idle = fun(Temp) ->
        maps:get(thirst, yonder_condition:advance(
            (yonder_condition:new())#{temperature := Temp, thirst := 0.0},
            1.0
        ))
    end,
    Regen = fun(Temp) ->
        maps:get(thirst, yonder_condition:advance(
            (yonder_condition:new())#{
                temperature := Temp,
                thirst := 0.0,
                stamina := 0.0
            },
            1.0
        ))
    end,
    ?assert(abs(Idle(50.0) - 100.0 / 36000.0) < 1.0e-4),
    ?assert(abs(Regen(50.0) - 100.0 / 9000.0) < 1.0e-3),
    ?assert(abs(Idle(0.0) - Idle(50.0) * 0.5) < 1.0e-4),
    ?assert(abs(Regen(0.0) - Regen(50.0) * 0.5) < 1.0e-3),
    ?assert(abs(Idle(100.0) - Idle(50.0) * 2.0) < 1.0e-3),
    ?assert(abs(Regen(100.0) - Regen(50.0) * 2.0) < 1.0e-3).

condition_temperature_tends_with_stamina_test() ->
    Idle = yonder_condition:advance(yonder_condition:new(), 60.0),
    ?assert(abs(maps:get(temperature, Idle) - 50.0) < 0.01),
    Hot = yonder_condition:advance(
        (yonder_condition:new())#{stamina := 0.0},
        60.0
    ),
    ?assert(maps:get(temperature, Hot) > 55.0),
    Cool = yonder_condition:advance(
        (yonder_condition:new())#{temperature := 80.0},
        60.0
    ),
    ?assert(maps:get(temperature, Cool) < 80.0),
    ?assert(maps:get(temperature, Cool) > 50.0),
    ColdAir = yonder_condition:advance(yonder_condition:new(), 60.0, 20.0),
    ?assert(maps:get(temperature, ColdAir) < 45.0),
    HotAir = yonder_condition:advance(yonder_condition:new(), 60.0, 80.0),
    ?assert(maps:get(temperature, HotAir) > 55.0),
    Jumped = yonder_condition:apply_ambient(yonder_condition:new(), 80.0),
    ?assert(maps:get(temperature, Jumped) > 60.0).

condition_damage_disable_death_test() ->
    C0 = yonder_condition:new(),
    {ok, C1} = yonder_condition:apply_damage(C0, right_arm, 55.0, #{}),
    ?assert(yonder_condition:part_disabled(C1, right_arm)),
    ?assertNot(yonder_condition:is_dead(C1)),
    ?assertEqual(55.0, yonder_condition:total_damage(C1)),
    {dead, C2} = yonder_condition:apply_damage(C1, torso, 45.0, #{}),
    ?assert(yonder_condition:is_dead(C2)),
    C3 = yonder_condition:respawn(C2),
    ?assertEqual(0.0, yonder_condition:total_damage(C3)),
    ?assertEqual(100.0, maps:get(stamina, C3)).

condition_wounds_separate_test() ->
    C0 = yonder_condition:new(),
    {ok, C1} = yonder_condition:apply_damage(C0, left_leg, 2.0, #{}),
    {ok, C2} = yonder_condition:apply_damage(C1, left_leg, 20.0, #{}),
    {ok, C3} = yonder_condition:apply_damage(C2, left_leg, 8.0, #{type => bite}),
    Ws = maps:get(left_leg, maps:get(body_parts, C3)),
    ?assertEqual(3, length(Ws)),
    ?assertEqual(scratch, maps:get(type, lists:nth(1, Ws))),
    ?assertEqual(2.0, maps:get(damage, lists:nth(1, Ws))),
    ?assertEqual(wound, maps:get(type, lists:nth(2, Ws))),
    ?assertEqual(20.0, maps:get(damage, lists:nth(2, Ws))),
    ?assertEqual(bite, maps:get(type, lists:nth(3, Ws))),
    ?assertEqual(8.0, maps:get(damage, lists:nth(3, Ws))),
    ?assertEqual(30.0, yonder_condition:total_damage(C3)),
    Migrated = yonder_condition:from_store(#{body_parts => #{right_arm => 22.0}}),
    [#{type := wound, damage := 22.0}] =
        maps:get(right_arm, maps:get(body_parts, Migrated)).

condition_hunger_does_not_damage_test() ->
    C0 = (yonder_condition:new())#{hunger := 100.0, thirst := 100.0, malnutrition := 100.0},
    C1 = yonder_condition:advance(C0, 60.0),
    ?assertEqual(0.0, yonder_condition:total_damage(C1)).

condition_move_speed_test() ->
    Full = yonder_condition:new(),
    ?assertEqual(1.0, yonder_condition:move_speed(Full)),
    Empty = Full#{stamina := 0.0},
    ?assertEqual(0.5, yonder_condition:move_speed(Empty)).

condition_stamina_regen_blocked_test() ->
    C0 = (yonder_condition:new())#{stamina := 50.0, stamina_blocked := true},
    C1 = yonder_condition:advance(C0, 2.0),
    ?assertEqual(50.0, maps:get(stamina, C1)),
    C2 = yonder_condition:advance(yonder_condition:set_blocked(C0, false), 2.0),
    ?assert(maps:get(stamina, C2) > 50.0).

condition_stamina_regen_standing_only_test() ->
    C0 = (yonder_condition:new())#{stamina := 50.0},
    Walk = yonder_condition:advance(C0, 2.0, 50.0, #{moving => true}),
    ?assertEqual(50.0, maps:get(stamina, Walk)),
    Stand = yonder_condition:advance(C0, 2.0, 50.0, #{moving => false}),
    ?assert(maps:get(stamina, Stand) > 50.0).

condition_swim_stamina_drain_test() ->
    C0 = yonder_condition:new(),
    C1 = yonder_condition:advance(C0, 2.0, 50.0, #{swimming => true, moving => true}),
    ?assert(abs(maps:get(stamina, C1) - 98.4) < 0.05),
    ?assertEqual(100.0, maps:get(wetness, C1)),
    Blocked = C0#{stamina := 50.0, stamina_blocked := true},
    C2 = yonder_condition:advance(Blocked, 2.0, 50.0, #{swimming => true, moving => true}),
    ?assert(abs(maps:get(stamina, C2) - 48.4) < 0.05).

condition_drown_water_torso_test() ->
    C0 = (yonder_condition:new())#{stamina := 0.0},
    C1 = yonder_condition:advance(C0, 1.0, 50.0, #{swimming => true, diving => true}),
    [W1] = maps:get(torso, maps:get(body_parts, C1)),
    ?assertEqual(water, maps:get(type, W1)),
    ?assert(abs(maps:get(damage, W1) - 8.0) < 0.05),
    C2 = yonder_condition:advance(C1, 1.0, 50.0, #{swimming => true, diving => true}),
    [W2] = maps:get(torso, maps:get(body_parts, C2)),
    ?assertEqual(water, maps:get(type, W2)),
    ?assert(abs(maps:get(damage, W2) - 16.0) < 0.15),
    Dead = yonder_condition:advance(C0, 20.0, 50.0, #{swimming => true, diving => true}),
    ?assert(yonder_condition:is_dead(Dead)).

condition_floating_recovers_stamina_test() ->
    C=(yonder_condition:new())#{stamina=>50.0},
    Rest=yonder_condition:advance(C,10.0,50.0,#{swimming=>true,moving=>false}),
    ?assert(maps:get(stamina,Rest)>50.0),
    ?assertEqual(100.0,maps:get(wetness,Rest)),
    Swim=yonder_condition:advance(Rest,1.0,50.0,#{swimming=>true,moving=>true}),
    ?assert(abs(maps:get(stamina,Swim)-(maps:get(stamina,Rest)-0.8))<0.00001),
    Again=yonder_condition:advance(Swim,10.0,50.0,#{swimming=>true,moving=>false}),
    ?assert(maps:get(stamina,Again)>maps:get(stamina,Swim)).

condition_wetness_and_temperature_test() ->
    Swim = yonder_condition:advance(yonder_condition:new(), 1.0, 50.0, #{swimming => true}),
    ?assertEqual(100.0, maps:get(wetness, Swim)),
    ?assert(maps:get(temperature, Swim) < 49.2),
    Dried = yonder_condition:advance(Swim#{stamina := 100.0}, 90.0, 50.0, #{}),
    ?assert(maps:get(wetness, Dried) < 1.0),
    LandWet = (yonder_condition:new())#{wetness := 100.0},
    Cool = yonder_condition:advance(LandWet, 12.0, 50.0, #{}),
    ?assert(maps:get(temperature, Cool) < 49.0),
    ?assert(yonder_condition:needs_followup(Swim)).

condition_followup_intervals_test() ->
    Fast = yonder_condition:followup_ms(),
    Idle = yonder_condition:idle_followup_ms(),
    ?assertEqual(400, Fast),
    ?assertEqual(1000, Idle),
    ?assert(Idle > Fast).

condition_proto_roundtrip_test() ->
    C = (yonder_condition:new())#{
        stamina := 37.5,
        hunger := 12.0,
        thirst := 8.5,
        malnutrition := 3.0,
        temperature := 62.0,
        body_parts := #{
            right_arm => [
                #{type => scratch, damage => 2.0},
                #{type => wound, damage => 22.0}
            ],
            torso => [#{type => water, damage => 11.0}]
        }
    },
    Bin = yonder_proto:encode({player_condition, C}),
    {ok, [{player_condition, Dec}], <<>>} = yonder_proto:decode_frames(Bin),
    ?assert(abs(maps:get(stamina, Dec) - 37.5) < 0.001),
    ?assert(abs(maps:get(hunger, Dec) - 12.0) < 0.001),
    ?assert(abs(maps:get(temperature, Dec) - 62.0) < 0.001),
    Arm = maps:get(right_arm, maps:get(body_parts, Dec)),
    ?assertEqual(2, length(Arm)),
    ?assertEqual(scratch, maps:get(type, lists:nth(1, Arm))),
    ?assertEqual(2.0, maps:get(damage, lists:nth(1, Arm))),
    ?assertEqual(wound, maps:get(type, lists:nth(2, Arm))),
    ?assertEqual(22.0, maps:get(damage, lists:nth(2, Arm))),
    [TW] = maps:get(torso, maps:get(body_parts, Dec)),
    ?assertEqual(water, maps:get(type, TW)),
    ?assert(abs(maps:get(damage, TW) - 11.0) < 0.001),
    R = yonder_proto:encode({player_respawned, 1.0, 2.0, 3.0, 0.5}),
    {ok, [{player_respawned, 1.0, 2.0, 3.0, 0.5}], <<>>} = yonder_proto:decode_frames(R).

condition_store_roundtrip_test() ->
    C = (yonder_condition:new())#{hunger := 40.0, stamina := 70.0, wetness := 80.0},
    Loaded = yonder_condition:from_store(yonder_condition:to_store(C)),
    ?assertEqual(40.0, maps:get(hunger, Loaded)),
    ?assertEqual(70.0, maps:get(stamina, Loaded)),
    ?assertEqual(50.0, maps:get(temperature, Loaded)),
    ?assertEqual(80.0, maps:get(wetness, Loaded)),
    Missing = yonder_condition:from_store(#{}),
    ?assertEqual(100.0, maps:get(stamina, Missing)),
    ?assertEqual(0.0, maps:get(hunger, Missing)),
    ?assertEqual(50.0, maps:get(temperature, Missing)),
    ?assertEqual(0.0, maps:get(wetness, Missing)),
    Saved = (yonder_condition:new()),
    {ok, Saved1} = yonder_condition:apply_damage(Saved, left_leg, 2.0, #{}),
    {ok, Saved2} = yonder_condition:apply_damage(Saved1, left_leg, 15.0, #{type => bite}),
    Reloaded = yonder_condition:from_store(yonder_condition:to_store(Saved2)),
    ReloadedWs = maps:get(left_leg, maps:get(body_parts, Reloaded)),
    ?assertEqual(2, length(ReloadedWs)),
    ?assertEqual(scratch, maps:get(type, lists:nth(1, ReloadedWs))),
    ?assertEqual(bite, maps:get(type, lists:nth(2, ReloadedWs))).

condition_food_inventory_offers_eat_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, #{id => 9, type => blackberry, quality => 8.0}),
    Acts = yonder_context:actions(World, P1, {inv, 9}),
    ?assertEqual([{1, <<"Examine">>}, {10, <<"Eat">>}, {2, <<"Drop">>}], Acts),
    P2 = yonder_player:add_item(P0, #{id => 8, type => water, quality => 8.0}),
    ActsW = yonder_context:actions(World, P2, {inv, 8}),
    ?assertEqual([{1, <<"Examine">>}, {10, <<"Drink">>}, {2, <<"Drop">>}], ActsW).

tile_wet_drink_test() ->
    Dry = #{
        {0, 0} => {1, dirt}, {1, 0} => {1, dirt},
        {0, 1} => {1, dirt}, {1, 1} => {1, dirt}
    },
    Wet = #{
        {0, 0} => {-2, dirt}, {1, 0} => {1, dirt},
        {0, 1} => {1, dirt}, {1, 1} => {1, dirt}
    },
    ?assertNot(yonder_map:tile_is_wet(Dry, 0, 0)),
    ?assert(yonder_map:tile_is_wet(Wet, 0, 0)),
    World = #{corners => Wet, walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    P = (yonder_player:new(<<"pat">>))#{x := 0.4, y := 0.4},
    ?assertEqual({ok, 0, 0}, yonder_context:drink_tile(World, P, {tile, 0, 0})).

corpse_weight_and_name_test() ->
    Stick = yonder_item:new(2, stick, 10.0),
    Now = 1000000,
    C = yonder_item:make_corpse(9, <<"Alice">>, [Stick], Now),
    ?assertEqual(corpse, maps:get(type, C)),
    ?assertEqual(80.3, yonder_item:weight(C)),
    ?assertEqual(80.0, yonder_item:body_weight(C)),
    ?assertEqual(<<"Alice's corpse">>, yonder_item:display_name(C)),
    ?assertEqual(Now, yonder_item:last_decay_ms(C)),
    {ok, Taken, C1} = yonder_item:take_content(C, 2),
    ?assertEqual(stick, maps:get(type, Taken)),
    ?assertEqual([], yonder_item:contents(C1)),
    ?assertEqual(80.0, yonder_item:weight(C1)).

decay_curve_corpse_test() ->
    Now = 1000000,
    C = (yonder_item:make_corpse(1, <<"pat">>, [], Now))#{tile_x=>10,tile_y=>10},
    T = yonder_item:decay_ms(C),
    ?assertEqual(172800000, T),
    {ok, Half} = yonder_item:advance(C, Now + T div 2),
    DMid = yonder_item:damage(Half),
    ?assert(DMid >= 16),
    ?assert(DMid =< 22),
    {ok, Late} = yonder_item:advance(C, Now + round(0.80 * T)),
    DLate = yonder_item:damage(Late),
    ?assert(DLate >= 48),
    ?assert(DLate =< 55),
    gone = yonder_item:advance(C, Now + T),
    ?assertEqual(86400000, yonder_item:decay_ms(bread)),
    ?assertEqual(604800000, yonder_item:decay_ms(stick)),
    ?assertEqual(1209600000, yonder_item:decay_ms(rock)).

container_and_weight_proto_test() ->
    Items = [#{id => 3, type => stick, quality => 10.0, damage => 0}],
    {ok, [{container, 9, <<"Alice's corpse">>, Dec}], <<>>} =
        yonder_proto:decode_frames(
            yonder_proto:encode({container, 9, <<"Alice's corpse">>, Items})
        ),
    [Row] = Dec,
    ?assertEqual(3, maps:get(id, Row)),
    ?assertEqual(stick, maps:get(type, Row)),
    Closed = yonder_proto:encode({container_closed, 9}),
    {ok, [{container_closed, 9}], <<>>} = yonder_proto:decode_frames(Closed),
    Corpse = #{
        id => 1, type => corpse, quality => 10.0, damage => 0, weight => 80.0,
        tile_x => 1, tile_y => 2, ox => 0.5, oy => 0.5
    },
    <<Len:32/little, Body:Len/binary>> = yonder_proto:encode({item_spawned, Corpse}),
    <<108:16/little, 1:64/little, 17:16/little, 255:8, _Ql:16/little, 0:8, Wg:32/little,
      1:16/little, 2:16/little, _Ox:32/little-float, _Oy:32/little-float, Flags:8, 0:136, 0:16/little>> = Body,
    ?assertEqual(80000, Wg),
    ?assertEqual(0, Flags),
    Death = Corpse#{death_spawn => true},
    <<DLen:32/little, DBody:DLen/binary>> = yonder_proto:encode({item_spawned, Death}),
    <<108:16/little, _Rest/binary>> = DBody,
    <<_:16/little, _:64/little, 17:16/little, 255:8, _:16/little, 0:8, _:32/little,
      _:16/little, _:16/little, _:32/little-float, _:32/little-float, 1:8, 0:136, 0:16/little>> = DBody,
    ?assertEqual(Len, byte_size(Body)),
    ?assertEqual(DLen, byte_size(DBody)).

context_corpse_actions_test() ->
    Stick = yonder_item:new(2, stick, 8.0),
    Now = 1000000,
    Corpse = (yonder_item:make_corpse(1, <<"Alice">>, [Stick], Now))#{
        tile_x => 16, tile_y => 16, ox => 0.5, oy => 0.5
    },
    World = #{
        corners => yonder_map:generate(64, 64),
        walls => #{},
        items => #{1 => Corpse},
        players => #{},
        width => 64,
        height => 64
    },
    P0 = (yonder_player:new(<<"pat">>))#{x := 16.4, y := 16.4},
    ?assertEqual(
        [{1, <<"Examine">>}, {5, <<"Take">>}, {6, <<"Open">>}],
        yonder_context:actions(World, P0, {item, 1})
    ),
    P1 = yonder_player:select(yonder_player:add_item(P0, yonder_item:new(8, shovel, 10.0)), 0),
    ?assertEqual(
        [{1, <<"Examine">>}, {5, <<"Take">>}, {6, <<"Open">>}, {12, <<"Bury">>}],
        yonder_context:actions(World, P1, {item, 1})
    ),
    InvCorpse = yonder_item:make_corpse(4, <<"Bob">>, [], Now),
    P2 = yonder_player:add_item(P0, InvCorpse),
    ?assertEqual(
        [{1, <<"Examine">>}, {2, <<"Drop">>}, {6, <<"Open">>}],
        yonder_context:actions(World, P2, {inv, 4})
    ),
    P3 = P0#{open_container => 1},
    ?assertEqual(
        [{1, <<"Examine">>}, {5, <<"Take">>}],
        yonder_context:actions(World, P3, {contained, 2})
    ),
    Text = yonder_context:examine(World, P0, {item, 1}),
    ?assertEqual(
        true,
        binary:match(Text, <<"Alice's corpse on the ground">>) =/= nomatch
    ).

unearth_age_thresholds_test() ->
    Now = 1000000,
    Fresh = (yonder_item:make_corpse(1, <<"pat">>, [], Now))#{damage => 18},
    ?assert(yonder_item:damage(Fresh) < 50),
    Bones = (yonder_item:make_corpse(2, <<"pat">>, [], Now))#{damage => 50},
    ?assert(yonder_item:damage(Bones) >= 50),
    Skel = yonder_item:make_skeleton(3, Now),
    ?assertEqual(skeleton, maps:get(type, Skel)),
    ?assertEqual(15.0, yonder_item:weight(Skel)),
    ?assertEqual([], yonder_item:contents(Skel)).

stamina_duration_slows_when_tired_test() ->
    Full = yonder_player:new(<<"pat">>),
    Tired = Full#{condition => (yonder_condition:new())#{stamina := 0.0}},
    ?assertEqual(5000, yonder_context:duration_ms(4, Full)),
    ?assertEqual(10000, yonder_context:duration_ms(4, Tired)),
    ?assertEqual(5000, yonder_context:duration_ms(9, Full)),
    ?assertEqual(10000, yonder_context:duration_ms(9, Tired)),
    ?assertEqual(2000, yonder_context:duration_ms(20, Full)),
    ?assertEqual(4000, yonder_context:duration_ms(20, Tired)).

stamina_drains_while_blocked_with_rate_test() ->
    C0 = (yonder_condition:new())#{stamina := 50.0},
    C1 = yonder_condition:set_blocked(C0, true, 2.4),
    C2 = yonder_condition:advance(C1, 1.0, 50.0, #{}),
    ?assert(abs(maps:get(stamina, C2) - 47.6) < 0.05),
    ?assertEqual(0.0, yonder_condition:stamina_drain_rate(1)),
    ?assert(abs(yonder_condition:stamina_drain_rate(4) - 8.0 / 25.0) < 1.0e-6),
    ?assert(abs(yonder_condition:stamina_drain_rate(9) - 12.0 / 25.0) < 1.0e-6),
    ?assert(abs(yonder_condition:stamina_drain_rate(13) - 12.0 / 25.0) < 1.0e-6),
    ?assert(abs(yonder_condition:stamina_drain_rate(20) - 6.0 / 10.0) < 1.0e-6).

skills_encode_thirty_two_fields_test() ->
    Bin = yonder_proto:encode({skills, #{skills => #{
        foraging => 1.0, carpentry => 2.0, digging => 3.0, woodcutting => 4.0
    }}}),
    <<66:32/little,112:16/little,100:16/little,200:16/little,300:16/little,400:16/little,Defaults/binary>> = Bin,
    ?assertEqual(lists:duplicate(28,100),[V||<<V:16/little>><=Defaults]),
    <<66:32/little,112:16/little,Values/binary>>=yonder_proto:encode({skills,#{skills=>#{
        construction=>12.34,paving=>56.78,animal_husbandry=>75.0,butchering=>42.0,repair=>63.75}}}),
    Levels=[V||<<V:16/little>><=Values],
    ?assertEqual([1234,5678,7500,4200,6375],[lists:nth(N,Levels)||N<-[14,15,16,19,31]]).

skills_wire_values_do_not_announce_unearned_levels_test() ->
    lists:foreach(fun({Skill,Expected})->
        <<_:32,112:16/little,Foraging:16/little,_/binary>> =
            yonder_proto:encode({skills,#{skills=>#{foraging=>Skill}}}),
        ?assertEqual(Expected,Foraging)
    end,[{1.995,199},{2.0,200},{9.999,999},{10.0,1000},
         {19.999,1999},{20.0,2000},{99.999,9999},{100.0,10000}]),
    %% Item quality keeps its existing rounding; only skill snapshots truncate.
    ?assertEqual(1000,yonder:ql_to_u16(9.999)).

wood_defaults_and_chop_damage_test() ->
    ?assertEqual(29.0, yonder_wood:default_quality(9)),
    ?assertEqual(4, yonder_wood:stump_stage()),
    Tree = yonder_wood:ensure_stats(#{
        id => 9, type => 0, stage => 3, tile_x => 4, tile_y => 5,
        ox => 0.5, oy => 0.5, yaw => 0, scale => 128
    }),
    ?assertEqual(29.0, yonder_wood:quality(Tree)),
    ?assertEqual(0, yonder_wood:damage(Tree)),
    ?assertEqual(80.0, yonder_wood:mass(Tree)),
    ?assertEqual(20.0, yonder_wood:mass(Tree#{stage := 1})),
    ?assertEqual(5.0, yonder_wood:mass(Tree#{stage := 0})),
    D = yonder_wood:chop_damage(1.0, 1.0, tree),
    ?assert(D >= 5.0),
    ?assert(D =< 25.0),
    StumpD = yonder_wood:chop_damage(1.0, 1.0, stump),
    ?assert(StumpD > D),
    T1 = yonder_wood:apply_chop_damage(Tree, 40),
    ?assertEqual(40, yonder_wood:damage(T1)),
    T2 = yonder_wood:apply_chop_damage(T1, 80),
    ?assertEqual(100, yonder_wood:damage(T2)),
    ?assertEqual(20.0, yonder_wood:log_kg(85.0)),
    ?assertEqual(5.0, yonder_wood:log_kg(5.0)),
    ?assertEqual(pine, yonder_wood:wood_material(Tree)),
    ?assertEqual(<<"pine">>, yonder_wood:species_name(Tree)),
    Log = yonder_item:new(4, log, 30.0, 20.0, yonder_wood:wood_material(Tree)),
    ?assertEqual(<<"pine log">>, yonder_item:display_name(Log)),
    Legacy = #{id => 5, type => log, material => none, quality => 10.0, weight => 5.0},
    ?assertEqual(pine, yonder_item:material(Legacy)),
    ?assertEqual(<<"pine log">>, yonder_item:display_name(Legacy)),
    ?assertNot(yonder_item:combinable(log)),
    ?assertNot(yonder_item:can_combine(Log,Legacy)),
    ?assertEqual({error,<<"Those cannot be combined">>},yonder_item:combine(Log,Legacy)).

tree_occupancy_adjust_is_local_test() ->
    Trees = #{
        1 => #{tile_x => 1, tile_y => 1},
        2 => #{tile_x => 17, tile_y => 1},
        3 => #{tile_x => 2, tile_y => 1}
    },
    Occ = yonder_map:tree_occupancy(Trees, 32, 32),
    Occ1 = yonder_map:adjust_tree_occupancy(Occ, 32, 32, 1, 1, -1),
    ?assertEqual(1, lists:nth(1, Occ1)),
    ?assertEqual(1, lists:nth(2, Occ1)).

context_hatchet_on_tree_offers_chop_test() ->
    Tree = #{
        id => 9, type => 0, stage => 3, tile_x => 4, tile_y => 5,
        ox => 0.5, oy => 0.5, yaw => 0, scale => 128
    },
    World = #{trees => #{9 => Tree}, width => 16, height => 16, corners => #{},
              walls => #{}, items => #{}, players => #{}, forage_until => #{}},
    Player = chopper(40.0, 4.2, 5.2),
    ?assertEqual(
        [{1, <<"Examine">>}, {13, <<"Chop">>}],
        yonder_context:actions(World, Player, {tree, 9})
    ),
    Far = chopper(40.0, 12.2, 12.2),
    ?assertEqual([{1, <<"Examine">>}], yonder_context:actions(World, Far, {tree, 9})).

context_hatchet_on_felled_offers_chop_hides_take_test() ->
    Item = (yonder_item:new(3, felled_tree, 40.0, 80.0))#{
        tile_x => 4, tile_y => 5, ox => 0.5, oy => 0.5
    },
    World = #{trees => #{}, width => 16, height => 16,
              corners => maps:from_list([{{X,Y},{10,grass,0}}||X<-[4,5],Y<-[5,6]]),
              walls => #{}, items => #{3 => Item}, players => #{}, forage_until => #{}},
    Player = chopper(40.0, 4.2, 5.2),
    ?assertEqual(
        [{1, <<"Examine">>}, {13, <<"Chop">>}],
        yonder_context:actions(World, Player, {item, 3})
    ).

context_stump_examine_test() ->
    Tree = #{
        id => 9, type => 0, stage => 4, tile_x => 4, tile_y => 5,
        ox => 0.5, oy => 0.5, yaw => 0, scale => 128, quality => 40.0, damage => 10
    },
    World = #{trees => #{9 => Tree}, width => 16, height => 16, corners => #{},
              walls => #{}, items => #{}, players => #{}, forage_until => #{}},
    Player = #{selected => none},
    ?assertEqual(
        <<"You examine a tree stump.">>,
        yonder_context:examine(World, Player, {tree, 9})
    ).

chop_duration_scales_with_skill_and_ql_test() ->
    Low = chopper(1.0, 4.2, 5.2),
    High0 = chopper(50.0, 4.2, 5.2),
    High = High0#{skills := #{foraging => 1.0, carpentry => 1.0, digging => 1.0, woodcutting => 50.0}},
    ?assertEqual(5000, yonder_context:duration_ms(13, Low)),
    HighMs = yonder_context:duration_ms(13, High),
    ?assert(HighMs < 5000),
    ?assert(HighMs >= 1000).

craft_hatchet_head_success_consumes_rock_test() ->
    P0 = knapper(20.0, 40.0, 1.0),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 25, 2, success),
    ?assertEqual(hatchet_head, maps:get(type, Product)),
    ?assertEqual(1.0, maps:get(weight, Product)),
    ?assertEqual(stone, maps:get(material, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 2)).

create_hatchet_success_consumes_both_test() ->
    P0 = hatchet_assembler(40.0, 40.0),
    {ok, success, P1, Product, _} = yonder_craft:try_craft(P0, 26, 2, success),
    ?assertEqual(hatchet, maps:get(type, Product)),
    ?assertEqual(1.1, maps:get(weight, Product)),
    ?assertEqual(stone, maps:get(material, Product)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 1)),
    ?assertEqual(none, yonder_player:item_by_id(P1, 2)).

create_hatchet_reverse_success_test() ->
    P0 = yonder_player:select(hatchet_assembler(30.0, 50.0), 1),
    {ok, success, _P1, Product, _} = yonder_craft:try_craft(P0, 27, 1, success),
    ?assertEqual(hatchet, maps:get(type, Product)),
    ?assertEqual(1.1, maps:get(weight, Product)).

context_head_on_handle_offers_create_hatchet_test() ->
    World = #{corners => yonder_map:generate(64, 64), walls => #{}, items => #{}, players => #{},
              width => 64, height => 64},
    Player = hatchet_assembler(40.0, 40.0),
    Acts = yonder_context:actions(World, Player, {inv, 2}),
    Hatchet = chance_lbl(<<"Hatchet">>, 8.0, 40.0),
    ?assertEqual([{1, <<"Examine">>}, {2, <<"Drop">>}, {26, Hatchet}], Acts).

chopper(HatchetQl, X, Y) ->
    P0 = (yonder_player:new(<<"pat">>))#{x => X, y => Y},
    P1 = yonder_player:add_item(P0, yonder_item:new(1, hatchet, HatchetQl)),
    yonder_player:select(P1, 0).

hatchet_assembler(HeadQl, HandleQl) ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:add_item(P0, yonder_item:new(1, hatchet_head, HeadQl, 1.0)),
    P2 = yonder_player:add_item(P1, yonder_item:new(2, handle, HandleQl, 0.1)),
    yonder_player:select(P2, 0).

clay_dig_and_small_height_step_test() ->
    C = #{{0,0}=>{200,clay,190}},
    {199,clay,clay,C1} = yonder_map:apply_dig(C,0,0),
    ?assert(abs(yonder_map:height_to_m(200)-yonder_map:height_to_m(199)-0.1)<1.0e-6),
    {200,dirt,_} = yonder_map:apply_fill(C1,0,0,dirt,1),
    ?assertEqual(4.0,yonder_map:tile_metres()),
    ?assertEqual(clay,yonder:material_from_id(yonder:material_id(clay))).

edge_examine_does_not_disclose_orientation_test() ->
    ?assertEqual(<<"You examine a tile edge.">>,yonder_context:examine(#{},#{},{edge,h,0,0})),
    ?assertEqual(<<"You examine a tile edge.">>,yonder_context:examine(#{},#{},{edge,v,0,0})).

crafting_knife_legacy_carving_test()->
 P0=carver(20.0,40.0,2.0),
 [Knife|Rest]=maps:get(inventory,P0),P=P0#{inventory=>[Knife#{type=>crafting_knife}|Rest]},
 ?assert(lists:keymember(20,1,yonder_craft:create_actions(P,2))),
 ?assertMatch({ok,success,_,_,_},yonder_craft:try_craft(P,20,2,success)),
 ?assertEqual([],yonder_craft:create_actions(P#{selected=>1},maps:get(id,Knife))).

forage_remains_available_and_authorized_with_any_activation_test()->
 World=grass_tile_world(16,16),Base=(yonder_player:new(<<"forager">>))#{x=>16.4,y=>16.4},
 [begin P=yonder_player:select(yonder_player:add_item(Base,yonder_item:new(1,T,1.0)),0),
   ?assert(lists:keymember(4,1,yonder_context:actions(World,P,{tile,16,16}))),
   ?assertEqual({ok,16,16},yonder_context:forage_tile(World,P,{tile,16,16}))
 end||T<-[stick,rock,shovel,wooden_rake,wheat_seed,crude_knife]].
