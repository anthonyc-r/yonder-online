-module(yonder_draw_water_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>4102444800000}.
water(N,Ul,Q)->(i(N,water))#{weight=>Ul/1000000,quality=>Q}.
p(Is)->(yonder_player:new(<<"drawer">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
source()->at((i(2,clay_pitcher))#{contents=>[water(3,100000,20.0),water(4,400000,80.0)]}).
receiver()->(i(5,ceramic_mug))#{contents=>[water(6,100000,40.0)]}.
id(I)->maps:get(id,I).
alloc()->yonder_identity:entity(item,99).
draw(W,P,T)->{ok,S}=yonder_serving:draw_start(W,P,T),yonder_serving:draw_plan(W,P,T,S,now_ms(),fun alloc/0).
carried(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.
ground(Plan,Id)->[I]=[I||{put,I}<-maps:get(ground,Plan),id(I)=:=Id],I.
close(A,B)->?assert(abs(A-B)<0.000001).

finite_fifo_draw_has_normal_menu_timing_and_no_rewards_test()->
    From=source(),To=receiver(),P=p([To]),T={item,id(From)},
    ?assert(lists:keymember(1948,1,yonder_expansion:actions(w([From]),P,T))),
    ?assertEqual(<<"Draw water">>,yonder_expansion:label(1948)),?assertEqual(0,yonder_expansion:group(1948)),
    ?assertEqual(1000,yonder_context:duration_ms(1948,P#{condition=>(maps:get(condition,P))#{stamina=>1.0}})),
    ?assertEqual(0.0,yonder_condition:stamina_cost(1948)),?assertNot(yonder_condition:is_strenuous(1948)),
    {ok,Plan}=draw(w([From]),P,T),Out=carried(Plan,id(To)),Left=ground(Plan,id(From)),
    ?assertEqual(350000,yonder_fluids:volume(Out)),?assertEqual(250000,yonder_fluids:volume(Left)),
    close(18000/350,yonder_fluids:quality(Out)),?assertEqual(80.0,yonder_fluids:quality(Left)),
    [Kept]=yonder_item:contents(Left),?assertEqual(id(water(4,1,1)),id(Kept)),
    [Merged]=yonder_item:contents(Out),?assertEqual(id(hd(yonder_item:contents(To))),id(Merged)),
    After=maps:get(player,Plan),?assertEqual(maps:get(condition,P),maps:get(condition,After)),
    ?assertEqual(maps:get(skills,P),maps:get(skills,After)),?assertEqual(maps:get(selected,P),maps:get(selected,After)),
    ?assertMatch({error,<<"The activated vessel is full">>},yonder_serving:draw_start(w([Left]),After,T)).

water_capabilities_follow_existing_vessels_including_empty_ink_tools_test()->
    From=source(),T={item,id(From)},
    Types=[wooden_bowl,wooden_cup,clay_jar,clay_pitcher,stone_basin,waterskin,wooden_bucket,
        pottery_amphora,watering_can,barrel,ceramic_mug,metal_tankard,fountain_pen,ink_bottle],
    lists:foreach(fun(Type)->To=i(5,Type),{ok,Plan}=draw(w([From]),p([To]),T),
        Out=carried(Plan,id(To)),?assertEqual(min(500000,yonder_fluids:capacity(To)),yonder_fluids:volume(Out)),
        ?assertEqual(500000,yonder_fluids:volume(Out)+yonder_fluids:volume(ground(Plan,id(From))))
    end,Types),
    [begin To=i(5,Type),?assertMatch({error,_},yonder_serving:draw_start(w([From]),p([To]),T)) end||Type<-[water,rock,ceramic_vase]],
    [begin To=(i(5,Type))#{ink_ul=>1},?assertMatch({error,<<"Different fluids cannot be mixed">>},yonder_serving:draw_start(w([From]),p([To]),T)) end||Type<-[fountain_pen,ink_bottle]],
    %% As with Fill and Pour, increased water mass uses ordinary encumbrance;
    %% there is no separate action-specific carrying allowance or hard gate.
    Heavy=p([i(5,wooden_bucket),(i(8,rock))#{weight=>60.0}]),
    ?assertMatch({ok,_},draw(w([From]),Heavy,T)).

single_microlitre_and_exhaustion_preserve_empty_vessel_and_other_rows_test()->
    From=at((i(2,barrel))#{contents=>[water(3,1,20.0),water(4,3,80.0)]}),
    To=(i(5,wooden_cup))#{contents=>[water(6,249999,40.0)]},
    {ok,Plan}=draw(w([From]),p([To]),{item,id(From)}),
    ?assertEqual([water(4,3,80.0)],yonder_item:contents(ground(Plan,id(From)))),
    ?assertEqual(250000,yonder_fluids:volume(carried(Plan,id(To)))),
    Empty=i(7,wooden_cup),Remaining=ground(Plan,id(From)),
    {ok,Last}=draw(w([Remaining]),p([Empty]),{item,id(From)}),
    ?assertEqual([],yonder_item:contents(ground(Last,id(From)))),
    ?assertEqual(id(From),id(ground(Last,id(From)))),?assertEqual(3,yonder_fluids:volume(carried(Last,id(Empty)))),
    [NewWater]=yonder_item:contents(carried(Last,id(Empty))),?assertEqual(alloc(),id(NewWater)).

legacy_watering_can_uses_keep_remaining_volume_and_hundred_quality_test()->
    From=at((i(2,watering_can))#{water_uses=>2,contents=>[water(3,50000,20.0)]}),
    To=(i(5,wooden_cup))#{contents=>[water(6,150000,40.0)]},
    {ok,Plan}=draw(w([From]),p([To]),{item,id(From)}),Left=ground(Plan,id(From)),
    ?assertNot(maps:is_key(water_uses,Left)),?assertEqual(150000,yonder_fluids:volume(Left)),
    [LegacyWater]=yonder_item:contents(Left),?assertEqual(alloc(),id(LegacyWater)),?assertEqual(100.0,yonder_fluids:quality(LegacyWater)),
    ?assertEqual(48.0,yonder_fluids:quality(carried(Plan,id(To)))),
    %% Receiver legacy uses are included in its existing volume and blend.
    Can=(i(5,watering_can))#{water_uses=>2},Source=source(),
    {ok,Filled}=draw(w([Source]),p([Can]),{item,id(Source)}),NewCan=carried(Filled,id(Can)),
    ?assertNot(maps:is_key(water_uses,NewCan)),?assertEqual(700000,yonder_fluids:volume(NewCan)),
    close(540/7,yonder_fluids:quality(NewCan)),?assertEqual(0,yonder_fluids:volume(ground(Filled,id(Source)))).

whole_carried_receiver_and_placed_source_are_required_test()->
    From=source(),To=receiver(),T={item,id(From)},
    [?assertMatch({error,_},yonder_serving:draw_start(w([From]),Bad,T))||Bad<-[
        (p([To]))#{selected=>none},(p([To]))#{selected_water=>{id(To),id(hd(yonder_item:contents(To)))}} ,
        p([(i(8,carved_chest))#{contents=>[To]}]),p([To#{contents=>[i(9,rock)]}]),p([To#{damage=>100}])]],
    P=p([To,yonder_item:strip_world(From)]),
    ?assertMatch({error,_},yonder_serving:draw_start(w([]),P,{inv,id(From)})),
    ?assertMatch({error,_},yonder_serving:draw_start(w([]),P,T)),
    ?assertMatch({error,_},yonder_serving:draw_start(w([From]),P,{contained,id(hd(yonder_item:contents(From)))})).

completion_pins_source_pose_type_and_active_receiver_identity_test()->
    From=source(),To=receiver(),P=p([To,i(7,wooden_cup)]),T={item,id(From)},
    {ok,S}=yonder_serving:draw_start(w([From]),P,T),
    [?assertMatch({error,_},yonder_serving:draw_plan(w([Bad]),P,T,S,now_ms(),fun alloc/0))||Bad<-[
        From#{ox=>0.6},From#{yaw=>1.0},From#{type=>barrel},From#{contents=>[]},From#{damage=>100}]],
    [?assertMatch({error,_},yonder_serving:draw_plan(w([From]),Bad,T,S,now_ms(),fun alloc/0))||Bad<-[
        P#{selected=>1},P#{selected=>none},P#{inventory=>[To#{type=>wooden_cup}]},P#{inventory=>[]}]],
    %% Legitimate updates to volumes do not stale the identities. Use the
    %% latest receiver room and current FIFO rows, not the admission snapshot.
    Current=From#{contents=>[water(4,100000,90.0)]},Changed=To#{contents=>[water(6,300000,30.0)]},
    {ok,Plan}=yonder_serving:draw_plan(w([Current]),p([Changed]),T,S,now_ms(),fun alloc/0),
    ?assertEqual(50000,yonder_fluids:volume(ground(Plan,id(From)))),
    ?assertEqual(350000,yonder_fluids:volume(carried(Plan,id(To)))),close(270/7,yonder_fluids:quality(carried(Plan,id(To)))).

access_floor_reach_traps_and_ship_exclusion_revalidate_test()->
    Now=now_ms(),From=source(),To=receiver(),T={item,id(From)},
    Lock=(i(7,lock))#{lock_id=>77},Key=(i(8,key))#{lock_id=>77},
    Trap=(i(9,trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+60000}},
    {ok,S}=yonder_serving:draw_start(w([From]),p([To]),T),
    [?assertMatch({error,_},yonder_serving:draw_plan(w([Bad]),p([To]),T,S,Now,fun alloc/0))||Bad<-[
        From#{fitted_lock=>Lock},From#{fitted_trap=>Trap},From#{mine_cell=>2},From#{tile_x=>30},From#{ship_id=>99},
        From#{ink_ul=>1},From#{contents=>[water(3,100000,80.0),i(10,rock)]}]],
    ?assertMatch({ok,_},yonder_serving:draw_plan(w([From#{fitted_lock=>Lock}]),p([To,Key]),T,S,Now,fun alloc/0)),
    ?assertMatch({error,_},yonder_serving:draw_plan(w([From]),p([To#{fitted_lock=>Lock}]),T,S,Now,fun alloc/0)),
    ?assertMatch({error,<<"Open the container first">>},yonder_serving:draw_plan(w([From]),p([To#{fitted_trap=>Trap}]),T,S,Now,fun alloc/0)),
    ?assertMatch({error,_},yonder_serving:draw_plan(w([From]),(p([To]))#{x=>30.0},T,S,Now,fun alloc/0)).

surface_draw_pins_host_child_and_turn_but_preserves_current_siblings_test()->
    Now=now_ms(),From=yonder_item:strip_world(source()),Lamp=(i(8,clay_lamp))#{fuel_ms=>60000,lit=>true,heat_tick=>Now-1000},
    Old=at((i(10,table))#{surface_items=>#{1=>From,2=>Lamp},yaw=>0.5}),To=receiver(),P=p([To]),
    T={surface_item,id(Old),1,id(From)},W=w([Old]),{ok,S}=yonder_serving:draw_start(W,P,T),
    ?assert(lists:keymember(1948,1,yonder_expansion:actions(W,P,T))),
    Changed=Old#{surface_items=>#{1=>From,2=>Lamp,3=>i(11,carved_die)}},
    {ok,Plan}=yonder_serving:draw_plan(w([Changed]),P,T,S,Now+4000,fun alloc/0),
    After=ground(Plan,id(Old)),Props=maps:get(surface_items,After),
    ?assertEqual(i(11,carved_die),maps:get(3,Props)),?assertEqual(55000,maps:get(fuel_ms,maps:get(2,Props))),
    ?assertEqual(250000,yonder_fluids:volume(maps:get(1,Props))),?assertEqual(0.5,maps:get(yaw,After)),
    ?assertEqual([{id(Old),Changed}],maps:get(expected_ground,Plan)),
    [?assertMatch({error,_},yonder_serving:draw_plan(w([Bad]),P,T,S,Now,fun alloc/0))||Bad<-[
        Old#{ox=>0.6},Old#{yaw=>1.0},Old#{type=>trestle_table},
        Old#{surface_items=>#{1=>From#{id=>alloc()},2=>Lamp}},Old#{surface_items=>#{1=>From#{surface_turn=>1},2=>Lamp}},
        Old#{surface_items=>#{1=>yonder_furniture:turn(From,1),2=>Lamp}},
        Old#{surface_items=>#{2=>From}},Old#{surface_items=>#{}},Old#{ship_id=>22}]],
    Trap=(i(9,trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+60000}},Trapped=Old#{fitted_trap=>Trap},
    ?assertMatch({error,<<"Open the container first">>},yonder_serving:draw_start(w([Trapped]),P,T)),
    ?assertNot(lists:keymember(1948,1,yonder_expansion:actions(w([Trapped]),P,T))),
    ?assertMatch({error,_},yonder_expansion:plan(w([Trapped]),P,1948,T,Now,fun alloc/0,success)).

ordinary_pour_roundtrip_conserves_volume_and_quality_mass_test()->
    From=source(),To=receiver(),Before=yonder_fluids:volume(From)+yonder_fluids:volume(To),
    QualityMass=quality_mass(From)+quality_mass(To),
    {ok,Draw}=draw(w([From]),p([To]),{item,id(From)}),Left=ground(Draw,id(From)),
    {ok,Pour}=yonder_expansion:plan(w([Left]),maps:get(player,Draw),1947,{item,id(From)},now_ms(),fun alloc/0,success),
    Out=ground(Pour,id(From)),Empty=carried(Pour,id(To)),
    ?assertEqual(0,yonder_fluids:volume(Empty)),?assertEqual(Before,yonder_fluids:volume(Out)),
    close(QualityMass,quality_mass(Out)),?assertEqual(id(To),id(Empty)).

atomic_projection_keeps_ownership_and_rejects_stale_source_or_receiver_test()->
    From=yonder_item:strip_world(source()),Old=at((i(10,table))#{surface_items=>#{1=>From}}),
    Current=Old#{damage=>3},To=i(5,ceramic_mug),P=p([To]),Actor=maps:get(entity_id,P),
    T={surface_item,id(Old),1,id(From)},W=(w([Current]))#{stored_items=>#{id(Old)=>Old}},
    {ok,Plan}=draw(W,P,T),?assertEqual([{id(Old),Old}],maps:get(read_ground,Plan)),
    Rows=rows_tree(To,Actor,rows_tree(Old,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),alloc()=>absent})),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    After=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R};({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes),
    ?assertEqual(Actor,maps:get(container_id,maps:get(id(To),After))),
    ?assertEqual(id(To),maps:get(container_id,maps:get(alloc(),After))),
    ?assertEqual(id(Old),maps:get(container_id,maps:get(id(From),After))),
    ?assertEqual(id(From),maps:get(container_id,maps:get(id(water(4,1,1)),After))),
    ?assertNot(maps:is_key(id(water(3,1,1)),After)),
    ?assertEqual(1,length(maps:get(ground,Plan))),
    Ids=[case X of {put,R}->maps:get(id,R);{delete,Id}->Id end||X<-Writes],?assertEqual(length(Ids),length(lists:usort(Ids))),
    [?assertMatch({error,_},request(Plan,Rows#{Id=>(maps:get(Id,Rows))#{payload=>yonder_transfer_pg:item_payload(Bad)}}))||{Id,Bad}<-[
        {id(From),From#{contents=>[]}},{id(To),To#{contents=>[water(12,100000,20.0)]}},{id(Old),Old#{yaw=>1.0}}]].

quality_mass(I)->case yonder_fluids:volume(I) of 0->0.0;N->N*yonder_fluids:quality(I) end.
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"draw">>,crypto:hash(sha256,<<"draw">>),Plan,Rows,#{}).
rows_tree(I,Parent,Rows)->Id=id(I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
