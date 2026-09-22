-module(yonder_router).
-behaviour(gen_server).
-export([start_link/0,init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).
-export([boot/0,register/2,owner/1,player/1,named/1,join/2,publish/2,remove/1,
    habitat_focus/0,public/1,nearby/4,nearby/5,subscribers/1,owners/0,changed/1,changed_animals/1,content_revision/0,invalidations/0,status/0,watch/1,unwatch/1,reserve/2,pressure/0,climate/0,set_climate/1]).

%% The router handles bounded login/activation/recovery work. Authenticated
%% sessions address their region PID and intent table directly.
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
boot()->persistent_term:get({?MODULE,boot}).
register(Region,Token)->gen_server:call(?MODULE,{register,Region,Token,self()}).
owner(Region)->case ets:lookup(yonder_region_routes,Region) of
    [{Region,Pid,Token}]->{ok,Pid,Token}; []->none end.
owners()->[R || R={_,_,_}<-ets:tab2list(yonder_region_routes)].
player(Id)->case public(Id) of #{owner:=Pid}->Pid; _->whereis(yonder_world) end.
named(User0)->
    User=case User0 of B when is_binary(B)->B; A when is_atom(A)->atom_to_binary(A); L->unicode:characters_to_binary(L) end,
    case ets:lookup(yonder_player_names,User) of
        [{User,Id,_}]->case public(Id) of #{owner:=P}->P; _->gen_server:call(?MODULE,{resolve,User},10000) end;
        []->gen_server:call(?MODULE,{resolve,User},10000)
    end.
join(Sid,User)->gen_server:call(?MODULE,{join,Sid,User},10000).
status()->gen_server:call(?MODULE,status).
climate()->[{climate,C}]=ets:lookup(yonder_region_routes,climate),C.
set_climate(C)->gen_server:cast(?MODULE,{climate,C}).
reserve(_,0)->ok;
reserve(Kind,Delta)->case get(yonder_region_identity) of
    undefined->ok; _->gen_server:call(?MODULE,{reserve,Kind,Delta}) end.
pressure()->case ets:lookup(yonder_region_routes,budget) of [{_,P}]->P; _->false end.

init([])->
    {ok,Loaded}=yonder_store:load_map(),
    _=yonder_store:load_buried(),
    Context=get(yonder_store_pg),
    {Sx,Sy,_}=maps:get(spawn,Loaded),Region=yonder_regions:from_tile({Sx,Sy}),
    Shared=yonder_distant:shared(maps:get(distant,Loaded),maps:get(tree_occupancy,Loaded)),
    CleanContext=Context#{chunks=>#{},rows=>#{},object_chunks=>#{},object_bytes=>0,
        cooldowns=>#{},walls=>#{},items=>#{},buried=>#{}},
    erase(yonder_store_pg),
    Boot=(maps:without([corners,trees],Loaded))#{distant=>Shared,tree_occupancy=>shared,context=>CleanContext,primary=>Region},
    persistent_term:put({?MODULE,boot},Boot),
    [ets:new(T,[named_table,public,set,{read_concurrency,true},{write_concurrency,true}]) ||
        T<-[yonder_combat_handoffs,yonder_vessel_transits,yonder_region_routes,yonder_player_replicas,yonder_player_names,yonder_player_subscriptions,yonder_replica_dirty,yonder_overview_dirty]],
    [ets:new(T,[named_table,public,bag,{read_concurrency,true},{write_concurrency,true}]) ||
        T<-[yonder_player_cells,yonder_chunk_subscribers,yonder_chunk_readers]],
    ets:insert(yonder_region_routes,{climate,yonder_climate:new(maps:get(width,Boot),maps:get(height,Boot))}),
    ets:insert(yonder_region_routes,{content_revision,atomics:new(1,[])}),
    erlang:send_after(yonder_climate:tick_ms(),self(),climate_tick),
    erlang:send_after(50,self(),overview_tick),
    erlang:send_after(1000,self(),join_deadlines),
    {ok,#{boot=>Boot,overview=>#{},jobs=>#{},starting=>#{},retiring=>#{},waiting=>#{},monitors=>#{},requests=>#{},residency=>#{},usage=>#{terrain=>0,objects=>0,commits=>0},
        limits=>#{commits=>67108864,terrain=>application:get_env(yonder,terrain_resident_pages,4096),objects=>application:get_env(yonder,object_resident_bytes,268435456)}}}.

handle_call({reserve,Kind,Delta},{Pid,_},S)->
    Usage=maps:get(usage,S),Used=maps:get(Kind,Usage),Limit=maps:get(Kind,maps:get(limits,S)),
    All=maps:get(residency,S),Own=maps:get(Pid,All,#{terrain=>0,objects=>0,commits=>0}),
    case Used+Delta=<Limit andalso maps:get(Kind,Own)+Delta>=0 of
        true->NextUsage=Usage#{Kind=>Used+Delta},
            Pressure=maps:get(terrain,NextUsage)>maps:get(terrain,maps:get(limits,S))*3 div 4 orelse
                maps:get(objects,NextUsage)>maps:get(objects,maps:get(limits,S))-83886080,
            ets:insert(yonder_region_routes,{budget,Pressure}),
            {reply,ok,S#{usage=>NextUsage,residency=>All#{Pid=>Own#{Kind=>maps:get(Kind,Own)+Delta}}}};
        false->{reply,{error,residency_budget},S}
    end;
handle_call(status,_,S)->{reply,#{regions=>length(owners()),players=>ets:info(yonder_player_replicas,size),
    residency=>maps:get(usage,S),limits=>maps:get(limits,S),joins=>map_size(maps:get(jobs,S))+map_size(maps:get(requests,S)),starting=>map_size(maps:get(starting,S))},S};
handle_call({register,Region,Token,Pid},_,S)->
    case owner(Region) of
        {ok,Old,_} when Old=/=Pid->
            case is_process_alive(Old) of true->{reply,{error,already_owned},S}; false->registered(S,Region,Token,Pid) end;
        _->registered(S,Region,Token,Pid)
    end;
handle_call({resolve,User},From,S)->start_join(S,element(1,From),User,resolve,From);
handle_call({join,Sid,User},From,S)->start_join(S,Sid,User,immediate,From);
handle_call({session_join,Sid,User},From,S)->start_join(S,Sid,User,staged,From);
handle_call(_,_,S)->{reply,{error,unknown},S}.
registered(S,Region,Token,Pid)->
    ets:insert(yonder_region_routes,{Region,Pid,Token}),Ref=monitor(process,Pid),
    {reply,ok,S#{monitors=>(maps:get(monitors,S))#{Ref=>{Region,Pid,Token}}}}.
start_join(S,Sid,User,Mode,From)->
    Count=map_size(maps:get(jobs,S))+map_size(maps:get(requests,S))+lists:sum([length(Js) || Js<-maps:values(maps:get(waiting,S))]),
    case Count<64 of
        false->{reply,{error,<<"Login busy; please rejoin">>},S};
        true->
            C=maps:get(context,maps:get(boot,S)),
            Q={runtime,maps:get(runtime_epoch,C),{get_player_identity,maps:get(world,C),maps:get(generation,C),User}},
            Job=#{sid=>Sid,user=>User,mode=>Mode,from=>From,phase=>identity,deadline=>erlang:monotonic_time(millisecond)+10000},
            Next=case ets:lookup(yonder_player_names,User) of
                [{User,Id,_}]->case public(Id) of #{owner:=Pid}->dispatch(S,Job,Pid); _->submit(S,Q,Job) end;
                []->submit(S,Q,Job) end,
            {noreply,Next}
    end.
submit(S,Q,Job)->case yonder_db_pool:submit(Q) of
    {ok,_,Ref}->S#{jobs=>(maps:get(jobs,S))#{Ref=>Job#{query=>Q}}};
    {error,R} when R=:=busy; R=:=unavailable ->retry_join(S,Job#{query=>Q},storage);
    {error,_}->failed_join(S,Job) end.
%% Retain at most one bounded job per caller. Reads are safe to repeat; a
%% rejected regional join has already retired its previous continuation.
retry_join(S,Job,Kind)->
    case maps:get(deadline,Job)>erlang:monotonic_time(millisecond)+100 andalso is_process_alive(maps:get(sid,Job)) of
        true->Ref=make_ref(),erlang:send_after(100,self(),{retry_join,Ref,Kind}),
            yonder_metrics:add(join_storage_retries),S#{jobs=>(maps:get(jobs,S))#{Ref=>Job}};
        false->failed_join(S,Job)
    end.
handle_cast({climate,C},S)->
    ets:insert(yonder_region_routes,{climate,C}),[P!{regional_climate,C,debug} || {_,P,_}<-owners()],{noreply,S};
handle_cast(_,S)->{noreply,S}.
handle_info({retry_join,Ref,Kind},S)->
    case maps:take(Ref,maps:get(jobs,S)) of
        error->{noreply,S};
        {J,Rest}->Next=S#{jobs=>Rest},
            case Kind of
                storage->{noreply,submit(Next,maps:get(query,J),J)};
                regional->C=maps:get(context,maps:get(boot,S)),
                    {noreply,submit(Next,{runtime,maps:get(runtime_epoch,C),
                        {get_player_identity,maps:get(world,C),maps:get(generation,C),maps:get(user,J)}},J#{phase=>identity})}
            end
    end;
handle_info({retry_online,Ref},S)->
    case maps:take(Ref,maps:get(jobs,S)) of
        error->{noreply,S};
        {J,Rest}->C=maps:get(context,maps:get(boot,S)),
            {noreply,submit(S#{jobs=>Rest},{runtime,maps:get(runtime_epoch,C),
                {get_player_identity,maps:get(world,C),maps:get(generation,C),maps:get(user,J)}},J#{phase=>identity})}
    end;
handle_info(join_deadlines,S)->
    ets:select_delete(yonder_combat_handoffs,[{{'_','_','_','$1','_'},[{'<','$1',erlang:monotonic_time(millisecond)}],[true]}]),
    Now=erlang:monotonic_time(millisecond),
    Live=fun(J)->maps:get(deadline,J)>Now andalso is_process_alive(maps:get(sid,J)) end,
    Filter=fun(_,J)->case Live(J) of true->true; false->gen_server:reply(maps:get(from,J),{error,<<"Region login expired">>}),false end end,
    Jobs=maps:filter(Filter,maps:get(jobs,S)),
    Requests=maps:filter(fun(Ref,J)->case Filter(Ref,J) of true->true;
        false->_=gen_server:receive_response(Ref,0),false end end,maps:get(requests,S)),
    Waiting=maps:map(fun(_,Js)->[J || J<-Js,Filter(none,J)] end,maps:get(waiting,S)),
    erlang:send_after(1000,self(),join_deadlines),{noreply,S#{jobs=>Jobs,requests=>Requests,waiting=>Waiting}};
handle_info(overview_tick,S)->
    erlang:send_after(50,self(),overview_tick),
    Pending=maps:get(overview,S),
    Keys=case ets:select(yonder_overview_dirty,[{{'$1','_'},[],['$1']}],4) of '$end_of_table'->[]; {Ks,_}->Ks end,
    C=maps:get(context,maps:get(boot,S)),
    Next=lists:foldl(fun({X,Y}=K,A)->
        case map_size(A)<4 andalso not lists:member(K,maps:values(A)) of
            true->case yonder_db_pool:submit({runtime,maps:get(runtime_epoch,C),{chunk_overview,maps:get(world,C),maps:get(generation,C),X,Y}}) of
                {ok,_,Ref}->ets:delete(yonder_overview_dirty,K),A#{Ref=>K}; _->A end;
            false->A end
    end,Pending,Keys),{noreply,S#{overview=>Next}};
handle_info({yonder_db,Ref,Result},#{overview:=Pending}=S) when is_map_key(Ref,Pending)->
    {X,Y}=K=maps:get(Ref,Pending),
    case Result of {ok,V}->yonder_distant:install_shared(maps:get(distant,maps:get(boot,S)),X,Y,V);
        _->ets:insert(yonder_overview_dirty,{K,true}) end,
    {noreply,S#{overview=>maps:remove(Ref,Pending)}};
handle_info(climate_tick,S)->
    C=yonder_climate:tick(climate(),yonder_climate:tick_ms()),
    ets:insert(yonder_region_routes,{climate,C}),[P!{regional_climate,C,tick} || {_,P,_}<-owners()],
    erlang:send_after(yonder_climate:tick_ms(),self(),climate_tick),{noreply,S};
handle_info({yonder_db,Ref,Result},S)->case maps:take(Ref,maps:get(jobs,S)) of
    error->{noreply,S};
    {Job,Rest}->{noreply,located(S#{jobs=>Rest},Job,Result)} end;
handle_info({retire_region,Region,Pid,Token},S)->
    Retiring=maps:get(retiring,S),
    case owner(Region)=:={ok,Pid,Token} andalso Region=/=maps:get(primary,maps:get(boot,S))
        andalso not maps:is_key(Region,Retiring) of
        true->Pid!{retire_probe,Region,Token},
            {noreply,S#{retiring=>Retiring#{Region=>{Pid,Token,probing}}}};
        false->{noreply,S}
    end;
handle_info({retire_ready,Region,Pid,Token,Ready},S)->
    case maps:get(Region,maps:get(retiring,S),none) of
        {Pid,Token,probing} when Ready->
            ets:delete_object(yonder_region_routes,{Region,Pid,Token}),Parent=self(),
            spawn(fun()->Result=yonder_region_sup:stop_region(Region),Parent!{region_retired,Region,Result} end),
            {noreply,S#{retiring=>(maps:get(retiring,S))#{Region=>{Pid,Token,stopping}}}};
        {Pid,Token,probing}->{noreply,S#{retiring=>maps:remove(Region,maps:get(retiring,S))}};
        _->{noreply,S}
    end;
handle_info({region_retired,Region,_},S)->
    yonder_metrics:add(regions_retired),
    {noreply,S#{retiring=>maps:remove(Region,maps:get(retiring,S))}};
handle_info({region_started,Region,Result},S)->
    Next=S#{starting=>maps:remove(Region,maps:get(starting,S)),waiting=>maps:remove(Region,maps:get(waiting,S))},
    Jobs=maps:get(Region,maps:get(waiting,S),[]),
    {noreply,lists:foldl(fun(J,A)->case Result of
        {ok,Pid}->dispatch(A,J,Pid);
        {error,{already_started,Pid}}->dispatch(A,J,Pid);
        _->gen_server:reply(maps:get(from,J),{error,<<"Region unavailable; please rejoin">>}),A end end,Next,Jobs)};
handle_info({'DOWN',Ref,process,_,_}=Message,S)->case maps:take(Ref,maps:get(monitors,S)) of
    error->{noreply,check_requests(Message,S)};
    {{Region,Pid,Token},Rest}->
        ets:delete_object(yonder_region_routes,{Region,Pid,Token}),
        %% Only this incarnation's replicas/subscriptions are removed. Other
        %% regions keep ticking and their sessions keep the same PID binding.
        [remove_owned(Id,Pid) || {Id,#{owner:=P}}<-ets:tab2list(yonder_player_replicas),P=:=Pid],
        %% A successor may already have published the same player ID. Remove
        %% only the dead incarnation's residual index rows in that race.
        ets:match_delete(yonder_player_cells,{'_','_',Pid}),
        ets:match_delete(yonder_chunk_subscribers,{'_','_',Pid}),
        ets:match_delete(yonder_player_names,{'_','_',Pid}),
        ets:match_delete(yonder_player_subscriptions,{{'_',Pid},'_'}),
        ets:match_delete(yonder_replica_dirty,{{Pid,'_'},'_'}),
        Keys=[K || {K,_}<-ets:match_object(yonder_chunk_readers,{'_',Pid})],
        ets:match_delete(yonder_chunk_readers,{'_',Pid}),
        [begin ets:insert(yonder_overview_dirty,{K,true}),
            [mark_dirty(P,K) || {_,P}<-ets:lookup(yonder_chunk_readers,K)] end || K<-Keys],
        Own=maps:get(Pid,maps:get(residency,S),#{terrain=>0,objects=>0,commits=>0}),
        Usage=maps:map(fun(K,V)->V-maps:get(K,Own) end,maps:get(usage,S)),
        Retiring=maps:get(retiring,S),
        Remaining=case maps:get(Region,Retiring,none) of {Pid,Token,probing}->maps:remove(Region,Retiring);_->Retiring end,
        {noreply,S#{monitors=>Rest,usage=>Usage,retiring=>Remaining,residency=>maps:remove(Pid,maps:get(residency,S))}}
    end;
handle_info(Message,S)->{noreply,check_requests(Message,S)}.

located(S,Job,{error,R}) when R=:=busy; R=:=unavailable ->retry_join(S,Job,storage);
located(S,#{phase:=identity}=Job,{ok,Id})->
    C=maps:get(context,maps:get(boot,S)),
    submit(S,{runtime,maps:get(runtime_epoch,C),{get_entity_state,maps:get(world,C),maps:get(generation,C),Id}},Job#{phase=>location});
located(S,#{phase:=identity}=Job,not_found)->activate(S,Job,maps:get(primary,maps:get(boot,S)));
located(S,#{phase:=location}=Job,{ok,#{entity:=Row,checkpoint:=CP}})->
    C=maps:get(context,maps:get(boot,S)),
    case yonder_checkpoints:restore(maps:get(generation,C),Row,CP) of
        {ok,#{x:=X,y:=Y}=Life}->Region=maps:get(ship_region,Life,yonder_regions:from_tile({X,Y})),
            case ets:lookup(yonder_player_names,maps:get(user,Job)) of
            [{_,Id,_}]->case public(Id) of #{owner:=Pid}->dispatch(S,Job,Pid); _->activate(S,Job,Region) end;
            []->activate(S,Job,Region) end;
        _->failed_join(S,Job)
    end;
located(S,Job,_)->failed_join(S,Job).
failed_join(S,J)->gen_server:reply(maps:get(from,J),{error,<<"Login storage unavailable">>}),S.
activate(S,Job,Region)->case maps:is_key(Region,maps:get(retiring,S)) of
    true->retry_join(S,Job,regional);false->activate_ready(S,Job,Region) end.
activate_ready(S,Job,Region)->case owner(Region) of
    {ok,Pid,_}->case is_process_alive(Pid) of true->dispatch(S,Job,Pid); false->start_region(S,Job,Region) end;
    none->start_region(S,Job,Region)
end.
start_region(S,Job,Region)->
    Waiting=maps:get(waiting,S),Starting=maps:get(starting,S),
    RegionCount=length(owners()),
    case maps:is_key(Region,Starting) of
        true->S#{waiting=>Waiting#{Region=>[Job|maps:get(Region,Waiting,[])]}};
        false when map_size(Starting)<8,RegionCount+map_size(Starting)<4096->
            Parent=self(),Primary=maps:get(primary,maps:get(boot,S)),
            spawn(fun()->Result=case Region=:=Primary of true->await_primary(Region,500);
                false->try yonder_region_sup:start_region(Region) catch C:R->{error,{C,R}} end end,
                Parent!{region_started,Region,Result} end),
            S#{starting=>Starting#{Region=>true},waiting=>Waiting#{Region=>[Job]}};
        false->failed_join(S,Job)
    end.
dispatch(S,#{mode:=resolve,from:=From},Pid)->gen_server:reply(From,Pid),S;
dispatch(S,Job,Pid)->
    #{sid:=Sid,user:=User,mode:=Mode}=Job,
    Q=case Mode of staged->{session_join,Sid,User}; immediate->{join,Sid,User} end,
    Ref=gen_server:send_request(Pid,{regional_request,Q}),
    S#{requests=>(maps:get(requests,S))#{Ref=>Job}}.
check_requests(Message,S)->
    lists:foldl(fun({Ref,Job},A)->case gen_server:check_response(Message,Ref) of
        no_reply->A;
        {reply,{error,<<"Already online">>}=Reply}->
            Next=A#{requests=>maps:remove(Ref,maps:get(requests,A))},
            case maps:get(online_retry,Job,0)<3 of
                true->Retry=make_ref(),erlang:send_after(100,self(),{retry_online,Retry}),
                    Next#{jobs=>(maps:get(jobs,Next))#{Retry=>Job#{online_retry=>maps:get(online_retry,Job,0)+1}}};
                false->gen_server:reply(maps:get(from,Job),Reply),Next end;
        {reply,{error,Reason}} when Reason=:=<<"Recovery storage unavailable; please rejoin">>;
                                  Reason=:=<<"Join storage busy; please rejoin">> ->
            retry_join(A#{requests=>maps:remove(Ref,maps:get(requests,A))},Job,regional);
        {reply,Reply}->gen_server:reply(maps:get(from,Job),Reply),A#{requests=>maps:remove(Ref,maps:get(requests,A))};
        {error,_}->failed_join(A#{requests=>maps:remove(Ref,maps:get(requests,A))},Job)
    end end,S,maps:to_list(maps:get(requests,S))).

%% Versioned, coalesced public replicas. A stale PID/token is never readable
%% after region replacement. No inventories or condition state are replicated.
publish(P,Z)->
    #{id:=Id,session:=Sid,username:=Name,x:=X,y:=Y}=P,
    {Region,Token}=get(yonder_region_identity),
    Cell=yonder_map:aoi_cell(X,Y),Chunks=maps:get(chunks,P,sets:new([{version,2}])),
    Previous=case get({?MODULE,published,Id}) of undefined->#{}; V->V end,
    OldCell=maps:get(cell,Previous,none),OldChunks=maps:get(chunks,Previous,sets:new([{version,2}])),
    case OldCell=:=Cell of true->ok; false->
        ets:delete_object(yonder_player_cells,{OldCell,Id,self()}),ets:insert(yonder_player_cells,{Cell,Id,self()}) end,
    case OldChunks=:=Chunks of true->ok; false->
        [ets:delete_object(yonder_chunk_subscribers,{K,Id,self()}) || K<-sets:to_list(sets:subtract(OldChunks,Chunks))],
        [ets:insert(yonder_chunk_subscribers,{K,Id,self()}) || K<-sets:to_list(sets:subtract(Chunks,OldChunks))],
        ets:insert(yonder_player_subscriptions,{{Id,self()},Chunks}) end,
    Value=#{id=>Id,x=>X,y=>Y,z=>Z,yaw=>maps:get(yaw,P),username=>Name,name=>Name,session=>Sid,
        combat_life=>maps:get(combat_life,P,maps:get(owner_epoch,P,0)),
        combat_target=>maps:get(target,maps:get(combat,P,#{}),0),pending_death=>maps:get(pending_death,P,false),awaiting_respawn=>maps:get(awaiting_respawn,P,false),
        ship_id=>maps:get(ship_id,P,0),leaving=>maps:get(leaving,P,false),cell=>Cell,region=>Region,owner=>self(),token=>Token,mine_cell=>maps:get(mine_cell,P,0)},
    case maps:get(pose,Previous,none)=:=Value of true->ok; false->ets:insert(yonder_player_replicas,{Id,Value}) end,
    put({?MODULE,published,Id},#{cell=>Cell,chunks=>Chunks,pose=>Value}),
    ets:insert(yonder_player_names,{Name,Id,self()}),ok.

%% Bounded, rotating sample of online poses. Each maintenance worker keeps its
%% own continuation; no player list or world-sized priority queue is retained.
habitat_focus()->
    case ets:whereis(yonder_player_replicas) of
        undefined->[];
        _->
            Result=case get(animal_player_cursor) of
                undefined->ets:select(yonder_player_replicas,[{'_',[],['$_']}],1);
                Cursor->case ets:select(Cursor) of
                    '$end_of_table'->ets:select(yonder_player_replicas,[{'_',[],['$_']}],1);
                    Page->Page end
            end,
            case Result of
                '$end_of_table'->erase(animal_player_cursor),[];
                {[{_,#{x:=X,y:=Y}}],Next}->
                    case Next of '$end_of_table'->erase(animal_player_cursor);_->put(animal_player_cursor,Next) end,
                    [{trunc(X) div 32+Dx,trunc(Y) div 32+Dy}||Dx<-[-1,0,1],Dy<-[-1,0,1],
                        trunc(X) div 32+Dx>=0,trunc(Y) div 32+Dy>=0]
            end
    end.

public(Id)->case ets:lookup(yonder_player_replicas,Id) of
    [{_,#{region:=Region,owner:=Pid,token:=Token}=V}]->case owner(Region) of
        {ok,Pid,Token}->V; _->none end;
    []->none end.
remove(Id)->erase({?MODULE,published,Id}),remove_owned(Id,self()).
remove_owned(Id,Pid)->case ets:lookup(yonder_player_replicas,Id) of
    [{_,#{owner:=Pid}=V}]->case ets:select_delete(yonder_player_replicas,[{{Id,V},[],[true]}]) of
        1->remove_indices(Id,V); _->ok end;
    _->ok end.
remove_indices(Id,V)->
    Pid=maps:get(owner,V),ets:delete_object(yonder_player_cells,{maps:get(cell,V),Id,Pid}),
    case ets:take(yonder_player_subscriptions,{Id,Pid}) of
        [{_,Chunks}]->[ets:delete_object(yonder_chunk_subscribers,{K,Id,Pid}) || K<-sets:to_list(Chunks)]; []->ok end,
    ets:delete_object(yonder_player_names,{maps:get(username,V),Id,Pid}),ok.
nearby(X,Y,W,H)->
    [V || Cell<-yonder_map:aoi_cells_near(X,Y,W,H),{_,Id,Pid}<-ets:lookup(yonder_player_cells,Cell),
        V<-[public(Id)],is_map(V),maps:get(owner,V)=:=Pid,
        yonder_map:in_range({X,Y},{maps:get(x,V),maps:get(y,V)},yonder_map:local_range())].
%% Animal activation uses an explicit margin around its interaction radius.
nearby(X,Y,W,H,Radius) when Radius>0,Radius=<64->
    Size=yonder_map:aoi_cell_size(),
    Cells=[{Cx,Cy}||Cx<-lists:seq(max(0,floor(X-Radius) div Size),min((W-1) div Size,floor(X+Radius) div Size)),
        Cy<-lists:seq(max(0,floor(Y-Radius) div Size),min((H-1) div Size,floor(Y+Radius) div Size))],
    lists:sublist([V||Cell<-Cells,{_,Id,Pid}<-ets:lookup(yonder_player_cells,Cell),
        V<-[public(Id)],is_map(V),maps:get(owner,V)=:=Pid,
        yonder_map:in_range({X,Y},{maps:get(x,V),maps:get(y,V)},Radius)],512).
subscribers(Chunks)->lists:usort([maps:get(session,V) || K<-Chunks,{_,Id,Pid}<-ets:lookup(yonder_chunk_subscribers,K),
    V<-[public(Id)],is_map(V),maps:get(owner,V)=:=Pid]).
changed(Resources)->case whereis(?MODULE) of undefined->ok; _->changed_live(Resources) end.
changed_animals(Resources)->case whereis(?MODULE) of undefined->ok; _->changed_live(Resources,animal_deltas) end.
%% One shared fence covers the brief gap between old and new subscriptions.
%% Conservatively refresh retained chunks if any world content changed there.
content_revision()->
    [{content_revision,Counter}]=ets:lookup(yonder_region_routes,content_revision),
    atomics:get(Counter,1).
changed_live(Resources)->changed_live(Resources,full).
changed_live(Resources,Mode)->
    Keys=lists:usort([{X,Y} || {Tag,_,X,Y}<-Resources,Tag=:=objects orelse Tag=:=chunk]),
    case Keys of []->ok; _->
        [{content_revision,Counter}]=ets:lookup(yonder_region_routes,content_revision),
        atomics:add(Counter,1,1) end,
    Terrain=maps:from_keys([{X,Y} || {chunk,_,X,Y}<-Resources],true),
    lists:foreach(fun({X,Y}=Key)->
        %% Live animal commits publish ordered removal/spawn deltas themselves.
        %% Reload collision replicas without resending terrain/object snapshots
        %% or rebuilding tree occupancy for every animal movement.
        Dirty=case {maps:is_key(Key,Terrain),Mode} of
            {false,animal_deltas}->{animal_objects,X,Y};
            {IsTerrain,_}->ets:insert(yonder_overview_dirty,{Key,true}),
                case IsTerrain of true->Key;false->{objects,X,Y} end
        end,
        [mark_dirty(Pid,Dirty) || {_,Pid}<-ets:lookup(yonder_chunk_readers,Key),Pid=/=self()]
    end,Keys),ok.
watch(Key)->case whereis(?MODULE) of undefined->ok; _->ets:insert(yonder_chunk_readers,{Key,self()}) end.
unwatch(Key)->case whereis(?MODULE) of undefined->ok; _->ets:delete_object(yonder_chunk_readers,{Key,self()}),ok end.
mark_dirty(Pid,Key)->ets:insert(yonder_replica_dirty,{{Pid,Key},true}),ok.
invalidations()->
    %% The owner polls on its existing terrain tick. At most three slots per resident or
    %% pending chunk (terrain, objects, animal deltas) bounds memory independently of edits/sec.
    Match=[{{{self(),'$1'},'_'},[],['$1']}],
    case ets:select(yonder_replica_dirty,Match,8) of
        '$end_of_table'->[];
        {Keys,_}->[ets:delete(yonder_replica_dirty,{self(),K}) || K<-Keys],Keys
    end.
terminate(_,_) ->persistent_term:erase({?MODULE,boot}),ok.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
animal_invalidation_preserves_full_refresh_test()->
    Tables=[yonder_region_routes,yonder_overview_dirty,yonder_replica_dirty,yonder_chunk_readers],
    [ets:new(T,[named_table,public,bag]) || T<-Tables],
    Reader=spawn(fun()->receive stop->ok end end),
    try
        ets:insert(yonder_region_routes,{content_revision,atomics:new(1,[])}),
        ets:insert(yonder_chunk_readers,{{2,3},Reader}),
        changed_live([{objects,world,2,3}],animal_deltas),
        ?assertEqual([],ets:tab2list(yonder_overview_dirty)),
        ?assertEqual([{{Reader,{animal_objects,2,3}},true}],ets:tab2list(yonder_replica_dirty)),
        changed_live([{objects,world,2,3}]),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{objects,2,3}})),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{animal_objects,2,3}})),
        ?assertEqual([{{2,3},true}],ets:tab2list(yonder_overview_dirty)),
        changed_live([{chunk,world,2,3}],animal_deltas),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{2,3}})),
        ?assertEqual(3,content_revision())
    after Reader!stop,[ets:delete(T)||T<-Tables] end.
-endif.

await_primary(_,0)->{error,unavailable};
await_primary(R,N)->case owner(R) of {ok,P,_}->case is_process_alive(P) of true->{ok,P}; false->timer:sleep(10),await_primary(R,N-1) end;
    none->timer:sleep(10),await_primary(R,N-1) end.
