#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 Corners=maps:from_list([{{X,Y},{80,dirt,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
 File=filename:join(Directory,"expansion.ymap"),ok=yonder_map:save(File,#{width=>64,height=>64,spawn=>{31.5,10.5,0.0},corners=>Corners}),
 ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),
 Metal=yonder_metal:stamp(item(metal,2.0),1200.0,Now),Mallet=item(mallet,1.1),Planks=item(plank,20.0),Nails=item(small_nail,0.2),
 Builder=yonder_player:new(<<"builder">>,{31.5,10.5}),
 P0=Builder#{inventory=>[Metal,Mallet,Planks,Nails],selected=>0,skills=>(maps:get(skills,Builder))#{construction=>8.0}},ok=fixture_pg:seed_player(P0),
 {ok,Saved}=fixture_pg:load_player(<<"builder">>),P=Saved#{id=>maps:get(entity_id,Saved)},
 Anvil=at(item(small_anvil,1.0),31,10),Chest=at(item(chest,20.0),31,10),
 ok=fixture_pg:save_ground_item(Anvil),ok=fixture_pg:save_ground_item(Chest),
 W=#{width=>64,height=>64,corners=>Corners,walls=>#{},items=>#{maps:get(id,Anvil)=>Anvil,maps:get(id,Chest)=>Chest}},
 {ok,Craft}=yonder_expansion:plan(W,P,action(small_nail),{item,maps:get(id,Anvil)},Now,fun fixture_pg:next_item_id/0,success),
 Q=project(Craft),{C,World}=get(fixture_pg),
 {ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),
 P1=maps:get(player,Craft),Produced=lists:last(maps:get(inventory,P1)),0.02=yonder_item:weight(Produced),
 {ok,Put}=yonder_container:store(W,P1,maps:get(id,Chest),maps:get(id,Metal),Now),
 {ok,_,committed}=yonder_pg:execute(C,project(Put)),
 [{put,Loaded}]=maps:get(ground,Put),[Stored]=yonder_item:contents(Loaded),true=maps:get(id,Metal)=:=maps:get(id,Stored),
 %% The expansion projector preserves one identity across a parent change.
 {ok,StoredRow}=yonder_pg:execute(C,{get_entity,World,maps:get(id,Stored)}),true=maps:get(id,Chest)=:=maps:get(container_id,StoredRow),
 Hurt=Loaded#{damage=>100},ok=fixture_pg:save_ground_item(Hurt),
 Rows=rows([Hurt]),Op=uuid(),Hash=crypto:hash(sha256,<<"spill">>),
 {ok,Spill}=yonder_burial_pg:ground_decay(World,1,Op,Hash,{Hurt,gone},Rows),
 {ok,_,committed}=yonder_pg:execute(C,Spill),
 {ok,Spilled}=yonder_pg:execute(C,{get_entity,World,maps:get(id,Stored)}),null=maps:get(container_id,Spilled),
 %% A two-chunk plan is represented by one durable identity and both footprints.
 P2=(maps:get(player,Put))#{selected=>0},
 {ok,Start}=yonder_expansion:plan(W,P2,410,{tile,31,10},Now,fun fixture_pg:next_item_id/0,success),commit(Start),
 [{put,Plan}]=maps:get(ground,Start),W1=W#{items=>(maps:get(items,W))#{maps:get(id,Plan)=>Plan}},
 {ok,Add}=yonder_expansion:plan(W1,maps:get(player,Start),411,{tile,32,10},Now,fun fixture_pg:next_item_id/0,success),commit(Add),
 {ok,Page}=yonder_pg:execute(C,{object_page,World,1,1,0,surface,any,0,128,65536}),
 true=lists:any(fun(R)->maps:get(id,R)=:=maps:get(id,Plan) end,maps:get(rows,Page)),
 %% Competing plans fail the durable footprint constraint without partial writes.
 Duplicate=Plan#{id=>fixture_pg:next_item_id()},
 Conflict=(yonder_economy:plan(maps:get(player,Add),maps:get(player,Add),[]))#{expansion=>true,expected_ground=>[{maps:get(id,Duplicate),absent}],ground=>[{put,Duplicate}]},
 {error,_}=yonder_pg:execute(C,project(Conflict)),
 projection_cleanup_checks(C,World,maps:get(id,Plan)),
 burning_checks(Now),
 live_checks(File,Now),
 io:format("PASS expansion atomic crafting, replay, storage, spill, footprints, live timers and lifecycle catch-up~n"),fixture_pg:close().
