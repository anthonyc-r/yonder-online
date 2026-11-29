-module(yonder_well_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
id(N) when is_integer(N)->yonder_identity:entity(item,N);
id(I)->maps:get(id,I).
i(N,T)->yonder_item:new(id(N),T,80.0).
p(Is)->(yonder_player:new(<<"well builder">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
w(Is)->#{width=>32,height=>32,walls=>#{},items=>maps:from_list([{id(I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)])}.
well(Now,Kg)->Water=(i(3,water))#{weight=>Kg,quality=>100.0,last_decay_ms=>Now},
    (i(2,well))#{fixed=>true,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,last_decay_ms=>Now,
        contents=>[Water],well=>#{progress=>10,complete=>true,water_id=>id(Water),refill_at=>Now,revision=>0}}.
ground(Plan,Id)->[I]=[I||{put,I}<-maps:get(ground,Plan),id(I)=:=Id],I.
carried(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.
weight(P,T)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=T]).

construction_uses_ten_bricks_mortar_timed_work_and_cannot_use_partial_site_test()->
    Now=now_ms(),P=p([i(1,mallet),(i(4,brick))#{weight=>200.0},(i(5,mortar))#{weight=>10.0}]),
    ?assertEqual(3,yonder_expansion:group(2154)),?assert(yonder_context:duration_ms(2154,P)>0),
    ?assert(yonder_condition:is_strenuous(2154)),
    ?assert(lists:keymember(2154,1,yonder_expansion:actions(w([]),p([i(1,mallet)]),{tile,10,10}))),
    {ok,First}=yonder_expansion:plan(w([]),P,2154,{tile,10,10},Now,fun()->id(2) end,success),
    Initial=ground(First,id(2)),?assertNot(yonder_well:complete(Initial)),
    ?assertNot(yonder_item:is_container(Initial)),?assertEqual(0,yonder_fluids:capacity(Initial)),
    ?assertEqual(180.0,weight(maps:get(player,First),brick)),
    ?assertEqual([],yonder_well:actions(w([Initial]),P,{tile,10,10})),
    {Finished,After}=lists:foldl(fun(_,{Well,Builder})->
        {ok,Next}=yonder_expansion:plan(w([Well]),Builder,2155,{item,id(Well)},Now,fun()->id(3) end,success),
        {ground(Next,id(Well)),maps:get(player,Next)}
    end,{Initial,maps:get(player,First)},lists:seq(2,10)),
    ?assert(yonder_well:complete(Finished)),?assert(yonder_item:is_container(Finished)),
    ?assertEqual(100000000,yonder_fluids:volume(Finished)),?assertEqual(0,weight(After,brick)),?assertEqual(0,weight(After,mortar)),
    ?assertEqual([],yonder_well:actions(w([Finished]),After,{item,id(Finished)})),
    ?assertMatch({error,_},yonder_transfer:take_ground(w([Finished]),After,Finished)),
    {ok,Tool}=yonder_player:selected_item(After),?assert(yonder_item:damage(Tool)>0),
    ?assert(maps:get(construction,maps:get(skills,After))>maps:get(construction,maps:get(skills,P))).

construction_failures_and_placement_are_authoritative_test()->
    Now=now_ms(),P=p([i(1,mallet),(i(4,brick))#{weight=>20.0},i(5,mortar)]),
    {ok,Failed}=yonder_expansion:plan(w([]),P,2154,{tile,10,10},Now,fun()->id(2) end,fail),
    ?assertEqual([],maps:get(ground,Failed)),?assertEqual(20.0,weight(maps:get(player,Failed),brick)),
    ?assert(yonder_item:damage(carried(Failed,id(4)))>0),
    {error,Missing}=yonder_expansion:check(w([]),p([i(1,mallet)]),2154,{tile,10,10}),
    ?assertNotEqual(nomatch,binary:match(Missing,<<"brick">>)),?assertNotEqual(nomatch,binary:match(Missing,<<"20">>)),
    [?assertEqual([],yonder_well:actions(w([]),Bad,{tile,10,10}))||Bad<-[p([]),P#{mine_cell=>1}]],
    ?assertEqual([],yonder_well:actions(w([]),P,{tile,30,30})),
    Wet=(w([]))#{corners=>maps:from_list([{{X,Y},{-10,dirt,0}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)])},
    ?assertEqual([],yonder_well:actions(Wet,P,{tile,10,10})).

empty_reservoir_refills_offline_deterministically_without_new_identity_test()->
    Now=now_ms(),Empty=well(Now,0.0),?assertEqual([],yonder_fluids:view(Empty)),
    {ok,Minute}=yonder_item:advance(Empty,Now+60000),
    ?assertEqual(1000000,yonder_fluids:volume(Minute)),?assertEqual(id(3),id(hd(yonder_item:contents(Minute)))),
    Steps=lists:foldl(fun(N,Well)->{ok,Next}=yonder_item:advance(Well,Now+N*1000),Next end,Empty,lists:seq(1,60)),
    ?assertEqual(yonder_fluids:volume(Minute),yonder_fluids:volume(Steps)),
    ?assertEqual(Minute,yonder_well:evolve(Minute,Now+60000)),
    ?assertEqual(yonder_fluids:volume(Minute),yonder_fluids:volume(yonder_well:evolve(Minute,Now))),
    {ok,Full}=yonder_item:advance(Empty,Now+60000000),?assertEqual(100000000,yonder_fluids:volume(Full)),
    {ok,Drained}=yonder_water:drain(w([Full]),(p([]))#{open_container=>id(2),selected_water=>{id(2),id(3)}},{contained,id(3)}),
    Left=ground(Drained,id(2)),?assertEqual(0,yonder_fluids:volume(Left)),
    ?assertEqual(none,maps:get(selected_water,maps:get(player,Drained))),
    ?assertEqual(0,yonder_fluids:volume(yonder_well:evolve(Left,Now+60000000))),
    ?assertEqual(1000000,yonder_fluids:volume(yonder_well:evolve(Left,Now+60060000))).

draw_and_drag_exhaust_water_without_deleting_reservoir_or_exceeding_capacity_test()->
    Now=now_ms(),Well=well(Now,0.5),Cup=i(4,wooden_bucket),P=p([Cup]),
    {ok,Draw}=yonder_serving:draw(w([Well]),P,{item,id(Well)},Now,fun()->id(5) end),
    Empty=ground(Draw,id(Well)),?assertEqual(0,yonder_fluids:volume(Empty)),
    ?assertEqual(500000,yonder_fluids:volume(carried(Draw,id(Cup)))),?assertEqual(id(3),id(hd(yonder_item:contents(Empty)))),
    ?assertEqual([],yonder_fluids:view(Empty)),
    ?assertMatch({error,_},yonder_serving:draw(w([Empty]),P,{item,id(Well)},Now,fun()->id(6) end)),
    {ok,Drag}=yonder_fluids:plan(w([Empty]),P,id(Well),id(Cup),water,fun()->id(7) end,Now+60000),
    ?assertEqual(1000000,yonder_fluids:volume(carried(Drag,id(Cup)))),
    ?assertEqual(0,yonder_fluids:volume(ground(Drag,id(Well)))),
    ?assertNot(yonder_water:can_store(Well,i(8,rock))),?assertNot(yonder_water:can_store(Well,(i(8,water))#{weight=>100.0})),
    ?assertMatch({error,_},yonder_fluids:plan(w([Well]),P#{x=>30.0},id(Well),id(Cup),water,fun()->id(7) end,Now)),
    Trap=(i(9,trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+60000}},
    ?assertMatch({error,<<"Open the container first">>},yonder_fluids:plan(w([Well#{fitted_trap=>Trap}]),P,id(Well),id(Cup),water,fun()->id(7) end,Now)).

reservoir_cannot_be_taken_as_an_item_or_moved_by_batch_transfer_test()->
    Now=now_ms(),Well=well(Now,1.0),Cup=i(4,wooden_bucket),P=(p([Cup]))#{open_container=>id(Well)},
    ?assertMatch({error,<<"Water must stay in a container">>},yonder_transfer:take_stored(w([Well]),P,Well,id(3))),
    [?assertMatch({error,<<"Water must stay in a container">>},yonder_container_batch:plan(w([Well]),P,id(Well),To,[id(3)],Now))||To<-[0,id(Cup)]],
    ?assertMatch({error,_},yonder_fluids:plan(w([Well]),P,id(3),id(Cup),water,fun()->id(7) end,Now)).

drink_tolerates_refill_but_rejects_other_withdrawals_test()->
    Now=now_ms(),Well=well(Now,1.0),P0=p([]),P=P0#{condition=>(maps:get(condition,P0))#{thirst=>80.0}},
    {ok,water,Cons,_}=yonder_drinking:start(w([Well]),P,{item,id(Well)},Now),
    {ok,Plan,NextCons}=yonder_drinking:step(w([Well]),P,Cons,1.0,Now+1000),
    Next=ground(Plan,id(Well)),?assert(yonder_fluids:volume(Next)<1016666),
    Used=(80.0-maps:get(thirst,maps:get(condition,maps:get(player,Plan))))/maps:get(hydration_per_kg,Cons),
    ?assert(abs(yonder_water:volume(Next)-(1.016666-Used))<0.000001),
    ?assertMatch({ok,_,_},yonder_drinking:step(w([Next]),maps:get(player,Plan),NextCons,1.0,Now+2000)),
    ?assertMatch({error,<<"That water has changed">>},yonder_drinking:step(w([Next]),P,Cons,1.0,Now+2000)).

empty_refill_commits_as_existing_child_and_rejects_stale_storage_test()->
    Now=now_ms(),Empty=well(Now,0.0),{ok,Full}=yonder_item:advance(Empty,Now+60000),
    Rows=rows_tree(Empty,null,#{}),Op = <<"well refill">>,Hash=crypto:hash(sha256,Op),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_burial_pg:ground_decay(<<"world">>,1,Op,Hash,{Empty,Full},Rows),
    ?assertEqual(2,length(Locks)),?assertEqual([id(2),id(3)],lists:sort([maps:get(id,R)||{put,R}<-Writes])),
    [WaterRow]=[R||{put,R}<-Writes,maps:get(id,R)=:=id(3)],?assertEqual(id(2),maps:get(container_id,WaterRow)),
    Bad=(maps:get(id(3),Rows))#{payload=>yonder_transfer_pg:item_payload((hd(yonder_item:contents(Empty)))#{weight=>0.1})},
    ?assertMatch({error,_},yonder_burial_pg:ground_decay(<<"world">>,1,Op,Hash,{Empty,Full},Rows#{id(3)=>Bad})).

rows_tree(I,Parent,Rows)->Id=id(I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>#{id=>Id,kind=>item,container_id=>Parent,payload=>yonder_transfer_pg:item_payload(I),revision=>1,owner_epoch=>1,
        region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}},yonder_lock:children(I)).
