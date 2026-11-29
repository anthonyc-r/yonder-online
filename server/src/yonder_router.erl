-module(yonder_router).
-export([tree_revision/0,tree_recovery/2,begin_tree_delivery/0,begin_tree_delivery/1,end_tree_delivery/0]).
-behaviour(gen_server).
-export([start_link/0,init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).
-export([tree_recipients/1,local_subscribers/1,changed_cooldowns/1,changed_object_deltas/1,changed_committed/3,changed_committed/4,retain_invalidation/1]).
-export([boot/0,register/2,owner/1,player/1,named/1,join/2,publish/2,pose_row/1,remove/1,with_nearby_snapshot/2,
    habitat_focus/0,public/1,nearby/4,nearby/5,subscribers/1,owners/0,changed/1,changed_animals/1,content_revision/0,invalidations/0,status/0,watch/1,unwatch/1,reserve/2,pressure/0,pressure/1,climate/0,set_climate/1]).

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
pressure(Kind) when Kind=:=terrain;Kind=:=objects->
    case ets:lookup(yonder_region_routes,{budget,Kind}) of [{_,P}]->P;_->false end.
publish_pressure(Usage,Limits)->
    Terrain=maps:get(terrain,Usage)>maps:get(terrain,Limits)*3 div 4,
    Objects=maps:get(objects,Usage)>maps:get(objects,Limits)-83886080,
    ets:insert(yonder_region_routes,[{budget,Terrain orelse Objects},
        {{budget,terrain},Terrain},{{budget,objects},Objects}]),ok.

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
        T<-[yonder_emote_cooldowns,yonder_rest_claims,yonder_combat_handoffs,yonder_vessel_transits,yonder_region_routes,yonder_player_replicas,yonder_player_names,yonder_player_subscriptions,yonder_replica_dirty,yonder_overview_dirty]],
    [ets:new(T,[named_table,public,bag,{read_concurrency,true},{write_concurrency,true}]) ||
        T<-[yonder_player_cells,yonder_chunk_subscribers,yonder_chunk_readers]],
    ets:insert(yonder_region_routes,{climate,yonder_climate:new(maps:get(width,Boot),maps:get(height,Boot),maps:get(climate_seed,Boot,maps:get(world,Context)))}),
    ets:insert(yonder_region_routes,{content_revision,atomics:new(1,[])}),
    ets:insert(yonder_region_routes,{nearby_revision,atomics:new(1,[])}),
    ets:insert(yonder_region_routes,{tree_history,yonder_ecology_history:new()}),
    erlang:send_after(yonder_climate:tick_ms(),self(),climate_tick),
    erlang:send_after(50,self(),overview_tick),
    erlang:send_after(1000,self(),join_deadlines),
    {ok,#{boot=>Boot,overview=>#{},jobs=>#{},starting=>#{},retiring=>#{},waiting=>#{},destination_waiting=>#{},monitors=>#{},requests=>#{},residency=>#{},usage=>#{terrain=>0,objects=>0,commits=>0},
        limits=>#{commits=>67108864,terrain=>application:get_env(yonder,terrain_resident_pages,4096),objects=>application:get_env(yonder,object_resident_bytes,536870912)}}}.

handle_call({reserve,Kind,Delta},{Pid,_},S)->
    Usage=maps:get(usage,S),Used=maps:get(Kind,Usage),Limit=maps:get(Kind,maps:get(limits,S)),
    All=maps:get(residency,S),Own=maps:get(Pid,All,#{terrain=>0,objects=>0,commits=>0}),
    case Used+Delta=<Limit andalso maps:get(Kind,Own)+Delta>=0 of
        true->NextUsage=Usage#{Kind=>Used+Delta},
            publish_pressure(NextUsage,maps:get(limits,S)),
            {reply,ok,S#{usage=>NextUsage,residency=>All#{Pid=>Own#{Kind=>maps:get(Kind,Own)+Delta}}}};
        false->{reply,{error,residency_budget},S}
    end;
handle_call(status,_,S)->{reply,#{regions=>length(owners()),players=>ets:info(yonder_player_replicas,size),
    residency=>maps:get(usage,S),limits=>maps:get(limits,S),joins=>join_count(S),starting=>map_size(maps:get(starting,S))},S};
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
    ets:insert(yonder_region_routes,{Region,Pid,Token}),bump_nearby_revision(),Ref=monitor(process,Pid),
    {reply,ok,S#{monitors=>(maps:get(monitors,S))#{Ref=>{Region,Pid,Token}}}}.
start_join(S,Sid,User,Mode,From)->
    Count=join_count(S),
    case Count<64 of
        false->{reply,{error,<<"Login busy; please rejoin">>},S};
        true->
            C=maps:get(context,maps:get(boot,S)),
            Q={runtime,maps:get(runtime_epoch,C),{get_player_location,maps:get(world,C),maps:get(generation,C),User}},
            Job=#{sid=>Sid,user=>User,mode=>Mode,from=>From,phase=>location,deadline=>erlang:monotonic_time(millisecond)+10000},
            Next=case ets:lookup(yonder_player_names,User) of
                [{User,Id,_}]->case public(Id) of #{owner:=Pid}->dispatch(S,Job,Pid); _->submit(S,Q,Job) end;
                []->submit(S,Q,Job) end,
            {noreply,Next}
    end.
join_count(S)->map_size(maps:get(jobs,S))+map_size(maps:get(requests,S))+
    lists:sum([length(Js)||Js<-maps:values(maps:get(waiting,S))])+
    lists:sum([queue:len(Q)||Q<-maps:values(maps:get(destination_waiting,S,#{}))]).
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
                        {get_player_location,maps:get(world,C),maps:get(generation,C),maps:get(user,J)}},J#{phase=>location})}
            end
    end;
handle_info({retry_online,Ref},S)->
    case maps:take(Ref,maps:get(jobs,S)) of
        error->{noreply,S};
        {J,Rest}->C=maps:get(context,maps:get(boot,S)),
            {noreply,submit(S#{jobs=>Rest},{runtime,maps:get(runtime_epoch,C),
                {get_player_location,maps:get(world,C),maps:get(generation,C),maps:get(user,J)}},J#{phase=>location})}
    end;
handle_info(join_deadlines,S)->
    yonder_emote:expire(erlang:monotonic_time(millisecond)),
    ets:select_delete(yonder_combat_handoffs,[{{'_','_','_','$1','_'},[{'<','$1',erlang:monotonic_time(millisecond)}],[true]}]),
    Now=erlang:monotonic_time(millisecond),
    Live=fun(J)->maps:get(deadline,J)>Now andalso is_process_alive(maps:get(sid,J)) end,
    Filter=fun(_,J)->case Live(J) of true->true; false->gen_server:reply(maps:get(from,J),{error,<<"Region login expired">>}),false end end,
    Jobs=maps:filter(Filter,maps:get(jobs,S)),
    Requests=maps:filter(fun(Ref,J)->case Filter(Ref,J) of true->true;
        false->_=gen_server:receive_response(Ref,0),false end end,maps:get(requests,S)),
    Waiting=maps:map(fun(_,Js)->[J || J<-Js,Filter(none,J)] end,maps:get(waiting,S)),
    Destinations=maps:fold(fun(Pid,Q,Acc)->case [J||J<-queue:to_list(Q),Filter(none,J)] of
        []->Acc;Js->Acc#{Pid=>queue:from_list(Js)} end end,#{},maps:get(destination_waiting,S,#{})),
    Next=S#{jobs=>Jobs,requests=>Requests,waiting=>Waiting,destination_waiting=>Destinations},
    Drained=maps:fold(fun(Pid,_,Acc)->drain_destination(Acc,Pid) end,Next,Destinations),
    erlang:send_after(1000,self(),join_deadlines),{noreply,Drained};
handle_info({ecology_tree_prepare,Sender,Ref,Key,_Ids},S)->
    Sender!{ecology_tree_prepared,Ref,self(),{ok,{overview,Ref}}},
    {noreply,S#{ecology_overview=>{Ref,Key,0}}};
handle_info({ecology_tree_overview_apply,Sender,Ref,{overview,Stamp},{X,Y}=Key,{Revision,_}=Counts},S)->
    case maps:get(ecology_overview,S,none) of
        {Stamp,Key,Have}->
            case Revision>=Have of
                true->yonder_distant:install_tree_counts(maps:get(distant,maps:get(boot,S)),X,Y,Counts);
                false->ok end,
            %% Existing foreground overview reads may have observed older tree
            %% counts. Keep just one fence on each of their four pending slots.
            Pending=maps:map(fun(_,#{key:=K}=J)->case K=:=Key of
                true->J#{minimum=>max(Revision,maps:get(minimum,J,0))};false->J end end,maps:get(overview,S)),
            Sender!{ecology_tree_applied,Ref,self(),ok},
            {noreply,S#{overview=>Pending,ecology_overview=>none}};
        _->Sender!{ecology_tree_applied,Ref,self(),{error,stale_delivery}},{noreply,S}
    end;
handle_info(overview_tick,S)->
    erlang:send_after(50,self(),overview_tick),
    Pending=maps:get(overview,S),
    Keys=case ets:select(yonder_overview_dirty,[{{'$1','_'},[],['$1']}],4) of '$end_of_table'->[]; {Ks,_}->Ks end,
    C=maps:get(context,maps:get(boot,S)),
    Next=lists:foldl(fun({X,Y}=K,A)->
        case map_size(A)<4 andalso not lists:any(fun(J)->maps:get(key,J)=:=K end,maps:values(A)) of
            true->case yonder_db_pool:submit({runtime,maps:get(runtime_epoch,C),{chunk_overview,maps:get(world,C),maps:get(generation,C),X,Y}}) of
                {ok,_,Ref}->ets:delete(yonder_overview_dirty,K),A#{Ref=>#{key=>K,minimum=>0}}; _->A end;
            false->A end
    end,Pending,Keys),{noreply,S#{overview=>Next}};
handle_info({yonder_db,Ref,Result},#{overview:=Pending}=S) when is_map_key(Ref,Pending)->
    #{key:={X,Y}=K,minimum:=Min}=maps:get(Ref,Pending),
    Next=case Result of
        {ok,V}->
            Rev=case maps:find(tree_counts,V) of {ok,{R,_}}->R;error->0 end,
            yonder_distant:install_shared(maps:get(distant,maps:get(boot,S)),X,Y,V#{skip_tree_counts=>Rev<Min}),
            case maps:get(ecology_overview,S,none) of
                {Stamp,K,Have}->S#{ecology_overview=>{Stamp,K,max(Have,Rev)}};_->S end;
        _->ets:insert(yonder_overview_dirty,{K,true}),S end,
    {noreply,Next#{overview=>maps:remove(Ref,Pending)}};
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
            ets:delete_object(yonder_region_routes,{Region,Pid,Token}),bump_nearby_revision(),Parent=self(),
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
    Jobs=lists:reverse(maps:get(Region,maps:get(waiting,S),[])),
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
        yonder_rest:release_owner(Pid),
        [remove_owned(Id,Pid) || {Id,#{owner:=P}}<-ets:tab2list(yonder_player_replicas),P=:=Pid],
        %% A successor may already have published the same player ID. Remove
        %% only the dead incarnation's residual index rows in that race.
        ets:match_delete(yonder_player_cells,{'_','_',Pid}),
        ets:match_delete(yonder_chunk_subscribers,{'_','_',Pid}),
        ets:match_delete(yonder_player_names,{'_','_',Pid}),
        ets:match_delete(yonder_player_subscriptions,{{'_',Pid},'_'}),
        bump_nearby_revision(),
        ets:match_delete(yonder_replica_dirty,{{Pid,'_'},'_'}),
        Keys=[K || {K,_}<-ets:match_object(yonder_chunk_readers,{'_',Pid})],
        ets:match_delete(yonder_chunk_readers,{'_',Pid}),
        [begin ets:insert(yonder_overview_dirty,{K,true}),
            [begin mark_dirty(P,K),{X,Y}=K,mark_dirty(P,{objects,X,Y}) end
                || {_,P}<-ets:lookup(yonder_chunk_readers,K)] end || K<-Keys],
        yonder_rappel_usage:release_owner(Pid),
        Own=maps:get(Pid,maps:get(residency,S),#{terrain=>0,objects=>0,commits=>0}),
        Usage=maps:map(fun(K,V)->V-maps:get(K,Own) end,maps:get(usage,S)),
        publish_pressure(Usage,maps:get(limits,S)),
        Retiring=maps:get(retiring,S),
        Remaining=case maps:get(Region,Retiring,none) of {Pid,Token,probing}->maps:remove(Region,Retiring);_->Retiring end,
        {noreply,fail_destination(S#{monitors=>Rest,usage=>Usage,retiring=>Remaining,
            residency=>maps:remove(Pid,maps:get(residency,S))},Pid)}
    end;
handle_info(Message,S)->{noreply,check_requests(Message,S)}.

located(S,Job,{error,R}) when R=:=busy; R=:=unavailable ->retry_join(S,Job,storage);
located(S,#{phase:=location}=Job,not_found)->activate(S,Job,maps:get(primary,maps:get(boot,S)));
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
        true->case length(maps:get(Region,Waiting,[]))<16 of
            true->S#{waiting=>Waiting#{Region=>[Job|maps:get(Region,Waiting,[])]}};
            false->destination_busy(S,Job)
        end;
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
    %% Accepted waiters keep their place and deadline. A busy region retains
    %% at most 16 executing requests plus 16 waiters within the global 64.
    %% Callers rejected outside these bounds still use the session retry path;
    %% this FIFO guarantee applies only after router admission.
    Waiting=maps:get(destination_waiting,S,#{}),Q=maps:get(Pid,Waiting,queue:new()),
    case queue:is_empty(Q) andalso destination_count(S,Pid)<16 of
        true->dispatch_destination(S,Job,Pid);
        false->case queue:len(Q)<16 of
            true->drain_destination(S#{destination_waiting=>Waiting#{Pid=>queue:in(Job,Q)}},Pid);
            false->destination_busy(S,Job)
        end
    end.
destination_count(S,Pid)->maps:fold(fun(_,J,N)->
    case maps:get(destination,J,none)=:=Pid of true->N+1;false->N end end,0,maps:get(requests,S)).
dispatch_destination(S,Job,Pid)->
    #{sid:=Sid,user:=User,mode:=Mode}=Job,
    Q=case Mode of staged->{session_join,Sid,User}; immediate->{join,Sid,User} end,
    Ref=gen_server:send_request(Pid,{regional_request,Q}),
    S#{requests=>(maps:get(requests,S))#{Ref=>Job#{destination=>Pid}}}.
drain_destination(S,none)->S;
drain_destination(S,Pid)->
    case is_process_alive(Pid) of
        false->fail_destination(S,Pid);
        true->case destination_count(S,Pid)<16 of
            false->S;
            true->Waiting=maps:get(destination_waiting,S,#{}),
                case queue:out(maps:get(Pid,Waiting,queue:new())) of
                    {empty,_}->S;
                    {{value,Job},Rest}->
                        Next=S#{destination_waiting=>case queue:is_empty(Rest) of
                            true->maps:remove(Pid,Waiting);false->Waiting#{Pid=>Rest} end},
                        Live=maps:get(deadline,Job)>erlang:monotonic_time(millisecond) andalso
                            is_process_alive(maps:get(sid,Job)),
                        Started=case Live of
                            true->dispatch_destination(Next,Job,Pid);
                            false->gen_server:reply(maps:get(from,Job),{error,<<"Region login expired">>}),Next
                        end,
                        drain_destination(Started,Pid)
                end
        end
    end.
fail_destination(S,Pid)->
    Waiting=maps:get(destination_waiting,S,#{}),
    case maps:take(Pid,Waiting) of
        error->S;
        {Q,Rest}->[failed_join(S,J)||J<-queue:to_list(Q)],S#{destination_waiting=>Rest}
    end.
destination_busy(S,Job)->
    yonder_metrics:add(router_destination_rejections),
    gen_server:reply(maps:get(from,Job),{error,<<"Login busy; please rejoin">>}),S.
check_requests(Message,S)->
    lists:foldl(fun({Ref,Job},A)->case gen_server:check_response(Message,Ref) of
        no_reply->A;
        {reply,{error,<<"Already online">>}=Reply}->
            Next=A#{requests=>maps:remove(Ref,maps:get(requests,A))},
            Retried=case maps:get(online_retry,Job,0)<3 of
                true->Retry=make_ref(),erlang:send_after(100,self(),{retry_online,Retry}),
                    Next#{jobs=>(maps:get(jobs,Next))#{Retry=>Job#{online_retry=>maps:get(online_retry,Job,0)+1}}};
                false->gen_server:reply(maps:get(from,Job),Reply),Next end,
            drain_destination(Retried,maps:get(destination,Job,none));
        {reply,{error,Reason}} when Reason=:=<<"Recovery storage unavailable; please rejoin">>;
                                  Reason=:=<<"Join storage busy; please rejoin">> ->
            drain_destination(retry_join(A#{requests=>maps:remove(Ref,maps:get(requests,A))},Job,regional),maps:get(destination,Job,none));
        {reply,Reply}->gen_server:reply(maps:get(from,Job),Reply),
            drain_destination(A#{requests=>maps:remove(Ref,maps:get(requests,A))},maps:get(destination,Job,none));
        {error,_}->drain_destination(failed_join(A#{requests=>maps:remove(Ref,maps:get(requests,A))},Job),maps:get(destination,Job,none))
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
        [begin ets:insert(yonder_chunk_subscribers,{K,Id,self()}),yonder_environment_cache:watch(K) end || K<-sets:to_list(sets:subtract(Chunks,OldChunks))],
        ets:insert(yonder_player_subscriptions,{{Id,self()},Chunks}) end,
    Pose={player_moved,Id,X,Y,Z,maps:get(yaw,P)},
    Prepared=prepare_pose(Pose,maps:get(pose_row,maps:get(pose,Previous,#{}),none)),
    Value=maps:merge(yonder_animal_handling:replica(P),#{id=>Id,cart_id=>yonder_cart:id(P),floor_z=>maps:get(floor_z,P,0.0),supported_kg=>80.0+maps:get(kg,yonder_strength:load(P)),x=>X,y=>Y,z=>Z,yaw=>maps:get(yaw,P),pose_row=>Prepared,username=>Name,name=>Name,session=>Sid,
        combat_life=>maps:get(combat_life,P,maps:get(owner_epoch,P,0)),
        rest=>maps:with([mode,support,slot,height,yaw],maps:get(rest,P,#{})),rest_revision=>maps:get(rest_revision,P,1),
        combat_target=>maps:get(target,maps:get(combat,P,#{}),0),pending_death=>maps:get(pending_death,P,false),awaiting_respawn=>maps:get(awaiting_respawn,P,false),
        ship_id=>maps:get(ship_id,P,0),leaving=>maps:get(leaving,P,false),cell=>Cell,region=>Region,owner=>self(),token=>Token,mine_cell=>maps:get(mine_cell,P,0)}),
    case maps:get(pose,Previous,none)=:=Value of true->ok; false->ets:insert(yonder_player_replicas,{Id,Value}) end,
    Visibility={Cell,Region,Token,Sid,Name,maps:get(owner_epoch,P,0),maps:get(combat_life,Value),
        maps:get(mine_cell,Value),maps:get(ship_id,Value),maps:get(pending_death,Value),
        maps:get(awaiting_respawn,Value),maps:get(leaving,Value)},
    put({?MODULE,published,Id},#{cell=>Cell,chunks=>Chunks,pose=>Value,visibility=>Visibility}),
    case maps:get(pose,Previous,none) of
        #{username:=Name}->ok;
        _->ets:insert(yonder_player_names,{Name,Id,self()}) end,
    %% Complete the public mutation before its caller emits lifecycle events.
    %% Ordinary movement within one cell can share the bounded pose snapshot.
    case maps:get(visibility,Previous,none)=:=Visibility of
        true->ok;false->bump_nearby_revision() end,ok.

%% Keep one encoded pose in the same fenced replica as its coordinates. Every
%% observer can reuse it, and removal/replacement drops it with that replica.
%% The exact tuple check also makes older or synthetic replicas safe to read.
pose_row(#{id:=Id,x:=X,y:=Y,z:=Z,yaw:=Yaw,pose_row:={{player_moved,Id,X,Y,Z,Yaw},Bin}=Row}) when is_binary(Bin)->Row;
pose_row(#{id:=Id,x:=X,y:=Y,z:=Z,yaw:=Yaw})->
    prepare_pose({player_moved,Id,X,Y,Z,Yaw},none).
prepare_pose(Pose,{Pose,Bin}=Row) when is_binary(Bin)->Row;
prepare_pose(Pose,_)->{Pose,yonder_proto:encode(Pose)}.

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

public(Id)->case ets:lookup_element(yonder_player_replicas,Id,2,none) of
    #{region:=Region,owner:=Pid,token:=Token}=V->case ets:lookup(yonder_region_routes,Region) of
        [{Region,Pid,Token}]->V; _->none end;
    none->none end.
remove(Id)->erase({?MODULE,published,Id}),remove_owned(Id,self()).
remove_owned(Id,Pid)->case ets:lookup(yonder_player_replicas,Id) of
    [{_,#{owner:=Pid}=V}]->case ets:select_delete(yonder_player_replicas,[{{Id,V},[],[true]}]) of
        1->remove_indices(Id,V),bump_nearby_revision(); _->ok end;
    _->ok end.
remove_indices(Id,V)->
    Pid=maps:get(owner,V),ets:delete_object(yonder_player_cells,{maps:get(cell,V),Id,Pid}),
    case ets:take(yonder_player_subscriptions,{Id,Pid}) of
        [{_,Chunks}]->[ets:delete_object(yonder_chunk_subscribers,{K,Id,Pid}) || K<-sets:to_list(Chunks)]; []->ok end,
    ets:delete_object(yonder_player_names,{maps:get(username,V),Id,Pid}),ok.
nearby(X,Y,W,H)->
    Radius=yonder_map:local_range(),
    nearby_replicas(yonder_map:aoi_cells_near(X,Y,W,H),X,Y,Radius).
%% Each query takes one owner-token observation per intersecting region. Do
%% not retain it across queries/ticks: replacement and handoff must invalidate
%% old public replicas. Spatial index owner and replica owner must also match.
nearby_replicas(Cells,X,Y,Radius)->
    case get({?MODULE,nearby_snapshot}) of
        #{deadline:=Deadline}=Scope->
            Counted=snapshot_count(queries,Scope),
            case erlang:monotonic_time(microsecond)<Deadline of
                true->nearby_snapshot(Cells,X,Y,Radius,Counted);
                false->put({?MODULE,nearby_snapshot},snapshot_count(fallbacks,Counted#{cells=>#{},count=>0})),
                    nearby_direct(Cells,X,Y,Radius)
            end;
        _->nearby_direct(Cells,X,Y,Radius)
    end.
nearby_direct(Cells,X,Y,Radius)->
    R2=Radius*Radius,
    %% Filter each bucket directly, before owner validation. No concatenated
    %% candidate list or intermediate out-of-range replica list is retained.
    {Values,_}=lists:foldl(fun(Cell,Acc)->
        lists:foldl(fun(Row,A)->collect_nearby_row(Row,X,Y,R2,A) end,Acc,ets:lookup(yonder_player_cells,Cell))
    end,{[],#{}},Cells),lists:reverse(Values).

collect_nearby_row({_,Id,Pid},X,Y,R2,Acc)->
    case ets:lookup_element(yonder_player_replicas,Id,2,none) of
        #{owner:=Pid}=V->collect_nearby(V,X,Y,R2,Acc);_->Acc end.
collect_nearby(#{region:=Region,owner:=Pid,token:=Token,x:=Px,y:=Py}=V,X,Y,R2,{Acc,Owners})
        when (Px-X)*(Px-X)+(Py-Y)*(Py-Y)=<R2->
    {Current,Next}=case maps:find(Region,Owners) of
        {ok,Known}->{Known,Owners};
        error->Known=ets:lookup(yonder_region_routes,Region),{Known,Owners#{Region=>Known}} end,
    case Current of [{Region,Pid,Token}]->{[V|Acc],Next};_->{Acc,Next} end;
collect_nearby(_,_,_,_,Acc)->Acc.

%% Only the pose publisher opts into this scope. Its captured candidate maps
%% live for at most one 2 ms slice, 64 cells and 1024 index entries. Other
%% callers retain fresh direct queries, including gameplay and animal reads.
with_nearby_snapshot(Deadline,Fun) when is_integer(Deadline),is_function(Fun,0)->
    Previous=get({?MODULE,nearby_snapshot}),
    put({?MODULE,nearby_snapshot},#{deadline=>min(Deadline,erlang:monotonic_time(microsecond)+2000),
        epoch=>none,cells=>#{},count=>0}),
    try Fun() after
        snapshot_metrics(get({?MODULE,nearby_snapshot})),
        case Previous of undefined->erase({?MODULE,nearby_snapshot});_->put({?MODULE,nearby_snapshot},Previous) end end.
snapshot_count(Key,Scope)->Scope#{Key=>maps:get(Key,Scope,0)+1}.
snapshot_metrics(Scope)->
    [yonder_metrics:add(Metric,maps:get(Key,Scope,0))||{Key,Metric}<-[
        {queries,nearby_snapshot_queries},{reused,nearby_snapshot_reused_queries},
        {hits,nearby_snapshot_cell_hits},{loads,nearby_snapshot_cell_loads},
        {fallbacks,nearby_snapshot_fallbacks},{cell_fallbacks,nearby_snapshot_cell_fallbacks}],
        maps:get(Key,Scope,0)>0],ok.

nearby_epoch()->
    try case ets:lookup(yonder_region_routes,nearby_revision) of
        [{_,Counter}]->{ets:whereis(yonder_region_routes),ets:whereis(yonder_player_cells),
            ets:whereis(yonder_player_replicas),Counter,atomics:get(Counter,1)};
        []->none end
    catch error:badarg->none end.
bump_nearby_revision()->
    try case ets:lookup(yonder_region_routes,nearby_revision) of
        [{_,Counter}]->atomics:add(Counter,1,1);[]->ok end
    catch error:badarg->ok end.

nearby_snapshot(Cells,X,Y,Radius,Scope)->
    case nearby_epoch() of
        none->put({?MODULE,nearby_snapshot},snapshot_count(fallbacks,Scope#{epoch=>none,cells=>#{},count=>0})),
            nearby_direct(Cells,X,Y,Radius);
        Epoch->
            Current=case maps:get(epoch,Scope)=:=Epoch of
                true->Scope;false->Scope#{epoch=>Epoch,cells=>#{},count=>0} end,
            R2=Radius*Radius,
            {{Values,_},Next}=lists:foldl(fun(Cell,{Acc,Cache})->
                case snapshot_cell(Cell,Cache) of
                    {cached,Candidates,Updated}->
                        {lists:foldl(fun(V,A)->collect_nearby(V,X,Y,R2,A) end,Acc,Candidates),Updated};
                    {direct,Rows,Updated}->
                        {lists:foldl(fun(Row,A)->collect_nearby_row(Row,X,Y,R2,A) end,Acc,Rows),Updated}
                end
            end,{{[],#{}},Current},Cells),
            finish_nearby_snapshot(Epoch,Cells,X,Y,Radius,Current,Next,Values)
    end.
%% A completed publication invalidates this memo. Use one ordinary query
%% rather than retrying until a crowded world becomes quiet. The current
%% query may finish beyond its deadline; expired cells cannot serve the next.
finish_nearby_snapshot(Epoch,Cells,X,Y,Radius,Current,Next,Values)->
    case nearby_epoch()=:=Epoch of
        true->Stored=case maps:get(hits,Next,0)>maps:get(hits,Current,0) of
                true->snapshot_count(reused,Next);false->Next end,
            Retained=case erlang:monotonic_time(microsecond)<maps:get(deadline,Next) of
                true->Stored;false->Stored#{cells=>#{},count=>0} end,
            put({?MODULE,nearby_snapshot},Retained),lists:reverse(Values);
        false->put({?MODULE,nearby_snapshot},snapshot_count(fallbacks,Next#{epoch=>none,cells=>#{},count=>0})),
            nearby_direct(Cells,X,Y,Radius)
    end.
snapshot_cell(Cell,#{cells:=Cells,count:=Count}=Scope)->
    case maps:find(Cell,Cells) of
        {ok,Values}->{cached,Values,snapshot_count(hits,Scope)};
        error->
            Rows=ets:lookup(yonder_player_cells,Cell),
            Size=length(Rows),
            case map_size(Cells)<64 andalso Count+Size=<1024 of
                true->Values=[V||{_,Id,Pid}<-Rows,
                        V<-[ets:lookup_element(yonder_player_replicas,Id,2,none)],
                        is_map(V),maps:get(owner,V,none)=:=Pid],
                    {cached,Values,snapshot_count(loads,Scope#{cells=>Cells#{Cell=>Values},count=>Count+Size})};
                false->{direct,Rows,snapshot_count(cell_fallbacks,Scope)}
            end
    end.
%% Animal activation uses an explicit margin around its interaction radius.
nearby(X,Y,W,H,Radius) when Radius>0,Radius=<64->
    lists:sublist(nearby_replicas(yonder_map:aoi_cells_near(X,Y,W,H,Radius),X,Y,Radius),512).
subscribers(Chunks)->lists:usort([maps:get(session,V) || K<-Chunks,{_,Id,Pid}<-ets:lookup(yonder_chunk_subscribers,K),
    V<-[public(Id)],is_map(V),maps:get(owner,V)=:=Pid]).
tree_recipients(Key)->
    %% Watchers are resident readers only; never activate an unloaded region.
    %% Rendered subscriptions can outlive object residency, and need events too.
    lists:usort([Pid||{_,Pid}<-ets:lookup(yonder_chunk_readers,Key)]++
        [Pid||{_,Id,Pid}<-ets:lookup(yonder_chunk_subscribers,Key),V<-[public(Id)],is_map(V),maps:get(owner,V)=:=Pid]).
local_subscribers(Key)->
    lists:usort([maps:get(session,V)||{_,Id,Pid}<-ets:lookup(yonder_chunk_subscribers,Key),Pid=:=self(),
        V<-[public(Id)],is_map(V),maps:get(owner,V)=:=Pid]).
changed(Resources)->case whereis(?MODULE) of undefined->ok; _->changed_live(Resources) end.
changed_animals(Resources)->case whereis(?MODULE) of undefined->ok; _->changed_live(Resources,animal_deltas) end.
changed_object_deltas(Resources)->case whereis(?MODULE) of undefined->ok;_->changed_live(Resources,object_deltas) end.
changed_cooldowns(Resources)->case whereis(?MODULE) of undefined->ok; _->changed_live(Resources,cooldown_only) end.
%% One shared bounded history covers the gap between handoff subscriptions.
%% Natural additions/maturation recover only affected retained chunks. Physical
%% removals retain the ordinary content revision and full recovery path.
tree_history()->
    case ets:whereis(yonder_region_routes) of
        undefined->yonder_ecology_history:new();
        _->case ets:lookup(yonder_region_routes,tree_history) of
            [{_,H}]->H;[]->yonder_ecology_history:new() end
    end.
tree_revision()->yonder_ecology_history:revision(tree_history()).
tree_recovery(From,Wanted)->yonder_ecology_history:recover(From,Wanted,tree_history()).
begin_tree_delivery()->begin_tree_delivery(all).
begin_tree_delivery(Key)->tree_history_update(fun(H)->yonder_ecology_history:begin_change(Key,H) end).
end_tree_delivery()->tree_history_update(fun yonder_ecology_history:finish_change/1).
tree_history_update(Fun)->
    %% The single supervised ecology worker is the only production writer.
    case ets:whereis(yonder_region_routes) of
        undefined->ok;
        _->ets:insert(yonder_region_routes,{tree_history,Fun(tree_history())}),ok
    end.
content_revision()->
    [{content_revision,Counter}]=ets:lookup(yonder_region_routes,content_revision),
    atomics:get(Counter,1).
changed_live(Resources)->changed_live(Resources,full).
changed_committed(Resources,Mode,Origin)->
    case whereis(?MODULE) of undefined->ok;_->changed_live(Resources,Mode,Origin,cache_invalidated) end.
changed_committed(Resources,Mode,Origin,Revisions)->
    case whereis(?MODULE) of undefined->ok;_->changed_live(Resources,Mode,Origin,{cache_invalidated,Revisions}) end.
changed_live(Resources,Mode)->changed_live(Resources,Mode,self(),true).
changed_live(Resources,Mode,Origin,Fence)->
    Keys=lists:usort([{X,Y} || {Tag,_,X,Y}<-Resources,Tag=:=objects orelse Tag=:=chunk]),
    Terrain=maps:from_keys([{X,Y} || {chunk,_,X,Y}<-Resources],true),
    Objects=maps:from_keys([{X,Y} || {objects,_,X,Y}<-Resources],true),
    case {Keys,Mode,map_size(Terrain)} of
        {[],_,_}->ok;
        {_,cooldown_only,0}->ok;
        _->
        [{content_revision,Counter}]=ets:lookup(yonder_region_routes,content_revision),
        atomics:add(Counter,1,1) end,
    lists:foreach(fun({X,Y}=Key)->
        %% Live animal commits publish ordered removal/spawn deltas themselves.
        %% Reload collision replicas without resending terrain/object snapshots
        %% or rebuilding tree occupancy for every animal movement.
        Dirty=case {maps:is_key(Key,Terrain),Mode} of
            {false,animal_deltas}->{animal_objects,X,Y};
            {false,loose_deltas}->{loose_objects,X,Y};
            {false,object_deltas}->{animal_objects,X,Y};
            %% Timestamp invalidation cannot remove collision objects.
            {false,cooldown_only}->{cooldowns,X,Y};
            {IsTerrain,_}->ets:insert(yonder_overview_dirty,{Key,true}),
                case IsTerrain of true->Key;false->{objects,X,Y} end
        end,
        %% Geometry and objects are refreshed independently. A transaction
        %% touching both must retain both bounded dirty slots.
        Extra=case maps:is_key(Key,Terrain) andalso maps:is_key(Key,Objects) of
            true->case Mode of loose_deltas->[{loose_objects,X,Y}];object_deltas->[{animal_objects,X,Y}];animal_deltas->[{animal_objects,X,Y}];_->[{objects,X,Y}] end;false->[] end,
        [mark_dirty(Pid,K,Fence) || {_,Pid}<-ets:lookup(yonder_chunk_readers,Key),Pid=/=Origin,K<-[Dirty|Extra]]
    end,Keys),ok.
watch(Key)->case whereis(?MODULE) of undefined->ok; _->ets:insert(yonder_chunk_readers,{Key,self()}) end.
unwatch(Key)->case whereis(?MODULE) of undefined->ok; _->ets:delete_object(yonder_chunk_readers,{Key,self()}),ok end.
mark_dirty(Pid,Key)->mark_dirty(Pid,Key,true).
mark_dirty(Pid,Key,{cache_invalidated,Revisions}) when is_map(Revisions)->
    mark_dirty(Pid,Key,case maps:find(Key,Revisions) of
        {ok,R}->{cache_invalidated,R};error->cache_invalidated end);
mark_dirty(Pid,Key,Value)->
    %% Coalesce into one slot. Unknown/raw invalidations dominate revision
    %% floors; delayed commits cannot lower the floor. CAS also fences a poll
    %% racing publication by another region.
    Slot={Pid,Key},
    case ets:insert_new(yonder_replica_dirty,{Slot,Value}) of
        true->ok;
        false->case ets:lookup(yonder_replica_dirty,Slot) of
            []->mark_dirty(Pid,Key,Value);
            [{_,Old}]->Next=merge_dirty(Old,Value),
                case ets:select_replace(yonder_replica_dirty,[{{Slot,Old},[],[{const,{Slot,Next}}]}]) of
                    1->ok;0->mark_dirty(Pid,Key,Value) end
        end
    end.
merge_dirty(true,_)->true;
merge_dirty(_,true)->true;
merge_dirty(cache_invalidated,_)->cache_invalidated;
merge_dirty(_,cache_invalidated)->cache_invalidated;
merge_dirty({cache_invalidated,A},{cache_invalidated,B})->{cache_invalidated,max(A,B)}.
retain_invalidation({cache_invalidated,Key,R})->mark_dirty(self(),Key,{cache_invalidated,R});
retain_invalidation({cache_invalidated,Key})->mark_dirty(self(),Key,cache_invalidated);
retain_invalidation(Key)->mark_dirty(self(),Key,true).
invalidations()->
    %% The owner polls on its existing terrain tick. At most three slots per resident or
    %% pending chunk (terrain, objects, animal deltas) bounds memory independently of edits/sec.
    Match=[{{{self(),'$1'},'_'},[],['$1']}],
    Page=case get({?MODULE,invalidation_cursor}) of
        undefined->ets:select(yonder_replica_dirty,Match,8);
        Cursor->ets:select(Cursor) end,
    case Page of
        '$end_of_table'->erase({?MODULE,invalidation_cursor}),[];
        {Keys,Next}->
            case Next of '$end_of_table'->erase({?MODULE,invalidation_cursor});
                _->put({?MODULE,invalidation_cursor},Next) end,
            lists:filtermap(fun(K)->case ets:take(yonder_replica_dirty,{self(),K}) of
                [{_,{cache_invalidated,R}}]->{true,{cache_invalidated,K,R}};
                [{_,cache_invalidated}]->{true,{cache_invalidated,K}};
                [{_,true}]->{true,K};[]->false end end,Keys)
    end.
terminate(_,_) ->persistent_term:erase({?MODULE,boot}),ok.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").

nearby_snapshot_fences_handoff_while_previous_owner_lives_test()->
    snapshot_test_tables(fun()->
        Parent=self(),{Other,Monitor}=spawn_monitor(fun Loop()->receive
            {publish,P}->put(yonder_region_identity,{{1,0},replacement}),publish(P,1.0),Parent!published,Loop();
            stop->ok
        end end),
        P=(yonder_player:new(<<"snapshot-handoff">>,{10.5,10.5}))#{
            id=>1,session=>self(),owner_epoch=>1,chunks=>sets:new([{version,2}])},
        try
            ets:insert(yonder_region_routes,{{1,0},Other,replacement}),
            publish(P,1.0),[Before]=snapshot_test_query(10.5,10.5),
            ?assertEqual(self(),maps:get(owner,Before)),
            Other!{publish,P#{owner_epoch=>2}},
            receive published->ok after 1000->error(missing_handoff_publication) end,
            [After]=snapshot_test_query(10.5,10.5),
            ?assertEqual(Other,maps:get(owner,After)),
            ?assertEqual({ok,self(),current},owner({0,0})),
            %% The previous incarnation cannot erase its successor's replica.
            remove(1),?assertEqual([After],snapshot_test_query(10.5,10.5)),
            remove_owned(1,Other),?assertEqual([],snapshot_test_query(10.5,10.5))
        after Other!stop,receive {'DOWN',Monitor,process,Other,_}->ok
            after 1000->exit(Other,kill) end end
    end).

nearby_snapshot_tracks_visibility_and_table_generations_test()->
    snapshot_test_tables(fun()->
        P=(yonder_player:new(<<"snapshot-visible">>,{10.5,10.5}))#{
            id=>1,session=>self(),owner_epoch=>1,chunks=>sets:new([{version,2}])},
        publish(P,1.0),[Initial]=snapshot_test_query(10.5,10.5),
        Epoch=nearby_epoch(),publish(P#{x=>10.75},1.0),
        ?assertEqual(Epoch,nearby_epoch()),
        %% Same-cell motion may share the captured pose within this scope.
        ?assertEqual([Initial],snapshot_test_query(10.5,10.5)),
        ?assertEqual(10.75,maps:get(x,hd(nearby_direct([{0,0}],10.5,10.5,25)))),
        OtherCellX=yonder_map:aoi_cell_size()+0.5,
        ?assertNotEqual(yonder_map:aoi_cell(maps:get(x,P),maps:get(y,P)),
            yonder_map:aoi_cell(OtherCellX,maps:get(y,P))),
        [begin
            %% Each mutation must invalidate independently of the previous one.
            publish(P,1.0),erase({?MODULE,nearby_snapshot}),
            [Baseline]=snapshot_test_query(10.5,10.5),?assertEqual(public(1),Baseline),
            Before=nearby_epoch(),publish(Changed,1.0),
            ?assertNotEqual(Before,nearby_epoch()),[V]=snapshot_test_query(10.5,10.5),
            ?assertEqual(public(1),V)
        end||Changed<-[P#{mine_cell=>9},P#{owner_epoch=>2},P#{combat_life=>3},
            P#{session=>replacement_session},P#{x=>OtherCellX},P#{ship_id=>7},
            P#{pending_death=>true},P#{awaiting_respawn=>true},P#{leaving=>true}]],
        Current=public(1),ets:insert(yonder_player_replicas,{1,Current#{x=>13.0}}),
        ets:insert(yonder_region_routes,{nearby_revision,atomics:new(1,[])}),
        ?assertEqual(13.0,maps:get(x,hd(snapshot_test_query(10.5,10.5)))),
        %% Named tables can be recreated with the same counter and actor ID.
        ets:delete(yonder_player_replicas),ets:new(yonder_player_replicas,[named_table,public,set]),
        ets:insert(yonder_player_replicas,{1,Current#{x=>13.5}}),
        ?assertEqual(13.5,maps:get(x,hd(snapshot_test_query(10.5,10.5)))),
        %% Route ownership remains a per-query fence even without a revision.
        ets:insert(yonder_region_routes,{{0,0},self(),superseded}),
        ?assertEqual([],snapshot_test_query(10.5,10.5))
    end).

nearby_snapshot_revalidates_after_collection_test()->
    snapshot_test_tables(fun()->
        P=(yonder_player:new(<<"snapshot-race">>,{10.5,10.5}))#{
            id=>1,session=>self(),owner_epoch=>1,chunks=>sets:new([{version,2}])},
        publish(P,1.0),Epoch=nearby_epoch(),
        Scope=#{deadline=>erlang:monotonic_time(microsecond)+1000000,
            epoch=>Epoch,cells=>#{},count=>0},
        {cached,[Captured],Loaded}=snapshot_cell({0,0},Scope),
        %% Model a completed mutation after collection but before validation.
        publish(P#{owner_epoch=>2},1.0),Current=public(1),
        ?assertNotEqual(Captured,Current),
        ?assertEqual([Current],finish_nearby_snapshot(Epoch,[{0,0}],10.5,10.5,25,
            Scope,Loaded,[Captured])),
        Invalidated=get({?MODULE,nearby_snapshot}),
        ?assertEqual(1,maps:get(fallbacks,Invalidated)),
        ?assertEqual(#{},maps:get(cells,Invalidated)),
        ?assertEqual(0,maps:get(count,Invalidated)),
        %% Deadline expiry alone must not repeat a completed crowded query.
        FreshEpoch=nearby_epoch(),Expired=Scope#{epoch=>FreshEpoch,
            deadline=>erlang:monotonic_time(microsecond)-1},
        {cached,[AtDeadline],ExpiredLoaded}=snapshot_cell({0,0},Expired),
        publish(P#{owner_epoch=>2,x=>10.75},1.0),
        ?assertEqual(FreshEpoch,nearby_epoch()),
        ?assertEqual([AtDeadline],finish_nearby_snapshot(FreshEpoch,[{0,0}],10.5,10.5,25,
            Expired,ExpiredLoaded,[AtDeadline])),
        Finished=get({?MODULE,nearby_snapshot}),
        ?assertEqual(0,maps:get(fallbacks,Finished,0)),
        ?assertEqual(#{},maps:get(cells,Finished)),?assertEqual(0,maps:get(count,Finished))
    end).

nearby_snapshot_limits_use_direct_fallback_test()->
    snapshot_test_tables(fun()->
        Scope=#{deadline=>erlang:monotonic_time(microsecond)+1000000,epoch=>nearby_epoch(),cells=>#{},count=>0},
        Full=lists:foldl(fun(N,S)->{cached,[],Next}=snapshot_cell({N,2},S),Next end,Scope,lists:seq(1,64)),
        ?assertEqual(64,map_size(maps:get(cells,Full))),
        {direct,[],Same}=snapshot_cell({65,2},Full),?assertEqual(64,map_size(maps:get(cells,Same))),
        V=#{region=>{0,0},owner=>self(),token=>current,x=>10.5,y=>10.5},
        [begin ets:insert(yonder_player_replicas,{Id,V#{id=>Id}}),
            ets:insert(yonder_player_cells,{{0,0},Id,self()}) end||Id<-lists:seq(1,1025)],
        {direct,Rows,NoCache}=snapshot_cell({0,0},Scope),
        ?assertEqual(1025,length(Rows)),?assertEqual(0,maps:get(count,NoCache)),
        put({?MODULE,nearby_snapshot},Scope),
        ?assertEqual(lists:sort(nearby_direct([{0,0}],10.5,10.5,25)),
            lists:sort(nearby_snapshot([{0,0}],10.5,10.5,25,Scope))),
        ets:delete_object(yonder_player_cells,{{0,0},1025,self()}),
        {cached,Loaded,AtLimit}=snapshot_cell({0,0},Scope),
        ?assertEqual(1024,length(Loaded)),?assertEqual(1024,maps:get(count,AtLimit)),
        ets:insert(yonder_player_cells,{{1,0},1025,self()}),
        {direct,[_],StillBounded}=snapshot_cell({1,0},AtLimit),
        ?assertEqual(1024,maps:get(count,StillBounded)),?assertEqual(1,map_size(maps:get(cells,StillBounded)))
    end).

nearby_snapshot_scope_deadline_cleanup_and_metrics_test()->
    snapshot_test_tables(fun()->
        Outer=#{sentinel=>true},put({?MODULE,nearby_snapshot},Outer),
        Now=erlang:monotonic_time(microsecond),
        ?assertThrow(scope_failure,with_nearby_snapshot(Now+1000000,fun()->
            Scope=get({?MODULE,nearby_snapshot}),?assert(maps:get(deadline,Scope)=<erlang:monotonic_time(microsecond)+2000),
            ?assertEqual(nested,with_nearby_snapshot(Now-1,fun()->nested end)),
            ?assertEqual(Scope,get({?MODULE,nearby_snapshot})),throw(scope_failure)
        end)),
        ?assertEqual(Outer,get({?MODULE,nearby_snapshot})),erase({?MODULE,nearby_snapshot}),
        with_nearby_snapshot(Now-1,fun()->
            ?assertEqual([],nearby(10.5,10.5,64,64)),
            Expired=get({?MODULE,nearby_snapshot}),
            ?assertEqual(1,maps:get(fallbacks,Expired)),?assertEqual(#{},maps:get(cells,Expired))
        end),
        ?assertEqual(undefined,get({?MODULE,nearby_snapshot})),
        Scope=#{deadline=>erlang:monotonic_time(microsecond)+1000000,epoch=>none,cells=>#{},count=>0},
        put({?MODULE,nearby_snapshot},Scope),nearby(10.5,10.5,64,64),nearby(10.5,10.5,64,64),
        Counted=get({?MODULE,nearby_snapshot}),
        ?assertEqual(2,maps:get(queries,Counted)),?assertEqual(1,maps:get(reused,Counted)),
        ?assert(maps:get(hits,Counted)>0),?assert(maps:get(loads,Counted)>0)
    end).

snapshot_test_query(X,Y)->
    %% Exercise the cache deterministically without making a 2 ms scheduling
    %% assumption in correctness tests; the public scope separately tests its cap.
    Scope=case get({?MODULE,nearby_snapshot}) of undefined->#{epoch=>none,cells=>#{},count=>0};S->S end,
    put({?MODULE,nearby_snapshot},Scope#{deadline=>erlang:monotonic_time(microsecond)+1000000}),
    nearby(X,Y,512,512).
snapshot_test_tables(Fun)->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
        yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end])||T<-Tables],
    put(yonder_region_identity,{{0,0},current}),
    ets:insert(yonder_region_routes,[{{0,0},self(),current},{nearby_revision,atomics:new(1,[])}]),
    try Fun() after [ets:delete(T)||T<-Tables],erase(yonder_region_identity),
        erase({?MODULE,published,1}),erase({?MODULE,nearby_snapshot}) end.

busy_destination_leaves_admission_for_healthy_handoffs_test()->
    Parent=self(),
    {Hot,HotMonitor}=spawn_monitor(fun Loop()->receive
        {'$gen_call',From,{regional_request,_}}->Parent!{held_join,self(),From},Loop();
        {finish,From}->gen_server:reply(From,{ok,hot}),Loop();
        stop->ok
    end end),
    {Healthy,HealthyMonitor}=spawn_monitor(fun Loop()->receive
        {'$gen_call',From,{regional_request,{session_join,_,_}}}->gen_server:reply(From,{ok,healthy}),Loop();
        stop->ok
    end end),
    Job=fun(Tag)->#{sid=>self(),user=><<"joining">>,mode=>staged,from=>{self(),Tag},
        phase=>location,deadline=>erlang:monotonic_time(millisecond)+10000} end,
    Empty=#{jobs=>#{},requests=>#{},waiting=>#{},starting=>#{}},
    try
        HotTags=[make_ref()||_<-lists:seq(1,16)],
        Full=lists:foldl(fun(Tag,S)->dispatch(S,Job(Tag),Hot) end,Empty,HotTags),
        Held=[receive {held_join,Hot,F}->F after 1000->error(missing_hot_request) end||_<-lists:seq(1,16)],
        QueueTags=[make_ref()||_<-lists:seq(1,16)],
        Queued=lists:foldl(fun(Tag,S)->dispatch(S,Job(Tag),Hot) end,Full,QueueTags),
        ?assertEqual(16,map_size(maps:get(requests,Queued))),
        ?assertEqual(32,join_count(Queued)),
        %% Retrying one overloaded region cannot consume the remaining slots.
        [begin Rejected=make_ref(),?assertEqual(Queued,dispatch(Queued,Job(Rejected),Hot)),
            receive {Rejected,{error,<<"Login busy; please rejoin">>}}->ok after 1000->error(missing_busy_reply) end
        end||_<-lists:seq(1,100)],
        receive {held_join,Hot,_}->error(overloaded_destination_grew) after 0->ok end,
        HealthyTag=make_ref(),Admitted=dispatch(Queued,Job(HealthyTag),Healthy),
        ?assertEqual(17,map_size(maps:get(requests,Admitted))),
        Completed=receive {_,{ok,healthy}}=Message->check_requests(Message,Admitted)
            after 1000->error(healthy_handoff_starved) end,
        receive {HealthyTag,{ok,healthy}}->ok after 1000->error(missing_healthy_reply) end,
        ?assertEqual(Queued,Completed),
        %% Completion starts the oldest retained waiter before any fresh call.
        Hot!{finish,hd(Held)},
        Released=receive {_,{ok,hot}}=Message2->check_requests(Message2,Completed)
            after 1000->error(hot_completion_stalled) end,
        FirstTag=hd(HotTags),
        receive {FirstTag,{ok,hot}}->ok after 1000->error(missing_hot_reply) end,
        receive {held_join,Hot,_}->ok after 1000->error(missing_refilled_request) end,
        ?assertEqual(16,map_size(maps:get(requests,Released))),
        [StartedRef]=maps:keys(maps:get(requests,Released))--maps:keys(maps:get(requests,Full)),
        ?assertEqual({self(),hd(QueueTags)},maps:get(from,maps:get(StartedRef,maps:get(requests,Released)))),
        FreshTag=make_ref(),Refilled=dispatch(Released,Job(FreshTag),Hot),
        Waiting=queue:to_list(maps:get(Hot,maps:get(destination_waiting,Refilled))),
        ?assertEqual(tl(QueueTags)++[FreshTag],[Tag||#{from:={_,Tag}}<-Waiting]),
        receive {held_join,Hot,_}->error(fresh_join_overtook_waiters) after 0->ok end,
        ?assertEqual(16,map_size(maps:get(requests,Refilled))),
        %% The shared admission bound still covers all destinations and stages.
        Global=Refilled#{jobs=>maps:from_list([{make_ref(),Job(make_ref())}||_<-lists:seq(1,16)]),
            waiting=>#{starting_region=>lists:duplicate(16,Job(make_ref()))}},
        ?assertEqual(64,join_count(Global)),
        ?assertMatch({reply,{error,<<"Login busy; please rejoin">>},Global},
            start_join(Global,self(),<<"global-bound">>,staged,{self(),make_ref()})),
        [gen_server:receive_response(Ref,0)||Ref<-maps:keys(maps:get(requests,Refilled))]
    after
        Hot!stop,Healthy!stop,
        receive {'DOWN',HotMonitor,process,Hot,_}->ok after 1000->error(hot_owner_not_stopped) end,
        receive {'DOWN',HealthyMonitor,process,Healthy,_}->ok after 1000->error(healthy_owner_not_stopped) end
    end.

destination_fifo_preserves_deadlines_and_cleans_failed_owners_test()->
    Parent=self(),{Owner,OwnerMonitor}=spawn_monitor(fun()->receive
        {'$gen_call',From,_}->Parent!{fifo_request,From},receive stop->ok end
    end end),
    {Gone,GoneMonitor}=spawn_monitor(fun()->ok end),
    receive {'DOWN',GoneMonitor,process,Gone,_}->ok after 1000->error(session_not_stopped) end,
    Now=erlang:monotonic_time(millisecond),ExpiredTag=make_ref(),GoneTag=make_ref(),LiveTag=make_ref(),
    Base=#{sid=>self(),user=><<"fifo">>,mode=>staged,phase=>location,deadline=>Now+7000},
    Expired=Base#{from=>{self(),ExpiredTag},deadline=>Now-1},
    Dead=Base#{from=>{self(),GoneTag},sid=>Gone},Live=Base#{from=>{self(),LiveTag}},
    S=#{jobs=>#{},requests=>#{},waiting=>#{},destination_waiting=>#{Owner=>queue:from_list([Expired,Dead,Live])}},
    try
        Drained=drain_destination(S,Owner),
        [receive {Tag,{error,<<"Region login expired">>}}->ok after 1000->error(missing_expiry_reply) end||Tag<-[ExpiredTag,GoneTag]],
        receive {fifo_request,_}->ok after 1000->error(live_waiter_not_started) end,
        ?assertEqual(1,join_count(Drained)),?assertEqual(#{},maps:get(destination_waiting,Drained)),
        [Request]=maps:keys(maps:get(requests,Drained)),
        ?assertEqual(Now+7000,maps:get(deadline,maps:get(Request,maps:get(requests,Drained)))),
        FailedTag=make_ref(),Waiting=Drained#{destination_waiting=>#{Owner=>queue:from_list([Base#{from=>{self(),FailedTag}}])}},
        Owner!stop,
        receive {'DOWN',OwnerMonitor,process,Owner,_}->ok after 1000->error(owner_not_stopped) end,
        Failed=drain_destination(Waiting,Owner),
        ?assertEqual(#{},maps:get(destination_waiting,Failed)),
        receive {FailedTag,{error,<<"Login storage unavailable">>}}->ok after 1000->error(missing_failed_owner_reply) end,
        ?assertMatch({error,_},gen_server:receive_response(Request,1000))
    after
        case is_process_alive(Owner) of true->exit(Owner,kill);false->ok end,
        demonitor(OwnerMonitor,[flush])
    end.

starting_destination_waiters_stay_bounded_test()->
    Tab=ets:new(yonder_region_routes,[named_table,public,set]),Region={1,1},
    Job=#{sid=>self(),user=><<"starting">>,mode=>staged,phase=>location,from=>{self(),make_ref()}},
    First=[Job#{user=>integer_to_binary(N)}||N<-lists:seq(1,15)],
    S=#{starting=>#{Region=>true},waiting=>#{Region=>lists:reverse(First)},requests=>#{}},
    Parent=self(),{Owner,Monitor}=spawn_monitor(fun Loop()->receive
        {'$gen_call',_,{regional_request,{session_join,_,User}}}->Parent!{startup_join,User},Loop();stop->ok end end),
    try
        Filled=start_region(S,Job#{user=><<"16">>},Region),
        ?assertEqual(16,length(maps:get(Region,maps:get(waiting,Filled)))),
        Tag=make_ref(),?assertEqual(Filled,start_region(Filled,Job#{from=>{self(),Tag}},Region)),
        receive {Tag,{error,<<"Login busy; please rejoin">>}}->ok after 1000->error(missing_starting_busy_reply) end,
        {noreply,Started}=handle_info({region_started,Region,{ok,Owner}},Filled),
        Order=[receive {startup_join,User}->User after 1000->error(missing_startup_join) end||_<-lists:seq(1,16)],
        ?assertEqual([integer_to_binary(N)||N<-lists:seq(1,16)],Order),
        [gen_server:receive_response(Ref,0)||Ref<-maps:keys(maps:get(requests,Started))]
    after
        ets:delete(Tab),Owner!stop,
        receive {'DOWN',Monitor,process,Owner,_}->ok after 1000->error(starting_owner_not_stopped) end
    end.

residency_pressure_is_specific_to_its_budget_test()->
    Tab=ets:new(yonder_region_routes,[named_table,public,set]),
    S0=#{usage=>#{terrain=>0,objects=>0,commits=>0},residency=>#{},
        limits=>#{terrain=>4096,objects=>268435456,commits=>67108864}},
    From={self(),make_ref()},
    try
        {reply,ok,S1}=handle_call({reserve,objects,220*1024*1024},From,S0),
        ?assert(pressure()),?assert(pressure(objects)),?assertNot(pressure(terrain)),
        {reply,ok,S2}=handle_call({reserve,terrain,3100},From,S1),
        ?assert(pressure(terrain)),
        {reply,ok,S3}=handle_call({reserve,objects,-220*1024*1024},From,S2),
        ?assert(pressure()),?assertNot(pressure(objects)),?assert(pressure(terrain)),
        {reply,ok,S4}=handle_call({reserve,terrain,-3100},From,S3),
        ?assertNot(pressure()),?assertNot(pressure(terrain)),
        {reply,{error,residency_budget},S4}=handle_call({reserve,objects,268435457},From,S4),
        ?assertNot(pressure(objects))
    after ets:delete(Tab) end.

terrain_invalidation_coalesces_revision_and_retained_notices_test()->
    ets:new(yonder_replica_dirty,[named_table,public,set]),Key={7,0},
    try
        mark_dirty(self(),Key,{cache_invalidated,8}),
        retain_invalidation({cache_invalidated,Key,6}),
        ?assertEqual([{cache_invalidated,Key,8}],invalidations()),
        mark_dirty(self(),Key,{cache_invalidated,9}),
        mark_dirty(self(),Key,cache_invalidated),
        mark_dirty(self(),Key,{cache_invalidated,10}),
        ?assertEqual([{cache_invalidated,Key}],invalidations()),
        mark_dirty(self(),Key,true),mark_dirty(self(),Key,{cache_invalidated,11}),
        ?assertEqual([Key],invalidations())
    after ets:delete(yonder_replica_dirty),erase({?MODULE,invalidation_cursor}) end.

published_pose_encoding_tracks_coordinates_identity_and_owner_test()->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
        yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end])||T<-Tables],
    Region={0,0},put(yonder_region_identity,{Region,current}),
    P=(yonder_player:new(<<"pose-cache">>,{10.5,10.5}))#{id=>1,session=>self(),chunks=>sets:new([{version,2}])},
    try
        ets:insert(yonder_region_routes,{Region,self(),current}),
        publish(P,1.0),Initial=public(1),InitialRow=pose_row(Initial),
        [begin
            publish(Changed,Z),V=public(1),
            Expected={player_moved,1,maps:get(x,Changed),maps:get(y,Changed),Z,maps:get(yaw,Changed)},
            ?assertEqual({Expected,yonder_proto:encode(Expected)},pose_row(V)),
            ?assertEqual(maps:get(pose_row,V),pose_row(V)),
            ?assertEqual(1,ets:info(yonder_player_replicas,size))
        end||{Changed,Z}<-[{P#{x=>11.5},1.0},{P#{y=>11.5},1.0},{P,2.0},{P#{yaw=>1.5},1.0}]],
        %% A captured snapshot keeps its own matching bytes after publication.
        ?assertEqual(InitialRow,pose_row(Initial)),
        %% Synthetic/older replicas cannot borrow another identity's bytes or
        %% keep stale coordinates merely because they contain a cached row.
        ChangedId={player_moved,2,10.5,10.5,1.0,maps:get(yaw,P)},
        ?assertEqual({ChangedId,yonder_proto:encode(ChangedId)},pose_row(Initial#{id=>2})),
        ?assertEqual(InitialRow,pose_row(maps:remove(pose_row,Initial))),
        ChangedX={player_moved,1,12.5,10.5,1.0,maps:get(yaw,P)},
        ?assertEqual({ChangedX,yonder_proto:encode(ChangedX)},pose_row(Initial#{x=>12.5})),
        ets:insert(yonder_region_routes,{Region,self(),replacement}),
        ?assertEqual(none,public(1)),?assertEqual([],nearby(10.5,10.5,64,64)),
        remove(1),?assertEqual([],ets:lookup(yonder_player_replicas,1)),
        ?assertEqual(undefined,get({?MODULE,published,1}))
    after [ets:delete(T)||T<-Tables],erase(yonder_region_identity),erase({?MODULE,published,1}) end.

nearby_replica_owner_fencing_test()->
    ets:new(yonder_player_cells,[named_table,public,bag]),
    ets:new(yonder_player_replicas,[named_table,public,set]),
    ets:new(yonder_region_routes,[named_table,public,set]),
    Other=spawn(fun()->receive stop->ok end end),
    Region={0,0},Cell=yonder_map:aoi_cell(10.5,10.5),
    V=#{id=>1,region=>Region,owner=>self(),token=>old,x=>10.5,y=>10.5},
    try
        ets:insert(yonder_region_routes,{Region,self(),old}),
        ets:insert(yonder_player_replicas,[{1,V},{2,V#{id=>2,token=>obsolete}},
            {3,V#{id=>3,owner=>Other}},{4,V#{id=>4,x=>200.0}}]),
        [ets:insert(yonder_player_cells,{Cell,I,self()})||I<-lists:seq(1,4)],
        ?assertEqual([V],nearby(10.5,10.5,512,512)),
        ?assertEqual([V],nearby(10.5,10.5,512,512,8)),
        ?assertEqual(V,public(1)),?assertEqual(none,public(2)),
        ets:insert(yonder_region_routes,{Region,Other,new}),
        ?assertEqual([],nearby(10.5,10.5,512,512)),?assertEqual(none,public(1)),
        New=V#{owner=>Other,token=>new},ets:insert(yonder_player_replicas,{1,New}),
        %% A superseded cell entry cannot resurrect a handoff's former owner.
        ?assertEqual([],nearby(10.5,10.5,512,512)),
        ets:insert(yonder_player_cells,{Cell,1,Other}),
        ?assertEqual([New],nearby(10.5,10.5,512,512)),?assertEqual(New,public(1))
    after Other!stop,[ets:delete(T)||T<-[yonder_player_cells,yonder_player_replicas,yonder_region_routes]] end.

nearby_matches_brute_force_at_cell_and_region_boundaries_test()->
    ets:new(yonder_player_cells,[named_table,public,bag]),
    ets:new(yonder_player_replicas,[named_table,public,set]),
    ets:new(yonder_region_routes,[named_table,public,set]),
    Points=[{192.0+(I*37 rem 128),192.0+(I*61 rem 128)}||I<-lists:seq(1,500)],
    Values=[begin Region=yonder_regions:from_tile({X,Y}),
        ets:insert(yonder_region_routes,{Region,self(),current}),
        #{id=>I,x=>X,y=>Y,region=>Region,owner=>self(),token=>current}
    end||{I,{X,Y}}<-lists:zip(lists:seq(1,500),Points)],
    try
        [begin ets:insert(yonder_player_replicas,{maps:get(id,V),V}),
            ets:insert(yonder_player_cells,{yonder_map:aoi_cell(maps:get(x,V),maps:get(y,V)),maps:get(id,V),self()}) end||V<-Values],
        [begin
            Expected=lists:sort([maps:get(id,V)||V<-Values,
                yonder_map:in_range({X,Y},{maps:get(x,V),maps:get(y,V)},R)]),
            ?assertEqual(Expected,lists:sort([maps:get(id,V)||V<-nearby(X,Y,512,512,R)]))
        end||X<-[191.999,192.0,203.999,204.0,255.999,256.0,319.999],
            Y<-[192.0,203.999,204.0,255.999,256.0,320.0],R<-[0.1,6,8,25,64]]
    after [ets:delete(T)||T<-[yonder_player_cells,yonder_player_replicas,yonder_region_routes]] end.

busy_replica_keys_do_not_starve_other_pages_test()->
    ets:new(yonder_replica_dirty,[named_table,public,set]),
    Keys=[{N,0}||N<-lists:seq(0,31)],
    try
        [mark_dirty(self(),K)||K<-Keys],
        Seen=lists:foldl(fun(_,Acc)->
            Page=invalidations(),?assert(length(Page)=<8),
            %% Every selected key remains busy and is retained for later.
            [mark_dirty(self(),K)||K<-Page],lists:usort(Page++Acc)
        end,[],lists:seq(1,8)),
        ?assertEqual(Keys,Seen),?assertEqual(32,ets:info(yonder_replica_dirty,size))
    after erase({?MODULE,invalidation_cursor}),ets:delete(yonder_replica_dirty) end.

replica_only_invalidations_preserve_full_refresh_test()->
    Tables=[yonder_region_routes,yonder_overview_dirty,yonder_replica_dirty,yonder_chunk_readers],
    [ets:new(T,[named_table,public,bag]) || T<-Tables],
    Reader=spawn(fun()->receive stop->ok end end),
    try
        ets:insert(yonder_region_routes,{content_revision,atomics:new(1,[])}),
        ets:insert(yonder_chunk_readers,{{2,3},Reader}),
        changed_live([{objects,world,2,3}],cooldown_only),
        ?assertEqual(0,content_revision()),
        ?assertEqual([],ets:tab2list(yonder_overview_dirty)),
        ?assertEqual([{{Reader,{cooldowns,2,3}},true}],ets:tab2list(yonder_replica_dirty)),
        changed_live([{objects,world,2,3}],animal_deltas),
        ?assertEqual([],ets:tab2list(yonder_overview_dirty)),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{animal_objects,2,3}})),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{cooldowns,2,3}})),
        changed_live([{objects,world,2,3}]),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{objects,2,3}})),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{animal_objects,2,3}})),
        ?assertEqual([{{2,3},true}],ets:tab2list(yonder_overview_dirty)),
        changed_live([{chunk,world,2,3}],animal_deltas),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{2,3}})),
        ?assertEqual(3,content_revision()),
        ets:delete_all_objects(yonder_replica_dirty),
        changed_live([{chunk,world,2,3},{objects,world,2,3}]),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{2,3}})),
        ?assertMatch([_],ets:lookup(yonder_replica_dirty,{Reader,{objects,2,3}})),
        ?assertEqual(2,ets:info(yonder_replica_dirty,size))
    after Reader!stop,[ets:delete(T)||T<-Tables] end.
tree_overview_races_are_bounded_test()->
    Grid=yonder_distant:shared(yonder_distant:new(32,32),lists:duplicate(9,0)),
    Ref=make_ref(),Old=make_ref(),New=make_ref(),Stamp=make_ref(),Key={0,0},
    Chunk=#{snapshot=>binary:copy(<<80:32/little-signed,0,20:32/little-signed>>,1089),overlays=>[]},
    S=#{boot=>#{distant=>Grid},overview=>#{Old=>#{key=>Key,minimum=>0},New=>#{key=>Key,minimum=>0}}},
    try
        {noreply,S1}=handle_info({ecology_tree_prepare,self(),Stamp,Key,[9]},S),
        receive {ecology_tree_prepared,Stamp,_,_}->ok end,
        %% A foreground removal/read wins after the ecology read has started.
        {noreply,S2}=handle_info({yonder_db,New,{ok,#{chunk=>Chunk,tree_counts=>{9,{5,0,0,0}}}}},S1),
        {noreply,S3}=handle_info({ecology_tree_overview_apply,self(),Ref,{overview,Stamp},Key,{8,{2,0,0,0}}},S2),
        receive {ecology_tree_applied,Ref,_,ok}->ok end,
        ?assertMatch([{0,_,5}],ets:lookup(yonder_distant_shared,0)),
        %% An older foreground request completing afterwards cannot undo it.
        {noreply,Done}=handle_info({yonder_db,Old,{ok,#{chunk=>Chunk,tree_counts=>{7,{1,0,0,0}}}}},S3),
        ?assertMatch([{0,_,5}],ets:lookup(yonder_distant_shared,0)),
        ?assertEqual(#{},maps:get(overview,Done)),?assertEqual(none,maps:get(ecology_overview,Done)),
        %% No world-sized ecology revision index was retained.
        ?assertEqual(10,ets:info(yonder_distant_shared,size))
    after ets:delete(yonder_distant_shared) end.
-endif.

await_primary(_,0)->{error,unavailable};
await_primary(R,N)->case owner(R) of {ok,P,_}->case is_process_alive(P) of true->{ok,P}; false->timer:sleep(10),await_primary(R,N-1) end;
    none->timer:sleep(10),await_primary(R,N-1) end.