live_checks(File,Now) ->
 application:set_env(yonder,map_file,File),
 Live=(yonder_player:new(<<"live_builder">>,{10.5,10.5}))#{inventory=>[item(shovel,1.2)],selected=>0},ok=fixture_pg:seed_player(Live),
 Child=(item(rock,0.2))#{damage=>37},Expired=(item(chest,20.0))#{damage=>100,contents=>[Child]},
 DecayPlayer=(yonder_player:new(<<"decay_builder">>,{11.5,10.5}))#{inventory=>[Expired],selected=>0},ok=fixture_pg:seed_player(DecayPlayer),
 Ore=(item(iron_ore,20.0))#{loaded_at=>Now-600000,batch_skill=>100.0,batch_seed=>1234},
 Fire=(at(item(furnace,20.0),60,60))#{lit=>true,heat_tick=>Now-600000,temperature=>20.0,fuel_ms=>1200000,contents=>[Ore]},
 Crop=(at(item(wheat_crop,0.2),61,60))#{fixed=>true,crop=>wheat,planted_at=>Now-43200000,crop_at=>Now-43200000,crop_damage=>0.0,seed_quality=>80.0},
 ok=fixture_pg:save_ground_item(Fire),ok=fixture_pg:save_ground_item(Crop),
 {C,W}=get(fixture_pg),{ok,_}=epgsql:equery(C,"UPDATE yonder_lifecycle_jobs SET due_at=clock_timestamp()-interval '1 second' WHERE world_id=$1 AND kind=20",[W]),
 {ok,Sup}=yonder_sup:start_link(),
 try
  {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),<<"live_builder">>),
  DecaySession=spawn(fun()->receive stop->ok end end),
  {ok,_,_,_,_,_,_,_}=yonder_world:join(DecaySession,<<"decay_builder">>),
  {ok,ChildRow}=yonder_pg:execute(C,{get_entity,W,maps:get(id,Child)}),null=maps:get(container_id,ChildRow),
  #{item:=ChildBody}=binary_to_term(maps:get(payload,ChildRow),[safe]),37=maps:get(damage,ChildBody),DecaySession!stop,
  %% An invalid client intent is rejected before timer admission.
  {error,_}=yonder_world:context_act(Id,426,{1,10,10,0,0}),
  {ok,_}=yonder_world:context_act(Id,423,{1,10,10,0,0}),
  sys:replace_state(yonder_world,fun(State)->{value,Seed}=lists:search(fun(N)->rand:seed(exsplus,{N,2,3}),rand:uniform()<0.001 end,lists:seq(1,10000)),rand:seed(exsplus,{Seed,2,3}),{noreply,Next}=yonder_world:handle_info({action_complete,Id,1},State),Next end),
  receive {push,{action_done,423,0}}->ok after 10000->error(expansion_timer_timeout) end,
  %% Cancellation invalidates the timer token and leaves the second tile untouched.
  {ok,_}=yonder_world:context_act(Id,423,{1,11,10,0,0}),
  {ok,_}=yonder_world:context_act(Id,0,{1,11,10,0,0}),
  sys:replace_state(yonder_world,fun(State)->{noreply,Next}=yonder_world:handle_info({action_complete,Id,2},State),Next end),
  wait_lifecycle(C,W,maps:get(id,Fire),maps:get(id,Crop),100),
  {_,_,Ground}=fixture_pg:load_world(),[Packed]=[I||I<-maps:values(Ground),maps:get(type,I)=:=packed_dirt],10=maps:get(tile_x,Packed)
 after unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end.
wait_lifecycle(_,_,_,_,0)->error(lifecycle_catchup_timeout);
wait_lifecycle(C,W,F,Crop,N)->
 {ok,FR}=yonder_pg:execute(C,{get_entity,W,F}),{ok,CR}=yonder_pg:execute(C,{get_entity,W,Crop}),
 #{item:=CB}=binary_to_term(maps:get(payload,CR),[safe]),
 #{contents_order:=[Ore]}=binary_to_term(maps:get(payload,FR),[safe]),
 {ok,OR}=yonder_pg:execute(C,{get_entity,W,Ore}),#{item:=OB}=binary_to_term(maps:get(payload,OR),[safe]),
 case maps:get(type,OB)=:=metal andalso maps:get(crop_damage,CB)>=24.0 of true->ok;false->timer:sleep(100),wait_lifecycle(C,W,F,Crop,N-1) end.

item(T,Kg) -> yonder_item:new(fixture_pg:next_item_id(),T,80.0,Kg).
at(I,X,Y) -> I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
action(T) -> [A|_]=[A||#{action:=A,product:=P}<-yonder_catalogue:recipes(),P=:=T],A.
commit(Plan)->{C,_}=get(fixture_pg),{ok,_,committed}=yonder_pg:execute(C,project(Plan)),ok.
project(Plan) ->
 {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(entity_id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
 Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan)]++[I||{_,I}<-maps:get(read_ground,Plan,[])],
 Rows=(rows(Is))#{A=>PR},
 {ok,Q}=yonder_expansion_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Rows,#{}),Q.
rows(Is) ->
 {C,W}=get(fixture_pg),Ids=lists:usort(lists:append([ids(I)||I<-Is])),
 maps:from_list([{Id,case yonder_pg:execute(C,{get_entity,W,Id}) of {ok,R}->R;not_found->absent end}||Id<-Ids]).
ids(I)->[maps:get(id,I)|lists:append([ids(C)||C<-yonder_item:contents(I)])].
uuid()-><<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).

