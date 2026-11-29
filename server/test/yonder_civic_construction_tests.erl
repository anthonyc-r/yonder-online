-module(yonder_civic_construction_tests).
-include_lib("eunit/include/eunit.hrl").
world(Is)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),walls=>#{},
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),width=>40,height=>40}.
i(Id,Type,Kg)->yonder_item:new(yonder_identity:entity(item,Id),Type,80.0,Kg).
p(Is)->(yonder_player:new(<<"builder">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
alloc()->yonder_identity:entity(item,999).
time_ms()->erlang:system_time(millisecond).
stock()->[i(2,mallet,1.1),i(3,plank,30.0),i(4,large_nail,0.5),i(5,brick,200.0),i(6,mortar,20.0),i(7,metal,20.0)].
weight(P,Type)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=Type]).

build_menu_without_membership_or_materials_test()->
    P=p([i(2,mallet,1.1)]),W=world([]),T={tile,11,10},
    [?assert(lists:keymember(A,1,yonder_expansion:actions(W,P,T)))||A<-[2150,2151,2152]],
    ?assertEqual(3,yonder_expansion:group(2150)),
    ?assert(yonder_context:duration_ms(2150,P)>0),
    ?assertMatch({error,_},yonder_expansion:check(W,P,2150,T)),
    ?assertEqual([],yonder_civic_construction:actions(W,p([]),T)),
    ?assertEqual([],yonder_civic_construction:actions(W,P,{tile,30,30})),
    ?assertEqual([],yonder_civic_construction:actions(W,P#{mine_cell=>123},T)),
    ?assertEqual([],yonder_civic_construction:actions(W,P,{edge,h,11,10})).

clicked_tile_and_costs_test()->
    P=p(stock()),
    lists:foreach(fun({Action,Type,Op,Material,Cost})->
        {ok,Plan}=yonder_expansion:plan(world([]),P,Action,{tile,11,10},time_ms(),fun alloc/0,success),
        [{put,I}]=maps:get(ground,Plan),
        ?assertMatch(#{tile_x:=11,tile_y:=10,type:=Type},I),
        ?assertEqual(Cost,weight(P,Material)-weight(maps:get(player,Plan),Material)),
        ?assertMatch([{command,Op,_,0,<<>>,{11,10},_}],maps:get(civic,Plan)),
        ?assertNot(yonder_civic_actions:project_complete(I)),
        ?assert(lists:keymember(2153,1,yonder_expansion:actions(world([I]),P,{item,maps:get(id,I)}))),
        ?assertEqual([],yonder_civic_construction:actions(world([I]),P,{tile,11,10}))
    end,[{2150,watchtower,2,brick,20.0},{2151,market_stall,3,plank,3.0},{2152,mint,4,brick,20.0}]).

market_can_be_completed_by_another_builder_test()->
    P=p(stock()),Now=time_ms(),
    {ok,First}=yonder_expansion:plan(world([]),P,2151,{tile,11,10},Now,fun alloc/0,success),
    [{put,Initial}]=maps:get(ground,First),
    Other=(maps:get(player,First))#{id=>2,entity_id=>yonder_identity:entity(player,2)},
    {Final,After}=lists:foldl(fun(_,{I,Builder})->
        {ok,Plan}=yonder_expansion:plan(world([I]),Builder,2153,{item,maps:get(id,I)},Now,fun alloc/0,success),
        ?assertMatch([{command,31,_,0,<<>>,{11,10},_}],maps:get(civic,Plan)),
        [{put,Next}]=maps:get(ground,Plan),{Next,maps:get(player,Plan)}
    end,{Initial,Other},lists:seq(1,9)),
    ?assert(yonder_civic_actions:project_complete(Final)),
    ?assertEqual(0,weight(After,plank)),
    ?assertEqual(0,weight(After,large_nail)),
    ?assertEqual([],yonder_civic_construction:actions(world([Final]),After,{item,maps:get(id,Final)})),
    ?assert(maps:get(construction,maps:get(skills,After))>maps:get(construction,maps:get(skills,P))),
    {ok,Tool}=yonder_player:selected_item(After),?assert(yonder_item:damage(Tool)>0).

failed_build_damages_materials_without_creating_structure_test()->
    P=p(stock()),{ok,Plan}=yonder_expansion:plan(world([]),P,2151,{tile,11,10},time_ms(),fun alloc/0,fail),
    ?assertEqual([],maps:get(ground,Plan)),
    ?assertEqual([],maps:get(civic,Plan,[])),
    After=maps:get(player,Plan),?assertEqual(weight(P,plank),weight(After,plank)),
    [Plank]=[I||I<-maps:get(inventory,After),maps:get(type,I)=:=plank],
    ?assert(yonder_item:damage(Plank)>0).

legacy_partial_project_finishes_with_only_remaining_material_test()->
    Project=#{remaining=>#{plank=>0.0,large_nail=>0.02},mass=>30.48,quality_mass=>1524.0,complete=>false},
    I=(i(10,market_stall,30.0))#{fixed=>true,tile_x=>11,tile_y=>10,civic=>#{project=>Project}},
    P=p([i(2,mallet,1.1),i(4,large_nail,0.02)]),
    {ok,Plan}=yonder_expansion:plan(world([I]),P,2153,{item,maps:get(id,I)},time_ms(),fun alloc/0,success),
    [{put,Done}]=maps:get(ground,Plan),?assert(yonder_civic_actions:project_complete(Done)),
    ?assertEqual(0,weight(maps:get(player,Plan),large_nail)).
