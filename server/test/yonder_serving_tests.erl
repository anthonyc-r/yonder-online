-module(yonder_serving_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
%% Keep unchanged-row assertions independent of wall-clock decay settlement.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>4102444800000}.
water(N,Ul,Q)->(i(N,water))#{weight=>Ul/1000000,quality=>Q}.
p(Is)->(yonder_player:new(<<"server">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
source()->(i(2,clay_pitcher))#{contents=>[water(3,100000,20.0),water(4,400000,80.0)]}.
target()->at(i(5,wooden_cup)).
alloc()->yonder_identity:entity(item,99).
plan(W,P,T,Now)->yonder_expansion:plan(W,P,1947,T,Now,fun alloc/0,success).
carried(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.
ground(Plan,Id)->[I]=[I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=Id],I.

selected_vessel_fills_only_capacity_with_fifo_quality_test()->
    From=source(),To=target(),P=p([From]),Id=maps:get(id,To),
    ?assert(lists:keymember(1947,1,yonder_expansion:actions(w([To]),P,{item,Id}))),
    {ok,Plan}=plan(w([To]),P,{item,Id},now_ms()),
    Left=carried(Plan,maps:get(id,From)),Full=ground(Plan,Id),
    ?assertEqual(250000,yonder_fluids:volume(Left)),?assertEqual(250000,yonder_fluids:volume(Full)),
    ?assertEqual(56.0,yonder_fluids:quality(Full)),
    [Remaining]=yonder_item:contents(Left),?assertEqual(maps:get(id,water(4,1,1)),maps:get(id,Remaining)),
    ?assertEqual(80.0,maps:get(quality,Remaining)),
    ?assertEqual(maps:get(condition,P),maps:get(condition,maps:get(player,Plan))),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))),
    ?assertEqual(1000,yonder_context:duration_ms(1947,P)),?assertEqual(0.0,yonder_condition:stamina_cost(1947)),
    ?assertMatch({error,_},plan(w([Full]),maps:get(player,Plan),{item,Id},now_ms())).

