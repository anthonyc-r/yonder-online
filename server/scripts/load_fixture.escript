#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Test-only listener. Refuses a nonempty directory; never uses server/data.
main(["diagnostic-self-test"])->
    Owners=[{{N,0},N,test}||N<-lists:seq(1,64)],
    [{{49,0},49,test}|_]=prioritise_diagnostic_owners(Owners,#{49=>true},20),
    20=length(prioritise_diagnostic_owners(Owners,#{49=>true},20)),
    Owners=prioritise_diagnostic_owners(Owners,#{},64),
    Players=#{1=>#{username=><<"other">>},107=>#{username=><<"load_107">>}},
    [{107,_}|_]=prioritise_diagnostic_players(Players,#{<<"load_107">>=>true}),
    Targets=#{<<"load_356">>=>true,<<"load_378">>=>true},
    Filled=lists:foldl(fun(N,Acc)->retain_diagnostic_session(Targets,
        #{player=>integer_to_binary(N)},Acc) end,{#{},[]},lists:seq(1,512)),
    {#{},OtherRows}=Filled,62=length(OtherRows),
    %% Failed targets arriving after hundreds of other replies still fit.
    TargetRow=#{player=><<"load_356">>,pending=>handoff},
    WithFirst=retain_diagnostic_session(Targets,TargetRow,Filled),
    {TargetRows,Others}=retain_diagnostic_session(Targets,
        #{player=><<"load_378">>,pending=>handoff},WithFirst),
    2=map_size(TargetRows),62=length(Others),
    TargetRow=maps:get(<<"load_356">>,TargetRows),
    {TargetRows,Others}=retain_diagnostic_session(Targets,TargetRow,{TargetRows,Others}),
    io:format("PASS targeted movement diagnostics~n");
main([Dir0, Port0, Count0, Layout]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    Dir = filename:absname(Dir0),
    {ok,fixture_pg,FixtureCode}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",FixtureCode),
    {ok, []} = file:list_dir(Dir),
    ok = file:set_cwd(Dir),
    ok = application:load(yonder),
    application:set_env(yonder, port, list_to_integer(Port0)),
    case os:getenv("YONDER_LOAD_PUBLIC") of "1"->application:set_env(yonder,ip,{0,0,0,0});_->ok end,
    application:set_env(yonder, metrics_file, filename:join(Dir,"metrics.jsonl")),
    Path = filename:join(Dir,"fixture.ymap"),
    D = list_to_integer(os:getenv("YONDER_LOAD_TILES","512")),
    true=lists:member(D,[512,1024,2048]),
    PreparationStarted=erlang:monotonic_time(millisecond),
    preparation(map_generation,PreparationStarted),
    Terrain=os:getenv("YONDER_LOAD_TERRAIN"),
    Quarry=os:getenv("YONDER_LOAD_QUARRY_WORK")=:= "1",
    DigTools=list_to_integer(os:getenv("YONDER_LOAD_TERRAIN_TOOLS","1")),
    true=DigTools>=1 andalso DigTools=<12,
    Corners = maps:from_list([{{X,Y},case Quarry andalso X rem 16>=4 andalso X rem 16=<7 of
        true->{40,rock,40};false->{case Terrain of "steep"->40+80*X;_->40 end,grass,20} end}
        || Y <- lists:seq(0,D), X <- lists:seq(0,D)]),
    Trees=case os:getenv("YONDER_LOAD_TREES") of "1"->fixture_trees(D);_->#{} end,
    ok = yonder_map:save(Path, #{width=>D,height=>D,spawn=>{D/2,D/2,0.0},corners=>Corners,trees=>Trees}),
    preparation(world_import,PreparationStarted),
    application:set_env(yonder, map_file, Path),
    ok = fixture_pg:prepare(Path),
    EcologyMode=os:getenv("YONDER_LOAD_ECOLOGY","legacy"),
    preparation(ecology_seed,PreparationStarted),
    ecology_seed(EcologyMode),
    preparation(player_and_object_seed,PreparationStarted),
    Buildings=case os:getenv("YONDER_LOAD_SETTLEMENT") of "1"->fixture_settlement(D);_->0 end,
    N = list_to_integer(Count0), Side = ceil(math:sqrt(N)),
    Span=list_to_integer(os:getenv("YONDER_LOAD_POPULATION_SPAN",integer_to_list(D))),
    true=Span>=64 andalso Span=<D,Offset=(D-Span)/2,
    Animals=case os:getenv("YONDER_LOAD_ANIMALS") of "1"->fixture_animals(D,Span);_->0 end,
    [begin
        Pos = case Layout of
            "dense" -> {D/2+(I rem 10)*0.1,D/2+(I rem 7)*0.1};
            %% Keep the same crowd and chunk seam, 64 tiles inside a region,
            %% to distinguish observer fanout from regional handoff pressure.
            "dense-interior" -> {D/2-64+(I rem 10)*0.1,D/2-64+(I rem 7)*0.1};
            "spread" -> {Offset+16.0+((I-1) rem Side)*(Span-32)/Side,
                         Offset+16.0+((I-1) div Side)*(Span-32)/Side}
        end,
        Initial=yonder_player:new(list_to_binary("load_"++integer_to_list(I)),Pos),
        %% Finite carry-in materials stagger the first replenishment cycle in
        %% the slower quarry/dig workload. No items are replenished at runtime;
        %% all subsequent crafting still consumes ordinary gathered sticks.
        StickCount=5+case Quarry of true->I rem 5;false->0 end,
        Player=case os:getenv("YONDER_LOAD_MIXED") of
            "1"->Initial#{skills=>(maps:get(skills,Initial))#{foraging=>50.0},
                inventory=>[yonder_item:new(fixture_pg:allocate(item),stick,40.0)||_<-lists:seq(1,StickCount)]};
            _->Initial end,
        WithTool=case os:getenv("YONDER_LOAD_TERRAIN_WORK") of
            "1"->Player#{skills=>(maps:get(skills,Player))#{digging=>50.0},
                inventory=>maps:get(inventory,Player)++
                    [yonder_item:new(fixture_pg:allocate(item),shovel,50.0)||_<-lists:seq(1,DigTools)]};
            _->Player end,
        WithPick=case Quarry of
            true->WithTool#{skills=>(maps:get(skills,WithTool))#{mining=>50.0},
                inventory=>maps:get(inventory,WithTool)++
                    [yonder_item:new(fixture_pg:allocate(item),metal_pickaxe,50.0)||_<-lists:seq(1,4)]};
            false->WithTool end,
        Equipped=case os:getenv("YONDER_LOAD_EQUIPMENT") of
            "1"->Items=[yonder_item:new(fixture_pg:allocate(item),list_to_atom("plate_"++atom_to_list(S)),100.0)||S<-yonder_equipment:slots()],
                Equipment=maps:from_list([{S,maps:get(id,Item)}||{S,Item}<-lists:zip(yonder_equipment:slots(),Items)]),
                WithPick#{inventory=>Items,equipment=>Equipment,strength_effort=>99.5};
            _->WithPick end,
        ok = fixture_pg:seed_player(Equipped,<<"load-test-only">>)
    end || I <- lists:seq(1,N)],
    application:set_env(yonder,tcp_backend,case os:getenv("YONDER_TCP_BACKEND") of "socket"->socket;_->inet end),
    fixture_pg:close(),
    preparation(service_start,PreparationStarted),
    {ok,_} = application:ensure_all_started(yonder),
    %% Matched fixtures have identical weather fronts and initial solar time.
    %% The game still advances ordinary weather throughout the workload.
    rand:seed(exsplus,{1947,2381,7919}),
    yonder_router:set_climate(yonder_climate:set_hour(yonder_climate:new(D,D),12)),
    _=yonder_router:status(),
    case EcologyMode of "normal"->ok=yonder_ecology_jobs:set_enabled(true);
        "backlog"->ok=yonder_ecology_jobs:set_enabled(true);_->ok end,
    {ok,Bin} = file:read_file(Path),
    io:format("READY ~s~n", [json:encode(#{port=>ranch:get_port(yonder_tcp),
        os_pid=>list_to_integer(os:getpid()),
        compiler_version=>list_to_binary(proplists:get_value(version,yonder_world:module_info(compile))),
        map_sha256=>binary:encode_hex(crypto:hash(sha256,Bin)), tiles=>D,population_span=>Span,
        fixture_buildings=>Buildings,fixture_animals=>Animals,
        fixture_terrain_work=>os:getenv("YONDER_LOAD_TERRAIN_WORK")=:= "1",
        fixture_terrain_tools=>case os:getenv("YONDER_LOAD_TERRAIN_WORK") of "1"->DigTools;_->0 end,
        fixture_quarry_work=>Quarry,
        tcp_backend=>application:get_env(yonder,tcp_backend,inet),scheduler_wait=>list_to_binary(os:getenv("YONDER_SCHEDULER_WAIT","default")),
        ecology_epoch_minute=>case get(ecology_epoch_minute) of undefined->null;EpochMinute->EpochMinute end,
        protocol=>yonder_proto:protocol_version(),fixture_foraging_skill=>case os:getenv("YONDER_LOAD_MIXED") of "1"->50;_->1 end,fixture_trees=>map_size(Trees),storage_backend=>postgres,ecology_mode=>list_to_binary(EcologyMode),
        profiled=>os:getenv("YONDER_PROFILE_REGIONS")=:= "1" orelse os:getenv("YONDER_DIAG_MOVEMENT")=:= "1",
        profile_scope=>list_to_binary(os:getenv("YONDER_PROFILE_SCOPE","regions")),
        schedulers=>erlang:system_info(schedulers_online), runtime=>list_to_binary(erlang:system_info(system_version))})]),
    case os:getenv("YONDER_PROFILE_REGIONS") of
        "1"->spawn(fun()->
            Delay=case os:getenv("YONDER_PROFILE_DELAY_MS") of false->35000; Value->list_to_integer(Value) end,
            timer:sleep(Delay),
            case os:getenv("YONDER_PROFILE_SCOPE") of
                "runtime"->runtime_profile(Dir);
                Scope->Targets=case Scope of "vm"->processes();_->[P || {_,P,_}<-yonder_router:owners()] end,
                    eprof:start(),eprof:start_profiling(Targets--[self()]),
                    timer:sleep(5000),eprof:stop_profiling(),
                    eprof:log(filename:join(Dir,"region-profile.txt")),
                    eprof:analyze(total,[{sort,time}]),eprof:stop()
            end
        end);
        _->ok
    end,
    case os:getenv("YONDER_DIAG_MOVEMENT") of
        "1"->spawn(fun()->movement_diagnostics(Root,Dir) end);_->ok end,
    commands(Root,Dir);
main(_) -> error({usage,"EMPTY_DIRECTORY PORT PLAYER_COUNT spread|dense|dense-interior"}).

%% Preparation is outside every measurement window. Large cold fixtures can
%% legitimately spend minutes importing terrain; keep their current stage
%% visible without querying or instrumenting the running simulation.
preparation(Stage,Started)->
    io:format("PREPARE ~s~n",[json:encode(#{stage=>Stage,
        elapsed_ms=>erlang:monotonic_time(millisecond)-Started})]).

%% Disposable-fixture diagnosis only. The written report contains bounded
%% summaries. Abort the sys callback after sending the summary: OTP preserves
%% its original state on callback exceptions, avoiding a copy of the complete
%% owner state in the reply. Still excluded from performance qualification.
%% The record positions come from this checkout, including archived baselines.
movement_diagnostics(Root,Dir)->movement_diagnostics(Root,Dir,0).
movement_diagnostics(Root,Dir,Start)->
    application:set_env(yonder,movement_diagnostics,true),
    {ok,Forms}=epp:parse_file(filename:join(Root,"src/yonder_world.erl"),[],[]),
    [Fields]=[Fs||{attribute,_,record,{state,Fs}}<-Forms],
    Names=[case F of {record_field,_,{atom,_,N}}->N;{record_field,_,{atom,_,N},_}->N end||F<-Fields],
    Positions=(maps:from_list(lists:zip(Names,lists:seq(2,length(Names)+1))))#{
        diagnostic_targets=>movement_diagnostic_targets(Dir),diagnostic_once=>Start=:=2399},
    {ok,F}=file:open(filename:join(Dir,"movement-diagnostics.jsonl"),[write]),
    movement_diagnostics_loop(Positions,F,Start),
    file:write_file(filename:join(Dir,"movement-diagnostics.done"),<<"complete\n">>).
movement_diagnostics_loop(_,F,2400)->file:close(F);
movement_diagnostics_loop(Positions,F,N)->
    Watcher=self(),Targets=maps:get(diagnostic_targets,Positions),
    Owners=yonder_router:owners(),
    TargetPids=maps:from_keys(lists:filtermap(fun(User)->
        case ets:lookup(yonder_player_names,User) of
            [{_,Id,_}]->case yonder_router:public(Id) of #{owner:=Pid}->{true,Pid};_->false end;
            _->false end end,maps:keys(Targets)),true),
    Limit=case maps:get(diagnostic_once,Positions) of
        false->4;true when map_size(Targets)>0->min(64,map_size(Targets)+4);true->64 end,
    Selected=prioritise_diagnostic_owners(Owners,TargetPids,Limit),
    file:write(F,[json:encode(#{diagnostic_selection=>true,targets=>maps:keys(Targets),
        target_owners=>map_size(TargetPids),total_owners=>length(Owners),
        selected_regions=>[tuple_to_list(R)||{R,_,_}<-Selected]}),"\n"]),
    Deadline=erlang:monotonic_time(millisecond)+1500,
    [begin Ref=make_ref(),
        try
        try sys:replace_state(Pid,fun(State)->
            Players=element(maps:get(players,Positions),State),
            Motion=element(maps:get(motion,Positions),State),C=get(yonder_store_pg),
            Commands=element(maps:get(commands,Positions),State),
            Rows=lists:sublist(lists:filtermap(fun({Id,P})->
                Seq=case ets:lookup(Motion,Id) of [{Id,_,V,_,_,_,_,_}]->V;_->maps:get(acked_seq,P,0) end,
                Ack=maps:get(acked_seq,P,Seq),Handoff=maps:get(handoff,P,none),
                        case maps:is_key(maps:get(username,P),Targets) orelse Handoff=/=none orelse (is_integer(Ack) andalso Seq-Ack>20) of
                            false->false;
                            true->X=maps:get(x,P),Y=maps:get(y,P),Cx=trunc(X) div 32,Cy=trunc(Y) div 32,
                                Keys=[{A,B}||A<-lists:seq(max(0,Cx-1),min((maps:get(width,C)-1) div 32,Cx+1)),B<-lists:seq(max(0,Cy-1),min((maps:get(height,C)-1) div 32,Cy+1))],
                                Speed=yonder_strength:speed(P),
                                MotionKeys=case maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=0 andalso
                                    2*1.1*max(yonder_condition:cfg(max_move_speed),yonder_condition:cfg(exhausted_move_speed))*Speed=<60 andalso
                                    yonder_locomotion:cfg(climb_speed)*Speed=<60 of
                                    true->yonder_motion:resident_chunks(X,Y,maps:get(width,C),maps:get(height,C));false->Keys end,
                                Missing=fun(K)->[tuple_to_list(Q)||Q<-MotionKeys,not maps:is_key(Q,maps:get(K,C))] end,
                                Blockers=[B#{key=>tuple_to_list(maps:get(key,B))}||B<-yonder_store_pg:terrain_blockers(MotionKeys)],
                                {true,#{player=>maps:get(username,P),seq=>Seq,ack=>Ack,x=>X,y=>Y,
                                    handoff=>case Handoff of {_,Phase}->Phase;_->none end,
                                    busy=>case maps:get(busy,P,none) of
                                        Busy when is_map(Busy)->maps:with([action_id,seq,finish_mode],Busy);
                                        _->none end,
                                    session_status=>case process_info(maps:get(session,P),[status,message_queue_len,current_function]) of
                                        undefined->#{};
                                        Info->maps:from_list([{K,case V of T when is_tuple(T)->iolist_to_binary(io_lib:format("~p",[T]));_->V end}||{K,V}<-Info]) end,
                                    last_simulated_age_ms=>(erlang:monotonic_time(microsecond)-maps:get(last_simulated_us,P,erlang:monotonic_time(microsecond))) div 1000,
                                    pending_storage=>yonder_store_pg:pending_player(Id),
                                    active_commands=>length(yonder_commands:actor(Commands,Id)),
                                    pending_commands=>[maps:get(phase,Context,none)||#{context:=Context}<-maps:values(maps:get(queries,Commands)),
                                        maps:get(player,Context,none)=:=Id orelse maps:get(actor,maps:get(command,Context,#{}),none)=:=Id],
                                    motion_pages=>[tuple_to_list(K)||K<-MotionKeys],page_blockers=>Blockers,
                                    environment_pages=>[movement_environment_page(K)||K<-MotionKeys],
                                    missing_terrain=>Missing(chunks),missing_objects=>Missing(object_chunks)}}
                        end
            end,prioritise_diagnostic_players(Players,Targets)),16),
            Joining=element(maps:get(joining,Positions),State),
            Waiting=element(maps:get(terrain_waiting,Positions),State),
            Pins=element(maps:get(joining_pins,Positions),State),
            JoinRows=[begin
                Basic=#{player=>U,stage=>case {maps:is_key(U,Waiting),maps:is_key(U,Pins)} of
                    {true,_}->terrain;{_,true}->settlement;_->storage end},
                case maps:get(U,maps:merge(Waiting,Pins),none) of
                    {Context,Base}->
                        {Jx,Jy}=yonder_map:chunk_of(maps:get(x,Base),maps:get(y,Base)),
                        JKeys=[{A,B}||A<-lists:seq(max(0,Jx-1),min((maps:get(width,C)-1) div 32,Jx+1)),
                            B<-lists:seq(max(0,Jy-1),min((maps:get(height,C)-1) div 32,Jy+1))],
                        Basic#{x=>maps:get(x,Base),y=>maps:get(y,Base),
                            page_blockers=>[B#{key=>tuple_to_list(maps:get(key,B))}||B<-yonder_store_pg:terrain_blockers(JKeys)],
                            remaining_ms=>maps:get(deadline,Context)-erlang:monotonic_time(millisecond)};
                    _->Basic end
            end||U<-lists:sublist(maps:keys(Joining),32)],
            Watcher!{Ref,#{region=>tuple_to_list(Region),owner=>iolist_to_binary(io_lib:format("~p",[self()])),players=>Rows,joining=>JoinRows,
                terrain=>yonder_store_pg:terrain_status(),objects=>yonder_store_pg:object_status(),
                pending_objects=>[tuple_to_list(K)||K<-maps:values(maps:get(object_reads,C))],
                pending_terrain=>[tuple_to_list(K)||K<-maps:values(maps:get(terrain_reads,C))],
                retired_reads=>map_size(maps:get(retired_reads,C,#{})),
                motion_tick_age_ms=>(erlang:monotonic_time(microsecond)-element(maps:get(motion_tick_us,Positions),State)) div 1000,
                motion_work=>case element(maps:get(motion_work,Positions),State) of none->0;{Ids,_,_,_}->length(Ids) end}},
            throw(movement_snapshot_complete)
        end,100) catch
            error:{callback_failed,{gen_server,system_replace_state},{throw,movement_snapshot_complete}}->ok
        end,
        receive {Ref,Row}->file:write(F,[json:encode(Row#{timestamp_ms=>erlang:system_time(millisecond)}),"\n"]) after 0->ok end
        catch _:Reason->file:write(F,[json:encode(#{region=>tuple_to_list(Region),error=>iolist_to_binary(io_lib:format("~p",[Reason]))}),"\n"]) end
    end||{Region,Pid,_}<-Selected,erlang:monotonic_time(millisecond)<Deadline],
    movement_diagnostics_router(F,Targets),
    movement_diagnostics_environment(F),
    movement_diagnostics_sessions(F,Targets),
    case N of 2399->ok;_->timer:sleep(500) end,
    movement_diagnostics_loop(Positions,F,N+1).

movement_diagnostic_targets(Dir)->
    try {ok,B}=file:read_file(filename:join(Dir,"movement-diagnostic-targets.json")),
        true=byte_size(B)=<4096,
        maps:from_keys(lists:sublist([U||U<-json:decode(B),is_binary(U),byte_size(U)=<128],16),true)
    catch _:_ ->#{} end.
prioritise_diagnostic_owners(Owners,Targets,Limit)->
    {First,Rest}=lists:partition(fun({_,Pid,_})->maps:is_key(Pid,Targets) end,Owners),
    lists:sublist(First++Rest,Limit).
prioritise_diagnostic_players(Players,Targets)->
    {First,Rest}=lists:partition(fun({_,P})->maps:is_key(maps:get(username,P),Targets) end,maps:to_list(Players)),
    First++Rest.
movement_environment_page(K)->
    Basic=#{key=>tuple_to_list(K),resident=>false},
    try case ets:lookup(yonder_environment_cache,K) of
        [{_,Revision,_,Lease}]->Basic#{resident=>true,revision=>Revision,
            lease_remaining_ms=>case Lease of 0->0;_->max(0,Lease-erlang:monotonic_time(millisecond)) end};
        [{_,Revision,_}]->Basic#{resident=>true,revision=>Revision};
        _->Basic end
    catch error:badarg->Basic end.
movement_diagnostics_environment(F)->
    Watcher=self(),Ref=make_ref(),
    try
        try sys:replace_state(yonder_environment_cache,fun(S)->
            Watcher!{Ref,#{environment=>true,pages=>map_size(maps:get(pages,S)),
                queued_count=>map_size(maps:get(queue,S)),
                queued_pages=>[tuple_to_list(K)||K<-lists:sublist(maps:keys(maps:get(queue,S)),128)],
                urgent_count=>map_size(maps:get(urgent,S)),
                urgent_pages=>[tuple_to_list(K)||K<-lists:sublist(maps:keys(maps:get(urgent,S)),128)],
                pending=>case maps:get(pending,S) of none->none;{_,K,B}->#{key=>tuple_to_list(K),break_count=>length(B)} end}},
            throw(movement_snapshot_complete)
        end,200) catch
            error:{callback_failed,{gen_server,system_replace_state},{throw,movement_snapshot_complete}}->ok end,
        receive {Ref,Row}->file:write(F,[json:encode(Row#{timestamp_ms=>erlang:system_time(millisecond)}),"\n"])
        after 0->ok end
    catch _:Reason->file:write(F,[json:encode(#{environment=>true,error=>iolist_to_binary(io_lib:format("~p",[Reason]))}),"\n"]) end.

movement_diagnostics_sessions(F,Targets)->
    %% Alias drops late replies. Bound both admitted requests and report rows;
    %% healthy sessions return only 'none'. This run is always diagnostic.
    Alias=alias(),Sessions=lists:sublist(ranch:procs(yonder_tcp,connections),512),
    [P!{movement_diagnostic,Alias}||P<-Sessions],
    {TargetRows,OtherRows}=movement_diagnostics_sessions(length(Sessions),Targets,{#{},[]},
        erlang:monotonic_time(millisecond)+100),
    unalias(Alias),
    [file:write(F,[json:encode(Row),"\n"])||Row<-maps:values(TargetRows)++lists:reverse(OtherRows)],
    file:write(F,[json:encode(#{diagnostic_sessions=>true,requested=>length(Sessions),
        targets_received=>maps:keys(TargetRows),targets_missing=>maps:keys(maps:without(maps:keys(TargetRows),Targets))}),"\n"]).
movement_diagnostics_sessions(0,_,Rows,_)->Rows;
movement_diagnostics_sessions(N,Targets,Rows,Deadline)->
    receive
        {movement_session,_,none}->movement_diagnostics_sessions(N-1,Targets,Rows,Deadline);
        {movement_session,Pid,Row}->
            Next=retain_diagnostic_session(Targets,Row#{pid=>iolist_to_binary(io_lib:format("~p",[Pid])),
                timestamp_ms=>erlang:system_time(millisecond)},Rows),
            movement_diagnostics_sessions(N-1,Targets,Next,Deadline)
    after max(0,Deadline-erlang:monotonic_time(millisecond))->Rows end.
retain_diagnostic_session(Targets,Row,{Selected,Others}=Rows)->
    User=maps:get(player,Row),
    case maps:is_key(User,Targets) of
        true->{Selected#{User=>Row},Others};
        false when length(Others)<64-map_size(Targets)->{Selected,[Row|Others]};
        false->Rows
    end.

movement_diagnostics_router(F,Targets)->
    Watcher=self(),Ref=make_ref(),
    try
        try sys:replace_state(yonder_router,fun(S)->
            Summarise=fun(J)->#{player=>maps:get(user,J),phase=>maps:get(phase,J),
                destination=>iolist_to_binary(io_lib:format("~p",[maps:get(destination,J,none)])),
                remaining_ms=>maps:get(deadline,J)-erlang:monotonic_time(millisecond)} end,
            Prioritise=fun(Jobs0)->Jobs=case is_map(Jobs0) of true->maps:values(Jobs0);false->Jobs0 end,
                {First,Rest}=lists:partition(fun(J)->maps:is_key(maps:get(user,J),Targets) end,Jobs),
                lists:sublist(First++Rest,32) end,
            Queued=lists:append([[J#{destination=>Pid,phase=>regional_wait}||J<-queue:to_list(Q)]
                ||{Pid,Q}<-maps:to_list(maps:get(destination_waiting,S,#{}))]),
            Watcher!{Ref,#{router=>true,
                residency=>maps:get(usage,S),residency_limits=>maps:get(limits,S),
                jobs=>[Summarise(J)||J<-Prioritise(maps:get(jobs,S))],
                requests=>[Summarise(J)||J<-Prioritise(maps:get(requests,S))],
                queued=>[Summarise(J)||J<-Prioritise(Queued)],queued_count=>length(Queued)}},
            throw(movement_snapshot_complete)
        end,500) catch
            error:{callback_failed,{gen_server,system_replace_state},{throw,movement_snapshot_complete}}->ok
        end,
        receive {Ref,Row}->file:write(F,[json:encode(Row#{timestamp_ms=>erlang:system_time(millisecond)}),"\n"])
        after 500->ok end
    catch _:_->ok end.

%% Lower-overhead diagnosis than tracing every function. These are runtime
%% state durations and reduction counts, not per-function CPU attribution.
runtime_profile(Dir)->
    Before=maps:from_list([{P,R}||P<-processes(),{reductions,R}<-[process_info(P,reductions)]]),
    msacc:start(5000),
    Rows=lists:reverse(lists:sort([{max(0,R-maps:get(P,Before)),P,
        process_info(P,[registered_name,current_function,initial_call])}
        ||P<-maps:keys(Before),{reductions,R}<-[process_info(P,reductions)]])),
    {ok,F}=file:open(filename:join(Dir,"region-profile.txt"),[write]),
    try msacc:print(F,msacc:stats(),#{}),
        io:format(F,"~nTop 40 process reduction deltas over five seconds:~n~p~n",[lists:sublist(Rows,40)])
    after file:close(F) end.

%% Test-only opt-in: this function can run only after explicit preparation in
%% the empty fixture directory above. It is not an importer/backfill command.
ecology_seed("legacy")->ok;
ecology_seed(Mode) when Mode=:= "disabled";Mode=:= "normal";Mode=:= "backlog"->
    {C,W}=get(fixture_pg),Now=case os:getenv("YONDER_ECOLOGY_EPOCH_MINUTE") of
        false->erlang:system_time(second) div 60;EpochText->list_to_integer(EpochText) end,
    true=Now>310000,true=Now<16#100000000,put(ecology_epoch_minute,Now),
    Due=Now-case Mode of "backlog"->180*1440;_->0 end,
    Established=Due-120*1440,
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"capacity ecology v1">>)]),
    Baseline=binary:copy(<<0,0,128,128,0,8,1,0>>,1024),
    Empty=yonder_ecology:new(0,Established),
    %% Alternating seeded and ready frontier tiles make the cost independent
    %% of incidental spawn/travel choices. Each job still obeys normal limits.
    State=lists:foldl(fun(I,S)->yonder_ecology:edit(S,I,case I rem 2 of
        0->#{cover=>8};1->#{suitable_since=>Established} end) end,Empty,lists:seq(0,1023)),
    {ok,_,Chunks}=epgsql:equery(C,"SELECT x,y FROM yonder_chunks WHERE world_id=$1 ORDER BY y,x",[W]),
    [begin
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface)"
            " VALUES($1,$2,$3,$4,$5,$6,$7,64,$8)",[W,X,Y,Baseline,State,yonder_ecology:candidates(),binary:copy(<<8>>,128),yonder_ecology:surface(State)]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,$2,$3,$4,$4,$5)",
            [W,X,Y,Due,yonder_ecology:candidates(lists:seq(0,1023))])
    end||{X,Y}<-Chunks],
    %% Seed exact occupancy from the already imported durable fixture trees.
    %% This path is accessible only during new disposable fixture preparation.
    {ok,_,Rows}=epgsql:equery(C,"SELECT id,payload FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted",[W]),
    [begin
        T=(yonder_tree_payload:decode(Payload))#{natural=>true},Body=term_to_binary(T,[deterministic]),
        {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET payload=$3 WHERE world_id=$1 AND id=$2",[W,Id,Body]),
        ok=yonder_ecology_pg:tree_update(C,W,#{id=>Id,payload=>Body})
    end||{Id,Payload}<-Rows],
    %% These are explicitly old fixture pines, not freshly generated trees.
    %% Keep their first establishment attempt due in active/backlog workloads.
    {ok,_,Pages}=epgsql:equery(C,"SELECT x,y,trees FROM yonder_ecology_pages WHERE world_id=$1",[W]),
    [begin Aged= << <<(case M of 0->0;_->1 end):32/little,(case M of 0->0;_->Due-43200 end):32/little>>
            || <<M:32/little,_:32>> <= Summary >>,
        {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$4 WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Aged])
    end||{X,Y,Summary}<-Pages],ok.

%% Four small completed homes in each of sixteen central chunks. The occupied
%% cells avoid fixture pine locations. Normal entity mutations create building
%% claims, collision footprints and ecological protection; no bypass SQL.
fixture_settlement(D)->
    Middle=D div 64,
    %% Quarry actors work the exposed strips at x mod 16 = 4..7. Keep
    %% their nearest corners outside intact homes in the combined long-run
    %% fixture; building-protection rejections have separate integration tests.
    Offset=case os:getenv("YONDER_LOAD_QUARRY_WORK") of "1"->8;_->0 end,
    Origins=[{Cx*32+X,Cy*32+Y}||Cx<-lists:seq(Middle-2,Middle+1),
        Cy<-lists:seq(Middle-2,Middle+1),{X,Y}<-[{2+Offset,2},{18+Offset,2},{2+Offset,14},{18+Offset,14}]],
    [begin
        I=yonder_item:new(fixture_pg:allocate(item),building_plan,60.0),
        Tiles=[{A,B}||A<-lists:seq(X,X+2),B<-lists:seq(Y,Y+2)],
        Edges=[{h,A,B}||A<-lists:seq(X,X+2),B<-[Y,Y+3]]++
              [{v,A,B}||A<-[X,X+3],B<-lists:seq(Y,Y+2)],
        Section=#{type=>timber_wall,progress=>10,required=>10,quality=>60.0,damage=>0,
            last_decay_ms=>maps:get(last_decay_ms,I)},
        Sections=(maps:from_list([{E,Section}||E<-Edges]))#{
            {h,X+1,Y}=>Section#{type=>wooden_door,open=>true}},
        ok=fixture_pg:save_ground_item(I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,
            fixed=>true,finished=>true,tiles=>Tiles,sections=>Sections,
            roofs=>maps:from_list([{T,Section#{type=>wooden_roof}}||T<-Tiles])})
    end||{X,Y}<-Origins],length(Origins).

fixture_trees(D)->
    Positions=[{Cx*32+X,Cy*32+Y}||Cx<-lists:seq(0,D div 32-1),Cy<-lists:seq(0,D div 32-1),
        {X,Y}<-[{5,5},{10,5},{15,10},{20,10},{5,20},{10,25},{20,20},{25,25}]],
    maps:from_list([{I,#{id=>I,type=>0,stage=>3,tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,yaw=>I rem 256,scale=>128}}
        ||{I,{X,Y}}<-lists:zip(lists:seq(1,length(Positions)),Positions)]).

%% One deer per occupied chunk, up to 256, alongside normal players and pines.
%% Seed through the normal durable mutation path so population and admission
%% constraints apply. Runtime movement, grazing and storage remain unchanged.
fixture_animals(D,Span)->
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    Side=min(16,Span div 32),Offset=(D-Side*32) div 2,
    Positions=[{Offset+X*32+12.5,Offset+Y*32+16.5}||X<-lists:seq(0,Side-1),Y<-lists:seq(0,Side-1)],
    Ids=[begin
        I=yonder_animal:new(fixture_pg:allocate(animal),deer,Pos,Now,N),Id=maps:get(id,I),
        {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Id,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
            crypto:hash(sha256,term_to_binary(I)),[{Id,0,0}],[{put,yonder_animal_pg:row(I)}],<<>>}),Id
    end||{N,Pos}<-lists:zip(lists:seq(1,length(Positions)),Positions)],
    put(fixture_animals,{W,Ids}),length(Positions).

animals_final()->
    case get(fixture_animals) of
        undefined->ok;
        {W,Ids}->
            {ok,C}=epgsql:connect(yonder_db_config:connection()),
            try
                {ok,_,[{Changed}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities"
                    " WHERE world_id=$1 AND id=ANY($2::bigint[]) AND revision>1",[W,Ids]),
                io:format("FINAL ~s~n",[json:encode(#{animals_with_committed_updates=>Changed})])
            after epgsql:close(C) end
    end.

terrain_final()->
    case os:getenv("YONDER_LOAD_TERRAIN_WORK")=:= "1" orelse os:getenv("YONDER_LOAD_QUARRY_WORK")=:= "1" of
        true->
            {_,W}=persistent_term:get(fixture_pg),
            {ok,C}=epgsql:connect(yonder_db_config:connection()),
            try
                %% Post-load verification only. Compare against immutable
                %% imported geology so consolidation cannot erase evidence.
                {ok,_,[{Changed,RockChanged}]}=epgsql:equery(C,"WITH corners AS ("
                    " SELECT substring(g.snapshot FROM i*9+1 FOR 9) old,"
                    " coalesce(o.value,substring(c.snapshot FROM i*9+1 FOR 9)) current"
                    " FROM yonder_chunks c JOIN yonder_geology_reference g USING(world_id,x,y)"
                    " CROSS JOIN LATERAL generate_series(0,octet_length(c.snapshot)/9-1) n(i)"
                    " LEFT JOIN yonder_corner_overlays o ON o.world_id=c.world_id AND o.chunk_x=c.x"
                    " AND o.chunk_y=c.y AND o.corner_index=n.i WHERE c.world_id=$1)"
                    " SELECT count(*) FILTER(WHERE old<>current),"
                    " count(*) FILTER(WHERE substring(old FROM 6 FOR 4)<>substring(current FROM 6 FOR 4)) FROM corners",[W]),
                io:format("FINAL ~s~n",[json:encode(#{terrain_committed_corners=>Changed,quarry_committed_corners=>RockChanged})])
            after epgsql:close(C) end;
        _->ok
    end.

commands(Root,Dir) ->
    case io:get_line("") of
        "restart\n" -> exit(whereis(yonder_router), kill), commands(Root,Dir);
        "diagnose\n" ->
            spawn(fun()->movement_diagnostics(Root,Dir,2399) end),commands(Root,Dir);
        "stop\n" ->
            case whereis(yonder_ecology_jobs) of undefined->ok;_->yonder_ecology_jobs:set_enabled(false) end,
            animals_final(),
            terrain_final(),
            whereis(yonder_metrics) ! sample,
            yonder_metrics:snapshot(),
            application:stop(yonder), halt(0);
        eof -> application:stop(yonder), halt(0);
        _ -> commands(Root,Dir)
    end.
