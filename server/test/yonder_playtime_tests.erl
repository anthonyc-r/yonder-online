-module(yonder_playtime_tests).
-include_lib("eunit/include/eunit.hrl").

connected_sessions_exclude_offline_time_test()->
    Joined=yonder_playtime:start(#{},1000),
    ?assertEqual(2500,yonder_playtime:total(Joined,3500)),
    Left=yonder_playtime:stop(Joined,3500),
    ?assertEqual(2500,yonder_playtime:total(Left,999999)),
    Rejoined=yonder_playtime:start(Left,1000000),
    ?assertEqual(3500,yonder_playtime:total(Rejoined,1001000)),
    ?assertEqual(Left,yonder_playtime:stop(Left,999999)).

exact_one_day_boundary_test()->
    P=yonder_playtime:start(#{playtime_ms=>86399000},-1000),
    ?assert(yonder_playtime:total(P,-1)<86400000),
    ?assertNot(yonder_playtime:total(P,0)<86400000),
    ?assertNot(yonder_playtime:total(P,1)<86400000).

death_commit_preserves_disconnect_clock_test()->
    Joined=yonder_playtime:start(#{},1000),
    Planned=(yonder_playtime:settle(Joined,1500))#{inventory=>[]},
    Stopped=yonder_playtime:stop(Joined,2000),
    Applied=yonder_playtime:retain_clock(Stopped,Planned),
    ?assertEqual([],maps:get(inventory,Applied)),
    ?assertEqual(1000,yonder_playtime:total(Applied,999999)),
    Online=yonder_playtime:retain_clock(Joined,Planned),
    ?assertEqual(2000,yonder_playtime:total(Online,3000)).

checkpoint_keeps_accumulated_time_without_session_clock_test()->
    P=(yonder_player:new(<<"traveller">>))#{playtime_ms=>123456},
    E=#{owner_epoch=>1,revision=>1,payload=>yonder_transfer_pg:player_snapshot_payload(P)},
    {ok,Saved}=yonder_checkpoints:restore(1,E,none),
    ?assertEqual(123456,maps:get(playtime_ms,Saved)),
    ?assertNot(maps:is_key(playtime_started_ms,Saved)),
    OldLife=maps:remove(playtime_ms,binary_to_term(yonder_checkpoints:payload(P),[safe])),
    Legacy=E#{payload=>term_to_binary(#{version=>1,life_state=>OldLife})},
    {ok,Old}=yonder_checkpoints:restore(1,Legacy,none),
    ?assertEqual(0,maps:get(playtime_ms,Old)),
    Bad=E#{payload=>term_to_binary(#{version=>1,life_state=>OldLife#{playtime_ms=>-1}})},
    ?assertEqual({error,invalid_checkpoint},yonder_checkpoints:restore(1,Bad,none)).
