-module(yonder_emote_tests).
-include_lib("eunit/include/eunit.hrl").
p(Id,Name,X,Y)->(yonder_player:new(Name,{X,Y}))#{id=>Id,session=>self(),locomotion=>#{z=>1.0}}.
w(Ps)->#{width=>512,height=>512,players=>maps:from_list([{maps:get(id,P),P}||P<-Ps])}.

catalogue_context_group_and_instant_test()->
    P=p(1,<<"Alice">>,10.0,10.0),Q=p(2,<<"Bob">>,11.0,10.0),W=w([P,Q]),
    Cs=yonder_emote:catalogue(),?assertEqual(16,length(Cs)),
    ?assertEqual(lists:seq(1960,1975),[A||{A,_,_,_}<-Cs]),
    ?assertEqual(lists:seq(1,16),[I||{_,I,_,_}<-Cs]),
    Acts=yonder_emote:actions(W,P,{player,2}),
    [?assert(lists:member(Row,yonder_context:actions(W,P,{player,2})))||Row<-Acts],
    [begin ?assertEqual(6,yonder_expansion:group(A)),?assertEqual(0,yonder_context:duration_ms(A,P)),
        ?assertNot(yonder_proto:durable_command({context_act,A,{5,0,0,0,2}})),
        ?assertMatch({ok,{emote,I,1,2,10.0,10.0,1.0,_},_,_},yonder_emote:prepare(W,P,A,{player,2})) end||{A,I,_,_}<-Cs],
    ?assertMatch({ok,{emote,15,1,2,_,_,_,<<"Alice farts on Bob.">>},_,_},yonder_emote:prepare(W,P,1974,{player,2})),
    ?assertMatch({ok,{emote,16,1,2,_,_,_,<<"Alice playfully whacks Bob.">>},_,_},yonder_emote:prepare(W,P,1975,{player,2})).

