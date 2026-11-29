#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,tcp_backend,case os:getenv("YONDER_TCP_BACKEND") of "socket"->socket;_->inet end),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,512),Y<-lists:seq(0,64)]),
    Parent=#{id=>1,type=>0,stage=>3,tile_x=>234,tile_y=>10,ox=>0.5,oy=>0.5,
        yaw=>0,scale=>128,planted_ms=>0,quality=>40.0,damage=>0},
    Other=Parent#{id=>2,tile_x=>266},
    ok=yonder_map:save(Path,#{width=>512,height=>64,spawn=>{10.5,32.5,0.0},corners=>Corners,trees=>#{1=>Parent,2=>Other}}),
    ok=fixture_pg:prepare(Path),{C,W}=get(fixture_pg),Now=erlang:system_time(second) div 60,
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"seed">>)]),
    S=yonder_ecology:new(8,Now-200*1440),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface,trees,natural_trees)"
        " VALUES($1,7,0,$2,$3,$4,$5,2,$6,$7,1)",[W,binary:copy(<<0,0,128,128,0,8,1,0>>,1024),S,
        yonder_ecology:candidates(),binary:copy(<<255>>,128),yonder_ecology:surface(S),
        yonder_ecology_trees:put(yonder_ecology_trees:new(),330,1,Now-43200)]),
    {ok,_,[{ParentId}]}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND kind=4 AND chunk_x=7",[W]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_tree_cells VALUES($1,$2,7,0,330,true)",[W,ParentId]),
    ok=fixture_pg:seed_player(yonder_player:new(<<"traveller">>,{255.8,32.5})),
    {ok,_,[{PhysicalRevision}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=7 AND y=0",[W]),
    {ok,_}=application:ensure_all_started(yonder),
    try
        %% Regional observations continue while natural succession is paused.
        wait(fun()->
            {ok,_,[{Ready}]}=epgsql:equery(C,"SELECT weather IS NOT NULL FROM yonder_ecology_worlds WHERE world_id=$1",[W]),
            Ready
        end),
        #{enabled:=false}=yonder_ecology_jobs:status(),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT natural_trees FROM yonder_ecology_pages WHERE world_id=$1 AND x=7 AND y=0",[W]),
        {ok,Socket}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
        ok=gen_tcp:send(Socket,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
            yonder_proto:encode_client({login,<<"traveller">>,<<"fixture">>})]),
        <<101:16/little,Id:64/little,_/binary>>=next_type(Socket,101),
        next_type(Socket,136),wait_stream(Id),probe(Socket,0),
        put(retained,yonder_map:interest_chunks(255.8,32.5,512,64)),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,7,0,$2,$2,$3)",
            [W,Now,yonder_ecology:candidates([330])]),
        ok=yonder_ecology_jobs:set_enabled(true),
        %% Stop natural advancement after the birth commits but before its
        %% bounded read/publication. Already durable trees must still reach
        %% subscribed clients, without consuming any further succession work.
        wait(fun()->case yonder_ecology_jobs:status() of
            #{delivery:=#{phase:=prepare_ready}}->true;_->false end end),
        ok=yonder_ecology_jobs:set_enabled(false),
        PausedDue=due_snapshot(C,W),
        Birth=next_tree(Socket),#{id:=NewId,stage:=0}=Birth,true=NewId=/=ParentId,
        wait(fun()->case yonder_ecology_jobs:status() of
            #{enabled:=false,delivery:=none,tree_ack:=[{NewId,_,_,_}]}->true;_->false end end),
        PausedDue=due_snapshot(C,W),probe(Socket,8),
        ok=yonder_ecology_jobs:set_enabled(true),
        wait(fun()->case yonder_ecology_jobs:status() of #{delivery:=none,tree_ack:=[]}->true;_->false end end),
        ok=yonder_ecology_jobs:set_enabled(false),
        %% Fast-forward only this disposable seedling's elapsed timeline.
        %% Every visual growth stage travels through ordinary object events.
        lists:foreach(fun(Stage)->
            age_seedling(C,W,NewId,Now,Stage),
            ok=yonder_ecology_jobs:set_enabled(true),
            #{id:=NewId,stage:=Stage}=next_tree(Socket),
            wait(fun()->case yonder_ecology_jobs:status() of #{delivery:=none,tree_ack:=[]}->true;_->false end end),
            ok=yonder_ecology_jobs:set_enabled(false)
        end,[1,2,3]),
        probe(Socket,1),
        %% Exercise the subscription gap while the shared publication fence is
        %% held. Recovery must emit tree identities without any retained mesh reset.
        Occupancy=lists:sum([begin [{_,_,O}]=ets:lookup(yonder_distant_shared,Y*33+X),O end||Y<-[0,1],X<-[14,15]]),
        2=Occupancy,put(recovered_trees,0),yonder_router:begin_tree_delivery({7,0}),
        [begin gen_tcp:send(Socket,yonder_proto:encode_client({move_intent,N,1.5707963,1,0})),timer:sleep(40) end||N<-lists:seq(1,20)],
        gen_tcp:send(Socket,yonder_proto:encode_client({move_intent,21,1.5707963,0,0})),
        wait(fun()->case yonder_router:public(Id) of #{region:={1,0}}->true;_->false end end),
        wait_stream(Id),probe(Socket,2),yonder_router:end_tree_delivery(),
        2=get(recovered_trees),
        {ok,_,[{PhysicalRevision}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=7 AND y=0",[W]),
        %% A subscribed client retains its mesh after every server owner drops
        %% the physical page. Publication and explicit snapshot recovery must
        %% still work, without an object reload or a chunk stream restart.
        probe(Socket,3),
        Owners=maps:keys(maps:get(owners,maps:get({7,0},maps:get(pages,sys:get_state(yonder_ecology_cache))))),
        [begin ok=sys:suspend(P),sys:replace_state(P,fun(St)->
            yonder_store_pg:forget_chunks([{7,0}]),St end) end||P<-Owners],
        try
            pending=yonder_ecology_cache:peek({7,0}),
            {ok,_,[{SR,Surface}]}=epgsql:equery(C,"SELECT surface_revision,surface FROM yonder_ecology_pages WHERE world_id=$1 AND x=7 AND y=0",[W]),
            Delta=yonder_ecology:delta(SR,SR+1,[{0,#{cover=>18,density=>0}}]),
            {ok,{NextRevision,NextSurface}}=yonder_ecology:apply_packet({SR,Surface},Delta),
            {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET surface_revision=$2,surface=$3 WHERE world_id=$1 AND x=7 AND y=0",[W,NextRevision,NextSurface]),
            ok=yonder_ecology_cache:publish({7,0},NextRevision,Delta),
            <<158:16/little,7:16/little,0:16/little,Delta/binary>>=next_type(Socket,158),
            pending=yonder_ecology_cache:peek({7,0}),
            ok=gen_tcp:send(Socket,yonder_proto:encode_client({ecology_recover,7,0})),
            [ok=sys:resume(P)||P<-Owners],
            <<158:16/little,7:16/little,0:16/little,1,0,NextRevision:64/little,NextSurface/binary>>=next_type(Socket,158),
            probe(Socket,4)
        after [try sys:resume(P) catch _:_ -> ok end||P<-Owners] end,
        overtaken_notice(C,W,Socket),
        cooldown_replica_without_collision_reload(C,W,Socket,Id),
        physical_replica_without_stream_restart(C,W,Socket,Id),
        loose_replica_preserves_movement(W,Socket,Id),
        gen_tcp:close(Socket),
        restart_recovery(C,W,NewId),
        io:format("PASS ecology streaming: durable birth/maturation, paused publication, ordinary tree events, distant counts, handoff and application restart recovery~n")
    after application:stop(yonder),fixture_pg:close() end.

cooldown_replica_without_collision_reload(C,W,Socket,Id)->
    #{x:=X,y:=Y}=yonder_router:public(Id),Tx=trunc(X),Ty=trunc(Y),Page={Tx div 32,Ty div 32},
    Op= <<"00000000-0000-0000-0000-000000007201">>,Until=erlang:system_time(millisecond)+60000,
    {ok,_,committed}=yonder_pg:execute(C,{mutate,W,0,Op,1,crypto:hash(sha256,Op),[],
        [{cooldown,forage,Tx,Ty,0,Until}],<<"remote forage timestamp">>}),
    yonder_router:changed_cooldowns([{objects,W,element(1,Page),element(2,Page)}]),
    Owner=yonder_router:player(Id),Parent=self(),
    wait(fun()->Ref=make_ref(),sys:replace_state(Owner,fun(St)->
        Ctx=get(yonder_store_pg),Parent!{Ref,maps:is_key(Page,maps:get(cooldown_stale,Ctx,#{}))
            andalso yonder_store_pg:objects_loaded(Page)},St end),receive {Ref,Ready}->Ready end end),
    ok=gen_tcp:send(Socket,yonder_proto:encode_client({context_act,4,{1,Tx,Ty,0,0}})),
    <<114:16/little,N:16/little,Text:N/binary>>=next_type(Socket,114),
    <<"This area is exhausted">>=Text,probe(Socket,10).

loose_replica_preserves_movement(W,Socket,Id)->
    #{x:=X,y:=Y}=yonder_router:public(Id),Page={trunc(X) div 32,trunc(Y) div 32},
    Resource={objects,W,element(1,Page),element(2,Page)},
    Owner=yonder_router:player(Id),Parent=self(),Cache=whereis(yonder_read_cache),
    MotionKeys=yonder_motion:resident_chunks(X,Y,512,64),
    %% Earlier snapshot tests deliberately evict {7,0}. A completed client
    %% stream does not imply that the server's collision halo has reloaded.
    %% Restore that precondition before freezing the shared terrain/object
    %% reader: this check must block only a loose-object refresh.
    wait(fun()->Ref=make_ref(),sys:replace_state(Owner,fun(St)->
        Parent!{Ref,yonder_store_pg:motion_request(MotionKeys)},St end),
        receive {Ref,Ready}->Ready end end),
    {ok,Cache,Barrier}=yonder_read_cache:invalidate([Resource]),
    receive {yonder_cache,Barrier,invalidated}->ok after 1000->error(cache_barrier_timeout) end,
    ok=sys:suspend(Cache),
    try
        yonder_router:changed_committed([Resource],loose_deltas,self()),
        wait(fun()->Ref=make_ref(),sys:replace_state(Owner,fun(St)->
            Ctx=get(yonder_store_pg),Parent!{Ref,maps:is_key(Page,maps:get(stale_objects,Ctx,#{}))
                andalso maps:is_key(Page,maps:get(object_chunks,Ctx))
                andalso not yonder_store_pg:objects_loaded(Page)},St end),receive {Ref,Ready}->Ready end end),
        %% A pending object refresh cannot suppress ordinary input acks while
        %% the unchanged collision snapshot remains resident and charged.
        ok=gen_tcp:send(Socket,yonder_proto:encode_client({move_intent,22,1.5707963,0,0})),
        try wait_input_ack(Socket,22,erlang:monotonic_time(millisecond)+1000)
        catch Class:Reason:Stack ->
            sys:replace_state(Owner,fun(St)->
                io:format("movement timeout: public=~p blockers=~p context=~p~n",[
                    maps:with([x,y,region,ship_id,mine_cell],yonder_router:public(Id)),
                    yonder_store_pg:terrain_blockers(MotionKeys),
                    maps:with([terrain_reads,object_reads,stale_terrain,stale_objects],get(yonder_store_pg))]),St end),
            erlang:raise(Class,Reason,Stack)
        end
    after sys:resume(Cache) end,
    wait(fun()->Ref=make_ref(),sys:replace_state(Owner,fun(St)->
        Parent!{Ref,yonder_store_pg:objects_loaded(Page)},St end),receive {Ref,Ready}->Ready end end),
    wait_stream(Id),probe(Socket,11).
wait_input_ack(Socket,Seq,Deadline)->
    Remaining=max(1,Deadline-erlang:monotonic_time(millisecond)),
    {ok,<<N:32/little>>}=gen_tcp:recv(Socket,4,Remaining),
    {ok,B}=gen_tcp:recv(Socket,N,max(1,Deadline-erlang:monotonic_time(millisecond))),inspect(B),
    {ok,Messages,<<>>}=yonder_proto:decode_frames(<<N:32/little,B/binary>>),
    case lists:any(fun({input_ack,S,_,_,_,_})->S=:=Seq;(_)->false end,Messages) of
        true->ok;false->wait_input_ack(Socket,Seq,Deadline) end.

physical_replica_without_stream_restart(C,W,Socket,Id)->
    %% Model a committed edit from the neighbouring owner: one durable corner
    %% update, replica invalidation, then the ordinary subscribed corner delta.
    Key={7,1},{ok,#{revision:=Revision}}=yonder_pg:execute(C,{get_chunk,W,7,1}),
    Op= <<"00000000-0000-0000-0000-000000006701">>,
    {ok,_,committed}=yonder_pg:execute(C,{mutate,W,0,Op,1,crypto:hash(sha256,Op),[],
        [{terrain,7,1,Revision,[{63,<<79:32/little-signed,0,20:32/little-signed>>}]}],<<"remote corner">>}),
    yonder_router:changed([{chunk,W,7,1}]),
    yonder_session:push_many(yonder_router:subscribers([Key]),{corners_updated,[{255,33,79,grass}]}),
    Owner=yonder_router:player(Id),Parent=self(),
    wait(fun()->
        Ref=make_ref(),sys:replace_state(Owner,fun(St)->
            Ready=yonder_store_pg:terrain_request([Key]),Ctx=get(yonder_store_pg),
            Have=maps:get(revision,maps:get(Key,maps:get(chunks,Ctx),#{}),0),
            Parent!{Ref,Ready andalso Have=:=Revision+1},St end),
        receive {Ref,Value}->Value end
    end),
    %% Every frame drained by the probe rejects a retained chunk_begin/reset.
    wait_stream(Id),probe(Socket,9).

due_snapshot(C,W)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT x,y,due_minute,oldest_minute,candidates,cursor,next_minute"
        " FROM yonder_ecology_due WHERE world_id=$1 ORDER BY x,y",[W]),Rows.

age_seedling(C,W,Id,Now,Stage)->
    {ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),
    T=yonder_tree_payload:decode(maps:get(payload,R)),
    Aged=T#{planted_ms=>(Now-Stage*57600)*60000},
    Cell=(maps:get(tile_y,T) rem 32)*32+maps:get(tile_x,T) rem 32,
    {ok,[],[]}=epgsql:squery(C,"BEGIN"),
    _=yonder_pg:animal_apply(C,W,1,[{Id,maps:get(revision,R),maps:get(owner_epoch,R)}],
        [{put,R#{payload=>term_to_binary(Aged,[deterministic])}}]),
    {ok,_,[{Trees}]}=epgsql:equery(C,"SELECT trees FROM yonder_ecology_pages WHERE world_id=$1 AND x=7 AND y=0",[W]),
    {M,Last}=yonder_ecology_trees:cell(Trees,Cell),
    Shifted=yonder_ecology_trees:put(Trees,Cell,M,case Last of 0->0;_->Last-57600 end),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$2 WHERE world_id=$1 AND x=7 AND y=0",[W,Shifted]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_due SET due_minute=$2,oldest_minute=$2 WHERE world_id=$1 AND x=7 AND y=0",[W,Now]),
    {ok,[],[]}=epgsql:squery(C,"COMMIT"),ok.

overtaken_notice(C,W,Socket)->
    %% Existing subscribers keep their surface. A new server cache owner reads
    %% the committed surface before its publication; that must not swallow the
    %% notice needed by those clients or restart their physical chunk stream.
    Key={7,0},probe(Socket,7),
    Page=maps:get(Key,maps:get(pages,sys:get_state(yonder_ecology_cache)),#{owners=>#{}}),
    Owners=maps:keys(maps:get(owners,Page)),
    [begin ok=sys:suspend(P),sys:replace_state(P,fun(St)->
        yonder_store_pg:forget_chunks([Key]),St end) end||P<-Owners],
    try
        pending=yonder_ecology_cache:peek(Key),
        {ok,_,[{R,Surface}]}=epgsql:equery(C,"SELECT surface_revision,surface FROM yonder_ecology_pages WHERE world_id=$1 AND x=7 AND y=0",[W]),
        Delta=yonder_ecology:delta(R,R+1,[{1,#{cover=>7,density=>2}}]),
        {ok,{Next,NewSurface}}=yonder_ecology:apply_packet({R,Surface},Delta),
        {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET surface_revision=$2,surface=$3 WHERE world_id=$1 AND x=7 AND y=0",[W,Next,NewSurface]),
        ok=yonder_ecology_cache:watch(Key),
        wait(fun()->yonder_ecology_cache:peek(Key)=:={Next,NewSurface} end),
        %% The foreground read does not emit a stream to the old subscriber.
        ok=yonder_ecology_cache:publish(Key,Next,Delta),
        <<158:16/little,7:16/little,0:16/little,Delta/binary>>=next_type(Socket,158)
    after
        yonder_ecology_cache:unwatch(Key),
        [try sys:resume(P) catch _:_ -> ok end||P<-Owners]
    end.

restart_recovery(C,W,TreeId)->
    %% A committed notice with no publication simulates the durable side of a
    %% crash gap. Restart every game service and reconnect through actual TCP;
    %% retaining only the database must recover the same tree and surface.
    {ok,_,[{Revision,Surface}]}=epgsql:equery(C,"SELECT surface_revision,surface FROM yonder_ecology_pages WHERE world_id=$1 AND x=7 AND y=0",[W]),
    Packet= <<1,0,Revision:64/little,Surface/binary>>,
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_ecology_notices(world_id,x,y,revision,packet) VALUES($1,7,0,$2,$3)"
        " ON CONFLICT(world_id,x,y) DO UPDATE SET revision=EXCLUDED.revision,packet=EXCLUDED.packet",[W,Revision,Packet]),
    {ok,_,[{Due}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1",[W]),
    {ok,_,[{Trees}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted",[W]),
    {ok,_,[{Physical}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=7 AND y=0",[W]),
    Router=whereis(yonder_router),Worker=whereis(yonder_ecology_jobs),
    ok=application:stop(yonder),{ok,_}=application:ensure_all_started(yonder),
    true=Router=/=whereis(yonder_router),true=Worker=/=whereis(yonder_ecology_jobs),
    #{enabled:=false}=yonder_ecology_jobs:status(),
    {ok,_,[{Due}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1",[W]),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_notices WHERE world_id=$1",[W]),
    erase(retained),erase(recovered_trees),
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    try
        ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
            yonder_proto:encode_client({login,<<"traveller">>,<<"fixture">>})]),
        <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),
        next_type(S,136),wait_stream(Id),probe(S,5),
        ok=gen_tcp:send(S,yonder_proto:encode_client({ecology_recover,7,0})),
        <<158:16/little,7:16/little,0:16/little,Packet/binary>>=next_type(S,158),
        %% Foreground actions continue while durable publication is resumed.
        ok=yonder_ecology_jobs:set_enabled(true),probe(S,6),
        wait(fun()->{ok,_,[{N}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_notices WHERE world_id=$1",[W]),N=:=0 end),
        ok=yonder_ecology_jobs:set_enabled(false),
        {ok,_,[{Trees}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted",[W]),
        {ok,#{payload:=Payload}}=yonder_pg:execute(C,{get_entity,W,TreeId}),
        #{stage:=3}=yonder_tree_payload:decode(Payload),
        {ok,_,[{Physical}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=7 AND y=0",[W])
    after gen_tcp:close(S) end.
next_tree(S)->
    B=next_type(S,123),{ok,[{tree_spawned,T}],<<>>}=yonder_proto:decode_frames(<<(byte_size(B)):32/little,B/binary>>),T.
probe(S,N)->ok=gen_tcp:send(S,yonder_proto:encode_client({probe,N})),next_type(S,131).
wait_stream(Id)->wait(fun()->maps:get(jobs,gen_server:call(yonder_router:player(Id),stream_status))=:=0 end).
next_type(S,Type)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,10000),{ok,B}=gen_tcp:recv(S,N,10000),inspect(B),
    case B of <<Type:16/little,_/binary>>->B;_->next_type(S,Type) end.
inspect(B)->
    case {B,get(recovered_trees)} of {<<123:16/little,_/binary>>,N} when is_integer(N)->put(recovered_trees,N+1);_->ok end,
    case get(retained) of
    undefined->ok;
    Retained->case B of
        <<137:16/little,_:64,X:16/little,Y:16/little,_/binary>>->
            case lists:member({X,Y},Retained) of true->error({retained_chunk_restarted,X,Y});false->ok end;
        <<103:16/little,_/binary>>->error(scene_reset);
        _->ok end end.
wait(F)->wait(F,1000).
wait(_,0)->error(wait_timeout);
wait(F,N)->case F() of true->ok;_->timer:sleep(10),wait(F,N-1) end.
