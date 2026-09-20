-module(yonder_settlement_upkeep_tests).
-include_lib("eunit/include/eunit.hrl").
coin(N,At)->(yonder_item:new(99,silver_coin,100.0,N*0.01))#{coins=>N,upkeep_deposited_at=>At}.

calendar_and_grace_test()->
    M=yonder_settlement_upkeep:period_ms(),G=yonder_settlement_upkeep:grace_ms(),S=#{upkeep_until=>M},
    {Initial,[]}=yonder_settlement_upkeep:settle(#{},[],123),?assertEqual(123+M,maps:get(upkeep_until,Initial)),
    {Grace,[]}=yonder_settlement_upkeep:settle(S,[],M+G-1),?assertNot(maps:get(dissolved,Grace)),
    {Gone,[]}=yonder_settlement_upkeep:settle(S,[],M+G),?assert(maps:get(dissolved,Gone)),
    {Rescued,[]}=yonder_settlement_upkeep:settle(S,[coin(1,M+G-1)],M+G-1),?assertEqual(2*M,maps:get(upkeep_until,Rescued)),
    {TooLate,[_]}=yonder_settlement_upkeep:settle(S,[coin(1,M+G+1)],M+G+1),?assert(maps:get(dissolved,TooLate)).
offline_catchup_and_replay_test()->
    M=yonder_settlement_upkeep:period_ms(),Coins=[coin(5,0)],
    {Paid,[Remaining]}=yonder_settlement_upkeep:settle(#{upkeep_until=>M},Coins,3*M),
    ?assertEqual(4*M,maps:get(upkeep_until,Paid)),?assertEqual(2,maps:get(coins,Remaining)),
    ?assertEqual({Paid,[Remaining]},yonder_settlement_upkeep:settle(Paid,[Remaining],3*M)),
    {Gone,[]}=yonder_settlement_upkeep:settle(#{upkeep_until=>M},[coin(1,0)],4*M),?assert(maps:get(dissolved,Gone)).
late_deposits_cannot_hide_missed_month_test()->
    M=yonder_settlement_upkeep:period_ms(),G=yonder_settlement_upkeep:grace_ms(),
    {Gone,[_]}=yonder_settlement_upkeep:settle(#{upkeep_until=>M},[coin(2,2*M)],2*M+G),
    ?assert(maps:get(dissolved,Gone)).
writs_are_sold_not_crafted_test()->
    ?assertEqual([], [R||#{product:=settlement_writ}=R<-yonder_catalogue:recipes()]),
    ?assert(yonder_item:is_container(settlement_marker)),
    Input={civic,34,123,0,<<>>},
    Id=crypto:strong_rand_bytes(16),
    Frame=yonder_proto:encode_client({command,Id,9,Input}),
    ?assertEqual({ok,[{command,Id,9,Input}],<<>>},yonder_proto:decode_frames(Frame)).
