-module(yonder_furniture_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
p()->(yonder_player:new(<<"furniture-test">>,{10.5,10.5}))#{id=>1,session=>self(),combat_life=>9,
    entity_id=>yonder_identity:entity(player,1)}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(I)->#{width=>32,height=>32,items=>#{maps:get(id,I)=>I}}.
plan(I,P,A,Now)->yonder_expansion:plan(w(I),P,A,{item,maps:get(id,I)},Now,fun()->error(unexpected_allocation) end,success).
rotated(I,A,Now)->{ok,Plan}=plan(I,p(),A,Now),[{put,N}]=maps:get(ground,Plan),N.
close(A,B)->?assert(abs(A-B)<1.0e-7).

only_ground_supports_offer_rotation_test()->
    [?assert(yonder_furniture:is_type(T))||T<-[shelf,cupboard,chest,carved_chest,bookcase,
        printing_press,loom,log_rack,rough_shelf,wooden_planter,garden_arch,birdhouse,
        woven_screen,woven_rug,clay_lamp,ceramic_vase,carved_game_board,banner,wooden_bucket]],
    lists:foreach(fun(T)->I=at(i(2,T)),As=yonder_expansion:actions(w(I),p(),{item,maps:get(id,I)}),
        ?assert(lists:keymember(1942,1,As)),?assert(lists:keymember(1943,1,As)) end,yonder_furniture:types()),
    lists:foreach(fun(T)->I=at(i(2,T)),
        ?assertEqual([],yonder_furniture:actions(w(I),p(),{item,maps:get(id,I)}))
        end,[standing_mirror,ornate_mirror,building_plan,brush_fence,wattle_wall,brush_roof,
            rowboat,handcart,trap_jaw,well,settlement_marker,flower_bed,rock]),
    I=at(i(2,chair)),Id=maps:get(id,I),
    [?assertMatch({error,_},yonder_furniture:plan(w(I),p(),1942,T,now_ms()))
        ||T<-[{inv,Id},{contained,Id},{surface_item,7,0,Id},{item,999}]],
    [?assertMatch({error,_},plan(maps:merge(I,Fields),p(),1943,now_ms()))
        ||Fields<-[#{fixed=>true},#{ship_id=>3},#{damage=>100},#{mine_cell=>123}]],
    ?assertMatch({error,_},plan(I,(p())#{x=>30.0},1943,now_ms())).

locks_checked_at_admission_and_completion_test()->
    L=(i(3,lock))#{lock_id=>123},I=(at(i(2,storage_crate)))#{fitted_lock=>L},
    ?assertMatch({error,<<"You need a matching key">>},plan(I,p(),1942,now_ms())),
    P=(p())#{inventory=>[(i(4,key))#{lock_id=>123}]},
    ?assertMatch({ok,_},plan(I,P,1942,now_ms())),
    ?assertMatch({error,_},plan(I,P#{inventory=>[]},1942,now_ms())).

armed_storage_traps_block_rotation_test()->
    Now=now_ms(),Trap=(i(3,trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+60000}},
    I=(at(i(2,chest)))#{fitted_trap=>Trap},
    ?assertEqual([],yonder_furniture:actions(w(I),p(),{item,maps:get(id,I)})),
    ?assertMatch({error,<<"Open the container first">>},plan(I,p(),1943,Now)),
    Safe=I#{fitted_trap=>Trap#{trap=>#{state=>disarmed}}},
    ?assertMatch({ok,_},plan(Safe,p(),1943,Now)).

one_second_actions_do_not_train_or_consume_test()->
    P=p(),I=at(i(2,table)),{ok,Plan}=plan(I,P,1943,now_ms()),
    ?assertEqual(P,maps:get(player,Plan)),?assertEqual(1,length(maps:get(messages,Plan))),
    [?assertEqual(1000,yonder_context:duration_ms(A,P#{condition=>#{stamina=>0.0}}))||A<-[1942,1943]],
    [?assertEqual(0,yonder_expansion:group(A))||A<-[1942,1943]],
    [?assertEqual(0.0,yonder_condition:stamina_drain_rate(A))||A<-[1942,1943]],
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))).

eight_turns_restore_heading_and_left_reverses_right_test()->
    Now=now_ms(),I=at(i(2,chair)),
    Full=lists:foldl(fun(_,N)->rotated(N,1943,Now) end,I,lists:seq(1,8)),
    close(0.0,maps:get(yaw,Full)),close(0.0,maps:get(yaw,rotated(rotated(I,1943,Now),1942,Now))),
    close(7*math:pi()/4,maps:get(yaw,rotated(I,1942,Now))),
    #{item:=Saved}=binary_to_term(yonder_transfer_pg:item_payload(Full),[safe]),
    ?assertEqual(Full,Saved#{id=>maps:get(id,Full)}).

occupied_seat_rejected_after_previously_valid_plan_test()->
    ets:new(yonder_rest_claims,[named_table,public,set]),
    try I=at(i(2,bench)),?assertMatch({ok,_},plan(I,p(),1943,now_ms())),
        {ok,Claim}=yonder_rest:claim(maps:get(id,I),1,p()),
        ?assertEqual([],yonder_furniture:actions(w(I),p(),{item,maps:get(id,I)})),
        ?assertMatch({error,<<"That furniture is occupied">>},plan(I,p(),1943,now_ms())),
        yonder_rest:release(Claim),?assertMatch({ok,_},plan(I,p(),1943,now_ms()))
    after ets:delete(yonder_rest_claims) end.

rotated_bench_anchor_matches_mesh_transform_test()->
    I=(at(i(2,town_bench)))#{yaw=>math:pi()/2},
    [Body]=yonder_expansion:render(I,now_ms()),close(math:pi()/2,element(8,Body)),
    Profile=yonder_rest:profile(town_bench),
    R0=yonder_rest:anchor(I,Profile,0),R1=yonder_rest:anchor(I,Profile,1),
    close(10.5,maps:get(x,R1)),close(10.5-0.43/4,maps:get(y,R1)),
    close(10.5+0.43/4,maps:get(y,R0)),close(3*math:pi()/2,maps:get(yaw,R1)),
    ?assertNotEqual(yonder_rest:signature(I),yonder_rest:signature(maps:remove(yaw,I))).

ornate_gem_parts_rotate_with_chair_test()->
    I=(at(i(2,ornate_chair)))#{gem_settings=>#{0=>#{species=>2,weight=>0.001}}},
    Original=yonder_expansion:render(I,now_ms()),Rotated=yonder_expansion:render(I#{yaw=>math:pi()/2},now_ms()),
    ?assertEqual(2,length(Rotated)),
    lists:foreach(fun({Before,After})->
        close(element(4,Before),element(2,After)),close(-element(2,Before),element(4,After)),
        close(element(8,Before)+math:pi()/2,element(8,After)),
        [?assertEqual(element(N,Before),element(N,After))||N<-[1,3,5,6,7,9,10,11]]
    end,lists:zip(Original,Rotated)).

surface_wire_offsets_identity_and_fuel_rotate_once_test()->
    Now=now_ms(),Lamp=(i(3,clay_lamp))#{lit=>true,fuel_ms=>60000,heat_tick=>Now},
    I=(at(i(2,storage_crate)))#{surface_items=>#{1=>Lamp}},
    [{Before,1,Child,60000}]=yonder_surface:render_entries(I,Now),
    N=I#{yaw=>math:pi()/2},[{Part,1,Child,60000}]=yonder_surface:render_entries(N,Now),
    close(element(4,Before),element(2,Part)),close(-element(2,Before),element(4,Part)),
    close(math:pi()/2,element(8,Part)),?assertEqual(0.6435,element(3,Part)),
    [_Body,Part]=yonder_expansion:render(N,Now),
    <<_:32/little,108:16/little,_Ground:31/binary,_Location:17/binary,2:16/little,
        _Parent:48/binary,484:16/little,X:32/little-float,H:32/little-float,Z:32/little-float,
        _:12/binary,Yaw:32/little-float,_:12/binary,12,1:16/little,0:16,0,Child:64/little,Ms:32/little>>
        =yonder_proto:encode({item_spawned,N}),
    close(element(2,Part),X),close(element(3,Part),H),close(element(4,Part),Z),close(math:pi()/2,Yaw),
    ?assert(Ms>59000 andalso Ms=<60000).

rotation_settles_fuel_without_refill_or_child_changes_test()->
    Now=now_ms(),Lamp=(i(3,clay_lamp))#{lit=>true,fuel_ms=>2000,heat_tick=>Now,temperature=>20.0},
    {ok,Cup}=yonder_water:fill(i(4,wooden_cup),fun()->maps:get(id,i(5,water)) end,Now),
    Rock=i(6,rock),I=(at(i(2,storage_crate)))#{surface_items=>#{1=>Lamp,2=>Cup},contents=>[Rock]},
    N=rotated(I,1943,Now+1250),[NL,NC]=yonder_surface:items(N),
    ?assertEqual(750,maps:get(fuel_ms,NL)),?assertEqual(maps:get(id,Lamp),maps:get(id,NL)),
    ?assertEqual(250000,yonder_fluids:volume(NC)),?assertEqual(maps:get(id,Cup),maps:get(id,NC)),
    ?assertEqual([maps:get(id,Rock)],[maps:get(id,C)||C<-yonder_item:contents(N)]),
    ?assertEqual(1,length(yonder_item:contents(NC))),close(yonder_item:weight(I),yonder_item:weight(N)).

persisted_yaw_retains_children_and_rejects_stale_row_test()->
    Now=now_ms(),I=(at(i(2,storage_crate)))#{surface_items=>#{1=>i(3,wooden_cup)},contents=>[i(4,rock)]},
    P=p(),Actor=maps:get(entity_id,P),Id=maps:get(id,I),
    Rows=rows_tree(I,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,Plan}=plan(I,P,1943,Now),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    ?assertEqual(lists:sort([Actor,Id]),lists:sort([maps:get(id,R)||{put,R}<-Writes])),
    [{put,Rotated}]=maps:get(ground,Plan),
    ?assertEqual(math:pi()/4,maps:get(yaw,yonder_item:strip_world(Rotated))),
    Next=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R#{revision=>maps:get(revision,R)+1}} end,Rows,Writes),
    ?assertMatch({error,_},request(Plan,Next)),
    Saved=maps:get(Id,Next),#{item:=Body}=binary_to_term(maps:get(payload,Saved),[safe]),
    ?assertEqual(math:pi()/4,maps:get(yaw,Body)),
    [?assertEqual(maps:get(Cid,Rows),maps:get(Cid,Next))||Cid<-[maps:get(id,i(3,wooden_cup)),maps:get(id,i(4,rock))]].

all_furnishings_render_their_45_degree_turn_test_()->
    [{atom_to_list(T),fun()->Now=now_ms(),I=at(i(2,T)),N=rotated(I,1943,Now),
        Before=yonder_expansion:render(I,Now),After=yonder_expansion:render(N,Now),
        ?assert(Before=/=[]),?assertEqual(length(Before),length(After)),
        lists:foreach(fun({B,A})->close(element(8,B)+math:pi()/4,element(8,A)) end,
            lists:zip(Before,After))
    end}||T<-yonder_furniture:types()].

mirrors_keep_their_own_45_degree_orientation_test()->
    lists:foreach(fun(T)->I=(at(i(2,T)))#{mirror_yaw=>math:pi()/2},
        {ok,Plan}=yonder_apparel:plan(w(I),p(),1104,{item,maps:get(id,I)},now_ms(),fun()->999 end,success),
        [{put,N}]=maps:get(ground,Plan),[Body|_]=yonder_expansion:render(N,now_ms()),
        close(3*math:pi()/4,element(8,Body)),?assertNot(maps:is_key(yaw,N))
    end,[standing_mirror,ornate_mirror]).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"rotation">>,crypto:hash(sha256,<<"rotation">>),Plan,Rows,#{}).
