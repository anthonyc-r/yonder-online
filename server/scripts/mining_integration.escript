#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 application:set_env(yonder,mining,#{enabled=>true}),
 Corners=maps:from_list([{{X,Y},{1000,rock,1000}}||X<-lists:seq(0,512),Y<-lists:seq(0,64)]),
 File=filename:join(Directory,"mining.ymap"),ok=yonder_map:save(File,#{width=>512,height=>64,spawn=>{255.5,10.5,0.0},corners=>Corners}),
 ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),
 P1=seed(<<"alice">>),P2=seed(<<"bob">>),
 Source=cell(fixture_pg:next_item_id(),255,10,0,Now),Ore=cell(fixture_pg:next_item_id(),256,10,20,Now),
 ok=fixture_pg:save_ground_item(Source),ok=fixture_pg:save_ground_item(Ore),
 Sid=maps:get(id,Source),Oid=maps:get(id,Ore),
 W=#{width=>512,height=>64,corners=>Corners,items=>#{Sid=>Source,Oid=>Ore},geology=>{<<"fixture">>,fun(_,_) ->100.0 end}},
 {ok,A0}=yonder_mining:plan(W,P1#{mine_cell=>Sid,floor_z=>90.0},701,{mine,Sid,1},Now,fun fixture_pg:next_item_id/0),
 {ok,B0}=yonder_mining:plan(W,P2#{mine_cell=>Sid,floor_z=>90.0},701,{mine,Sid,1},Now,fun fixture_pg:next_item_id/0),
 %% The regional final-action gateway prepares Mind in the same outcome.
 A=yonder_mind:complete(A0,#{kind=>job}),B=yonder_mind:complete(B0,#{kind=>job}),
 QA=project(A),QB=project(B),{C,World}=get(fixture_pg),
 %% Fail inside the durable transaction, then retry its unchanged command ID.
 {ok,_,_}=epgsql:squery(C,"CREATE FUNCTION mining_test_failure() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected mining transaction failure'; END $$"),
 {ok,_,_}=epgsql:squery(C,"CREATE TRIGGER mining_test_failure BEFORE UPDATE ON yonder_entities FOR EACH ROW EXECUTE FUNCTION mining_test_failure()"),
 {error,_}=yonder_pg:execute(C,QA),
 {ok,Unmined}=yonder_pg:execute(C,{get_entity,World,Oid}),
 #{item:=#{mining:=#{remaining:=20,status:=solid}}}=binary_to_term(maps:get(payload,Unmined),[safe]),
 {ok,BeforeRetry}=fixture_pg:load_player(<<"alice">>),
 true=mind(BeforeRetry)=:=mind(P1),
 []=[I||I<-maps:get(inventory,BeforeRetry),maps:get(type,I)=:=iron_ore],
 {ok,_,_}=epgsql:squery(C,"DROP TRIGGER mining_test_failure ON yonder_entities"),
 Results=race([{<<"alice">>,QA},{<<"bob">>,QB}]),
 [{Winner,{ok,Receipt,committed}}]=[{U,R}||{U,{ok,_,committed}=R}<-Results],
 [{Loser,{error,revision_conflict}}]=[{U,R}||{U,{error,_}=R}<-Results],
 WinnerQ=case Winner of <<"alice">>->QA;_->QB end,
 {ok,Receipt,replayed}=yonder_pg:execute(C,WinnerQ),
 {ok,Row}=yonder_pg:execute(C,{get_entity,World,Oid}),
 #{item:=#{mining:=#{remaining:=0,status:=open}}}=binary_to_term(maps:get(payload,Row),[safe]),
 {ok,Recovered}=fixture_pg:load_player(Winner),
 []=[I||I<-maps:get(inventory,Recovered),maps:get(type,I)=:=iron_ore],
 WinnerPlan=case Winner of <<"alice">>->A;_->B end,
 true=mind(Recovered)=:=mind(yonder_mind:gain(maps:get(before,WinnerPlan))),
 [Reward]=[I||{put,#{type:=iron_ore}=I}<-maps:get(ground,WinnerPlan)],
 {ok,GroundRow}=yonder_pg:execute(C,{get_entity,World,maps:get(id,Reward)}),
 null=maps:get(container_id,GroundRow),#{item:=Found}=binary_to_term(maps:get(payload,GroundRow),[safe]),
 Sid=maps:get(mine_cell,Found),90.0=maps:get(floor_z,Found),
 true=maps:get(quality,Found)=<12.0,20.0=yonder_item:weight(Found),
 {ok,Untouched}=fixture_pg:load_player(Loser),
 true=mind(Untouched)=:=mind(P1),
 []=[I||I<-maps:get(inventory,Untouched),maps:get(type,I)=:=iron_ore],
 verify_stone(W,Winner,WinnerPlan,Oid,Now),
 verify_collapse_upgrade(Now),
 {ok,Bundle}=yonder_pg_load:objects(C,World,1,0,0),
 {_,References}=maps:get(geology,Bundle),true=length(References)>0,true=length(References)=<81,
 %% The frozen bedrock is not affected by later surface overlays.
 {ok,_,[{Before}]}=epgsql:equery(C,"SELECT snapshot FROM yonder_geology_reference WHERE world_id=$1 AND x=0 AND y=0",[World]),
 {ok,_}=epgsql:equery(C,"UPDATE yonder_chunks SET snapshot=set_byte(snapshot,0,0) WHERE world_id=$1 AND x=0 AND y=0",[World]),
 {ok,_,[{Before}]}=epgsql:equery(C,"SELECT snapshot FROM yonder_geology_reference WHERE world_id=$1 AND x=0 AND y=0",[World]),
 io:format("PASS mining durable final swing, 20 stone swings, Mind exactly once, rollback, replay, competing miner, quality ceiling, reload, frozen geology, collapse timer upgrade and lifecycle scheduling~n").
mind(P)->maps:get(mind,maps:get(skills,P)).
verify_stone(W,User,PreviousPlan,SourceId,Now)->
 {C,World}=get(fixture_pg),RockId=fixture_pg:next_item_id(),R0=cell(RockId,257,10,800,Now),
 Rock=R0#{mining=>(maps:get(mining,R0))#{mineral=>rock,initial_reserve=>800,source_cell=>SourceId}},
 ok=fixture_pg:save_ground_item(Rock),
 Previous=maps:from_list([{maps:get(id,I),I}||{put,#{type:=mine_section}=I}<-maps:get(ground,PreviousPlan)]),
 Initial=W#{items=>maps:merge(maps:get(items,W),Previous#{RockId=>Rock})},
 lists:foldl(fun(N,State)->
  {ok,Loaded}=fixture_pg:load_player(User),P=Loaded#{id=>maps:get(entity_id,Loaded),mine_cell=>SourceId,floor_z=>90.0},
  {ok,Raw}=yonder_mining:plan(State,P,701,{mine,RockId,1},Now+N,fun fixture_pg:next_item_id/0),
  Plan=yonder_mind:complete(Raw,#{kind=>job}),Plan=yonder_mind:complete(Plan,#{kind=>job}),
  [Stone]=[I||{put,#{type:=rock}=I}<-maps:get(ground,Plan)],40.0=yonder_item:weight(Stone),
  Q=project(Plan),{ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),
  {ok,Saved}=fixture_pg:load_player(User),true=mind(Saved)=:=mind(yonder_mind:gain(P)),
  {ok,Row}=yonder_pg:execute(C,{get_entity,World,RockId}),#{item:=Stored}=binary_to_term(maps:get(payload,Row),[safe]),
  Mining=maps:get(mining,Stored),true=maps:get(remaining,Mining)=:=800-40*N,
  true=maps:get(status,Mining)=:=case N of 20->open;_->solid end,
  State#{items=>lists:foldl(fun({put,I},Acc)->Acc#{maps:get(id,I)=>I} end,maps:get(items,State),maps:get(ground,Plan))}
 end,Initial,lists:seq(1,20)),ok.

verify_collapse_upgrade(Now)->
 {C,World}=get(fixture_pg),Grace=yonder_mining_config:get(unsupported_life_ms),
 Warn=yonder_mining_config:get(collapse_warning_ms),OldAt=Now-60000,Deadline=OldAt+Grace-600000,
 Base=cell(fixture_pg:next_item_id(),270,10,0,Now),
 Legacy=Base#{mining=>maps:remove(collapse_timing_version,(maps:get(mining,Base))#{collapse_at=>OldAt})},
 ok=fixture_pg:save_ground_item(Legacy),
 %% A newly touched legacy row schedules its extended deadline even before the
 %% version has been written; an existing old job settles through the same path.
 assert_mine_job(C,World,maps:get(id,Legacy),Deadline-Warn),
 {ok,Upgraded}=yonder_item:settle(Legacy,Now),
 Saved=commit_collapse(Legacy,Upgraded),
 #{status:=open,collapse_at:=Deadline,collapse_timing_version:=2}=maps:get(mining,Saved),
 assert_mine_job(C,World,maps:get(id,Saved),Deadline-Warn),
 {ok,Again}=yonder_item:settle(Saved,Now+3600000),
 Reloaded=commit_collapse(Saved,Again),
 Deadline=yonder_mining:collapse_at(Reloaded),
 %% Settled rubble must never be reopened by the timing upgrade.
 RubbleBase=cell(fixture_pg:next_item_id(),271,10,0,Now),
 Rubble=RubbleBase#{mining=>maps:remove(collapse_timing_version,(maps:get(mining,RubbleBase))#{status=>rubble,collapse_at=>OldAt})},
 ok=fixture_pg:save_ground_item(Rubble),{ok,RubbleNext}=yonder_item:settle(Rubble,Now),
 #{mining:=#{status:=rubble,collapse_at:=OldAt,collapse_timing_version:=2}}=commit_collapse(Rubble,RubbleNext),
 {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20",[World,maps:get(id,Rubble)]),
 %% Unscheduled legacy sections retain their sentinel and do not wake every millisecond.
 UnscheduledBase=cell(fixture_pg:next_item_id(),272,10,0,Now),
 Unscheduled=UnscheduledBase#{mining=>maps:remove(collapse_timing_version,(maps:get(mining,UnscheduledBase))#{collapse_at=>0})},
 ok=fixture_pg:save_ground_item(Unscheduled),{ok,UnscheduledNext}=yonder_item:settle(Unscheduled,Now),
 #{mining:=#{status:=open,collapse_at:=0,collapse_timing_version:=2}}=commit_collapse(Unscheduled,UnscheduledNext),
 {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20",[World,maps:get(id,Unscheduled)]),ok.

commit_collapse(Old,New)->
 {C,World}=get(fixture_pg),
 {ok,Q}=yonder_burial_pg:ground_decay(World,1,uuid(),crypto:hash(sha256,term_to_binary({Old,New})),{Old,New},rows([Old])),
 {ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),
 {ok,Row}=yonder_pg:execute(C,{get_entity,World,maps:get(id,Old)}),
 #{item:=Saved}=binary_to_term(maps:get(payload,Row),[safe]),Saved#{id=>maps:get(id,Old)}.

assert_mine_job(C,World,Id,Due)->
 {ok,_,[{true}]}=epgsql:equery(C,
  "SELECT abs(extract(epoch FROM due_at)*1000-$3::double precision)<5000 FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20",
  [World,Id,Due]),ok.

seed(Name)->Tool=yonder_item:new(fixture_pg:next_item_id(),metal_pickaxe,100.0),P=yonder_player:new(Name,{255.5,10.5}),
 ok=fixture_pg:seed_player(P#{selected=>0,inventory=>[Tool],skills=>(maps:get(skills,P))#{mining=>100.0}}),
 {ok,Saved}=fixture_pg:load_player(Name),Saved#{id=>maps:get(entity_id,Saved)}.
cell(Id,X,Y,Remaining,Now)->#{id=>Id,type=>mine_section,material=>stone,quality=>1.0,damage=>0,weight=>1.0,fixed=>true,
 tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,mining=>#{floor=>90.0,rise=>0,dir=>1,entrance=>false,geological=>{X,Y,22},
 quality=>12.0,mineral=>iron_ore,remaining=>Remaining,status=>case Remaining of 0->open;_->solid end,
 support_until=>0,collapse_at=>Now+yonder_mining_config:get(unsupported_life_ms),collapse_timing_version=>2,links=>#{}}}.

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

race(Commands)->
 Parent=self(),
 Pids=[spawn(fun()->{ok,C}=epgsql:connect(yonder_db_config:connection()),Parent!{ready,self()},
     receive go->Result=yonder_pg:execute(C,Q),Parent!{race_result,User,Result},epgsql:close(C) end
 end)||{User,Q}<-Commands],
 [receive {ready,Pid}->ok after 5000->error(race_connect_timeout) end||Pid<-Pids],
 [Pid!go||Pid<-Pids],
 [receive {race_result,U,R}->{U,R} after 5000->error(race_timeout) end||_<-Pids].
