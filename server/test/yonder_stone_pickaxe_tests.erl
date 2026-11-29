-module(yonder_stone_pickaxe_tests).
-include_lib("eunit/include/eunit.hrl").

player(Is)->(yonder_player:new(<<"stone miner">>,{0.75,0.75}))#{id=>1,entity_id=>1,selected=>0,inventory=>Is}.
item(Id,T,Kg)->(yonder_item:new(Id,T,60.0,Kg))#{last_decay_ms=>4102444800000}.
world()->#{width=>2,height=>2,items=>#{},walls=>#{},geology=>{<<"stone-pickaxe">>,fun(_,_) ->10.0 end},corners=>maps:from_list(
    [{{X,Y},{100,rock,100}}||X<-lists:seq(0,2),Y<-lists:seq(0,2)])}.

stone_pickaxe_head_uses_knapping_rules_test()->
    lists:foreach(fun({Knife,Rock})->
        P=player([item(1,Knife,0.25),item(2,Rock,2.0)]),
        ?assert(lists:keymember(28,1,yonder_context:actions(world(),P,{inv,2}))),
        ?assertEqual(1,yonder_craft:action_group(28)),
        ?assertEqual(2000,yonder_context:duration_ms(28,P)),
        {ok,success,After,Head,_}=yonder_craft:try_craft(P,28,2,success),
        ?assertEqual(pickaxe_head,maps:get(type,Head)),?assertEqual(stone,maps:get(material,Head)),
        ?assertEqual(2.0,maps:get(weight,Head)),?assertEqual(none,yonder_player:item_by_id(After,2)),
        ?assertEqual(<<"stone pickaxe head">>,yonder_item:display_name(Head)),
        {ok,fail,Failed,_}=yonder_craft:try_craft(P,28,2,fail),
        {ok,Damaged}=yonder_player:item_by_id(Failed,2),
        ?assertEqual(2.0,yonder_item:weight(Damaged)),?assert(yonder_item:damage(Damaged)>0),
        Short=P#{inventory=>[item(1,Knife,0.25),item(2,Rock,1.0)]},
        ?assertMatch({error,_},yonder_craft:can_craft(Short,28,2))
    end,[{rock,rock},{flint,flint}]).

stone_pickaxe_assembles_in_either_order_and_repairs_test()->
    Head=item(1,pickaxe_head,2.0),Shaft=(item(2,shaft,0.2))#{material=>pine},
    lists:foreach(fun({Is,Action,Target})->
        P=player(Is),?assert(lists:keymember(Action,1,yonder_context:actions(world(),P,{inv,Target}))),
        ?assertEqual(2,yonder_craft:action_group(Action)),
        {ok,success,After,Pick,_}=yonder_craft:try_craft(P,Action,Target,success),
        ?assertEqual([],maps:get(inventory,After)),?assertEqual(2.2,maps:get(weight,Pick)),
        ?assertEqual(stone,maps:get(material,Pick)),?assertEqual(<<"stone pickaxe">>,yonder_item:display_name(Pick)),
        Damaged=Pick#{id=>3,damage=>2,last_decay_ms=>4102444800000},
        User=player([Damaged]),
        ?assertEqual(ok,yonder_identity_actions:validate(world(),User,1402,3,<<>>,none)),
        {ok,Repair}=yonder_identity_actions:plan(world(),User,1402,3,<<>>,4102444800000,fail),
        {ok,Fixed}=yonder_player:item_by_id(maps:get(player,Repair),3),?assertEqual(1,yonder_item:damage(Fixed))
    end,[{[Head,Shaft],29,2},{[Shaft,Head],30,1}]).

stone_pickaxe_quarries_and_uses_mining_actions_test()->
    P=player([item(1,pickaxe,2.2)]),W=world(),T={tile,0,0},
    ?assertEqual(ok,yonder_quarry:check(W,P,T)),
    {ok,Plan}=yonder_quarry:plan(W,P,T,1000,fun()->2 end),
    [{put,Rock}]=maps:get(ground,Plan),?assertEqual(rock,maps:get(type,Rock)),
    ?assertEqual([{{1,1},{100,rock,100},{99,rock,99}}],maps:get(terrain,Plan)),
    Old=application:get_env(yonder,mining),application:set_env(yonder,mining,#{enabled=>true}),
    try
        ?assertEqual(ok,yonder_mining:check(W,P,700,T)),
        ?assertEqual(ok,yonder_mining:check(W,P,704,T)),
        ?assertEqual(yonder_mining_config:get(clear_pick_ms),yonder_mining:duration(708,P)),
        Broken=P#{inventory=>[(item(1,pickaxe,2.2))#{damage=>100}]},
        ?assertMatch({error,_},yonder_mining:check(W,Broken,700,T)),
        ?assertMatch({error,_},yonder_quarry:check(W,Broken,T))
    after case Old of undefined->application:unset_env(yonder,mining);{ok,V}->application:set_env(yonder,mining,V) end end.

stone_pickaxe_catalogue_and_pile_membership_test()->
    ?assertEqual(508,yonder:item_type_id(pickaxe_head)),?assertEqual(509,yonder:item_type_id(pickaxe)),
    ?assertEqual(pickaxe,yonder:item_type_from_id(509)),
    Ground=fun(I)->I#{tile_x=>0,tile_y=>0} end,
    ?assert(yonder_pile:eligible(Ground(item(1,pickaxe_head,2.0)))),
    ?assertNot(yonder_pile:eligible(Ground(item(2,pickaxe,2.2)))).
