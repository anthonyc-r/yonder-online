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
    Corners = yonder_map:generate(),
    {H, Mat} = maps:get({5, 7}, Corners),
    {NewH, NewMat, ItemType, Corners1} = yonder_map:apply_dig(Corners, 5, 7),
    ?assertEqual(H - 10, NewH),
    ?assertEqual({NewH, NewMat}, maps:get({5, 7}, Corners1)),
    ?assertEqual(maps:get({4, 7}, Corners), maps:get({4, 7}, Corners1)),
    case Mat of
        grass ->
            ?assertEqual(dirt, NewMat),
            ?assertEqual(dirt, ItemType);
        _ ->
            ?assertEqual(Mat, NewMat),
            ?assertEqual(yonder_map:dig_item_type(Mat), ItemType)
    end.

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
    {ok, WallQl, Remaining, Carp1} = yonder_craft:craft_wall(Player),
    ?assert(WallQl >= 1.0),
    ?assert(WallQl =< 20.0),
    ?assertEqual(1, length(Remaining)),
    ?assertEqual(6, maps:get(id, hd(Remaining))),
    ?assert(Carp1 > 20.0).

craft_wall_needs_five_test() ->
    Player = #{
        inventory => [#{id => 1, type => stick, quality => 10.0}],
        skills => #{carpentry => 10.0}
    },
    {error, _} = yonder_craft:craft_wall(Player).

wall_rejects_occupied_edge_test() ->
    Walls = #{{h, 3, 4} => {wooden_wall, 12.0}},
    ?assertNot(yonder_map:can_place(Walls, {h, 3, 4})),
    ?assert(yonder_map:can_place(Walls, {h, 3, 5})),
    ?assertNot(yonder_map:can_place(Walls, {h, 99, 0})).

enclosed_one_by_one_test() ->
    Walls = #{
        {h, 5, 5} => {wooden_wall, 10.0},
        {h, 5, 6} => {wooden_wall, 10.0},
        {v, 5, 5} => {wooden_wall, 10.0},
        {v, 6, 5} => {wooden_wall, 10.0}
    },
    ?assert(yonder_map:is_enclosed(Walls, 5, 5)),
    ?assertNot(yonder_map:is_enclosed(Walls, 4, 5)).

proto_client_roundtrip_test() ->
    Bin = yonder_proto:encode_client({login, <<"alice">>, <<"secret">>}),
    {ok, [{login, <<"alice">>, <<"secret">>}], <<>>} = yonder_proto:decode_frames(Bin),
    Place = yonder_proto:encode_client({place_wall, {v, 4, 8}}),
    {ok, [{place_wall, {v, 4, 8}}], <<>>} = yonder_proto:decode_frames(Place),
    Chat = yonder_proto:encode_client({chat, <<"hello there">>}),
    {ok, [{chat, <<"hello there">>}], <<>>} = yonder_proto:decode_frames(Chat),
    Q = yonder_proto:encode_client({context_query, 7, {1, 16, 16, 0, 0}}),
    {ok, [{context_query, 7, {1, 16, 16, 0, 0}}], <<>>} = yonder_proto:decode_frames(Q),
    Act = yonder_proto:encode_client({context_act, 4, {1, 16, 16, 0, 0}}),
    {ok, [{context_act, 4, {1, 16, 16, 0, 0}}], <<>>} = yonder_proto:decode_frames(Act).

context_hand_on_nearby_grass_offers_forage_test() ->
    World = #{corners => yonder_map:generate(), walls => #{}, items => #{}, players => #{}},
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {4, <<"Forage">>}], Acts).

