-module(yonder_progression_tests).
-include_lib("eunit/include/eunit.hrl").

world()->#{width=>32,height=>32,items=>#{}}.
player(Is)->(yonder_player:new(<<"beginner">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
item(Id,T,Kg)->yonder_item:new(Id,T,1.0,Kg).
select(P,Id)->{ok,N}=yonder_player:item_index(P,Id),yonder_player:select(P,N).

simple_fittings_preview_and_actual_roll_agree_test()->
    P=player([item(1,crafting_knife,0.25),item(2,stick,0.3)]),
    lists:foreach(fun(A)->
        {A,Label}=lists:keyfind(A,1,yonder_craft:create_actions(P,2)),
        ?assertNotEqual(nomatch,binary:match(Label,<<"75%">>)),
        {ok,success,Good,_,Meta}=yonder_craft:try_craft(P,A,2,success),
        {ok,fail,Bad,FailMeta}=yonder_craft:try_craft(P,A,2,fail),
        ?assertEqual(75.0,maps:get(chance,Meta)),
        ?assertEqual(75.0,maps:get(chance,FailMeta)),
        ?assertEqual(maps:get(skills,Good),maps:get(skills,Bad)),
        {ok,Material}=yonder_player:item_by_id(Bad,2),
        ?assertEqual(0.3,yonder_item:weight(Material)),
        ?assertEqual(15,yonder_item:damage(Material)),
        Expert=P#{skills=>(maps:get(skills,P))#{carpentry=>100.0},
            inventory=>[I#{quality=>100.0}||I<-maps:get(inventory,P)]},
        {ok,success,_,_,High}=yonder_craft:try_craft(Expert,A,2,success),
        ?assert(maps:get(chance,High)>75.0)
    end,[20,21]).

catalogue_reliability_is_narrow_and_does_not_replace_skill_test()->
    lists:foreach(fun({A,Floor})->
        R=yonder_catalogue:recipe(A),?assertEqual(Floor,maps:get(min_chance,R))
    end,[{A,75.0}||A<-[256,257,259,260,261,295,2021]]++
        [{A,35.0}||A<-[258,262,263,286,287,1708]]),
    lists:foreach(fun(A)->?assertNot(maps:is_key(min_chance,yonder_catalogue:recipe(A))) end,
        [264,265,266,267,268,269,288,289,292,301,310,2030]),
    %% Master work still follows the ordinary chance and quality curves.
    ?assert(yonder_craft:success_chance(100.0,40.0,100.0)>35.0),
    ?assertEqual(1.07925,yonder_craft:tick_skill(1.0)).

campfire_failure_still_costs_material_condition_and_trains_test()->
    P=player([item(1,stick,0.3),item(2,stick,0.3)]),Now=erlang:system_time(millisecond),
    {2021,Label}=lists:keyfind(2021,1,yonder_expansion:actions(world(),P,{inv,2})),
    ?assertNotEqual(nomatch,binary:match(Label,<<"75%">>)),
    {ok,Fail}=yonder_expansion:plan(world(),P,2021,{inv,2},Now,fun()->99 end,fail),
    After=maps:get(player,Fail),?assertEqual([],maps:get(ground,Fail)),
    lists:foreach(fun(I)->?assertEqual(0.3,yonder_item:weight(I)),
        ?assertEqual(1,yonder_item:damage(I)) end,maps:get(inventory,After)),
    ?assertEqual(yonder_craft:tick_skill(1.0),maps:get(carpentry,maps:get(skills,After))),
    ?assertEqual(20000,yonder_context:duration_ms(2021,P)),
    ?assertEqual(40000,yonder_context:duration_ms(2021,P#{condition=>#{stamina=>0.0}})).

saved_crate_keeps_original_recipe_and_finishes_in_place_test()->
    %% Simulate an actual pre-pass saved project: only new starts get the floor.
    R=maps:remove(min_chance,yonder_catalogue:recipe(1708)),
    P=player([item(1,mallet,1.1),item(2,plank,8.0),item(3,rope,0.4)]),
    Now=erlang:system_time(millisecond),Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
    Started=yonder_craft_project:start(world(),P,R,{inv,2},Now,fun()->99 end,success,Base),
    Saved=binary_to_term(term_to_binary(maps:get(player,Started)),[safe]),
    {ok,Old}=yonder_player:item_by_id(Saved,99),
    ?assertEqual(maps:remove(staged,R),maps:get(recipe,maps:get(craft_project,Old))),
    [{2160,Label}]=yonder_craft_project:actions(world(),select(Saved,2),{inv,99}),
    ?assertEqual(nomatch,binary:match(Label,<<"35%">>)),
    {ok,Done}=yonder_craft_test_support:complete(world(),{ok,Started#{player=>Saved}},Now,success),
    {ok,Crate}=yonder_player:item_by_id(maps:get(player,Done),99),
    ?assertEqual(storage_crate,maps:get(type,Crate)),
    ?assert(abs(8.4-yonder_item:weight(Crate))<0.000001),
    ?assert(yonder_item:is_container(Crate)),
    ?assertNot(maps:is_key(craft_project,Crate)).
