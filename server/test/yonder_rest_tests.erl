-module(yonder_rest_tests).
-include_lib("eunit/include/eunit.hrl").
p()->(yonder_player:new(<<"rest-test">>,{10.5,10.5}))#{id=>1,session=>self(),combat_life=>9}.
i(T)->(yonder_item:new(2,T,80.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(I)->#{width=>32,height=>32,items=>#{2=>I}}.

profiles_use_support_height_and_two_bench_slots_test()->
    ?assertEqual(0.580,maps:get(height,yonder_rest:profile(bed))),
    ?assertEqual(0.058,maps:get(height,yonder_rest:profile(hide_bedroll))),
    ?assertEqual(0.404,maps:get(height,yonder_rest:profile(ornate_chair))),
    [?assertEqual(2,length(maps:get(slots,yonder_rest:profile(T))))||T<-[bench,rough_bench,town_bench,garden_bench]],
    [?assertEqual(1,length(maps:get(slots,yonder_rest:profile(T))))||T<-[chair,stool,ornate_chair,rough_stool,bed,reed_mat,brush_bed,sleeping_mat,hide_bedroll]],
    ?assertEqual(none,yonder_rest:profile(table)).

anchors_convert_metres_and_keep_seat_facing_test()->
    R=yonder_rest:anchor(i(town_bench),yonder_rest:profile(town_bench),1),
    ?assert(abs(maps:get(x,R)-10.5-0.43/yonder_map:tile_metres())<1.0e-9),
    ?assertEqual(math:pi(),maps:get(yaw,R)),
    Back=yonder_rest:anchor(i(ornate_chair),yonder_rest:profile(ornate_chair),0),?assertEqual(0.0,maps:get(yaw,Back)),
    Bed=yonder_rest:anchor(i(bed),yonder_rest:profile(bed),0),?assertEqual(math:pi(),maps:get(yaw,Bed)),
    Roll=yonder_rest:anchor(i(hide_bedroll),yonder_rest:profile(hide_bedroll),0),?assertEqual(0.0,maps:get(yaw,Roll)).

validate_ground_type_lifecycle_and_combat_test()->
    P=p(),I=i(chair),?assertMatch({ok,_,_},yonder_rest:validate(w(I),P,1930,{item,2})),
    ?assertMatch({error,_},yonder_rest:validate(w(I),P,1931,{item,2})),
    ?assertMatch({error,_},yonder_rest:validate(w(I),P#{inventory=>[I]},1930,{inv,2})),
    ?assertMatch({error,_},yonder_rest:validate(w(I),P#{x=>20.0},1930,{item,2})),
    [?assertMatch({error,_},yonder_rest:validate(w(I),maps:merge(P,Fields),1930,{item,2}))||Fields<-[
        #{busy=>#{action_id=>1}},#{ship_id=>3},#{locomotion=>#{mode=>falling}},#{pending_death=>true},
        #{leaving=>true},#{disconnected_until=>1},#{handoff=>waiting},#{combat=>#{target=>8}},
        #{combat=>#{exposed_until=>erlang:monotonic_time(millisecond)+5000}}]],
    ?assertMatch({error,_},yonder_rest:validate(w(I#{damage=>100}),P,1930,{item,2})).

standing_wire_is_stable_when_turning_test()->
    P=p(),M=yonder_rest:message(P),?assertEqual(M,yonder_rest:message(P#{yaw=>1.2,x=>10.8})),
    ?assertEqual({player_posture,1,9,1,0,0,0,0.0,0.0},M),
    <<44:32/little,163:16/little,1:64/little,9:64/little,1:64/little,0:8,0:64/little,0:8,0.0:32/little-float,0.0:32/little-float>>=yonder_proto:encode(M).

same_life_handoff_keeps_revision_order_test()->
    First=yonder_rest:next_revision(),R=(p())#{rest_revision=>First,rest=>#{mode=>sitting,support=>2,height=>0.455,slot=>0,yaw=>3.14}},
    Stood=yonder_rest:clear(R),Second=maps:get(rest_revision,Stood),?assert(Second>First),
    Joined=Stood#{rest_revision=>yonder_rest:next_revision()},?assert(maps:get(rest_revision,Joined)>Second),
    ?assertEqual(9,maps:get(combat_life,Joined)).

atomic_claims_have_one_winner_and_release_without_sweep_test()->
    ets:new(yonder_rest_claims,[named_table,public,set]),
    try
        Parent=self(),Workers=[spawn(fun()->receive go->Parent!{claim,self(),yonder_rest:claim(2,0,p())},receive stop->ok end end end)||_<-lists:seq(1,12)],
        [Pid!go||Pid<-Workers],Results=[receive {claim,Pid,R}->{Pid,R} after 2000->error(claim_timeout) end||Pid<-Workers],
        [{Winner,{ok,Claim}}]=[{Pid,R}||{Pid,{ok,_}=R}<-Results],
        ?assertEqual(11,length([occupied||{_,{error,occupied}}<-Results])),
        ?assertNot(yonder_rest:available(2,0)),?assert(yonder_rest:available(2,1)),
        yonder_rest:release(Claim),?assert(yonder_rest:available(2,0)),
        [Pid!stop||Pid<-Workers],?assert(is_pid(Winner)),
        {ok,C}=yonder_rest:claim(2,0,p()),
        Q=(p())#{rest_pending=>#{rest=>#{claim=>C}}},
        _=yonder_rest:normalize(Q#{leaving=>true}),?assert(yonder_rest:available(2,0))
    after ets:delete(yonder_rest_claims) end.

stale_owner_claim_is_reclaimed_on_demand_test()->
    ets:new(yonder_rest_claims,[named_table,public,set]),
    try Parent=self(),Pid=spawn(fun()->Parent!{claimed,yonder_rest:claim(2,0,p())} end),Ref=monitor(process,Pid),
        receive {claimed,{ok,_}}->ok after 1000->error(claim_timeout) end,
        receive {'DOWN',Ref,process,Pid,_}->ok after 1000->error(owner_alive) end,
        ?assert(yonder_rest:available(2,0)),?assertEqual([],ets:tab2list(yonder_rest_claims))
    after ets:delete(yonder_rest_claims) end.

rest_not_persisted_and_no_health_or_skill_reset_test()->
    P=p(),R=P#{rest=>#{mode=>sleeping,support=>2,slot=>0,height=>0.58,yaw=>3.14},rest_revision=>yonder_rest:next_revision()},
    ?assertEqual(yonder_checkpoints:payload(P),yonder_checkpoints:payload(R)),
    Standing=yonder_rest:clear(R),?assertEqual(maps:get(condition,P),maps:get(condition,Standing)),
    ?assertEqual(maps:get(skills,P),maps:get(skills,Standing)).
