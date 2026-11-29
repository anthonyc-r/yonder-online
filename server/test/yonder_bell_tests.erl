-module(yonder_bell_tests).
-include_lib("eunit/include/eunit.hrl").
epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>epoch()}.
id(I)->maps:get(id,I).
p(Is)->(yonder_player:new(<<"ringer">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none,locomotion=>#{z=>1.0}}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{id(I),I}||I<-Is])}.
sig(W,P,T)->{ok,S}=yonder_bell:start(W,P,T),S.
ring(W,P,T,Now)->yonder_bell:plan(W,P,T,sig(W,P,T),Now).
carried(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.

normal_one_second_menu_no_rewards_and_validation_has_no_event_test()->
    B=i(2,metal_bell),P=p([B]),T={inv,id(B)},W=w([]),
    ?assertEqual([{1952,<<"Ring bell">>}],yonder_bell:actions(W,P,T)),
    ?assert(lists:keymember(1952,1,yonder_expansion:actions(W,P,T))),
    [?assertEqual(1000,yonder_context:duration_ms(A,P#{condition=>(maps:get(condition,P))#{stamina=>St}}))
        ||A<-[1951,1952],St<-[0.0,5.0,100.0]],
    [begin ?assertEqual(0.0,yonder_condition:stamina_cost(A)),?assertEqual(0.0,yonder_condition:stamina_drain_rate(A)),
        ?assertEqual(0,yonder_expansion:group(A)),?assertEqual(none,yonder_catalogue:recipe(A)) end||A<-[1951,1952]],
    {ok,Check}=yonder_expansion:plan(W,P,1952,T,epoch(),fun()->error(unexpected_allocation) end,validate),
    ?assertEqual(P,maps:get(player,Check)),?assertEqual([],maps:get(messages,Check)),?assertNot(maps:is_key(bell_event,Check)).

carried_bell_stores_only_cooldown_and_authenticated_postcommit_event_test()->
    B=i(2,metal_bell),P=p([B]),{ok,Plan}=ring(w([]),P,{inv,id(B)},epoch()),Next=carried(Plan,id(B)),
    ?assertEqual(B,maps:remove(bell_rung_at,Next)),?assertEqual(epoch(),maps:get(bell_rung_at,Next)),
    ?assertEqual(maps:remove(inventory,P),maps:remove(inventory,maps:get(player,Plan))),
    ?assertEqual([{inventory,maps:get(player,Plan)},{log,<<"ringer rings a bell.">>},trap_alarm],maps:get(messages,Plan)),
    ?assertEqual(#{actor=>1,text=><<"ringer rings a bell.">>,origin=>#{x=>10.5,y=>10.5,z=>1.0,mine_cell=>0,ship_id=>0}},maps:get(bell_event,Plan)),
    ?assertEqual([],maps:get(ground,Plan)),?assertEqual([],maps:get(events,Plan)),
    #{item:=Stored}=binary_to_term(yonder_transfer_pg:item_payload(Next),[safe]),?assertEqual(epoch(),maps:get(bell_rung_at,Stored)),
    NameP=P#{username=><<"ring\ner">>},{ok,Named}=ring(w([]),NameP,{inv,id(B)},epoch()),
    ?assertEqual(<<"ringer rings a bell.">>,maps:get(text,Named)).

cooldown_is_per_bell_shared_after_transfer_and_old_signature_cannot_replay_test()->
    Now=erlang:system_time(millisecond),B=i(2,metal_bell),P=p([B,i(3,metal_bell)]),W=w([]),T={inv,id(B)},S=sig(W,P,T),
    {ok,Plan}=yonder_bell:plan(W,P,T,S,Now),After=maps:get(player,Plan),Rung=carried(Plan,id(B)),
    ?assertEqual([],yonder_bell:actions(W,After,T)),?assertEqual([],yonder_bell:actions(w([at(Rung)]),p([]),{item,id(B)})),
    ?assertMatch({ok,_},yonder_bell:start(W,After,{inv,id(i(3,metal_bell))})),
    ?assertMatch({error,<<"The bell is still ringing; wait a moment">>},yonder_bell:plan(W,After,T,S,Now+4999)),
    ?assertMatch({error,<<"The bell moved or was rung by someone else">>},yonder_bell:plan(W,After,T,S,Now+5000)),
    Ready=B#{bell_rung_at=>Now-5000},ReadyP=p([Ready]),ReadySig=sig(W,ReadyP,T),
    {ok,Again}=yonder_bell:plan(W,ReadyP,T,ReadySig,Now),?assertEqual(Now,maps:get(bell_rung_at,carried(Again,id(B)))),
    ?assertEqual(<<"The bell is still ringing; wait a moment">>,element(2,yonder_bell:start(W,p([B#{bell_rung_at=>Now+100000}]),T))).

source_signature_pins_pose_type_slot_turn_and_last_ring_test()->
    B=i(3,metal_bell),G=at(B),P=p([]),T={item,id(B)},S=sig(w([G]),P,T),
    [?assertMatch({error,_},yonder_bell:plan(w([Bad]),P,T,S,epoch()))||Bad<-[G#{ox=>0.6},G#{yaw=>1.0},G#{type=>clay_rattle},G#{bell_rung_at=>1}]],
    H=at((i(2,table))#{surface_items=>#{1=>B}}),ST={surface_item,id(H),1,id(B)},SS=sig(w([H]),P,ST),
    [?assertMatch({error,_},yonder_bell:plan(w([Bad]),P,ST,SS,epoch()))||Bad<-[
        H#{yaw=>1.0},H#{surface_items=>#{1=>B#{surface_turn=>1}}},H#{surface_items=>#{1=>B#{id=>id(i(8,metal_bell))}}},
        H#{surface_items=>#{1=>yonder_furniture:turn(B,1)}},
        H#{surface_items=>#{2=>B}},H#{surface_items=>#{1=>B#{bell_rung_at=>1}}}]],
    ?assertMatch({error,_},yonder_bell:plan(w([]),p([B]),ST,SS,epoch())).

access_life_state_and_non_bell_targets_reject_before_aging_test()->
    B=i(2,metal_bell),G=at(B),P=p([]),T={item,id(B)},
    Lock=(i(3,lock))#{lock_id=>9},Key=(i(4,key))#{lock_id=>9},Trap=(i(5,trap_thorn_lash))#{trap=>#{state=>armed,expires=>epoch()+10000}},
    [?assertMatch({error,_},yonder_bell:start(w([Bad]),P,T))||Bad<-[G#{tile_x=>30},G#{mine_cell=>1},G#{ship_id=>9},G#{damage=>100},G#{fitted_lock=>Lock},G#{fitted_trap=>Trap}]],
    ?assertMatch({ok,_},yonder_bell:start(w([G#{fitted_lock=>Lock}]),p([Key]),T)),
    ?assertMatch({error,_},yonder_bell:start(w([G]),P#{pending_death=>true},T)),
    ?assertMatch({error,_},yonder_bell:start(w([]),p([(i(8,chest))#{contents=>[B]}]),{inv,id(B)})),
    %% Invalid aging data makes a regression that needlessly advances these
    %% unrelated items fail, rather than adding work to every context query.
    Other=(i(2,table))#{last_decay_ms=>not_a_timestamp},
    ?assertEqual([],yonder_bell:actions(w([at(Other)]),P,T)),
    ?assertEqual([],yonder_bell:actions(w([]),p([Other]),{inv,id(Other)})),
    Cup=(i(3,wooden_cup))#{last_decay_ms=>not_a_timestamp},H=at((i(7,table))#{surface_items=>#{1=>Cup}}),
    ?assertEqual([],yonder_bell:actions(w([H]),P,{surface_item,id(H),1,id(Cup)})),
    BellHost=H#{surface_items=>#{1=>B},fitted_trap=>Trap},
    ?assertMatch({error,_},yonder_bell:start(w([BellHost]),P,{surface_item,id(H),1,id(B)})).

actual_surface_placement_and_ring_preserve_current_water_fuel_and_flower_ids_test()->
    B=i(3,metal_bell),Table=at(i(2,table)),P=(p([B]))#{selected=>0},
    {ok,Placement}=yonder_expansion:plan(w([Table]),P,1940,{item,id(Table)},epoch(),fun()->error(unexpected_allocation) end,success),
    [{put,Placed}]=maps:get(ground,Placement),[{Slot,_}]=maps:to_list(maps:get(surface_items,Placed)),
    T={surface_item,id(Table),Slot,id(B)},After=maps:get(player,Placement),S=sig(w([Placed]),After,T),
    ?assertEqual(1,length(yonder_expansion:render(B,epoch()))),?assert(lists:keymember(1952,1,yonder_surface:actions(w([Placed]),After,T))),
    Cup=(i(4,wooden_cup))#{contents=>[(i(5,water))#{weight=>0.2}]},
    Lamp=(i(6,clay_lamp))#{lit=>true,fuel_ms=>120000,heat_tick=>epoch(),temperature=>20.0},
    Vase=(i(7,ceramic_vase))#{vase_flowers=>(i(8,bouquet))#{floral=>#{colour=>{0.3,0.6,0.9}}}},
    [CupSlot,LampSlot,VaseSlot|_]=lists:seq(0,7)--[Slot],
    Current=Placed#{surface_items=>(maps:get(surface_items,Placed))#{CupSlot=>Cup,LampSlot=>Lamp,VaseSlot=>Vase}},
    {ok,Plan}=yonder_bell:plan(w([Current]),After,T,S,epoch()+1000),[{put,Next}]=maps:get(ground,Plan),Props=maps:get(surface_items,Next),
    {ok,Settled}=yonder_item:advance(Current,epoch()+1000,[]),SettledProps=maps:get(surface_items,Settled),
    [?assertEqual(maps:get(N,SettledProps),maps:get(N,Props))||N<-[CupSlot,LampSlot,VaseSlot]],
    ?assert(maps:get(fuel_ms,maps:get(LampSlot,Props))<120000),?assertEqual(epoch()+1000,maps:get(bell_rung_at,maps:get(Slot,Props))),
    ?assertEqual(id(B),maps:get(id,maps:get(Slot,Props))),?assertEqual([{id(Table),Current}],maps:get(read_ground,Plan)),
    ?assertEqual(1,length([E||E<-maps:get(messages,Plan),E=:=trap_alarm])).

surface_atomic_projection_fences_parent_and_preserves_child_ownership_test()->
    B=i(3,metal_bell),H=at((i(2,table))#{surface_items=>#{1=>B}}),P=p([]),Actor=maps:get(entity_id,P),
    T={surface_item,id(H),1,id(B)},Old=H#{damage=>1},W=(w([H]))#{stored_items=>#{id(H)=>Old}},
    {ok,Plan}=ring(W,P,T,epoch()),?assertEqual([{id(H),Old}],maps:get(expected_ground,Plan)),
    Rows=tree(Old,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),[Saved]=[R||{put,R}<-Writes,maps:get(id,R)=:=id(B)],
    ?assertEqual(id(H),maps:get(container_id,Saved)),#{item:=Body}=binary_to_term(maps:get(payload,Saved),[safe]),
    ?assertEqual(epoch(),maps:get(bell_rung_at,Body)),
    Changed=Rows#{id(B)=>(maps:get(id(B),Rows))#{payload=>yonder_transfer_pg:item_payload(B#{bell_rung_at=>1})}},
    ?assertMatch({error,_},request(Plan,Changed)),
    G=at(B),{ok,GroundPlan}=ring(w([G]),P,{item,id(B)},epoch()),?assertEqual([{id(B),G}],maps:get(expected_ground,GroundPlan)).

announcement_uses_existing_same_level_eight_metre_recipient_filter_test()->
    B=i(2,metal_bell),P=(p([B]))#{ship_id=>9,mine_cell=>4},
    {ok,Plan}=ring(w([]),P,{inv,id(B)},epoch()),E=maps:get(bell_event,Plan),
    Near=#{id=>2,session=>self(),x=>12.5,y=>10.5,z=>1.0,ship_id=>9,mine_cell=>4},
    ?assertEqual([self()],yonder_dice:recipient_sessions(E,[Near,Near])),
    [?assertEqual([],yonder_dice:recipient_sessions(E,[Bad]))||Bad<-[Near#{id=>1},Near#{x=>12.501},Near#{z=>3.01},Near#{ship_id=>0},Near#{mine_cell=>0}]],
    ?assertEqual(<<2:32/little,162:16/little>>,yonder_proto:encode(trap_alarm)).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
tree(I,Parent,Rows)->Id=id(I),lists:foldl(fun(C,A)->tree(C,Id,A) end,Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"bell">>,crypto:hash(sha256,<<"bell">>),Plan,Rows,#{}).