context_selected_item_hides_forage_test() ->
    World = #{corners => yonder_map:generate(), walls => #{}, items => #{}, players => #{}},
    P0 = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    P1 = yonder_player:select(yonder_player:add_item(P0, #{id => 1, type => stick, quality => 5.0}), 0),
    Acts = yonder_context:actions(World, P1, {tile, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}], Acts).

context_far_grass_has_no_forage_test() ->
    World = #{corners => yonder_map:generate(), walls => #{}, items => #{}, players => #{}},
    Player = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    Acts = yonder_context:actions(World, Player, {tile, 20, 20}),
    ?assertEqual([{1, <<"Examine">>}], Acts).

context_wall_in_hand_on_edge_offers_place_test() ->
    World = #{corners => yonder_map:generate(), walls => #{}, items => #{}, players => #{}},
    P0 = (yonder_player:new(<<"pat">>))#{x => 16.4, y => 16.4},
    P1 = yonder_player:select(
        yonder_player:add_item(P0, #{id => 2, type => wooden_wall, quality => 12.0}),
        0
    ),
    Acts = yonder_context:actions(World, P1, {edge, h, 16, 16}),
    ?assertEqual([{1, <<"Examine">>}, {7, <<"Place wall">>}], Acts).

forageable_only_grass_test() ->
    ?assert(yonder_map:forageable(grass)),
    ?assertNot(yonder_map:forageable(dirt)),
    ?assertNot(yonder_map:forageable(rock)).

forage_find_outcomes_test() ->
    Found = [yonder_craft:forage_find() || _ <- lists:seq(1, 250)],
    ?assert(lists:all(fun(T) -> lists:member(T, [stick, rock, empty]) end, Found)),
    ?assert(lists:member(stick, Found)),
    ?assert(lists:member(rock, Found)),
    ?assert(lists:member(empty, Found)).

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
    ?assertEqual(0, yonder_item:damage(#{id => 1, type => rock, quality => 4.0})).

item_damage_becomes_scraps_test() ->
    I0 = #{id => 1, type => stick, quality => 10.0, damage => 40},
    {ok, I1} = yonder_item:apply_damage(I0, 59),
    ?assertEqual(99, yonder_item:damage(I1)),
    {scrap, Scrap} = yonder_item:apply_damage(I1, 1),
    ?assertEqual(scrap, maps:get(type, Scrap)),
    ?assertEqual(0, yonder_item:damage(Scrap)),
    ?assertEqual(1, maps:get(id, Scrap)),
    ?assertEqual(10.0, maps:get(quality, Scrap)),
    gone = yonder_item:apply_damage(Scrap, 100).

item_load_settles_broken_scraps_test() ->
    Settled = yonder_item:settle_list([
        #{id => 1, type => stick, quality => 8.0, damage => 100},
        #{id => 2, type => scrap, quality => 3.0, damage => 100},
        #{id => 3, type => rock, quality => 5.0}
    ]),
    ?assertEqual(2, length(Settled)),
    [A, B] = Settled,
    ?assertEqual(scrap, maps:get(type, A)),
    ?assertEqual(0, yonder_item:damage(A)),
    ?assertEqual(rock, maps:get(type, B)),
    ?assertEqual(0, yonder_item:damage(B)).

inventory_damage_replaces_with_scraps_test() ->
    P0 = yonder_player:new(<<"pat">>),
    P1 = yonder_player:select(
        yonder_player:add_item(P0, #{id => 1, type => rock, quality => 8.0, damage => 90}),
        0
    ),
    {ok, Text, P2} = yonder_player:apply_damage(P1, 0, 10),
    [Scrap] = maps:get(inventory, P2),
    ?assertEqual(scrap, maps:get(type, Scrap)),
    ?assertEqual(0, maps:get(selected, P2)),
    ?assertEqual(<<"Your rock disintegrates into scraps.">>, Text).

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
    <<0:8, 1:16/little, 7:32/little, 0:8, Ql:16/little, 42:8>> = Rest,
    ?assertEqual(1000, Ql).

skill_tick_shrinks_test() ->
    A = yonder_craft:tick_skill(1.0),
    B = yonder_craft:tick_skill(90.0),
    ?assert(A > 1.0),
    ?assert(B > 90.0),
    ?assert((A - 1.0) > (B - 90.0)).

corners(NW, NE, SW, SE) ->
    #{
        {0, 0} => {100, NW},
        {1, 0} => {100, NE},
        {0, 1} => {100, SW},
        {1, 1} => {100, SE}
    }.