forged_actions_life_targets_and_names_test()->
    P=p(1,<<"Alice\n">>,10.0,10.0),Q=p(2,<<"Bob\t">>,11.0,10.0),W=w([P,Q]),
    [?assertMatch({error,_},yonder_emote:prepare(W,P,A,{player,2}))||A<-[0,1,1959,1976,65535]],
    [?assertEqual([],yonder_emote:actions(W,P,T))||T<-[none,{player,1},{player,0},{player,99},{item,2},{inv,2},{tile,10,10}]],
    [?assertMatch({error,_},yonder_emote:prepare(w([Bad,Q]),Bad,1960,{player,2}))||Bad<-[
        P#{leaving=>true},P#{pending_death=>true},P#{awaiting_respawn=>true},P#{disconnected_until=>1},
        P#{handoff=>{ref,waiting}},P#{streaming=>true,stream_ready=>false},maps:remove(session,P)]],
    [?assertEqual([],yonder_emote:actions(w([P,Bad]),P,{player,2}))||Bad<-[
        Q#{leaving=>true},Q#{pending_death=>true},Q#{awaiting_respawn=>true},Q#{disconnected_until=>1}]],
    ?assertMatch({ok,{emote,1,1,2,_,_,_,<<"Alice smiles at Bob.">>},_,_},yonder_emote:prepare(W,P,1960,{player,2})).

range_level_and_stale_local_height_test()->
    P=(p(1,<<"Alice">>,10.0,10.0))#{z=>99.0},Q=p(2,<<"Bob">>,12.0,10.0),
    ?assertMatch({ok,{emote,1,1,2,_,_,1.0,_},_,_},yonder_emote:prepare(w([P,Q]),P,1960,{player,2})),
    [?assertEqual([],yonder_emote:actions(w([P,Bad]),P,{player,2}))||Bad<-[
        Q#{x=>12.001},Q#{x=>11.5,y=>11.5},
        Q#{mine_cell=>4,floor_z=>0.95},Q#{locomotion=>#{z=>3.001}}]],
    High=Q#{locomotion=>#{z=>3.0}},?assertEqual(16,length(yonder_emote:actions(w([P,High]),P,{player,2}))).

cross_region_target_uses_fenced_replica_test()->
    Tables=[yonder_player_replicas,yonder_region_routes],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    try
        P=p(1,<<"Alice">>,255.5,10.0),
        Remote=#{id=>2,username=><<"Bob">>,session=>self(),x=>256.5,y=>10.0,z=>1.0,
            region=>{1,0},owner=>self(),token=>current},
        ets:insert(yonder_region_routes,{{1,0},self(),current}),ets:insert(yonder_player_replicas,{2,Remote}),
        ?assertEqual(16,length(yonder_emote:actions(w([P]),P,{player,2}))),
        ets:insert(yonder_region_routes,{{1,0},self(),replacement}),
        ?assertEqual([],yonder_emote:actions(w([P]),P,{player,2}))
    after [ets:delete(T)||T<-Tables] end.

audience_is_bounded_and_includes_participants_once_test()->
    Target=spawn(fun()->receive stop->ok end end),Near=spawn(fun()->receive stop->ok end end),Far=spawn(fun()->receive stop->ok end end),
    try
        P=(p(1,<<"Alice">>,10.0,10.0))#{z=>1.0},Q=(p(2,<<"Bob">>,11.0,10.0))#{z=>1.0,session=>Target},
        N=(p(3,<<"Carol">>,13.0,10.0))#{z=>1.0,session=>Near},F=N#{id=>4,session=>Far},
        Nearby=[P,P,Q,N,N,F#{x=>13.001},F#{mine_cell=>7},F#{z=>3.01},F#{leaving=>true}],
        ?assertEqual(lists:sort([self(),Target,Near]),yonder_emote:recipients(#{},P,Q,Nearby))
    after [Pid!stop||Pid<-[Target,Near,Far]] end.

cooldown_is_atomic_shared_across_owners_and_expires_test()->
    ets:new(yonder_emote_cooldowns,[named_table,public,set]),
    try
        ?assert(yonder_emote:claim(1,-10000)),?assertNot(yonder_emote:claim(1,-7001)),
        ?assert(yonder_emote:claim(1,-7000)),?assert(yonder_emote:claim(2,-7000)),
        Parent=self(),[spawn(fun()->Parent!{claimed,yonder_emote:claim(3,1000)} end)||_<-lists:seq(1,20)],
        Results=[receive {claimed,R}->R after 1000->error(missing_claim) end||_<-lists:seq(1,20)],
        ?assertEqual(1,length([ok||true<-Results])),
        yonder_emote:expire(3999),?assertEqual([{3,4000}],ets:tab2list(yonder_emote_cooldowns)),
        yonder_emote:expire(4000),?assertEqual([],ets:tab2list(yonder_emote_cooldowns))
    after ets:delete(yonder_emote_cooldowns) end.

wire_and_durable_replay_rejection_test()->
    Msg={emote,15,1,2,10.0,11.0,1.0,<<"Alice farts on Bob.">>},
    ?assertEqual({ok,[Msg],<<>>},yonder_proto:decode_frames(yonder_proto:encode(Msg))),
    <<_:32/little,164:16/little,15,1:64/little,2:64/little,10.0:32/little-float,11.0:32/little-float,1.0:32/little-float,_/binary>>=yonder_proto:encode(Msg),
    Raw={context_act,1974,{5,0,0,0,2}},Frame=yonder_proto:encode_client(Raw),
    ?assertEqual({ok,[Raw],<<>>},yonder_proto:decode_frames(Frame)),
    <<_:32/little,Payload/binary>>=Frame,Envelope= <<14:16/little,0:128,0:64/little,Payload/binary>>,
    ?assertEqual({error,bad_msg},yonder_proto:decode_frames(<<(byte_size(Envelope)):32/little,Envelope/binary>>)),
    [?assertEqual({error,bad_msg},yonder_proto:decode_frames(yonder_proto:encode(Bad)))||Bad<-[
        {emote,0,1,2,0.0,0.0,0.0,<<"bad">>},{emote,17,1,2,0.0,0.0,0.0,<<"bad">>},
        {emote,1,1,1,0.0,0.0,0.0,<<"bad">>},{emote,1,0,2,0.0,0.0,0.0,<<"bad">>},
        {emote,1,1,2,0.0,0.0,0.0,<<>>},{emote,1,1,2,0.0,0.0,0.0,binary:copy(<<"a">>,161)}]].

connected_open_caves_and_nearby_boats_share_emotes_test()->
    P=p(1,<<"Alice">>,10.0,10.0),Q=p(2,<<"Bob">>,11.0,10.0),Boat=Q#{ship_id=>7,z=>1.0},
    ?assertEqual(16,length(yonder_emote:actions(w([P,Boat]),P,{player,2}))),
    Source=#{id=>10,mining=>#{status=>open,collapse_at=>0,collapse_timing_version=>2,links=>#{0=>11}}},
    Open=#{id=>11,mining=>#{status=>open,collapse_at=>0,collapse_timing_version=>2}},
    Miner=P#{mine_cell=>10,floor_z=>1.0},Other=Q#{mine_cell=>11,floor_z=>1.0},
    W=(w([Miner,Other]))#{items=>#{10=>Source,11=>Open}},
    ?assertEqual(16,length(yonder_emote:actions(W,Miner,{player,2}))),
    {ok,_,Actor,Target}=yonder_emote:prepare(W,Miner,1960,{player,2}),
    ?assertEqual([self()],yonder_emote:recipients(W,Actor,Target,[Target])),
    [begin Closed=W#{items=>#{10=>Source,11=>Open#{mining=>#{status=>Status}}}},
        ?assertEqual([],yonder_emote:actions(Closed,Miner,{player,2})),
        ?assertEqual([],yonder_emote:recipients(Closed,Actor#{session=>undefined},Target,[Target]))
        end||Status<-[solid,rubble]],
    ?assertEqual([],yonder_emote:actions(W#{players=>#{2=>Q}},Miner,{player,2})),
    ?assertEqual([],yonder_emote:actions(w([P,Other]),P,{player,2})).