selected_water_row_is_exact_and_clears_only_when_used_up_test()->
    First=water(3,100000,20.0),Selected=water(4,100000,90.0),Other=water(6,1,50.0),
    From=(source())#{contents=>[First,Selected,Other]},To=target(),Cid=maps:get(id,From),Wid=maps:get(id,Selected),
    P=(p([From]))#{selected=>none,selected_water=>{Cid,Wid}},
    {ok,Plan}=plan(w([To]),P,{item,maps:get(id,To)},now_ms()),
    Left=carried(Plan,Cid),Out=ground(Plan,maps:get(id,To)),
    ?assertEqual([First,Other],yonder_item:contents(Left)),
    ?assertEqual(100000,yonder_fluids:volume(Out)),?assertEqual(90.0,yonder_fluids:quality(Out)),
    ?assertEqual(none,maps:get(selected_water,maps:get(player,Plan))),
    Larger=From#{contents=>[First,Selected#{weight=>0.4},Other]},
    {ok,Partial}=plan(w([To]),P#{inventory=>[Larger]},{item,maps:get(id,To)},now_ms()),
    ?assertEqual({Cid,Wid},maps:get(selected_water,maps:get(player,Partial))),
    ?assertEqual([First,Selected#{weight=>0.15},Other],yonder_item:contents(carried(Partial,Cid))),
    ?assertMatch({error,_},plan(w([To]),P#{selected_water=>{Cid,Wid+1}},{item,maps:get(id,To)},now_ms())).

source_must_be_owned_carried_fluid_vessel_test()->
    From=source(),To=target(),Cid=maps:get(id,From),T={item,maps:get(id,To)},
    ?assertMatch({error,_},plan(w([To,at(From)]),(p([]))#{selected_water=>{Cid,maps:get(id,water(3,1,1))}},T,now_ms())),
    Box=(i(8,carved_chest))#{contents=>[From]},
    ?assertMatch({error,_},plan(w([To]),(p([Box]))#{selected_water=>{Cid,maps:get(id,water(3,1,1))}},T,now_ms())),
    [?assertMatch({error,_},plan(w([To]),p([Bad]),T,now_ms()))||Bad<-[
        water(2,100000,80.0),From#{contents=>[]},From#{damage=>100},
        From#{ink_ul=>1},From#{contents=>[water(3,100000,80.0),i(9,rock)]}]],
    ?assertMatch({error,_},plan(w([To]),p([From]),{inv,maps:get(id,To)},now_ms())).

locks_traps_floor_reach_and_projected_deck_reject_at_completion_test()->
    Now=now_ms(),From=source(),To=target(),Tid=maps:get(id,To),T={item,Tid},
    Lock=(i(7,lock))#{lock_id=>77},Key=(i(8,key))#{lock_id=>77},
    Locked=To#{fitted_lock=>Lock},
    ?assertMatch({error,_},plan(w([Locked]),p([From]),T,Now)),
    ?assertMatch({ok,_},plan(w([Locked]),p([From,Key]),T,Now)),
    ?assertMatch({error,_},plan(w([To]),p([From#{fitted_lock=>Lock}]),T,Now)),
    ?assertMatch({ok,_},plan(w([To]),p([From#{fitted_lock=>Lock},Key]),T,Now)),
    Trap=(i(9,trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+60000}},
    ?assertMatch({error,<<"Open the container first">>},plan(w([To#{fitted_trap=>Trap}]),p([From]),T,Now)),
    ?assertMatch({error,<<"Open the container first">>},plan(w([To]),p([From#{fitted_trap=>Trap}]),T,Now)),
    [?assertMatch({error,_},plan(w([Bad]),p([From]),T,Now))||Bad<-[
        To#{tile_x=>30},To#{mine_cell=>4},To#{damage=>100},To#{ship_id=>99},
        To#{ink_ul=>1},To#{contents=>[i(10,rock)]},To#{type=>ceramic_vase}]],
    ?assertMatch({error,_},plan(w([To]),(p([From]))#{x=>30.0},T,Now)),
    ?assertMatch({error,_},plan(w([]),p([From]),T,Now)).

surface_updates_parent_and_water_rows_without_spill_or_identity_changes_test()->
    From=source(),Existing=water(11,50000,50.0),Merged=water(12,50000,70.0),
    Cup=(i(5,wooden_cup))#{contents=>[Existing,Merged]},
    Table=at((i(10,table))#{surface_items=>#{2=>Cup,3=>i(13,carved_die)}}),
    Parent=maps:get(id,Table),Child=maps:get(id,Cup),T={surface_item,Parent,2,Child},
    {ok,Plan}=plan(w([Table]),p([From]),T,now_ms()),
    [{put,After}]=maps:get(ground,Plan),?assertEqual(Parent,maps:get(id,After)),
    Out=maps:get(2,maps:get(surface_items,After)),[Water]=yonder_item:contents(Out),
    ?assertEqual(Child,maps:get(id,Out)),?assertEqual(maps:get(id,Existing),maps:get(id,Water)),
    ?assertEqual(48.0,yonder_fluids:quality(Out)),?assertEqual(250000,yonder_fluids:volume(Out)),
    ?assertEqual(maps:get(3,maps:get(surface_items,Table)),maps:get(3,maps:get(surface_items,After))),
    ?assertEqual([{Parent,Table}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Parent,Table}],maps:get(read_ground,Plan)),
    ?assertMatch({error,_},plan(w([Table]),p([From]),{surface_item,Parent,2,Child+1},now_ms())),
    ?assertMatch({error,_},plan(w([Table#{ship_id=>99}]),p([From]),T,now_ms())).

empty_surface_cup_adds_one_child_within_descendant_budget_test()->
    From=source(),Cup=i(5,wooden_cup),ParentId=maps:get(id,i(10,storage_crate)),
    Table=at((i(10,storage_crate))#{surface_items=>#{2=>Cup},contents=>[i(N,rock)||N<-lists:seq(20,66)]}),
    T={surface_item,ParentId,2,maps:get(id,Cup)},
    ?assertMatch({error,<<"Clear some items from the furniture first">>},plan(w([Table]),p([From]),T,now_ms())),
    Room=Table#{contents=>tl(yonder_item:contents(Table))},
    {ok,Plan}=plan(w([Room]),p([From]),T,now_ms()),
    [{put,Full}]=maps:get(ground,Plan),[Water]=yonder_item:contents(maps:get(2,maps:get(surface_items,Full))),
    ?assertEqual(alloc(),maps:get(id,Water)),?assertEqual(250000,yonder_fluids:volume(Water)),
    ?assertEqual(yonder_item:contents(Room),yonder_item:contents(Full)).

atomic_projection_retains_both_ownership_chains_and_rejects_stale_parent_test()->
    Now=now_ms(),From=source(),Cup=i(5,wooden_cup),
    Old=at((i(10,table))#{surface_items=>#{2=>Cup},damage=>4}),Current=Old#{damage=>5},
    Parent=maps:get(id,Old),Child=maps:get(id,Cup),P=p([From]),Actor=maps:get(entity_id,P),
    {ok,Plan}=plan((w([Current]))#{stored_items=>#{Parent=>Old}},P,{surface_item,Parent,2,Child},Now),
    Rows=rows_tree(From,Actor,rows_tree(Old,null,
        #{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),alloc()=>absent})),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    Applied=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R};({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes),
    ?assertEqual(Actor,maps:get(container_id,maps:get(maps:get(id,From),Applied))),
    ?assertEqual(maps:get(id,From),maps:get(container_id,maps:get(maps:get(id,water(4,1,1)),Applied))),
    ?assertEqual(Parent,maps:get(container_id,maps:get(Child,Applied))),
    ?assertEqual(Child,maps:get(container_id,maps:get(alloc(),Applied))),
    ?assertNot(maps:is_key(maps:get(id,water(3,1,1)),Applied)),
    Ids=[case X of {put,R}->maps:get(id,R);{delete,Id}->Id end||X<-Writes],
    ?assertEqual(length(Ids),length(lists:usort(Ids))),
    Changed=Rows#{Parent=>(maps:get(Parent,Rows))#{payload=>yonder_transfer_pg:item_payload(Old#{yaw=>1.5})}},
    ?assertMatch({error,_},request(Plan,Changed)).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"serve">>,crypto:hash(sha256,<<"serve">>),Plan,Rows,#{}).
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
