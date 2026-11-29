-module(yonder_shaft_craft_tests).
-include_lib("eunit/include/eunit.hrl").

knife_on_log_offers_existing_shaft_craft_and_preserves_wood_test() ->
    lists:foreach(fun({KnifeType, Wood}) ->
        Log = (item(2, log, 20.0))#{material => Wood},
        P = player([item(1, KnifeType, 0.25), Log]),
        Actions = yonder_context:actions(world(), P, {inv, id(2)}),
        ?assert(lists:keymember(20, 1, Actions)),
        ?assertNot(lists:keymember(21, 1, Actions)),
        ?assertEqual(1, yonder_craft:action_group(20)),
        ?assertEqual(2000, yonder_context:duration_ms(20, P)),
        ?assertEqual(ok, yonder_craft:can_craft(P, 20, id(2))),
        {ok, success, Next, Product, Meta} = yonder_craft:try_craft(P, 20, id(2), success),
        ?assertEqual(shaft, maps:get(type, Product)),
        ?assertEqual(0.2, maps:get(weight, Product)),
        ?assertEqual(Wood, maps:get(material, Product)),
        {ok, Remaining} = yonder_player:item_by_id(Next, id(2)),
        ?assertEqual(log, maps:get(type, Remaining)),
        ?assert(abs(yonder_item:weight(Remaining) - 19.8) < 0.000001),
        ?assertEqual(Wood, yonder_item:material(Remaining)),
        ?assertEqual(maps:get(quality, Log), maps:get(quality, Remaining)),
        ?assertEqual(5, maps:get(tool_wear, maps:get(recipe, Meta))),
        ?assertMatch({ok, #{type := KnifeType}}, yonder_player:item_by_id(Next, id(1))),
        ?assert(maps:get(carpentry, maps:get(skills, Next)) > maps:get(carpentry, maps:get(skills, P)))
    end, [{crafting_knife, willow}, {crude_knife, pine}]).

shaft_from_log_keeps_failure_and_material_quantity_rules_test() ->
    P = player([item(1, crafting_knife, 0.25), item(2, log, 0.2)]),
    {ok, fail, Failed, _} = yonder_craft:try_craft(P, 20, id(2), fail),
    {ok, Damaged} = yonder_player:item_by_id(Failed, id(2)),
    ?assertEqual(log, maps:get(type, Damaged)),
    ?assertEqual(0.2, yonder_item:weight(Damaged)),
    ?assertEqual(15, yonder_item:damage(Damaged)),
    ?assertEqual(pine, yonder_item:material(Damaged)),
    {ok, success, Next, Product, _} = yonder_craft:try_craft(Failed, 20, id(2), success),
    ?assertEqual(none, yonder_player:item_by_id(Next, id(2))),
    ?assertEqual(0.2, maps:get(weight, Product)),
    ?assertEqual(pine, maps:get(material, Product)),
    Short = player([item(1, crafting_knife, 0.25), item(2, log, 0.1)]),
    ?assertEqual({error, <<"Need at least 0.20 kg of log">>}, yonder_craft:can_craft(Short, 20, id(2))),
    Unselected = P#{selected => none},
    ?assertNot(lists:keymember(20, 1, yonder_craft:create_actions(Unselected, id(2)))),
    ?assertMatch({error, _}, yonder_craft:can_craft(Unselected, 20, id(2))).

core_knife_recipes_accept_shafts_test() ->
    lists:foreach(fun(KnifeType) ->
        lists:foreach(fun({Action, ProductType, Weight}) ->
            P = player([item(1, KnifeType, 0.25), item(2, shaft, Weight)]),
            ?assert(lists:keymember(Action, 1, yonder_craft:create_actions(P, id(2)))),
            ?assertEqual(ok, yonder_craft:can_craft(P, Action, id(2))),
            {ok, success, Next, Product, _} = yonder_craft:try_craft(P, Action, id(2), success),
            ?assertEqual(ProductType, maps:get(type, Product)),
            ?assertEqual(Weight, maps:get(weight, Product)),
            ?assertEqual(none, yonder_player:item_by_id(Next, id(2))),
            ?assertMatch({ok, #{type := KnifeType}}, yonder_player:item_by_id(Next, id(1)))
        end, [{21, handle, 0.1}])
    end, [crude_knife, crafting_knife]).

core_shaft_shortage_names_the_used_material_test() ->
    P = player([item(1, crafting_knife, 0.25), item(2, shaft, 0.05)]),
    ?assertEqual({error, <<"Need at least 0.10 kg of shaft">>},
                 yonder_craft:can_craft(P, 21, id(2))).

shafts_cannot_be_recrafted_into_shafts_test() ->
    lists:foreach(fun(KnifeType)->
        P=player([item(1,KnifeType,0.25),item(2,shaft,0.2)]),
        ?assertNot(lists:keymember(20,1,yonder_craft:create_actions(P,id(2)))),
        ?assertMatch({error,_},yonder_craft:can_craft(P,20,id(2))),
        ?assertMatch({error,_},yonder_craft:try_craft(P,20,id(2),success))
    end,[crude_knife,crafting_knife]).

all_knife_on_stick_recipes_accept_shafts_test() ->
    W = world(),
    lists:foreach(fun(KnifeType) ->
        P = player([item(1, KnifeType, 0.25), item(2, shaft, 5.0), item(3, fibre, 3.0)]),
        Actions = yonder_expansion:actions(W, P, {inv, id(2)}),
        lists:foreach(fun({Action, ProductType}) ->
            ?assert(lists:keymember(Action, 1, Actions)),
            ?assertEqual(ok, yonder_expansion:check(W, P, Action, {inv, id(2)})),
            {ok, Plan} = plan(P, Action, success),
            {ok, Product} = yonder_player:item_by_id(maps:get(player, Plan), id(999)),
            ?assertEqual(ProductType, maps:get(type, Product))
        end, [{256, fire_drill}, {259, rope_spindle}, {1453, brush_bed},
              {1455, twig_basket}, {1470, trap_peg}, {1471, wooden_barb},
              {1472, wooden_spikes}, {1704, wooden_cup}, {1707, trail_marker},
              {1815, carved_hare}, {1916, carved_die}, {2000, wooden_spoon},
              {2142, wooden_fishing_hook}])
    end, [crude_knife, crafting_knife]).

trap_peg_uses_one_exact_weight_shaft_test() ->
    P = player([item(1, crafting_knife, 0.25), item(2, shaft, 0.2)]),
    {ok, Plan} = plan(P, 1470, success),
    Next = maps:get(player, Plan),
    ?assertEqual(none, yonder_player:item_by_id(Next, id(2))),
    {ok, Peg} = yonder_player:item_by_id(Next, id(999)),
    ?assertEqual(trap_peg, maps:get(type, Peg)),
    ?assertEqual(0.2, yonder_item:weight(Peg)).

trap_peg_mixes_sticks_and_shafts_with_actual_quality_test() ->
    P = mixed_wood_player(),
    {ok, Plan} = plan(P, 1470, validate),
    Next = maps:get(player, Plan),
    lists:foreach(fun(N) -> ?assertEqual(none, yonder_player:item_by_id(Next, id(N))) end, [2, 3, 4]),
    {ok, Peg} = yonder_player:item_by_id(Next, id(999)),
    ?assertEqual(0.2, yonder_item:weight(Peg)),
    ?assert(abs(maps:get(quality, Peg) - 60.0) < 0.000001),
    {ok, Unused} = yonder_player:item_by_id(Next, id(5)),
    ?assertEqual(2.0, yonder_item:weight(Unused)).

trap_peg_failure_preserves_and_damages_used_mixed_wood_test() ->
    P = mixed_wood_player(),
    {ok, Plan} = plan(P, 1470, fail),
    Next = maps:get(player, Plan),
    lists:foreach(fun(N) ->
        {ok, Before} = yonder_player:item_by_id(P, id(N)),
        {ok, After} = yonder_player:item_by_id(Next, id(N)),
        ?assertEqual(yonder_item:weight(Before), yonder_item:weight(After)),
        ?assert(yonder_item:damage(After) > 0)
    end, [2, 3, 4]),
    {ok, Unused} = yonder_player:item_by_id(Next, id(5)),
    ?assertEqual(2.0, yonder_item:weight(Unused)),
    ?assertEqual(0, yonder_item:damage(Unused)),
    ?assertEqual(ok, yonder_expansion:check(world(), Next, 1470, {inv, id(2)})).

shaft_extra_shortage_names_both_wood_options_test() ->
    P = player([item(1, crafting_knife, 0.25), item(2, shaft, 0.1),
                item(3, stick, 0.025), item(4, shaft, 0.05)]),
    {error, Reason} = plan(P, 1470, success),
    ?assertEqual(<<"Need 0.100 kg of stick or shaft (have 0.075 kg; missing 0.025 kg).">>, Reason).

campfire_recipes_accept_shafts_in_either_ingredient_role_test() ->
    lists:foreach(fun({Action, Active, Target, ActiveKg, TargetKg}) ->
        P = player([item(1, Active, ActiveKg), item(2, Target, TargetKg)]),
        lists:foreach(fun(Selected) ->
            Other = case Selected of 0 -> 2; 1 -> 1 end,
            Ready = P#{selected => Selected},
            ?assert(lists:keymember(Action, 1, yonder_expansion:actions(world(), Ready, {inv, id(Other)}))),
            {ok, Plan} = yonder_expansion:plan(world(), Ready, Action, {inv, id(Other)},
                erlang:system_time(millisecond), fun() -> id(999) end, success),
            [{put, Fire}] = maps:get(ground, Plan),
            ?assertEqual(campfire, maps:get(type, Fire)),
            ?assertEqual([], maps:get(inventory, maps:get(player, Plan))),
            ?assert(abs(yonder_item:weight(Fire) - ActiveKg - TargetKg) < 0.000001)
        end, [0, 1])
    end, [{257, shaft, log, 0.3, 2.0}, {2021, shaft, stick, 0.2, 0.2},
          {2021, stick, shaft, 0.2, 0.2}, {2021, shaft, shaft, 0.2, 0.2}]).

all_extra_stick_ingredients_accept_shafts_test() ->
    Recipes = [R || R <- yonder_catalogue:recipes(), lists:keymember(stick, 1, maps:get(extra, R, []))],
    lists:foreach(fun(R) ->
        Extras = maps:get(extra, R),
        Materials = [item(10 + N, case Type of stick -> shaft; _ -> Type end, Kg)
            || {{Type, Kg}, N} <- lists:zip(Extras, lists:seq(1, length(Extras)))],
        Tools = [item(30 + N, Type, 1.0)
            || {Type, N} <- lists:zip(maps:get(tools, R, []), lists:seq(1, length(maps:get(tools, R, []))))],
        P = player([item(1, maps:get(tool, R), 1.0),
                    item(2, maps:get(material, R), maps:get(consume_kg, R))] ++ Materials ++ Tools),
        {ok, Plan} = plan(P, maps:get(action, R), success),
        Next = maps:get(player, Plan),
        {ok, Product} = yonder_player:item_by_id(Next, id(999)),
        ?assertEqual(maps:get(product, R), maps:get(type, Product)),
        [?assertEqual(none, yonder_player:item_by_id(Next, maps:get(id, I))) || I <- Materials]
    end, Recipes).

legacy_wall_accepts_mixed_sticks_and_shafts_test() ->
    P = player([item(N, case N rem 2 of 0 -> shaft; _ -> stick end, 0.2) || N <- lists:seq(1, 5)]),
    {ok, _, Remaining, _, Weight} = yonder_craft:craft_wall(P),
    ?assertEqual([], Remaining),?assert(abs(Weight - 1.0) < 0.000001).

mixed_wood_player() ->
    P = player([item(1, crafting_knife, 0.25), item(2, shaft, 0.1),
                (item(3, stick, 0.05))#{quality => 20.0},
                (item(4, shaft, 0.05))#{quality => 60.0},
                (item(5, shaft, 2.0))#{quality => 1.0}]),
    P#{skills => (maps:get(skills, P))#{carpentry => 100.0}}.

plan(P, Action, Outcome) ->
    Now=erlang:system_time(millisecond),
    yonder_craft_test_support:complete(world(),
        yonder_expansion:plan(world(), P, Action, {inv, id(2)}, Now,
                             fun() -> id(999) end, Outcome),Now,Outcome).

world() ->
    #{items => #{}, walls => #{}, width => 20, height => 20,
      corners => maps:from_list([{{X, Y}, {10, dirt, 0}} || X <- lists:seq(0, 20), Y <- lists:seq(0, 20)])}.

player(Items) ->
    (yonder_player:new(<<"carver">>, {10.5, 10.5}))#{id => 1,
        entity_id => yonder_identity:entity(player, 1), inventory => Items, selected => 0}.

item(N, Type, Weight) -> yonder_item:new(id(N), Type, 80.0, Weight).
id(N) -> yonder_identity:entity(item, N).
