-module(yonder_checkpoints_tests).
-include_lib("eunit/include/eunit.hrl").

staggered_bounded_and_no_backlog_test() ->
    S = lists:foldl(fun(Id,A)->{ok,N}=yonder_checkpoints:register(A,Id,1,0,0),N end,yonder_checkpoints:new(),lists:seq(1,2000)),
    {Early,_} = yonder_checkpoints:due(S,100,128),
    ?assert(length(Early)>0), ?assert(length(Early)<128),
    {Batch,S1} = yonder_checkpoints:due(S,5000,128),
    ?assertEqual(128,length(Batch)),
    ?assertMatch(#{registered:=2000,pending:=128,scheduled:=1872},yonder_checkpoints:status(S1,5000)),
    {Rest,S2} = drain(S1,5000,[]), ?assertEqual(1872,length(Rest)),
    ?assertEqual({[],S2},yonder_checkpoints:due(S2,500000,128)),
    [Row|_] = Batch,
    S3 = yonder_checkpoints:complete(S2,Row,ok,500000),
    {[],_} = yonder_checkpoints:due(S3,500000,128),
    {[Next],S4} = yonder_checkpoints:due(S3,500001,128),
    ?assertEqual(2,maps:get(sequence,Next)),
    ?assertEqual(S4,yonder_checkpoints:complete(S4,Row,ok,500001)).

retry_and_owner_fencing_test() ->
    {ok,S} = yonder_checkpoints:register(yonder_checkpoints:new(#{limit=>1}),1,1,9,0),
    ?assertMatch({error,busy,_},yonder_checkpoints:register(S,2,1,0,0)),
    {[Row],S1} = yonder_checkpoints:due(S,5000,1),
    ?assertEqual(10,maps:get(sequence,Row)),
    S2 = yonder_checkpoints:complete(S1,Row,{error,unavailable},5000),
    {[],_} = yonder_checkpoints:due(S2,5999,1),
    {[Retry],S3} = yonder_checkpoints:due(S2,6000,1),
    ?assertEqual(11,maps:get(sequence,Retry)),
    {ok,S4} = yonder_checkpoints:register(S3,1,2,0,6000),
    ?assertEqual(S4,yonder_checkpoints:complete(S4,Retry,ok,6000)),
    ?assertMatch({error,stale_owner,_},yonder_checkpoints:register(S4,1,1,99,6000)),
    ?assertMatch(#{registered:=0,pending:=0,scheduled:=0},yonder_checkpoints:status(yonder_checkpoints:remove(S4,1),6000)).

restore_rejects_old_life_and_generation_test() ->
    P = yonder_player:new(<<"mortal">>,{12.0,12.0}),
    Life = binary_to_term(yonder_checkpoints:payload(P),[safe]),
    Entity = #{owner_epoch=>2,revision=>3,payload=>term_to_binary(#{version=>1,life_state=>Life})},
    Old = #{generation=>1,owner_epoch=>1,entity_revision=>3,payload=>yonder_checkpoints:payload(P#{x=>99.0})},
    ?assertEqual({ok,Life},yonder_checkpoints:restore(1,Entity,Old)),
    ?assertEqual({ok,Life},yonder_checkpoints:restore(2,Entity,Old#{owner_epoch=>2})),
    ?assertEqual({ok,Life},yonder_checkpoints:restore(1,Entity,Old#{owner_epoch=>2,entity_revision=>2})),
    {ok,Current} = yonder_checkpoints:restore(1,Entity,Old#{owner_epoch=>2}),
    ?assertEqual(99.0,maps:get(x,Current)),
    ?assertNot(maps:is_key(last_condition_us,maps:get(condition,Current))),
    ?assertEqual({error,invalid_checkpoint},yonder_checkpoints:restore(1,Entity,Old#{owner_epoch=>2,payload=><<"bad">>})).
drain(S,Now,Acc) ->
    case yonder_checkpoints:due(S,Now,128) of {[],Next}->{Acc,Next}; {Batch,Next}->drain(Next,Now,Batch++Acc) end.
