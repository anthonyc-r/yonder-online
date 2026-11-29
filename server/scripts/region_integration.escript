#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    ok=application:load(yonder),
    ok=logger:set_primary_config(level,warning),
    {ok,_}=application:ensure_all_started(epgsql),
    #{connection:=Connection}=Options=yonder_db_config:options(),
    {ok,C}=epgsql:connect(Connection),
    ok=yonder_pg:migrate(C),ok=yonder_pg:migrate(C),ok=yonder_pg:ready(C),
    {ok,Pool}=yonder_db_pool:start_link(Options#{size=>4,queue_limit=>8}),
    try
        wait(fun()->maps:get(connected,yonder_db_pool:status())=:=4 end),
        {ok,W}=q({create_world,<<"regions">>,1024,512,crypto:hash(sha256,<<"regions">>)}),
        {ok,1}=q({claim_runtime,W,1}),
        {ok,[]}=q({region_page,W,1,-1,-1,128}),
        A=yonder_regions:new_owner(),B=yonder_regions:new_owner(),
        {ok,[I,J,K]}=q({allocate,item,3}),
        RI=row(I,0,0),RJ=row(J,8,0),RK=row(K,1,0),
        committed(owned(1,A,mutation(W,[{I,0,0},{K,0,0}],[{put,RI},{put,RK}]))),
        committed(owned(1,B,mutation(W,[{J,0,0}],[{put,RJ}]))),
        {ok,[#{region:={0,0},owner:=A,epoch:=1},#{region:={1,0},owner:=B,epoch:=1}]}=
            q({region_page,W,1,-1,-1,128}),
        {ok,[#{region:={1,0}}]}=q({region_page,W,1,0,0,1}),
        %% Destination and source authority are both mandatory. No caller can
        %% conceal a source location by submitting a different put location.
        Cross=mutation(W,[{I,1,1}],[{put,RI#{chunk_x=>8,region_x=>1}}]),
        {error,stale_region_owner}=q(owned(1,A,Cross)),
        {error,stale_region_owner}=q(owned(1,B,Cross)),
        {ok,#{revision:=1,region_x:=0}}=q({get_entity,W,I}),
        Bad=mutation(W,[{I,1,1}],[{put,RI#{chunk_x=>8}}]),
        {error,invalid_region_location}=q(owned(1,A,Bad)),
        %% A partial auto-claim in a failed multi-region transaction rolls back.
        {error,stale_region_owner}=q(owned(1,A,mutation(W,[],[
            {cooldown,forage,1,257,0,1000},{cooldown,forage,257,1,0,1000},
            {cooldown,forage,1,1,0,1000}]))),
        {ok,[_,_]}=q({region_page,W,1,-1,-1,128}),
        checkpoint_and_cooldown(W,A,B,I,RI),
        player_and_commands(W,A,B,I),
        claims(W,A,B),
        write_barrier(C,W,A,B,I,J,K,RI,RJ,RK),
        aborted_write(C,W),
        %% A new runtime fences all earlier ownership without sweeping rows.
        {ok,2}=q({claim_runtime,W,1}),
        {error,stale_runtime}=q(owned(1,A,mutation(W,[],[{cooldown,forage,2,2,0,2000}]))),
        Fresh=yonder_regions:new_owner(),
        committed(owned(2,Fresh,mutation(W,[],[{cooldown,forage,2,2,0,2000}]))),
        {ok,[#{owner:=Fresh,runtime_epoch:=2,epoch:=3}]}=q({region_page,W,1,-1,-1,1}),
        {error,stale_region_owner}=q(owned(2,A,mutation(W,[],[{cooldown,forage,3,2,0,2000}]))),
        {ok,[{3,0,3}]}=q({runtime,2,{claim_regions,W,1,Fresh,[{3,0,2}]}}),
        {ok,[{3,0,3}]}=q({runtime,2,{claim_regions,W,1,Fresh,[{3,0,2}]}}),
        {error,stale_generation}=q({runtime,2,{claim_regions,W,2,Fresh,[{0,0,3}]}}),
        {error,runtime_required}=q({claim_regions,W,1,Fresh,[{0,0,3}]}),
        {error,runtime_required}=q({region_owner,Fresh,mutation(W,[],[])}),
        io:format("PASS regional ownership: sparse directory, contention, source/destination fences, atomic boundary rollback, checkpoints, cooldowns, CAS replay, in-flight replacement, interrupted writes and runtime recovery~n")
    after gen_server:stop(Pool),epgsql:close(C) end,
    live_owner(Root,Directory).

live_owner(Root,Directory) ->
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}} || X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Item=yonder_item:new(fixture_pg:allocate(item),stick,40.0),
    ok=fixture_pg:seed_player((yonder_player:new(<<"regional">>,{10.5,10.5}))#{inventory=>[Item],selected=>0}),
    application:set_env(yonder,port,0),
    {ok,_}=application:ensure_all_started(yonder),
    try
        S=login(),Old=whereis(yonder_world),Ref=monitor(process,Old),
        Motion=gen_server:call(Old,motion_handle),
        {ok,#{world:=W,generation:=G}}=q({active_world,<<"fixture">>}),
        {ok,[#{runtime_epoch:=Runtime,epoch:=Epoch}]}=q({region_page,W,G,-1,-1,128}),
        {ok,[_]}=q({runtime,Runtime,{claim_regions,W,G,yonder_regions:new_owner(),[{0,0,Epoch}]}}),
        ok=gen_tcp:send(S,yonder_proto:encode_client(drop_selected)),
        receive {'DOWN',Ref,process,Old,storage_region_owner_replaced}->ok after 5000->error(owner_did_not_stop) end,
        {error,world_stopped}=yonder_motion:submit(Motion,1,self(),1,0.0,1,0,0),
        gen_tcp:close(S),
        wait(fun()->is_pid(whereis(yonder_world)) andalso whereis(yonder_world)=/=Old end),
        S2=login(),
        {ok,#{inventory:=[Saved]}}=fixture_pg:load_player(<<"regional">>),
        %% Rejoining settles ordinary sub-point decay. Compare with the same
        %% elapsed-time result, while retaining exact identity/quantity checks.
        {ok,Aged}=yonder_item:advance(Item,maps:get(last_decay_ms,Saved),[]),
        true=maps:remove(decay_state,Aged)=:=maps:remove(decay_state,Saved),
        {_,ExpectedDamage}=maps:get(decay_state,Aged,{0,0.0}),
        {_,ActualDamage}=maps:get(decay_state,Saved,{0,0.0}),
        true=abs(ExpectedDamage-ActualDamage)<1.0e-9,
        {ok,[#{runtime_epoch:=NewRuntime}]}=q({region_page,W,G,-1,-1,128}),
        true=NewRuntime=:=Runtime,gen_tcp:close(S2),
        io:format("PASS live region fence closes the old session, rejects its drop, destroys intent slots and recovers on rejoin~n")
    after application:stop(yonder),fixture_pg:close() end.
login() ->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
        yonder_proto:encode_client({login,<<"regional">>,<<"fixture">>})]),
    next_type(S,101),next_type(S,126),S.
next_type(S,Type) ->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    case B of <<Type:16/little,_/binary>>->B; _->next_type(S,Type) end.

checkpoint_and_cooldown(W,A,B,I,RI) ->
    CP=#{id=>I,owner_epoch=>1,entity_revision=>1,sequence=>1,payload=>term_to_binary(#{x=>1.0,y=>1.0})},
    ok=q(owned(1,A,{checkpoint,W,1,[CP]})),
    {error,stale_region_owner}=q(owned(1,B,{checkpoint,W,1,[CP#{sequence=>2}]})),
    {error,stale_region_owner}=q(owned(1,A,{checkpoint,W,1,[CP#{sequence=>2,
        payload=>term_to_binary(#{x=>257.0,y=>1.0})}]})),
    {ok,#{sequence:=1}}=q({get_checkpoint,W,I}),
    committed(owned(1,A,mutation(W,[],[{cooldown,forage,10,10,0,1000}]))),
    {ok,#{revision:=R}}=q({get_cooldown,W,forage,10,10}),
    {error,stale_region_owner}=q(owned(1,B,{expire_cooldown_keys,W,1,2000,[{10,10,R,1000}]})),
    {ok,1}=q(owned(1,A,{expire_cooldown_keys,W,1,2000,[{10,10,R,1000}]})),
    %% Terrain-only boundary edits cannot bypass ownership through an empty
    %% entity expectation list. Both chunks remain at their old revisions.
    {ok,C}=epgsql:connect(maps:get(connection,yonder_db_config:options())),
    try
        Bin=binary:copy(<<80:32/little-signed,0,20:32/little-signed>>,1024),
        {ok,2}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,7,0,$2),($1,8,0,$2)",[W,Bin])
    after epgsql:close(C) end,
    Edit = <<81:32/little-signed,0,20:32/little-signed>>,
    Seam=mutation(W,[{I,1,1}],[{put,RI#{payload=><<"must rollback">>}},
        {terrain,7,0,1,[{0,Edit}]},{terrain,8,0,1,[{0,Edit}]}]),
    {error,stale_region_owner}=q(owned(1,A,Seam)),
    {ok,#{revision:=1}}=q({get_chunk,W,7,0}),
    {ok,#{revision:=1}}=q({get_chunk,W,8,0}),
    {ok,#{revision:=1,payload:=<<"item">>}}=q({get_entity,W,I}).

player_and_commands(W,A,B,I) ->
    Command = <<"00000000-0000-4000-9000-000000000001">>,Hash=crypto:hash(sha256,Command),
    Claim={claim_command,W,1,I,Command,Hash,1},
    {error,stale_region_owner}=q(owned(1,B,Claim)),
    {ok,new,1}=q(owned(1,A,Claim)),
    Finish={finish_command,W,1,I,Command,Hash,1},
    {error,stale_region_owner}=q(owned(1,B,Finish)),
    {ok,1}=q(owned(1,A,Finish)),
    %% Without a locked actor, a command mutation must not bypass the actor's
    %% region via an empty or unrelated expectation list.
    Unlocked=setelement(3,mutation(W,[],[]),I),
    {error,incomplete_lock_set}=q(owned(1,B,{command_mutate,
        #{actor=>I,id=>Command,hash=>Hash,final=>true},Unlocked})),
    User = <<"region_new">>,
    {ok,created}=q({create_account,User,crypto:strong_rand_bytes(16),crypto:strong_rand_bytes(32)}),
    {ok,[Id]}=q({allocate,player,1}),
    P=yonder_player:new(User,{1.0,1.0}),
    R=(row(Id,0,0))#{kind=>player,payload=>yonder_transfer_pg:player_snapshot_payload(P)},
    Load={load_player,W,1,User,{1.0,1.0},R},
    {error,stale_region_owner}=q(owned(1,B,Load)),
    not_found=q({get_player_identity,W,1,User}),
    {ok,#{player:=#{entity_id:=Id}}}=q(owned(1,A,Load)),
    not_found=q({runtime,1,{get_player_location,W,1,<<"missing">>}}),
    {ok,#{entity:=Stored}}=Before=q({get_entity_state,W,1,Id}),
    Before=q({runtime,1,{get_player_location,W,1,User}}),
    Epoch=maps:get(owner_epoch,Stored),Revision=maps:get(revision,Stored),
    CP=#{id=>Id,owner_epoch=>Epoch,entity_revision=>Revision,sequence=>1,
        payload=>yonder_checkpoints:payload(P#{x=>5.0,y=>6.0})},
    ok=q(owned(1,A,{checkpoint,W,1,[CP]})),
    {ok,#{entity:=Located,checkpoint:=Saved}}=After=q({get_entity_state,W,1,Id}),
    After=q({runtime,1,{get_player_location,W,1,User}}),
    {ok,#{x:=5.0,y:=6.0}}=yonder_checkpoints:restore(1,Located,Saved),
    {error,stale_runtime}=q({runtime,2,{get_player_location,W,1,User}}),
    {error,stale_generation}=q({runtime,1,{get_player_location,W,2,User}}),
    committed(owned(1,A,mutation(W,[{Id,Revision,Epoch}],[{delete,Id}]))),
    {error,player_unavailable}=q({runtime,1,{get_player_location,W,1,User}}).

claims(W,A,B) ->
    X=yonder_regions:new_owner(),Y=yonder_regions:new_owner(),
    R1=submit({runtime,1,{claim_regions,W,1,X,[{2,0,0}]}}),
    R2=submit({runtime,1,{claim_regions,W,1,Y,[{2,0,0}]}}),
    Results=[await(R1),await(R2)],
    1=length([ok || {ok,[{2,0,1}]}<-Results]),
    1=length([ok || {error,region_claim_conflict}<-Results]),
    {ok,[#{owner:=Winner}]}=q({region_page,W,1,1,255,1}),
    Claim={runtime,1,{claim_regions,W,1,A,[{2,0,1}]}},
    {ok,[{2,0,2}]}=q(Claim),{ok,[{2,0,2}]}=q(Claim),
    {ok,[{2,0,3}]}=q({runtime,1,{claim_regions,W,1,B,[{2,0,2}]}}),
    {error,region_claim_conflict}=q(Claim),
    {error,region_claim_conflict}=q({runtime,1,{claim_regions,W,1,Winner,[{2,0,0}]}}),
    %% Earlier rows in a failed batch (including absent ones) remain unchanged.
    {error,region_claim_conflict}=q({runtime,1,{claim_regions,W,1,X,[{0,1,0},{2,0,0}]}}),
    {ok,[#{region:={1,0}},#{region:={2,0}}]}=q({region_page,W,1,0,0,128}),
    {error,region_out_of_bounds}=q({runtime,1,{claim_regions,W,1,X,[{4,0,0}]}}).

write_barrier(C,W,A,B,I,J,K,RI,RJ,RK) ->
    pause_trigger(C,0),
    try
        Write=submit(owned(1,A,mutation(W,[{I,1,1}],[{put,RI#{payload=><<"finished">>}}]))),
        wait_paused(C),
        %% SHARE locks allow an independent write even in this same region.
        committed(owned(1,A,mutation(W,[{K,1,1}],[{put,RK}]))),
        Next=yonder_regions:new_owner(),
        Replace=submit({runtime,1,{claim_regions,W,1,Next,[{0,0,1}]}}),
        wait(fun()->{ok,_,[{N}]}=epgsql:equery(C,"SELECT count(*) FROM pg_stat_activity"
            " WHERE wait_event_type='Lock' AND query LIKE 'SELECT generation,runtime_epoch,owner_token,epoch%'",[]),N>0 end),
        %% An unrelated region still commits while replacement waits.
        committed(owned(1,B,mutation(W,[{J,1,1}],[{put,RJ}]))),
        receive {yonder_db,Replace,_}->error(replaced_before_write_finished) after 0->ok end,
        unlock(C),
        {ok,<<"done">>,committed}=await(Write),
        {ok,[{0,0,2}]}=await(Replace),
        {error,stale_region_owner}=q(owned(1,A,mutation(W,[{I,2,1}],[{delete,I}]))),
        {ok,#{revision:=2,payload:=<<"finished">>}}=q({get_entity,W,I})
    after unlock(C),drop_trigger(C) end.

aborted_write(C,W) ->
    Owner=yonder_regions:new_owner(),Next=yonder_regions:new_owner(),
    {ok,[{3,0,1}]}=q({runtime,1,{claim_regions,W,1,Owner,[{3,0,0}]}}),
    {ok,[Id]}=q({allocate,item,1}),R=row(Id,24,0),
    committed(owned(1,Owner,mutation(W,[{Id,0,0}],[{put,R}]))),
    pause_trigger(C,24),
    try
        Write=submit(owned(1,Owner,mutation(W,[{Id,1,1}],[{put,R#{payload=><<"aborted">>}}]))),
        Backend=wait_paused(C),
        Replace=submit({runtime,1,{claim_regions,W,1,Next,[{3,0,1}]}}),
        {ok,_,[{true}]}=epgsql:equery(C,"SELECT pg_terminate_backend($1)",[Backend]),
        {error,_}=await(Write),{ok,[{3,0,2}]}=await(Replace),
        {ok,#{revision:=1,payload:=<<"item">>}}=q({get_entity,W,Id}),
        unlock(C),
        committed(owned(1,Next,mutation(W,[{Id,1,1}],[{put,R}]))),
        {error,stale_region_owner}=q(owned(1,Owner,mutation(W,[{Id,2,1}],[{put,R}])))
    after unlock(C),drop_trigger(C) end.

pause_trigger(C,Chunk) ->
    {ok,_,_}=epgsql:equery(C,"SELECT pg_advisory_lock(894032720)",[]),
    {ok,[],[]}=epgsql:squery(C,"CREATE FUNCTION region_pause() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN IF NEW.chunk_x="++integer_to_list(Chunk)++" THEN PERFORM pg_advisory_xact_lock(894032720); END IF; RETURN NEW; END $$"),
    {ok,[],[]}=epgsql:squery(C,"CREATE TRIGGER region_pause BEFORE UPDATE ON yonder_entities FOR EACH ROW EXECUTE FUNCTION region_pause()").
drop_trigger(C) ->
    epgsql:squery(C,"DROP TRIGGER region_pause ON yonder_entities"),
    epgsql:squery(C,"DROP FUNCTION region_pause()").
unlock(C)->epgsql:equery(C,"SELECT pg_advisory_unlock(894032720)",[]).
wait_paused(C) ->
    wait(fun()->{ok,_,Rows}=epgsql:equery(C,"SELECT pid FROM pg_stat_activity WHERE wait_event='advisory'"
        " AND query LIKE 'INSERT INTO yonder_entities%'",[]),
        case Rows of [{Pid}]->put(paused_backend,Pid),true; _->false end end),erase(paused_backend).
wait(F)->wait(F,300).
wait(_,0)->error(wait_timeout);
wait(F,N)->case F() of true->ok; false->timer:sleep(10),wait(F,N-1) end.
owned(R,O,Q)->{runtime,R,{region_owner,O,Q}}.
q(Q)->yonder_db_pool:request(Q).
submit(Q)->{ok,_,Ref}=yonder_db_pool:submit(Q),Ref.
await(Ref)->receive {yonder_db,Ref,Result}->Result after 6000->error(database_timeout) end.
committed(Q)->{ok,<<"done">>,committed}=q(Q),ok.
row(Id,X,Y)->#{id=>Id,kind=>item,owner_epoch=>1,region_x=>X div 8,region_y=>Y div 8,
    chunk_x=>X,chunk_y=>Y,container_id=>null,payload=><<"item">>}.
mutation(W,Expected,Changes)->
    Op=list_to_binary(io_lib:format("00000000-0000-4000-8000-~12.16.0b",[erlang:unique_integer([positive])])),
    {mutate,W,0,Op,1,crypto:hash(sha256,term_to_binary({Expected,Changes})),Expected,Changes,<<"done">>}.
