-module(yonder_diving_tests).
-include_lib("eunit/include/eunit.hrl").

player()->yonder_player:new(<<"diver">>,{10.0,10.0}).
water()->fun(_,_) -> #{z=>-9.95,gx=>0.0,gy=>0.0,flat=>true,swimming=>true} end.
free(_,Next)->Next.
step(P,F,S,V,T,Sample)->yonder_condition:with_config(fun()->
    yonder_locomotion:step(P#{swim_vertical=>V},0.0,F,S,T,Sample,fun free/2) end).
z(P)->maps:get(z,maps:get(locomotion,P)).
near(A,B)->?assert(abs(A-B)<1.0e-6).
run(P,0,_,_,_,_)->P;
run(P,N,F,S,V,Sample)->run(step(P,F,S,V,0.05,Sample),N-1,F,S,V,Sample).

downward_enters_diving_and_zero_input_holds_depth_test()->
    P=step(player(),0,0,-1,0.05,water()),
    ?assertEqual(diving,yonder_locomotion:mode(P)),near(z(P),-0.05),
    ?assert(yonder_locomotion:active(P)),?assertNot(yonder_locomotion:unstable(P)),
    Still=run(P,40,0,0,0,water()),near(z(P),z(Still)),
    near(maps:get(swim_seconds,P),maps:get(swim_seconds,Still)).

three_axis_speed_is_normalized_test()->
    P=step(player(),1,1,-1,0.1,water()),
    DX=4*(maps:get(x,P)-10),DY=4*(maps:get(y,P)-10),DZ=z(P)-0.05,
    near(math:sqrt(DX*DX+DY*DY+DZ*DZ),0.2),near(DX,-DZ),near(DY,-DZ),near(maps:get(swim_seconds,P),0.1).

seabed_and_surface_bounds_test()->
    Floor=run(player(),150,0,0,-1,water()),near(z(Floor),-9.45),
    Seconds=maps:get(swim_seconds,Floor),Blocked=run(Floor,20,0,0,-1,water()),
    near(Seconds,maps:get(swim_seconds,Blocked)),
    Up=run(Floor,150,0,0,1,water()),near(z(Up),0.05),?assertEqual(walking,yonder_locomotion:mode(Up)).

raised_bank_cannot_be_tunnelled_test()->
    Water=water(),P=run(player(),30,0,0,-1,Water),
    Bank=fun(X,Y)->case Y>10.01 of true->#{z=>2.05,gx=>0.0,gy=>0.0,swimming=>false};false->Water(X,Y) end end,
    A=step(P,1,0,0,0.1,Bank),near(maps:get(y,A),10.0),near(z(A),z(P)),
    near(maps:get(swim_seconds,A),maps:get(swim_seconds,P)).

vertical_input_ignored_on_dry_or_frozen_ground_test()->
    Dry=fun(_,_) -> #{z=>0.05,gx=>0.0,gy=>0.0,flat=>true,swimming=>false} end,
    P=step(player(),0,0,-1,0.1,Dry),near(z(P),0.05),?assertEqual(walking,yonder_locomotion:mode(P)),
    ?assertEqual(0.0,maps:get(swim_seconds,P,0.0)),
    Diver=run(player(),10,0,0,-1,water()),
    Ice=step(Diver,0,0,-1,0.1,Dry),near(z(Ice),0.05),?assertEqual(walking,yonder_locomotion:mode(Ice)).

exhaustion_rises_and_does_not_train_test()->
    P=run(player(),20,0,0,-1,water()),C=maps:get(condition,P),
    A=step(P#{condition=>C#{stamina=>0.0}},0,0,-1,0.1,water()),
    near(z(A)-z(P),0.06),near(maps:get(swim_seconds,A),maps:get(swim_seconds,P)).

swimming_efficiency_endpoints_clamping_and_midpoint_test()->
    near(yonder_locomotion:swimming_efficiency(1),1),near(yonder_locomotion:swimming_efficiency(100),20),
    near(yonder_locomotion:swimming_efficiency(-4),1),near(yonder_locomotion:swimming_efficiency(500),20),
    near(yonder_locomotion:swimming_efficiency(50.5),10.5),
    C=(yonder_condition:new())#{stamina=>90.0},
    [begin
        Ctx=#{swimming=>true,diving=>Diving,moving=>not Diving,swimming_skill=>Skill},
        Next=yonder_condition:advance(C,10.0,50.0,Ctx),
        near(90.0-maps:get(stamina,Next),8.0/yonder_locomotion:swimming_efficiency(Skill))
    end||Skill<-[1.0,50.5,100.0],Diving<-[true,false]].

stationary_divers_still_spend_stamina_and_drown_test()->
    C=(yonder_condition:new())#{stamina=>0.4},Ctx=#{swimming=>true,diving=>true,moving=>false},
    Next=yonder_condition:advance(C,1.0,50.0,Ctx),near(maps:get(stamina,Next),0),
    ?assert(yonder_condition:total_damage(Next)>0),
    Rest=yonder_condition:advance(Next,1.0,50.0,#{swimming=>true,moving=>false}),
    ?assert(maps:get(stamina,Rest)>0),?assert(yonder_condition:total_damage(Rest)=<yonder_condition:total_damage(Next)).

underwater_action_cost_is_additive_test()->
    C=yonder_condition:set_blocked(yonder_condition:new(),true,2.0),
    Next=yonder_condition:advance(C,1.0,50.0,#{swimming=>true,diving=>true,swimming_skill=>100.0}),
    near(maps:get(stamina,Next),97.96).

skill_and_depth_checkpoint_and_death_test()->
    P=(run(player(),40,0,0,-1,water()))#{swim_seconds=>12.5},Body=yonder_checkpoints:payload(P),
    E=#{owner_epoch=>1,revision=>1,payload=>term_to_binary(#{version=>1,life_state=>binary_to_term(Body)})},
    {ok,Restored}=yonder_checkpoints:restore(1,E,none),
    ?assertEqual(maps:get(locomotion,P),maps:get(locomotion,Restored)),near(maps:get(swim_seconds,Restored),12.5),
    Old=maps:remove(swim_seconds,binary_to_term(Body)),
    {ok,Legacy}=yonder_checkpoints:restore(1,E#{payload=>term_to_binary(#{version=>1,life_state=>Old})},none),
    near(maps:get(swim_seconds,Legacy),0),
    {_,After,_}=yonder_death:plan(P,123,{10,10,0.0,0.0},{1.0,1.0},1000,2000),
    ?assertNot(maps:is_key(locomotion,After)),?assertNot(maps:is_key(swim_vertical,After)),
    near(maps:get(swim_seconds,maps:get(life_state,After)),12.5).

vertical_wire_and_motion_slot_test()->
    [begin M={move_intent,4294967295,1.25,1,-1,V},
        ?assertEqual({ok,[M],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(M)))
    end||V<-[-127,0,127]],
    P=step(player(),0,0,-1,0.05,water()),Msg=yonder_locomotion:message(P),
    ?assertEqual({ok,[Msg],<<>>},yonder_proto:decode_frames(yonder_proto:encode(Msg))),
    T=yonder_motion:new(),try
        ok=yonder_motion:submit(T,1,self(),2,0.0,0,0,-127,500),
        ?assertEqual([{1,self(),2,0.0,0,0,-127,500}],ets:lookup(T,1)),
        ok=yonder_motion:submit(T,1,self(),3,0.0,0,0,600),
        ?assertEqual([{1,self(),3,0.0,0,0,0,600}],ets:lookup(T,1))
    after ets:delete(T) end,
    ?assertEqual(32,length(yonder_catalogue:skills())),?assertEqual(swimming,lists:last(yonder_catalogue:skills())).

legacy_movement_packet_is_rejected_test()->
    Old= <<12:32/little,3:16/little,1:32/little,0.0:32/little-float,0:8,0:8>>,
    ?assertEqual({error,bad_msg},yonder_proto:decode_frames(Old)).

head_above_water_recovers_but_submerged_head_spends_test()->
    Base=(player())#{condition=>(yonder_condition:new())#{stamina=>50.0}},
    Barely=step(Base,0,0,-1,0.05,water()),?assertNot(yonder_locomotion:submerged(Barely)),
    Deep=run(Barely,5,0,0,-1,water()),?assert(yonder_locomotion:submerged(Deep)),
    C=maps:get(condition,Base),
    Rest=yonder_condition:advance(C,1.0,50.0,#{swimming=>true,diving=>yonder_locomotion:submerged(Barely)}),
    Held=yonder_condition:advance(C,1.0,50.0,#{swimming=>true,diving=>yonder_locomotion:submerged(Deep)}),
    ?assert(maps:get(stamina,Rest)>50),?assert(maps:get(stamina,Held)<50).
