-module(yonder_surface_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
p(Is)->(yonder_player:new(<<"surfacecrafter">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
plan(W,P,A,T)->yonder_expansion:plan(W,P,A,T,now_ms(),fun()->999 end,success).
place(I,C)->{ok,Plan}=plan(w([I]),p([C]),1940,{item,maps:get(id,I)}),
    [N]=[N||{put,N}<-maps:get(ground,Plan),maps:get(id,N)=:=maps:get(id,I)],{N,Plan}.
target(I,C)->[{Slot,_}]=[{S,J}||{S,J}<-maps:to_list(maps:get(surface_items,I)),maps:get(id,J)=:=maps:get(id,C)],
    {surface_item,maps:get(id,I),Slot,maps:get(id,C)}.

cup_with_water_round_trip_test()->
    Table=at(i(2,trestle_table)),{ok,Cup}=yonder_water:fill(i(3,wooden_cup),fun()->maps:get(id,i(4,water)) end,now_ms()),
    Player=p([Cup]),?assert(lists:keymember(1940,1,yonder_expansion:actions(w([Table]),Player,{item,maps:get(id,Table)}))),
    {Placed,Put}=place(Table,Cup),[Child]=yonder_surface:items(Placed),
    ?assertEqual(maps:get(id,Cup),maps:get(id,Child)),?assertEqual(250000,yonder_fluids:volume(Child)),
    ?assertEqual([],maps:get(inventory,maps:get(player,Put))),
    ?assert(abs(yonder_item:weight(Placed)-yonder_item:weight(Table)-yonder_item:weight(Cup))<0.000001),
    ?assertMatch({error,_},yonder_transfer:take_ground(w([Placed]),p([]),Placed)),
    T=target(Placed,Cup),?assert(yonder_surface:can_examine(w([Placed]),p([]),T)),
    ?assert(is_binary(yonder_surface:examine(w([Placed]),p([]),T))),
    ?assert(lists:keymember(1941,1,yonder_expansion:actions(w([Placed]),p([]),T))),
    {ok,Taken}=plan(w([Placed]),p([]),1941,T),After=maps:get(player,Taken),
    {ok,Recovered}=yonder_player:item_by_id(After,maps:get(id,Cup)),
    ?assertEqual(yonder_fluids:volume(Cup),yonder_fluids:volume(Recovered)),
    ?assertEqual([maps:get(id,C)||C<-yonder_item:contents(Cup)],[maps:get(id,C)||C<-yonder_item:contents(Recovered)]),
    [{put,Empty}]=maps:get(ground,Taken),?assertNot(yonder_surface:occupied(Empty)),
    ?assertMatch({ok,_},yonder_transfer:take_ground(w([Empty]),After,Empty)).

stale_target_reach_and_nested_budget_test()->
    Table=at(i(2,table)),Cup=i(3,wooden_cup),{Placed,_}=place(Table,Cup),T=target(Placed,Cup),
    {surface_item,Id,Slot,_}=T,Replacement=Placed#{surface_items=>#{Slot=>i(8,wooden_cup)}},
    ?assertNot(yonder_surface:can_examine(w([Replacement]),p([]),T)),
    ?assertEqual([],yonder_expansion:actions(w([Replacement]),p([]),T)),
    ?assertMatch({error,<<"That surface item has changed">>},plan(w([Replacement]),p([]),1941,T)),
    ?assertMatch({error,_},plan(w([Placed]),(p([]))#{x=>35.0},1941,T)),
    ?assertMatch({error,_},plan(w([Table]),p([Table]),1940,{item,Id})),
    ?assertMatch({error,_},plan(w([Table]),p([Cup#{contents=>[(i(9,wooden_cup))#{contents=>[i(10,water)]}]}]),1940,{item,Id})),
    Huge=at((i(2,storage_crate))#{contents=>[i(N,rock)||N<-lists:seq(10,58)]}),
    ?assertMatch({error,<<"Clear some items from the furniture first">>},plan(w([Huge]),p([Cup]),1940,{item,Id})).

crate_storage_cannot_outgrow_surface_budget_test()->
    Crate=at((i(2,storage_crate))#{contents=>[i(N,rock)||N<-lists:seq(10,55)]}),
    {Placed,_}=place(Crate,i(3,wooden_cup)),Rock=i(60,rock),
    {ok,Stored}=yonder_container:store(w([Placed]),p([Rock]),maps:get(id,Placed),maps:get(id,Rock),now_ms()),
    [{put,Full}]=maps:get(ground,Stored),More=i(61,rock),
    ?assertMatch({error,<<"Clear some items from the furniture first">>},
        yonder_container:store(w([Full]),p([More]),maps:get(id,Full),maps:get(id,More),now_ms())),
    EmptyTop=maps:remove(surface_items,Full),
    ?assertMatch({ok,_},yonder_container:store(w([EmptyTop]),p([More]),maps:get(id,EmptyTop),maps:get(id,More),now_ms())).

board_cups_and_eight_slot_fit_test()->
    Board=i(3,carved_game_board),{T0,_}=place(at(i(2,table)),Board),
    {T1,_}=place(T0,i(4,wooden_cup)),{T2,_}=place(T1,i(5,wooden_cup)),
    ?assertEqual(3,length(yonder_surface:items(T2))),
    ?assertMatch({error,_},plan(w([at(i(2,stone_plinth))]),p([Board]),1940,{item,maps:get(id,T0)})),
    Full=lists:foldl(fun(N,I)->{Next,_}=place(I,i(N,carved_die)),Next end,at(i(2,trestle_table)),lists:seq(10,17)),
    ?assertEqual(8,length(yonder_surface:items(Full))),
    ?assertMatch({error,<<"There is no clear space on that surface">>},plan(w([Full]),p([i(18,carved_die)]),1940,{item,maps:get(id,Full)})),
    ?assertEqual(9,length(yonder_expansion:render(Full,now_ms()))).

static_props_have_one_authored_part_test()->
    Types=[wooden_bowl,wooden_cup,clay_jar,clay_pitcher,serving_tray,ceramic_vase,wooden_plate,
           carved_hare,carved_deer,model_rowboat,heather_bundle,carved_game_board,carved_die,stone_owl,
           candle,candleholder,rushlight,clay_lamp,metal_lantern],
    lists:foreach(fun(T)->{Placed,_}=place(at(i(2,trestle_table)),i(3,T)),
        [{Part,_,_,0}]=yonder_surface:render_entries(Placed,now_ms()),
        ?assertEqual(T,element(1,Part)),?assertEqual(0.7952,element(3,Part)),
        ?assertEqual(2,length(yonder_expansion:render(Placed,now_ms()))) end,Types).

supported_lamp_reuses_finite_fuel_and_die_result_is_parent_owned_test()->
    Now=now_ms(),Lamp=(i(3,clay_lamp))#{fuel_ms=>1000,lit=>false,heat_tick=>Now},
    {Table,_}=place(at(i(2,table)),Lamp),Target=target(Table,Lamp),Player=p([i(5,fire_drill)]),
    ?assert(lists:keymember(403,1,yonder_expansion:actions(w([Table]),Player,Target))),
    {ok,Lighting}=plan(w([Table]),Player,403,Target),[{put,LitTable}]=maps:get(ground,Lighting),
    [Lit]=yonder_surface:items(LitTable),Started=maps:get(heat_tick,Lit),
    ?assertNotEqual(nomatch,binary:match(yonder_surface:examine(w([LitTable]),Player,Target),<<"go out very soon">>)),
    ?assertEqual(1000,yonder_surface:light_interval(LitTable,Started)),
    [{_,_,_,1000}]=yonder_surface:render_entries(LitTable,Started),
    ?assertEqual(1000,yonder_surface:light_interval(yonder_lock:payload(LitTable),Started)),
    {ok,Expired}=yonder_item:advance(LitTable,Started+1001,[]),
    ?assertEqual(0,yonder_surface:light_interval(Expired,Started+1001)),
    [{_,_,_,0}]=yonder_surface:render_entries(Expired,Started+1001),
    ?assertMatch({error,<<"Add fuel first">>},plan(w([Expired]),Player,403,Target)),
    Wax=p([(i(6,wax))#{weight=>0.1}]),{ok,Refill}=plan(w([Expired]),Wax,402,Target),
    [{put,Full}]=maps:get(ground,Refill),[Fueled]=yonder_surface:items(Full),
    ?assertEqual(yonder_hearths:fuel_capacity(clay_lamp),maps:get(fuel_ms,Fueled)),
    {DieTable,_}=place(at(i(20,table)),i(21,carved_die)),
    {ok,Rolled}=plan(w([DieTable]),p([]),1920,target(DieTable,i(21,carved_die))),
    ?assertEqual([],maps:get(inventory,maps:get(player,Rolled))),
    Logs=[Text||{log,Text}<-maps:get(messages,Rolled)],
    [Text]=Logs,?assertEqual(Text,maps:get(text,maps:get(die_roll_event,Rolled))),
    [{put,RolledTable}]=maps:get(ground,Rolled),[RolledDie]=yonder_surface:items(RolledTable),
    ?assert(maps:is_key(die_roll,RolledDie)),
    ?assertEqual(maps:get(id,DieTable),maps:get(id,RolledTable)).

payload_restore_and_atomic_place_take_test()->
    Table=at(i(2,table)),{ok,Cup}=yonder_water:fill(i(3,wooden_cup),fun()->maps:get(id,i(4,water)) end,now_ms()),
    [Water]=yonder_item:contents(Cup),P=p([Cup]),Actor=maps:get(entity_id,P),Id=maps:get(id,Table),Cid=maps:get(id,Cup),Wid=maps:get(id,Water),
    Rows=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        Id=>row(Id,item,null,yonder_transfer_pg:item_payload(Table)),
        Cid=>row(Cid,item,Actor,yonder_transfer_pg:item_payload(Cup)),
        Wid=>row(Wid,item,Cid,yonder_transfer_pg:item_payload(Water))},
    {ok,Plan}=plan(w([Table]),P,1940,{item,Id}),[{put,Placed}]=maps:get(ground,Plan),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows),
    ?assert(length(Locks)=<4),?assertEqual(length(Writes),length(lists:usort([maps:get(id,R)||{put,R}<-Writes]))),
    AfterRows=apply_writes(Writes,Rows),?assertEqual(Id,maps:get(container_id,maps:get(Cid,AfterRows))),
    ?assertEqual(Cid,maps:get(container_id,maps:get(Wid,AfterRows))),
    Recovered=restore(Id,AfterRows),?assertEqual(Placed,Recovered),
    ?assert(yonder_transfer_pg:item_matches(maps:get(payload,maps:get(Id,AfterRows)),Recovered)),
    AfterP=maps:get(player,Plan),{ok,Take}=plan(w([Recovered]),AfterP,1941,target(Recovered,Cup)),
    {ok,{mutate,_,_,_,_,_,_,TakeWrites,_}}=request(Take,AfterRows),
    TakenRows=apply_writes(TakeWrites,AfterRows),?assertEqual(Actor,maps:get(container_id,maps:get(Cid,TakenRows))),
    ?assertEqual(Cid,maps:get(container_id,maps:get(Wid,TakenRows))),
    ?assertNot(yonder_surface:occupied(restore(Id,TakenRows))),
    ?assertMatch({error,_},request(Take,Rows)).

parent_and_child_decay_spill_without_duplicates_test()->
    Now=now_ms(),Cup=(i(3,wooden_cup))#{contents=>[i(4,water)]},
    Table=at((i(2,table))#{surface_items=>#{0=>Cup},last_decay_ms=>Now,damage=>100}),
    ?assertEqual(gone,yonder_item:advance(Table,Now,[])),
    [Spilled]=yonder_burial_pg:decay_spills(Table,gone),
    ?assertEqual(maps:get(id,Cup),maps:get(id,Spilled)),?assertEqual(1,length(yonder_item:contents(Spilled))),
    DeadCup=Cup#{damage=>100,last_decay_ms=>Now},Live=at((i(2,table))#{surface_items=>#{0=>DeadCup}}),
    {ok,After}=yonder_item:advance(Live,Now,[]),?assertNot(yonder_surface:occupied(After)),
    Released=yonder_lock:released(Live,After,Now,[]),
    ?assertEqual([maps:get(id,i(4,water))],[maps:get(id,C)||C<-Released]),
    Rows=rows_tree(Table,null,#{}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=yonder_burial_pg:ground_decay(<<"world">>,1,<<"decay">>,crypto:hash(sha256,<<"decay">>),{Table,gone},Rows,[Spilled]),
    ?assert(lists:member({delete,maps:get(id,Table)},Writes)),
    Final=apply_writes(Writes,Rows),?assertEqual(null,maps:get(container_id,maps:get(maps:get(id,Cup),Final))),
    ?assertEqual(maps:get(id,Cup),maps:get(container_id,maps:get(maps:get(id,i(4,water)),Final))).

surface_protocol_conditional_tail_test()->
    Id=maps:get(id,i(2,table)),Child=maps:get(id,i(3,wooden_cup)),Target={12,3,0,0,Id,Child},
    Query={context_query,123,Target},
    ?assertEqual({ok,[Query],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Query))),
    {ok,[{command,_,0,{context_act,1941,Target}}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode_client({context_act,1941,Target})),
    {ok,[{context_act,1,Target}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode_client({context_act,1,Target})),
    ?assertEqual({surface_item,Id,3,Child},yonder_context:decode_target(Target)),
    ?assertMatch({error,_},yonder_proto:decode_frames(<<20:32/little,11:16/little,123:32/little,12,3:16/little,0:16,0,Id:64/little>>)),
    Table=at((i(2,table))#{surface_items=>#{3=>i(3,wooden_cup)}}),
    <<_:32/little,108:16/little,_Ground:31/binary,_Location:17/binary,2:16/little,
      _Parent:48/binary,445:16/little,_Floats:40/binary,12,3:16/little,0:16,0,Child:64/little,0:32/little>>=yonder_proto:encode({item_spawned,Table}),
    Chunk=#{x=>0,y=>0,tw=>1,th=>1,corners=>[{10,dirt},{10,dirt},{10,dirt},{10,dirt}],walls=>[],items=>[Table,at(i(8,rock))]},
    {ok,[{chunk_data,Decoded}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({chunk_data,Chunk})),
    ?assertEqual([Id,maps:get(id,i(8,rock))],[maps:get(id,C)||C<-maps:get(items,Decoded)]).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"surface">>,crypto:hash(sha256,<<"surface">>),Plan,Rows,#{}).
apply_writes(Writes,Rows)->lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R#{revision=>maps:get(revision,R,0)+1}};
    ({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes).
restore(Id,Rows)->R=maps:get(Id,Rows),#{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),
    Cs=[restore(Cid,Rows)||{Cid,CR}<-maps:to_list(Rows),maps:get(container_id,CR)=:=Id],
    yonder_lock:restore(Body#{id=>Id},yonder_transfer_pg:ordered_contents(maps:get(payload,R),Cs)).
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
