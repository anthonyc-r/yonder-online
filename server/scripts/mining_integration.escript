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
 {ok,A}=yonder_mining:plan(W,P1#{mine_cell=>Sid,floor_z=>90.0},701,{mine,Sid,1},Now,fun fixture_pg:next_item_id/0),
 {ok,B}=yonder_mining:plan(W,P2#{mine_cell=>Sid,floor_z=>90.0},701,{mine,Sid,1},Now,fun fixture_pg:next_item_id/0),
 QA=project(A),QB=project(B),{C,World}=get(fixture_pg),
 %% Fail inside the durable transaction, then retry its unchanged command ID.
 {ok,_,_}=epgsql:squery(C,"CREATE FUNCTION mining_test_failure() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected mining transaction failure'; END $$"),
 {ok,_,_}=epgsql:squery(C,"CREATE TRIGGER mining_test_failure BEFORE UPDATE ON yonder_entities FOR EACH ROW EXECUTE FUNCTION mining_test_failure()"),
 {error,_}=yonder_pg:execute(C,QA),
 {ok,Unmined}=yonder_pg:execute(C,{get_entity,World,Oid}),
 #{item:=#{mining:=#{remaining:=20,status:=solid}}}=binary_to_term(maps:get(payload,Unmined),[safe]),
 {ok,BeforeRetry}=fixture_pg:load_player(<<"alice">>),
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
 [Found]=[I||I<-maps:get(inventory,Recovered),maps:get(type,I)=:=iron_ore],
 true=maps:get(quality,Found)=<12.0,20.0=yonder_item:weight(Found),
 {ok,Untouched}=fixture_pg:load_player(Loser),
 []=[I||I<-maps:get(inventory,Untouched),maps:get(type,I)=:=iron_ore],
 {ok,Bundle}=yonder_pg_load:objects(C,World,1,0,0),
 {_,References}=maps:get(geology,Bundle),true=length(References)>0,true=length(References)=<81,
 %% The frozen bedrock is not affected by later surface overlays.
 {ok,_,[{Before}]}=epgsql:equery(C,"SELECT snapshot FROM yonder_geology_reference WHERE world_id=$1 AND x=0 AND y=0",[World]),
 {ok,_}=epgsql:equery(C,"UPDATE yonder_chunks SET snapshot=set_byte(snapshot,0,0) WHERE world_id=$1 AND x=0 AND y=0",[World]),
 {ok,_,[{Before}]}=epgsql:equery(C,"SELECT snapshot FROM yonder_geology_reference WHERE world_id=$1 AND x=0 AND y=0",[World]),
 io:format("PASS mining durable final swing, replay, competing miner, quality ceiling, reload, frozen geology~n").
seed(Name)->Tool=yonder_item:new(fixture_pg:next_item_id(),metal_pickaxe,100.0),P=yonder_player:new(Name,{255.5,10.5}),
 ok=fixture_pg:seed_player(P#{selected=>0,inventory=>[Tool],skills=>(maps:get(skills,P))#{mining=>100.0}}),
 {ok,Saved}=fixture_pg:load_player(Name),Saved#{id=>maps:get(entity_id,Saved)}.
cell(Id,X,Y,Remaining,Now)->#{id=>Id,type=>mine_section,material=>stone,quality=>1.0,damage=>0,weight=>1.0,fixed=>true,
 tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,mining=>#{floor=>90.0,rise=>0,dir=>1,entrance=>false,geological=>{X,Y,22},
 quality=>12.0,mineral=>iron_ore,remaining=>Remaining,status=>case Remaining of 0->open;_->solid end,
 support_until=>0,collapse_at=>Now+600000,links=>#{}}}.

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