%% Fire damage uses normal item condition, and removes children in the same
%% bounded decay commit. Restart/replay cannot restore burned documents.
burning_checks(Now)->
 {C,W}=get(fixture_pg),
 Note=(item(trade_contract,0.005))#{document=>#{pages=>1,characters=>10}},
 Letter=(item(paper,0.005))#{document=>#{pages=>1,characters=>10}},
 Book=(item(book,0.13))#{document=>#{pages=>2,characters=>20}},
 Stone=item(rock,1),
 Fire=(at(item(furnace,20),20,20))#{lit=>true,heat_tick=>Now,temperature=>500.0,fuel_ms=>600000,contents=>[Note,Letter,Book,Stone]},
 ok=fixture_pg:save_ground_item(Fire),
 {ok,Half}=yonder_item:settle(Fire,Now+30000),
 50=yonder_item:damage(hd(yonder_item:contents(Half))),
 {ok,HalfQ}=yonder_burial_pg:ground_decay(W,1,uuid(),crypto:hash(sha256,<<"half burn">>),{Fire,Half},rows([Fire])),
 {ok,_,committed}=yonder_pg:execute(C,HalfQ),
 {_,_,Loaded}=fixture_pg:load_world(),Restored=maps:get(maps:get(id,Fire),Loaded),
 {ok,Burned}=yonder_item:settle(Restored,Now+60000),
 [Remaining]=yonder_item:contents(Burned),rock=maps:get(type,Remaining),
 {ok,Q}=yonder_burial_pg:ground_decay(W,1,uuid(),crypto:hash(sha256,<<"burn">>),{Restored,Burned},rows([Restored])),
 {ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),
 lists:foreach(fun(I)->{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,maps:get(id,I)}) end,[Note,Letter,Book]),
 {_,_,After}=fixture_pg:load_world(),[#{type:=rock}]=yonder_item:contents(maps:get(maps:get(id,Fire),After)),ok.

%% Losing structural/timed state clears all three projections together; a
%% failed economic transaction restores them together, including its due work.
projection_cleanup_checks(C,W,Id)->
 {ok,Row}=yonder_pg:execute(C,{get_entity,W,Id}),
 Counts=projection_counts(C,W,Id),{Claims,Footprints,0}=Counts,
 true=Claims>0,true=Footprints>0,
 {ok,_,_}=epgsql:squery(C,"BEGIN"),
 try
  {ok,_,[{Id}]}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,Id]),
  {ok,1}=epgsql:equery(C,"INSERT INTO yonder_lifecycle_jobs(world_id,entity_id,kind,due_at,revision,payload) VALUES($1,$2,20,clock_timestamp(),1,$3)",[W,Id,<<>>]),
  ok=yonder_expansion_storage:update(C,W,Row#{payload=>term_to_binary(#{item=>#{}})}),
  {0,0,0}=projection_counts(C,W,Id)
 after {ok,_,_}=epgsql:squery(C,"ROLLBACK") end,
 Counts=projection_counts(C,W,Id),
 {ok,_,_}=epgsql:squery(C,"BEGIN"),
 try
  {ok,_,[{Id}]}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,Id]),
  {ok,1}=epgsql:equery(C,"INSERT INTO yonder_print_source VALUES($1,$2,1,$3)",[W,Id,<<>>]),
  {ok,1}=epgsql:equery(C,"INSERT INTO yonder_vessels VALUES($1,$2,0,0,0,0,0,true,0,1)",[W,Id]),
  {ok,1}=epgsql:equery(C,"INSERT INTO yonder_vessel_members VALUES($1,$2,$2,2,0,0,0,0)",[W,Id]),
  ok=yonder_expansion_storage:remove(C,W,Id),
  {0,0,0}=projection_counts(C,W,Id),
  {ok,_,[{0,0,0}]}=epgsql:equery(C,"SELECT (SELECT count(*) FROM yonder_print_source WHERE world_id=$1 AND press_id=$2),"
   "(SELECT count(*) FROM yonder_vessels WHERE world_id=$1 AND entity_id=$2),"
   "(SELECT count(*) FROM yonder_vessel_members WHERE world_id=$1 AND entity_id=$2)",[W,Id])
 after {ok,_,_}=epgsql:squery(C,"ROLLBACK") end,
 Counts=projection_counts(C,W,Id),ok.
projection_counts(C,W,Id)->
 {ok,_,[Counts]}=epgsql:equery(C,"SELECT (SELECT count(*) FROM yonder_construction_claims WHERE world_id=$1 AND entity_id=$2),"
  "(SELECT count(*) FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=$2),"
  "(SELECT count(*) FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20)",[W,Id]),Counts.
