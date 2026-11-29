-module(yonder_quarry_tests).
-include_lib("eunit/include/eunit.hrl").

world()->#{width=>2,height=>2,items=>#{},corners=>maps:from_list(
    [{{X,Y},{100,rock,100}}||X<-lists:seq(0,2),Y<-lists:seq(0,2)])}.
player()->(yonder_player:new(<<"quarry worker">>,{0.75,0.75}))#{selected=>0,
    inventory=>[yonder_item:new(1,metal_pickaxe,50.0)]}.

water_and_soil_limits_test()->
    ?assertEqual({ok,{0,rock,0}},yonder_quarry:lower({1,rock,1})),
    ?assertMatch({error,_},yonder_quarry:lower({0,rock,0})),
    ?assertMatch({error,_},yonder_quarry:lower({10,dirt,9})),
    ?assertMatch({error,_},yonder_quarry:lower({10,rock,9})),
    ?assertEqual([{0,0}],yonder_quarry:footprint({0,0},2,2)),
    ?assertEqual([{1,1}],yonder_quarry:footprint({2,2},2,2)).

nearest_corner_building_and_mine_cover_test()->
    W=world(),P=player(),T={tile,0,0},
    ?assertEqual(ok,yonder_quarry:check(W,P,T)),
    %% The selected (1,1) corner also belongs to the diagonally adjacent tile.
    ?assertMatch({error,_},yonder_quarry:check(W#{items=>#{2=>#{tiles=>[{1,1}]}}},P,T)),
    Mine=#{type=>mine_section,tile_x=>1,tile_y=>1,mining=>#{floor=>6.0,rise=>0}},
    ?assertMatch({error,_},yonder_quarry:check(W#{items=>#{2=>Mine}},P,T)),
    Deep=Mine#{mining=>#{floor=>5.9,rise=>0}},
    ?assertEqual(ok,yonder_quarry:check(W#{items=>#{2=>Deep}},P,T)),
    Opening=Deep#{mining=>#{floor=>0.0,rise=>0,entrance=>true}},
    ?assertMatch({error,_},yonder_quarry:check(W#{items=>#{2=>Opening}},P,T)),
    C=maps:get(corners,W),Covered=W#{corners=>C#{{1,1}=>{101,dirt,100}}},
    ?assertMatch({error,_},yonder_quarry:check(Covered,P,T)).

output_wear_and_height_share_one_plan_test()->
    P=player(),{ok,Plan}=yonder_quarry:plan(world(),P,{tile,0,0},1000,fun()->2 end),
    ?assertEqual([{{1,1},{100,rock,100},{99,rock,99}}],maps:get(terrain,Plan)),
    After=maps:get(player,Plan),[{put,Rock}]=maps:get(ground,Plan),
    ?assertEqual(none,yonder_player:item_by_id(After,2)),
    ?assertEqual(maps:get(x,P),maps:get(tile_x,Rock)+maps:get(ox,Rock)),
    ?assertEqual(maps:get(y,P),maps:get(tile_y,Rock)+maps:get(oy,Rock)),
    ?assertEqual([{2,absent}],maps:get(expected_ground,Plan)),
    ?assertEqual([{spawn,Rock}],maps:get(events,Plan)),
    ?assertEqual(rock,maps:get(type,Rock)),?assertEqual(20.0,maps:get(weight,Rock)),
    {ok,Pick}=yonder_player:item_by_id(After,1),?assert(yonder_item:damage(Pick)>0),
    ?assertEqual(P,maps:get(before,Plan)),
    ?assertMatch({error,_},yonder_quarry:check(world(),P#{selected=>none},{tile,0,0})).

geological_materials_are_physical_extractions_test()->
    lists:foreach(fun({Surface,Product})->
        W=(world())#{corners=>maps:map(fun(_,{H,_,R})->{H,Surface,R} end,maps:get(corners,world()))},
        {ok,Plan}=yonder_quarry:plan(W,player(),{tile,0,0},1000,fun()->2 end),
        ?assertEqual([{{1,1},{100,Surface,100},{99,Surface,99}}],maps:get(terrain,Plan)),
        ?assert(yonder_quarry_pg:valid(hd(yonder_quarry_pg:changes(Plan)))),
        [{put,I}]=maps:get(ground,Plan),
        ?assertEqual(Product,maps:get(type,I)),?assertEqual(20.0,maps:get(weight,I)),
        ?assertNot(yonder_map:diggable(Surface)),
        ?assertMatch({error,_},yonder_quarry:lower({0,Surface,0})),
        ?assertMatch({error,_},yonder_quarry:check(W#{items=>#{3=>#{tiles=>[{1,1}]}}},player(),{tile,0,0}))
    end,[{rock,rock},{limestone_outcrop,limestone},{slate_outcrop,slate}]).
