-module(yonder_drinking_tests).
-include_lib("eunit/include/eunit.hrl").
now_ms()->erlang:system_time(millisecond).
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>4102444800000}.
p()->(yonder_player:new(<<"drinker">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),
    condition=>(yonder_condition:new())#{thirst=>80.0}}.
at(C)->C#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Cs)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,C),C}||C<-Cs])}.
water(N,Kg)->(i(N,water))#{weight=>Kg}.
cup()->(i(2,wooden_cup))#{contents=>[water(3,0.25)]}.
carried(C)->(p())#{inventory=>[C],selected=>0,open_container=>maps:get(id,C)}.
start(W,P,T)->yonder_drinking:start(W,P,T,now_ms()).
step(W,P,C,Dt)->yonder_drinking:step(W,P,C,Dt,now_ms()).
child(Plan,Id)->case yonder_player:item_by_id(maps:get(player,Plan),Id) of
    {ok,C}->C;none->[C]=[C||{put,C}<-maps:get(ground,Plan),maps:get(id,C)=:=Id],C end.
close(A,B)->?assert(abs(A-B)<1.0e-7).

all_finite_vessels_offer_inventory_ground_and_water_row_drinking_test()->
    Types=[pottery_amphora,watering_can,barrel,fountain_pen,ink_bottle,wooden_bowl,
        wooden_cup,clay_jar,clay_pitcher,stone_basin,waterskin,wooden_bucket],
    [begin C=(i(2,T))#{contents=>[water(3,min(0.1,yonder_water:capacity(T)))]},P=carried(C),G=at(C),
        [begin ?assert(lists:keymember(1946,1,yonder_context:actions(W,A,Target))),
            ?assertMatch({ok,water,_,_},start(W,A,Target)) end || {W,A,Target}<-
            [{w([]),P,{inv,maps:get(id,C)}},{w([G]),p(),{item,maps:get(id,C)}},
             {w([]),P,{contained,maps:get(id,water(3,0.1))}},
             {w([G]),(p())#{open_container=>maps:get(id,C)},{contained,maps:get(id,water(3,0.1))}}]]
    end||T<-Types].

carried_partial_portion_conserves_mass_and_condition_test()->
    C=cup(),P=carried(C),{ok,water,Cons,_}=start(w([]),P,{inv,maps:get(id,C)}),
    {ok,Plan,Next}=step(w([]),P,Cons,1.0),N=child(Plan,maps:get(id,C)),
    Used=yonder_water:volume(C)-yonder_water:volume(N),?assert(Used>0),?assert(yonder_water:volume(N)>0),
    close(Used,maps:get(mass_left,Cons)-maps:get(mass_left,Next)),
    close(Used*maps:get(hydration_per_kg,Cons),80-maps:get(thirst,maps:get(condition,maps:get(player,Plan)))),
    ?assertEqual(maps:get(id,C),maps:get(id,N)),?assertEqual([],maps:get(ground,Plan)).

exact_contained_row_and_selected_water_cleanup_test()->
    First=water(3,0.1),Chosen=water(4,0.000001),Other=water(5,0.000003),C=(cup())#{contents=>[First,Chosen,Other]},
    Cid=maps:get(id,C),Wid=maps:get(id,Chosen),P=(carried(C))#{selected_water=>{Cid,Wid}},
    {ok,water,Cons,_}=start(w([]),P,{contained,Wid}),{ok,Plan,Next}=step(w([]),P,Cons,10.0),
    ?assertEqual(0.0,maps:get(mass_left,Next)),N=child(Plan,Cid),
    ?assertEqual([First,Other],yonder_item:contents(N)),?assertEqual(none,maps:get(selected_water,maps:get(player,Plan))),
    P2=P#{selected_water=>{Cid,maps:get(id,Other)}},{ok,Plan2,_}=step(w([]),P2,Cons,10.0),
    ?assertEqual(maps:get(selected_water,P2),maps:get(selected_water,maps:get(player,Plan2))).

last_sip_preserves_empty_container_and_ground_identity_test()->
    C=at(cup()),Cid=maps:get(id,C),W=w([C]),P=(p())#{selected_water=>{Cid,maps:get(id,water(3,1.0))}},
    {ok,water,Cons,_}=start(W,P,{item,Cid}),{ok,Plan,Next}=step(W,P,Cons,1000.0),
    ?assertEqual(0.0,maps:get(mass_left,Next)),N=child(Plan,Cid),?assertEqual([],yonder_item:contents(N)),
    ?assertEqual(Cid,maps:get(id,N)),?assertEqual([{Cid,C}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Cid,C}],maps:get(read_ground,Plan)),?assertEqual(none,maps:get(selected_water,maps:get(player,Plan))),
    ?assertMatch({error,_},start(w([N]),p(),{item,Cid})).

moved_taken_replaced_and_shared_source_rejected_test()->
    C=at(cup()),Cid=maps:get(id,C),W=w([C]),{ok,water,Cons,_}=start(W,p(),{item,Cid}),
    ?assertMatch({error,_},step(w([]),carried(yonder_item:strip_world(C)),Cons,1.0)),
    ?assertMatch({error,_},step(w([C#{ox=>0.6}]),p(),Cons,1.0)),
    ?assertMatch({error,_},step(w([C#{type=>wooden_bowl}]),p(),Cons,1.0)),
    ?assertMatch({error,_},step(w([C#{contents=>[water(9,0.25)]}]),p(),Cons,1.0)),
    ?assertMatch({error,_},step(w([C#{contents=>[water(3,0.249999)]}]),p(),Cons,1.0)),
    {ok,First,Next}=step(W,p(),Cons,1.0),N=child(First,Cid),
    ?assertMatch({error,_},step(w([N]),p(),Cons,1.0)),
    ?assertMatch({ok,_,_},step(w([N]),maps:get(player,First),Next,1.0)),
    P=carried(yonder_item:strip_world(C)),{ok,water,CarriedCons,_}=start(w([]),P,{inv,Cid}),
    ?assertMatch({error,_},step(W,p(),CarriedCons,1.0)).

permission_floor_reach_and_trap_checked_every_portion_test()->
    C=at(cup()),Cid=maps:get(id,C),W=w([C]),{ok,water,Cons,_}=start(W,p(),{item,Cid}),
    ?assertMatch({error,_},step(W,(p())#{x=>20.0},Cons,1.0)),
    ?assertMatch({error,_},step(w([C#{mine_cell=>2}]),p(),Cons,1.0)),
    Lock=(i(8,lock))#{lock_id=>8},Key=(i(9,key))#{lock_id=>8},Locked=C#{fitted_lock=>Lock},
    ?assertMatch({error,_},step(w([Locked]),p(),Cons,1.0)),
    ?assertMatch({ok,_,_},step(w([Locked]),(p())#{inventory=>[Key]},Cons,1.0)),
    Trap=(i(7,trap_thorn_lash))#{trap=>#{state=>armed,expires=>now_ms()+60000}},Trapped=C#{fitted_trap=>Trap},
    ?assertMatch({error,<<"Open the container first">>},start(w([Trapped]),p(),{item,Cid})),
    ?assertMatch({error,<<"Open the container first">>},step(w([Trapped]),p(),Cons,1.0)).

empty_mixed_ink_damaged_and_full_player_rejected_test()->
    C=cup(),Cid=maps:get(id,C),
    [begin P=carried(N),?assertEqual([],yonder_drinking:actions(w([]),P,{inv,Cid})),
        ?assertMatch({error,_},start(w([]),P,{inv,Cid})) end||N<-
        [C#{contents=>[]},C#{ink_ul=>100},C#{damage=>100},C#{type=>stick}]],
    P=(carried(C))#{condition=>(yonder_condition:new())#{thirst=>0.0}},
    ?assertMatch({error,<<"You're not thirsty">>},start(w([]),P,{inv,Cid})).

projected_deck_vessel_is_not_a_ground_root_test()->
    Ship=(at(i(8,rowboat)))#{vessel=>#{launched=>true}},C=(at(cup()))#{ship_id=>maps:get(id,Ship)},
    W=w([Ship,C]),P=p(),
    ?assertEqual([],yonder_drinking:actions(W,P,{item,maps:get(id,C)})),
    ?assertMatch({error,_},start(W,P,{item,maps:get(id,C)})).

current_quality_and_age_never_refresh_test()->
    Now=now_ms(),Water=(water(3,0.25))#{quality=>30.0,damage=>20,decay_state=>{20,20.5},last_decay_ms=>Now-1000},
    C=(cup())#{contents=>[Water]},P=carried(C),{ok,water,Cons,_}=start(w([]),P,{inv,maps:get(id,C)}),
    {ok,Plan,_}=step(w([]),P,Cons,1.0),[Remaining]=yonder_item:contents(child(Plan,maps:get(id,C))),
    ?assertEqual(30.0,maps:get(quality,Remaining)),?assert(yonder_item:damage(Remaining)>=20),
    {_,Age}=maps:get(decay_state,Remaining),?assert(Age>=20.5).

stored_parent_precondition_and_atomic_projection_test()->
    C=at(cup()),Cid=maps:get(id,C),P=p(),Actor=maps:get(entity_id,P),
    W=(w([C]))#{stored_items=>#{Cid=>C}},
    {ok,water,Cons,_}=start(W,P,{item,Cid}),{ok,Plan,_}=step(W,P,Cons,1000.0),
    Rows=rows(C,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    ?assert(lists:member({delete,maps:get(id,water(3,1.0))},Writes)),
    ?assert(lists:any(fun({put,R})->maps:get(id,R)=:=Cid;(_)->false end,Writes)),
    Changed=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R#{revision=>2}};({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes),
    ?assertMatch({error,_},request(Plan,Changed)).
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
rows(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"drink">>,crypto:hash(sha256,<<"drink">>),Plan,Rows,#{}).
