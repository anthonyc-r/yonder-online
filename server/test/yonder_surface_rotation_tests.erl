-module(yonder_surface_rotation_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>4102444800000}.
p(Is)->(yonder_player:new(<<"table-turner">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
table(C)->at((i(2,table))#{surface_items=>#{0=>C}}).
target(I,Slot)->C=maps:get(Slot,maps:get(surface_items,I)),{surface_item,maps:get(id,I),Slot,maps:get(id,C)}.
turned(I,A)->T=target(I,0),P=p([]),{ok,Signature}=yonder_surface:rotation_start(w([I]),P,A,T),
    {ok,Plan}=yonder_surface:rotation_plan(w([I]),P,A,T,Signature,now_ms()),[{put,N}]=maps:get(ground,Plan),{N,Plan}.
prop(I,Slot)->maps:get(Slot,maps:get(surface_items,I)).
place(I,C)->yonder_expansion:plan(w([I]),p([C]),1940,{item,maps:get(id,I)},now_ms(),fun()->999 end,success).

eight_turns_preserve_prop_children_and_player_without_rewards_test()->
    Water=(i(4,water))#{weight=>0.123,quality=>42.0},Cup=(i(3,ceramic_mug))#{contents=>[Water]},Initial=table(Cup),
    Last=lists:foldl(fun(Turn,Old)->{Next,Plan}=turned(Old,1943),
        ?assert(abs((Turn rem 8)*math:pi()/4-maps:get(yaw,prop(Next,0)))<1.0e-7),
        ?assertEqual(Cup,maps:remove(yaw,prop(Next,0))),
        ?assertEqual(maps:get(before,Plan),maps:get(player,Plan)),?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
        ?assertEqual(yonder_item:weight(Old),yonder_item:weight(Next)),
        ?assertEqual([{maps:get(id,Old),Old}],maps:get(expected_ground,Plan)),
        ?assertEqual([{maps:get(id,Old),Old}],maps:get(read_ground,Plan)),Next
    end,Initial,lists:seq(1,8)),
    {Left,_}=turned(Last,1942),?assertEqual(7*math:pi()/4,maps:get(yaw,prop(Left,0))),
    {Right,_}=turned(Left,1943),?assertEqual(0.0,maps:get(yaw,prop(Right,0))).

normal_menu_progress_and_zero_cost_test()->
    I=table(i(3,folded_napkin)),P=p([]),T=target(I,0),
    Actions=yonder_expansion:actions(w([I]),P,T),
    lists:foreach(fun(A)->?assert(lists:keymember(A,1,Actions)),
        ?assertEqual(1000,yonder_context:duration_ms(A,P)),?assertEqual(0,yonder_expansion:group(A)),
        ?assertEqual(0.0,yonder_condition:stamina_cost(A)),?assertNot(yonder_condition:is_strenuous(A)),
        ?assertEqual(ok,yonder_expansion:check(w([I]),P,A,T))
    end,[1942,1943]).

turn_rechecks_surface_edges_and_neighbour_clearance_test()->
    Boat=i(3,model_rowboat),Edge=at((i(2,table))#{surface_items=>#{1=>Boat}}),
    ?assertMatch({error,<<"There is not enough clear space to turn that item">>},
        yonder_surface:rotation_start(w([Edge]),p([]),1943,target(Edge,1))),
    Basket=i(3,reed_table_basket),Initial=at((i(2,trestle_table))#{surface_items=>#{0=>Basket}}),
    T=target(Initial,0),{ok,Signature}=yonder_surface:rotation_start(w([Initial]),p([]),1943,T),
    Crowded=Initial#{surface_items=>#{0=>Basket,5=>i(4,ceramic_mug)}},
    ?assertMatch({error,<<"There is not enough clear space to turn that item">>},
        yonder_surface:rotation_plan(w([Crowded]),p([]),1943,T,Signature,now_ms())),
    ?assertMatch({error,_},yonder_expansion:check(w([Crowded]),p([]),1943,T)),
    ?assertMatch({ok,_},yonder_surface:rotation_plan(w([Initial]),p([]),1943,T,Signature,now_ms())).

placing_turned_props_and_neighbours_uses_oriented_footprints_test()->
    Boat=(i(3,model_rowboat))#{surface_turn=>1},Table=at(i(2,table)),
    {ok,Put}=place(Table,Boat),[{put,Placed}]=maps:get(ground,Put),
    %% Its rotated depth crosses the corner edges, so it needs the side-centre.
    ?assertEqual([7],maps:keys(maps:get(surface_items,Placed))),
    ?assertEqual(Boat,prop(Placed,7)),
    Blockers=maps:from_list([{N,i(10+N,carved_die)}||N<-[1,2,3,4,6,7]]),
    Basket=i(3,reed_table_basket),Narrow=at((i(2,trestle_table))#{surface_items=>Blockers#{0=>Basket}}),
    ?assertMatch({ok,_},place(Narrow,i(4,ceramic_mug))),
    Wide=Narrow#{surface_items=>Blockers#{0=>Basket#{surface_turn=>1}}},
    ?assertMatch({error,<<"There is no clear space on that surface">>},place(Wide,i(4,ceramic_mug))).

source_pin_rejects_host_pose_child_replacement_and_other_turn_test()->
    C=i(3,clay_lamp),I=table(C),P=p([]),T=target(I,0),
    {ok,Signature}=yonder_surface:rotation_start(w([I]),P,1943,T),
    Changed=[I#{type=>trestle_table},I#{ox=>0.6},I#{yaw=>math:pi()/2},
        I#{surface_items=>#{0=>i(4,clay_lamp)}},I#{surface_items=>#{0=>C#{type=>metal_lantern}}},
        I#{surface_items=>#{0=>C#{surface_turn=>1}}},I#{surface_items=>#{1=>C}}],
    [?assertMatch({error,_},yonder_surface:rotation_plan(w([N]),P,1943,T,Signature,now_ms()))||N<-Changed],
    ?assertMatch({error,_},yonder_surface:rotation_plan(w([]),P,1943,T,Signature,now_ms())).

permissions_floor_range_and_current_condition_revalidate_test()->
    I=table(i(3,wooden_spoon)),P=p([]),T=target(I,0),
    {ok,Signature}=yonder_surface:rotation_start(w([I]),P,1943,T),
    Lock=(i(8,lock))#{lock_id=>99},Key=(i(9,key))#{lock_id=>99},
    [?assertMatch({error,_},yonder_surface:rotation_plan(w([N]),P,1943,T,Signature,now_ms()))||N<-[
        I#{fitted_lock=>Lock},I#{mine_cell=>1},I#{tile_x=>30},I#{ship_id=>88},I#{damage=>100},
        I#{surface_items=>#{0=>(i(3,wooden_spoon))#{damage=>100}}}]],
    ?assertMatch({error,_},yonder_surface:rotation_plan(w([I]),P#{x=>30.0},1943,T,Signature,now_ms())),
    ?assertMatch({ok,_},yonder_surface:rotation_plan(w([I#{fitted_lock=>Lock}]),p([Key]),1943,T,Signature,now_ms())),
    ?assertMatch({error,_},yonder_surface:rotation_start(w([I]),P,1943,{surface_item,maps:get(id,I),8,maps:get(id,i(3,wooden_spoon))})).

completion_uses_current_water_and_fuel_without_restarting_either_test()->
    Now=now_ms(),Cup=i(3,ceramic_mug),I=table(Cup),T=target(I,0),P=p([]),
    {ok,Signature}=yonder_surface:rotation_start(w([I]),P,1943,T),
    Water=(i(4,water))#{weight=>0.213,quality=>37.0},Filled=I#{surface_items=>#{0=>Cup#{contents=>[Water]}}},
    {ok,Plan}=yonder_surface:rotation_plan(w([Filled]),P,1943,T,Signature,Now),[{put,Next}]=maps:get(ground,Plan),
    ?assertEqual([Water],yonder_item:contents(prop(Next,0))),?assertEqual(213000,yonder_fluids:volume(prop(Next,0))),
    Lamp=(i(3,clay_lamp))#{lit=>true,fuel_ms=>60000,heat_tick=>Now-1000,temperature=>20.0},Host=table(Lamp),
    {ok,LampSignature}=yonder_surface:rotation_start(w([Host]),P,1943,T),
    {ok,LampPlan}=yonder_surface:rotation_plan(w([Host]),P,1943,T,LampSignature,Now+4000),[{put,Turned}]=maps:get(ground,LampPlan),
    ?assertEqual(55000,maps:get(fuel_ms,prop(Turned,0))),?assertEqual(Now+4000,maps:get(heat_tick,prop(Turned,0))),
    ?assertEqual(math:pi()/4,maps:get(yaw,prop(Turned,0))),?assertEqual(0,yonder_item:damage(prop(Turned,0))),
    [{_,0,_,55000}]=yonder_surface:render_entries(Turned,Now+4000).

host_and_prop_turn_compose_once_in_render_descriptor_test()->
    HalfPi=math:pi()/2,C=(i(3,clay_lamp))#{surface_turn=>1},
    I=at((i(2,table))#{yaw=>HalfPi,surface_items=>#{1=>C}}),
    [{Part,1,Child,0}]=yonder_surface:render_entries(I,now_ms()),?assertEqual(maps:get(id,C),Child),
    ?assert(abs(element(2,Part)+0.232)<0.000001),?assert(abs(element(4,Part)-0.462)<0.000001),
    ?assertEqual(0.728028,element(3,Part)),?assert(abs(element(8,Part)-math:pi())<0.000001),
    [_,FullPart]=yonder_expansion:render(I,now_ms()),?assertEqual(Part,FullPart).

malformed_turn_metadata_is_bounded_and_repaired_test()->
    lists:foreach(fun(Bad)->C=(i(3,wooden_spoon))#{surface_turn=>Bad},I=table(C),
        [{Before,0,_,0}]=yonder_surface:render_entries(I,now_ms()),?assertEqual(0.0,element(8,Before)),
        {Next,_}=turned(I,1943),?assertEqual(math:pi()/4,maps:get(yaw,prop(Next,0)))
    end,[-1,4,4000000000,1.5,invalid,<<"bad">>]).

take_and_replace_preserve_orientation_and_nested_identity_test()->
    C=(i(3,ceramic_mug))#{surface_turn=>3,contents=>[(i(4,water))#{weight=>0.05}]},I=table(C),T=target(I,0),
    {ok,Taken}=yonder_expansion:plan(w([I]),p([]),1941,T,now_ms(),fun()->999 end,success),
    {ok,Recovered}=yonder_player:item_by_id(maps:get(player,Taken),maps:get(id,C)),?assertEqual(C,Recovered),
    [{put,Empty}]=maps:get(ground,Taken),{ok,Put}=place(Empty,Recovered),[{put,Placed}]=maps:get(ground,Put),
    [Again]=yonder_surface:items(Placed),?assertEqual(C,Again),
    ?assertEqual(50000,yonder_fluids:volume(Again)),?assertEqual([maps:get(id,i(4,water))],[maps:get(id,W)||W<-yonder_item:contents(Again)]).

atomic_projection_fences_stored_parent_and_persists_child_turn_test()->
    Water=(i(4,water))#{weight=>0.123},Cup=(i(3,ceramic_mug))#{contents=>[Water]},Stored=table(Cup),
    Current=Stored#{damage=>3},P=p([]),Actor=maps:get(entity_id,P),Parent=maps:get(id,Stored),Cid=maps:get(id,Cup),Wid=maps:get(id,Water),
    W=(w([Current]))#{stored_items=>#{Parent=>Stored}},T=target(Current,0),
    {ok,Signature}=yonder_surface:rotation_start(W,P,1943,T),
    {ok,Plan}=yonder_surface:rotation_plan(W,P,1943,T,Signature,now_ms()),
    ?assertEqual([{Parent,Stored}],maps:get(expected_ground,Plan)),
    Rows=rows_tree(Stored,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    After=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R};({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes),
    ?assertEqual(Parent,maps:get(container_id,maps:get(Cid,After))),?assertEqual(Cid,maps:get(container_id,maps:get(Wid,After))),
    Recovered=restore(Parent,After),?assertEqual(math:pi()/4,maps:get(yaw,prop(Recovered,0))),
    ?assertEqual([Water],yonder_item:contents(prop(Recovered,0))),?assertEqual(3,yonder_item:damage(Recovered)),
    Stale=Rows#{Cid=>(maps:get(Cid,Rows))#{payload=>yonder_transfer_pg:item_payload(Cup#{surface_turn=>2})}},
    ?assertMatch({error,_},request(Plan,Stale)).

ground_heading_controls_surface_fit_and_survives_take_test()->
    C=yonder_furniture:turn(i(3,model_rowboat),1),Table=at(i(2,table)),
    {ok,Plan}=place(Table,C),[{put,Placed}]=maps:get(ground,Plan),
    %% At 45 degrees the model overhangs either corner, but fits at the side.
    ?assertEqual([7],maps:keys(maps:get(surface_items,Placed))),
    [{Part,7,_,0}]=yonder_surface:render_entries(Placed,now_ms()),
    ?assertEqual(math:pi()/4,element(8,Part)),
    {ok,Taken}=yonder_surface:plan(w([Placed]),p([]),1941,target(Placed,7),now_ms(),fun()->999 end,success),
    {ok,Recovered}=yonder_player:item_by_id(maps:get(player,Taken),maps:get(id,C)),
    [GroundPart]=yonder_expansion:render(at(Recovered),now_ms()),
    ?assertEqual(math:pi()/4,element(8,GroundPart)).

legacy_quarter_turn_migrates_without_changing_saved_heading_test()->
    C=(i(3,wooden_cup))#{surface_turn=>1},I=table(C),
    [{Before,0,_,0}]=yonder_surface:render_entries(I,now_ms()),
    ?assertEqual(math:pi()/2,element(8,Before)),
    {N,_}=turned(I,1943),Child=prop(N,0),
    ?assertNot(maps:is_key(surface_turn,Child)),
    [{After,0,_,0}]=yonder_surface:render_entries(N,now_ms()),
    ?assert(abs(3*math:pi()/4-element(8,After))<1.0e-7).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"surface-turn">>,crypto:hash(sha256,<<"surface-turn">>),Plan,Rows,#{}).
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
restore(Id,Rows)->R=maps:get(Id,Rows),#{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),
    Cs=[restore(Cid,Rows)||{Cid,CR}<-maps:to_list(Rows),maps:get(container_id,CR)=:=Id],
    yonder_lock:restore(Body#{id=>Id},yonder_transfer_pg:ordered_contents(maps:get(payload,R),Cs)).
