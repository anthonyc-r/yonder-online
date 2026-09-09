-module(yonder_terrain_inspection_tests).
-include_lib("eunit/include/eunit.hrl").

world() -> #{width=>2,height=>2,corners=>maps:from_list([{{X,Y},{100,dirt,90}}||X<-lists:seq(0,2),Y<-lists:seq(0,2)])}.
player(Tool) -> (yonder_player:new(<<"surveyor">>,{0.25,0.25}))#{inventory=>[yonder_item:new(1,Tool,10.0)],selected=>0}.

edge_shovel_and_direction_test() ->
    W=world(),C=maps:get(corners,W),
    Slope=W#{corners=>C#{{1,0}=>{103,dirt,90},{0,1}=>{97,dirt,90}}},
    lists:foreach(fun(Tool)->
        P=player(Tool),
        ?assertEqual(<<"You examine a tile edge (3 up).">>,yonder_context:examine(Slope,P,{edge,h,0,0})),
        ?assertEqual(<<"You examine a tile edge (3 down).">>,yonder_context:examine(Slope,P#{x=>0.75},{edge,h,0,0})),
        ?assertEqual(<<"You examine a tile edge (3 down).">>,yonder_context:examine(Slope,P,{edge,v,0,0})),
        ?assertEqual(<<"You examine a tile edge (3 up).">>,yonder_context:examine(Slope,P#{y=>0.75},{edge,v,0,0})),
        ?assertEqual(<<"You examine a tile edge (flat).">>,yonder_context:examine(W,P,{edge,h,0,0})),
        ?assertEqual(<<"You examine a tile edge.">>,yonder_context:examine(Slope,P#{selected=>none},{edge,h,0,0}))
    end,[shovel,metal_shovel]),
    ?assertEqual(<<"You examine a tile edge.">>,yonder_context:examine(Slope,player(mallet),{edge,h,0,0})).

examine_flatness_ignores_digging_skill_test() ->
    W=world(),C=maps:get(corners,W),P=player(shovel),
    lists:foreach(fun(Skill)->
        Skilled=P#{skills=>#{digging=>Skill}},
        ?assertMatch(<<"You examine the dirt tile (flat).",_/binary>>,yonder_context:examine(W,Skilled,{tile,1,1})),
        ?assertEqual(<<"You examine a tile edge (flat).">>,yonder_context:examine(W,Skilled,{edge,h,1,1}))
    end,[0.0,1.0,10.0,100.0]),
    lists:foreach(fun(XY)->
        Sloped=W#{corners=>C#{XY=>{101,dirt,90}}},
        ?assertMatch(<<"You examine the dirt tile.",_/binary>>,yonder_context:examine(Sloped,P,{tile,0,0}))
    end,[{0,0},{1,0},{0,1},{1,1}]),
    ?assertMatch(<<"You examine the dirt tile.",_/binary>>,yonder_context:examine(W,P#{selected=>none},{tile,0,0})),
    ?assertMatch(<<"You examine the dirt tile.",_/binary>>,yonder_context:examine(W,P#{mine_cell=>1},{tile,0,0})).
