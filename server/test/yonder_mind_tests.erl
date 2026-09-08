-module(yonder_mind_tests).
-include_lib("eunit/include/eunit.hrl").

capacity_test() ->
    ?assertEqual(1,yonder_mind:capacity(#{skills=>#{}})),
    [?assertEqual(C,yonder_mind:capacity(#{skills=>#{mind=>M}})) ||
     {M,C}<-[{1,1},{30,3},{99.99,9},{100,10},{150,10},{-10,1}]].

progression_pacing_test() ->
    P=yonder_player:new(<<"learner">>),
    {To30,P30}=advance(P,30.0,0),
    {To100,P100}=advance(P30,100.0,To30),
    ?assert(To30>6000 andalso To30<7000),
    ?assert(To100>750000 andalso To100<800000),
    ?assertEqual(P100,yonder_mind:gain(P100)),
    Legacy=P#{skills=>maps:remove(mind,maps:get(skills,P))},
    ?assert(mind(yonder_mind:gain(Legacy))>1.0).
advance(P,Target,N) ->
    case mind(P)>=Target of true->{N,P};false->advance(yonder_mind:gain(P),Target,N+1) end.
mind(P)->maps:get(mind,maps:get(skills,P)).

craft_attempts_and_persistence_test() ->
    Knife=yonder_item:new(1,crude_knife,50.0),Stick=yonder_item:new(2,stick,50.0,1.0),
    P=(yonder_player:new(<<"learner">>))#{inventory=>[Knife,Stick],selected=>0},
    ?assertEqual(ok,yonder_craft:can_craft(P,20,2)),
    {ok,success,Success,_,_}=yonder_craft:try_craft(P,20,2,success),
    {ok,fail,Failure,_}=yonder_craft:try_craft(P,20,2,fail),
    ?assertEqual(mind(Success),mind(Failure)),
    ?assert(mind(Success)>mind(P)),
    ?assertMatch({error,_},yonder_craft:try_craft(P,20,999,success)),
    Stored=binary_to_term(yonder_transfer_pg:player_payload(Success)),
    ?assertEqual(mind(Success),maps:get(mind,maps:get(skills,Stored))),
    ?assertEqual(<<4:32/little,140:16/little,3,10>>,yonder_proto:encode({action_queued,3,10})).
