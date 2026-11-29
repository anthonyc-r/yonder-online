#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 Corners=maps:from_list([{{X,Y},{80,grass,0}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
 File=filename:join(Directory,"garden.ymap"),ok=yonder_map:save(File,#{width=>64,height=>64,spawn=>{31.5,10.5,0.0},corners=>Corners}),
 ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),H=3600000,{C,World}=get(fixture_pg),
 Can=item(watering_can,2.0),
 Player=yonder_player:new(<<"gardener">>,{31.5,10.5}),
 ok=fixture_pg:seed_player(Player#{inventory=>[Can],selected=>0,skills=>(maps:get(skills,Player))#{gardening=>80.0}}),
 {ok,Saved}=fixture_pg:load_player(<<"gardener">>),P=Saved#{id=>maps:get(entity_id,Saved)},Actor=maps:get(id,P),
 Genes=yonder_garden_genetics:new(garden_fixture),
 G=yonder_gardening:new(daisy,Genes,80.0,Now-48*H),
 Pot=(at(item(flower_pot,20.0),31,10))#{soil=>true,garden=>G},Id=maps:get(id,Pot),ok=fixture_pg:save_ground_item(Pot),
 W=#{width=>64,height=>64,corners=>Corners,walls=>#{},items=>#{Id=>Pot}},
 Wet=W#{corners=>maps:map(fun(_,{_,M,R})->{-10,M,R} end,Corners)},
 {ok,Fill}=yonder_expansion:plan(Wet,P,901,{tile,31,10},Now,fun fixture_pg:next_item_id/0,success),
 commit(Fill),FilledPlayer=maps:get(player,Fill),
 {ok,FilledStored}=fixture_pg:load_player(<<"gardener">>),
 [FilledCan]=maps:get(inventory,FilledStored),[StoredWater]=yonder_item:contents(FilledCan),
 water=maps:get(type,StoredWater),1.0=yonder_item:weight(StoredWater),100.0=maps:get(quality,StoredWater),
 3.0=yonder_item:weight(FilledCan),
 WaterId=maps:get(id,StoredWater),CanId=maps:get(id,FilledCan),
 {ok,Active}=yonder_water:activate(W,FilledPlayer#{open_container=>CanId},WaterId),
 ActivatePlan=(yonder_economy:plan(FilledPlayer,Active,[]))#{expansion=>true},commit(ActivatePlan),
 {ok,ActiveStored}=fixture_pg:load_player(<<"gardener">>),
 {CanId,WaterId}=maps:get(selected_water,ActiveStored),
 Claim=#{kind=>settlement,id=>9999,parent=>0,x=>31,y=>10,radius=>10,dissolved=>false,outlaw=>false},
 ok=yonder_civic_pg:save(C,World,Claim),
 %% A visitor's helpful care changes plant/tool/skill atomically and never incurs crime.
 {ok,Water}=yonder_expansion:plan(W,Active,903,{item,Id},Now,fun fixture_pg:next_item_id/0,success),commit(Water),
 {ok,WateredStored}=fixture_pg:load_player(<<"gardener">>),
 [UsedCan]=maps:get(inventory,WateredStored),[RemainingWater]=yonder_item:contents(UsedCan),
 0.9=yonder_item:weight(RemainingWater),
 true=maps:get(id,StoredWater)=:=maps:get(id,RemainingWater),
 0=maps:get(alignment,yonder_civic_pg:get(C,World,person,Actor)),
 [{put,Watered}]=maps:get(ground,Water),WateredPlayer=maps:get(player,Water),W1=W#{items=>#{Id=>Watered}},
 {error,_}=yonder_transfer:take_carried(WateredPlayer,CanId,WaterId),
 {ok,Drain}=yonder_water:drain(W,WateredPlayer,{contained,WaterId}),commit(Drain),P1=maps:get(player,Drain),
 {ok,DrainedStored}=fixture_pg:load_player(<<"gardener">>),[EmptyCan]=maps:get(inventory,DrainedStored),
 []=yonder_item:contents(EmptyCan),none=maps:get(selected_water,DrainedStored),
 {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,World,WaterId}),
 {error,_}=yonder_expansion:plan(W1,P1,903,{item,Id},Now,fun fixture_pg:next_item_id/0,success),
 %% Two independently planned harvests compete for the same durable parent revision.
 {ok,Harvest}=yonder_expansion:plan(W1,P1,906,{item,Id},Now,fun fixture_pg:next_item_id/0,success),
 {ok,Other}=yonder_expansion:plan(W1,P1,906,{item,Id},Now,fun fixture_pg:next_item_id/0,success),
 Q=project(Harvest),Q2=project(Other),
 {ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),
 {error,_}=yonder_pg:execute(C,Q2),
 true=maps:get(alarm_until,yonder_civic_pg:get(C,World,settlement,9999))>Now,
 -5=maps:get(alignment,yonder_civic_pg:get(C,World,person,Actor)),
 [{put,Picked}]=maps:get(ground,Harvest),P2=maps:get(player,Harvest),
 %% Membership is read at commit, after the action was planned.
 {ok,Clear}=yonder_expansion:plan(W#{items=>#{Id=>Picked}},P2,911,{item,Id},Now,fun fixture_pg:next_item_id/0,success),
 QC=project(Clear),Person=yonder_civic_pg:get(C,World,person,Actor),
 ok=yonder_civic_pg:save(C,World,Person#{parent=>9999}),
 {ok,_,committed}=yonder_pg:execute(C,QC),-5=maps:get(alignment,yonder_civic_pg:get(C,World,person,Actor)),
 %% Leaving after planning makes a successful destructive change unlawful.
 P3=maps:get(player,Clear),Pot2=Pot#{id=>fixture_pg:next_item_id()},Id2=maps:get(id,Pot2),
 ok=fixture_pg:save_ground_item(Pot2),
 {ok,Vandal}=yonder_expansion:plan(W#{items=>#{Id2=>Pot2}},P3,911,{item,Id2},Now,fun fixture_pg:next_item_id/0,success),
 QV=project(Vandal),Member=yonder_civic_pg:get(C,World,person,Actor),
 ok=yonder_civic_pg:save(C,World,Member#{parent=>0}),
 {ok,_,committed}=yonder_pg:execute(C,QV),{ok,_,replayed}=yonder_pg:execute(C,QV),
 -20=maps:get(alignment,yonder_civic_pg:get(C,World,person,Actor)),
 %% Dissolving a claim before commit makes the garden public immediately.
 Pot3=Pot#{id=>fixture_pg:next_item_id()},Id3=maps:get(id,Pot3),ok=fixture_pg:save_ground_item(Pot3),
 {ok,Public}=yonder_expansion:plan(W#{items=>#{Id3=>Pot3}},maps:get(player,Vandal),911,{item,Id3},Now,fun fixture_pg:next_item_id/0,success),
 QP=project(Public),ok=yonder_civic_pg:save(C,World,Claim#{dissolved=>true,due=>9223372036854775807}),
 {ok,_,committed}=yonder_pg:execute(C,QP),-20=maps:get(alignment,yonder_civic_pg:get(C,World,person,Actor)),
 %% Moving through container persistence keeps the exact genome and timestamps.
 Flower=lists:last(maps:get(inventory,P2)),Genes=maps:get(genes,maps:get(plant_material,Flower)),
 {ok,FlowerRow}=yonder_pg:execute(C,{get_entity,World,maps:get(id,Flower)}),
 #{item:=LoadedFlower}=binary_to_term(maps:get(payload,FlowerRow),[safe]),
 Genes=maps:get(genes,maps:get(plant_material,LoadedFlower)),
 %% Real lifecycle wake-ups restore established collision after offline time.
 Hedge=(at(item(box_hedge,1.0),60,60))#{fixed=>true,edge=>{h,60,60},slot=>{edge,{h,60,60}},
 garden=>yonder_gardening:new(box,Genes,80.0,Now-49*H),
 construction=>#{type=>box_hedge,progress=>0,required=>1,quality=>80.0,damage=>0,last_decay_ms=>Now}},
 ok=fixture_pg:save_ground_item(Hedge),HedgeId=maps:get(id,Hedge),
 {ok,_}=epgsql:equery(C,"UPDATE yonder_lifecycle_jobs SET due_at=clock_timestamp()-interval '1 second' WHERE world_id=$1 AND entity_id=$2",[World,HedgeId]),
 application:set_env(yonder,map_file,File),application:set_env(yonder,starter_refuge,disabled),
 {ok,Sup}=yonder_sup:start_link(),
 try wait_hedge(C,World,HedgeId,100)
 after unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end,
 fixture_pg:close(),{ok,C2}=epgsql:connect(yonder_db_config:connection()),
 #{alignment:= -20}=yonder_civic_pg:get(C2,World,person,Actor),epgsql:close(C2),
 io:format("PASS gardening atomic care, competing harvest, replay, membership commit, genome storage, offline hedge collision and restart~n").
wait_hedge(_,_,_,0)->error(garden_lifecycle_timeout);
wait_hedge(C,W,Id,N)->
 {ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),#{item:=I}=binary_to_term(maps:get(payload,R),[safe]),
 case maps:get(progress,maps:get(construction,I)) of 1->ok;_->timer:sleep(100),wait_hedge(C,W,Id,N-1) end.

item(T,Kg) -> yonder_item:new(fixture_pg:next_item_id(),T,80.0,Kg).
at(I,X,Y) -> I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
action(T) -> [A|_]=[A||#{action:=A,product:=P}<-yonder_catalogue:recipes(),P=:=T],A.
commit(Plan)->{C,_}=get(fixture_pg),{ok,_,committed}=yonder_pg:execute(C,project(Plan)),ok.
project(Plan) ->
 {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(entity_id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
 Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan)]++[I||{_,I}<-maps:get(read_ground,Plan,[])],
 Rows=(rows(Is))#{A=>PR},
 {ok,Q}=yonder_civic_actions:decorate(yonder_expansion_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Rows,#{}),Plan),Q.
rows(Is) ->
 {C,W}=get(fixture_pg),Ids=lists:usort(lists:append([ids(I)||I<-Is])),
 maps:from_list([{Id,case yonder_pg:execute(C,{get_entity,W,Id}) of {ok,R}->R;not_found->absent end}||Id<-Ids]).
ids(I)->[maps:get(id,I)|lists:append([ids(C)||C<-yonder_item:contents(I)])].
uuid()-><<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).
