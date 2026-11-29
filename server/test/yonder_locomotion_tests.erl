-module(yonder_locomotion_tests).
-include_lib("eunit/include/eunit.hrl").

plane(Gx,Gy)->fun(X,Y)->#{z=>20.05+4*Gx*X+4*Gy*Y,gx=>Gx,gy=>Gy,swimming=>false} end.
free(_,Next)->Next.
player()->yonder_player:new(<<"climber">>,{10.0,10.0}).
step(P,F,S,Dt,Surface)->yonder_condition:with_config(fun()->yonder_locomotion:step(P,0.0,F,S,Dt,Surface,fun free/2) end).
run(P,0,_,_,_)->P;
run(P,N,F,S,Surface)->run(step(P,F,S,0.05,Surface),N-1,F,S,Surface).
near(A,B)->?assert(abs(A-B)<0.00001).

painted_material_without_ecology_test()->
    %% A physical material works on legacy maps without creating ecology state.
    %% Exercise the packed page seam and verify that a real ecology byte wins.
    C0=yonder_terrain:new(64,32),
    C1=yonder_terrain:install(C0,0,0,#{snapshot=>binary:copy(<<100:32/little-signed,11,0:32>>,32*33),overlays=>[]}),
    C=yonder_terrain:install(C1,1,0,#{snapshot=>binary:copy(<<100:32/little-signed,16,0:32>>,33*33),overlays=>[]}),
    ets:new(yonder_ecology_cache,[named_table,public,set]),
    try
        ?assertEqual(11,maps:get(surface,yonder_locomotion:sample(C,31.5,10.5,64,32))),
        ?assertEqual(16,maps:get(surface,yonder_locomotion:sample(C,32.5,10.5,64,32))),
        P=(player())#{x=>31.5,y=>10.5},
        Sample=fun(X,Y)->yonder_locomotion:sample(C,X,Y,64,32) end,
        Moved=step(P,1,0,0.05,Sample),near(maps:get(y,Moved)-10.5,0.025*0.65),
        ?assertEqual([],ets:tab2list(yonder_ecology_cache)),
        ets:insert(yonder_ecology_cache,{{0,0},{1,binary:copy(<<0>>,1024)}}),
        ?assertEqual(0,maps:get(surface,Sample(31.5,10.5))),
        ets:insert(yonder_ecology_cache,{{0,0},{2,binary:copy(<<71>>,1024)}}),
        ?assertEqual(71,maps:get(surface,Sample(31.5,10.5)))
    after ets:delete(yonder_ecology_cache) end.

flat_diagonal_and_exhaustion_test()->
    P=player(),Flat=plane(0,0),A=step(P,1,0,0.05,Flat),B=step(P,1,1,0.05,Flat),
    near(maps:get(y,A)-10,0.025),near(math:sqrt(math:pow(maps:get(x,B)-10,2)+math:pow(maps:get(y,B)-10,2)),0.025),
    C=maps:get(condition,P),E=step(P#{condition=>C#{stamina=>0}},1,0,0.05,Flat),near(maps:get(y,E)-10,0.0125).

debug_speed_matches_authoritative_travel_and_wire_test()->
    P=player(),C=maps:get(condition,P),
    Flat=fun(_,_) -> #{z=>20.05,gx=>0,gy=>0,flat=>true,surface=>16,swimming=>false} end,
    Swim=fun(_,_) -> #{z=>-2.0,gx=>0,gy=>0,flat=>true,swimming=>true} end,
    lists:foreach(fun({Base,Surface})->
        Normal=step(Base,1,0,0.05,Surface),Fast=step(Base#{debug_speed=>5.0},1,0,0.05,Surface),
        near(maps:get(y,Fast)-10,5*(maps:get(y,Normal)-10)),
        ?assertEqual(maps:get(condition,Normal),maps:get(condition,Fast))
    end,[{P,plane(0,0)},{P,Flat},{P,plane(0,2)},{P,Swim},{P#{condition=>C#{stamina=>0}},Flat}]),
    Tuned=#{condition_max_move_speed=>2.0,condition_exhausted_move_speed=>0.75,locomotion_climb_speed=>0.8},
    lists:foreach(fun(Scale)->yonder_condition:with_config(Tuned,fun()->
        Fast=P#{debug_speed=>Scale},
        Message={locomotion,walking,4*Scale,10.0,45.0,40.0,0.8*Scale,1.5*Scale},
        ?assertEqual(Message,yonder_locomotion:message(Fast)),
        {ok,[Decoded],<<>>}=yonder_proto:decode_frames(yonder_proto:encode(Message)),
        near(element(3,Message),element(3,Decoded)),near(element(7,Message),element(7,Decoded)),
        Moved=yonder_locomotion:step(Fast,0.0,1,0,0.05,plane(0,0),fun free/2),
        near(maps:get(y,Moved)-10,Scale*0.05)
    end) end,[0.1,1.0,5.0,20.0]).

debug_speed_is_transient_and_does_not_scale_falls_test()->
    P=player(),Fast=P#{debug_speed=>5.0},
    ?assertEqual(yonder_checkpoints:payload(P),yonder_checkpoints:payload(Fast)),
    ?assertEqual(yonder_transfer_pg:player_snapshot_payload(P),yonder_transfer_pg:player_snapshot_payload(Fast)),
    {ok,Committed}=yonder_economy:apply_player(Fast,yonder_economy:plan(P,P,[])),
    ?assertEqual(5.0,maps:get(debug_speed,Committed)),
    {_,Respawned,_}=yonder_death:plan(Fast,123,{10,10,0.0,0.0},{1.0,1.0},1000,2000),
    ?assertEqual(5.0,maps:get(debug_speed,Respawned)),
    Air=airborne(9,false),Sample=maps:get(test_surface,Air),
    Normal=step(Air,0,0,0.05,Sample),Boosted=step(Air#{debug_speed=>5.0},0,0,0.05,Sample),
    ?assertEqual(maps:get(locomotion,Normal),maps:get(locomotion,Boosted)),
    ?assertEqual(maps:get(burden,P,none),maps:get(burden,Fast,none)).
uphill_downhill_contour_test()->
    P=player(),S=plane(0,math:tan(30*math:pi()/180)),
    Up=step(P,1,0,0.05,S),Down=step(P,-1,0,0.05,S),Across=step(P,0,1,0.05,S),
    near(maps:get(y,Up)-10,0.025*(1-0.75*20/35)),near(10-maps:get(y,Down),0.025),near(maps:get(x,Across)-10,0.025).
climbing_surface_speed_and_progress_test()->
    P=run(player(),200,1,0,plane(0,2)),
    ?assertEqual(climbing,yonder_locomotion:mode(P)),
    near((maps:get(y,P)-10)*4*math:sqrt(5),5),near(maps:get(climb_seconds,P),10),
    near(maps:get(stamina,maps:get(condition,P)),90).
stationary_climbing_and_no_blocked_progress_test()->
    S=plane(0,2),Base=player(),C=maps:get(condition,Base),
    P=run(Base#{condition=>C#{stamina=>0.02}},200,0,0,S),
    near(maps:get(stamina,maps:get(condition,P)),0.02),
    ?assertEqual(climbing,yonder_locomotion:mode(P)),near(maps:get(x,P),10),near(maps:get(y,P),10),
    near(maps:get(climb_seconds,P),0),
    Block=fun(Old,_)->Old end,
    B=yonder_locomotion:step(P,0,1,0,0.05,S,Block),near(maps:get(climb_seconds,B),0),
    near(maps:get(stamina,maps:get(condition,B)),0.02),?assertEqual(climbing,yonder_locomotion:mode(B)).
climbing_pause_preserves_stamina_and_progress_until_movement_resumes_test()->
    S=plane(0,2),Moving=run(player(),20,1,0,S),Paused=run(Moving,200,0,0,S),
    near(maps:get(stamina,maps:get(condition,Paused)),99),
    near(maps:get(climb_seconds,Paused),1),near(maps:get(y,Paused),maps:get(y,Moving)),
    Resumed=run(Paused,20,-1,0,S),near(maps:get(stamina,maps:get(condition,Resumed)),98),
    near(maps:get(climb_seconds,Resumed),2).
zero_depletion_scale_climbing_test()->
    yonder_condition:with_config(#{condition_vitals_depletion_scale=>0.0},fun()->
        P=yonder_locomotion:step(player(),0,1,0,0.05,plane(0,2),fun free/2),
        near(maps:get(stamina,maps:get(condition,P)),100),?assert(maps:get(y,P)>10)
    end).
skill_efficiency_test()->near(yonder_locomotion:drain(1),1),near(yonder_locomotion:drain(100),0.5).
threshold_hysteresis_test()->
    P=step(player(),0,0,0,plane(0,1.1)),?assertEqual(climbing,yonder_locomotion:mode(P)),
    %% Keep surface elevation identical while changing the local gradient.
    Z=maps:get(z,maps:get(locomotion,P)),
    S=fun(Deg)->fun(_,_) -> #{z=>Z,gx=>0,gy=>math:tan(Deg*math:pi()/180),swimming=>false} end end,
    A=step(P,0,0,0,S(42)),?assertEqual(climbing,yonder_locomotion:mode(A)),
    B=step(A,0,0,0,S(39)),?assertEqual(walking,yonder_locomotion:mode(B)).
exhaustion_starts_autonomous_slide_test()->
    P=player(),C=maps:get(condition,P),A=step(P#{condition=>C#{stamina=>0.02}},1,0,0.05,plane(0,2)),
    ?assertEqual(falling,yonder_locomotion:mode(A)),?assert(lists:member(grip_lost,maps:get(locomotion_events,A))),
    B=run(A,30,0,0,plane(0,2)),?assert(maps:get(y,B)<maps:get(y,A)),?assertEqual(falling,yonder_locomotion:mode(B)),
    ?assertEqual(0.0,maps:get(stamina,maps:get(condition,B))).
no_regen_or_drowning_in_air_test()->
    C=(yonder_condition:new())#{stamina=>0},
    A=yonder_condition:advance(C,1,50,#{locomotion_active=>true}),near(maps:get(stamina,A),0),near(yonder_condition:total_damage(A),0).
airborne(Drop,Water)->
    P=player(),Z=20.05+Drop,
    P#{locomotion=>#{mode=>falling,z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0},
       test_surface=>fun(_,_) -> #{z=>20.05,gx=>0,gy=>0,swimming=>Water} end}.
fall_height_damage_once_test()->
    lists:foreach(fun({Drop,Damage})->
        P=airborne(Drop,false),A=run(P,80,0,0,maps:get(test_surface,P)),
        ?assertEqual(walking,yonder_locomotion:mode(A)),near(yonder_condition:total_damage(maps:get(condition,A)),Damage),
        B=run(A,20,0,0,maps:get(test_surface,P)),near(yonder_condition:total_damage(maps:get(condition,B)),Damage)
    end,[{2,0},{3,0},{9,50},{15,100},{25,100}]).
water_landing_test()->
    P=airborne(5,true),S=fun(_,_) -> #{z=>-1.05,gx=>0,gy=>0,swimming=>true} end,
    A=run(P,80,0,0,S),?assertEqual(walking,yonder_locomotion:mode(A)),
    near(yonder_condition:total_damage(maps:get(condition,A)),0),near(maps:get(z,maps:get(locomotion,A)),0.05).
injured_fall_kills_test()->
    P=airborne(9,false),{_,C}=yonder_condition:apply_damage(maps:get(condition,P),head,60,#{}),
    A=run(P#{condition=>C},80,0,0,maps:get(test_surface,P)),?assert(yonder_condition:is_dead(maps:get(condition,A))).
terrain_removed_starts_fall_test()->
    P=step(player(),0,0,0.05,plane(0,0)),S=fun(_,_) -> #{z=>10.05,gx=>0,gy=>0,swimming=>false} end,
    A=step(P,0,0,0.05,S),?assertEqual(falling,yonder_locomotion:mode(A)),?assert(maps:get(z,maps:get(locomotion,A))>10.05).
steep_contact_does_not_finish_fall_test()->
    S=plane(0,2),P=step(player(),0,0,0.05,S),L=maps:get(locomotion,P),
    A=run(P#{locomotion=>L#{mode=>falling}},20,0,0,S),?assertEqual(falling,yonder_locomotion:mode(A)).
checkpoint_and_old_save_test()->
    P=step(player(),1,0,0.05,plane(0,2)),Body=yonder_checkpoints:payload(P),
    E=#{owner_epoch=>1,revision=>1,payload=>term_to_binary(#{version=>1,life_state=>binary_to_term(Body)})},
    {ok,Restored}=yonder_checkpoints:restore(1,E,none),?assertEqual(maps:get(locomotion,P),maps:get(locomotion,Restored)),
    near(maps:get(climb_seconds,P),maps:get(climb_seconds,Restored)),
    Old=maps:without([locomotion,climb_seconds],binary_to_term(Body)),
    {ok,Legacy}=yonder_checkpoints:restore(1,E#{payload=>term_to_binary(#{version=>1,life_state=>Old})},none),
    ?assertEqual(walking,yonder_locomotion:mode(Legacy)).
protocol_roundtrip_test()->
    M=yonder_locomotion:message(player()),?assertEqual({ok,[M],<<>>},yonder_proto:decode_frames(yonder_proto:encode(M))).
bilinear_gradient_test()->
    C=#{{0,0}=>{0,grass,0},{1,0}=>{40,grass,0},{0,1}=>{80,grass,0},{1,1}=>{160,grass,0}},
    S=yonder_locomotion:sample(C,0.5,0.5,1,1),near(maps:get(gx,S),1.5),near(maps:get(gy,S),2.5),near(maps:get(z,S),7.05),
    ?assertThrow({terrain_missing,{0,0}},yonder_locomotion:sample(yonder_terrain:new(32,32),0.5,0.5,32,32)).

walking_timer_jitter_is_one_step_test()->
    put(collision_calls,0),
    Collide=fun(_,Next)->put(collision_calls,get(collision_calls)+1),Next end,
    yonder_locomotion:step(player(),0,1,0,0.0507,plane(0,0),Collide),
    ?assertEqual(1,erase(collision_calls)).
fall_work_is_bounded_test()->
    put(sample_calls,0),
    S=fun(_,_) -> put(sample_calls,get(sample_calls)+1),#{z=>0.05,gx=>0,gy=>0,swimming=>false} end,
    P=airborne(500,false),L=maps:get(locomotion,P),
    A=yonder_locomotion:step(P#{locomotion=>L#{vx=>10000.0,vz=>-10000.0}},0,0,0,0.1,S,fun free/2),
    ?assert(erase(sample_calls)=<50),
    AL=maps:get(locomotion,A),?assert(math:pow(maps:get(vx,AL),2)+math:pow(maps:get(vz,AL),2)=<3600.01).
pending_skill_commit_preserves_motion_test()->
    Before=player(),Skills=maps:get(skills,Before),
    After=Before#{skills=>Skills#{climbing=>2.0}},
    Current=step(Before,1,0,0.05,plane(0,2)),
    {ok,Applied}=yonder_economy:apply_player(Current,yonder_economy:plan(Before,After,[])),
    ?assertEqual(maps:get(locomotion,Current),maps:get(locomotion,Applied)),
    ?assertEqual(maps:get(condition,Current),maps:get(condition,Applied)),
    near(maps:get(climbing,maps:get(skills,Applied)),2).
death_clears_motion_and_retains_earned_progress_test()->
    P=(step(player(),1,0,0.05,plane(0,2)))#{climb_seconds=>12.0},
    {_,After,_}=yonder_death:plan(P,123,{10,10,0.0,0.0},{1.0,1.0},1000,2000),
    ?assertNot(maps:is_key(locomotion,After)),
    near(maps:get(climb_seconds,After),12),near(maps:get(climb_seconds,maps:get(life_state,After)),12).
