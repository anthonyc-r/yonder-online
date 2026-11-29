-module(yonder_ecology_cache).
-behaviour(gen_server).
-export([start_link/0,watch/1,unwatch/1,peek/1,footing/2,footing/3,watched/1,environment/2,publish/3,status/0,pressure/0]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).
-export([action/4]).

%% One server-wide admission ledger, including the worker's permanent 128 KiB
%% reservation, 32 KiB handoff history, pending replies and retained owner refs.
%% Movement reads a resident byte. It never sends a request to this process.
-define(LIMIT,16777216).
-define(WORKER,131072).
-define(PAGE,5120). %% Surface, environment, traffic masks and retained references.
-define(OWNER,256).
-define(READ,16384).
-define(ACTION,4096).
action({Id,Seq}=Token,X,Y,Now) when is_integer(Id),is_integer(Seq),Seq>=0,
    is_integer(X),X>=0,X<65536,is_integer(Y),Y>=0,Y<65536,is_integer(Now),Now>0->
    gen_server:call(?MODULE,{action,Token,X,Y,Now}).
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
watch(Key)->case whereis(?MODULE) of undefined->ok;_->gen_server:call(?MODULE,{watch,Key}) end.
unwatch(Key)->case whereis(?MODULE) of undefined->ok;_->gen_server:call(?MODULE,{unwatch,self(),Key}) end.
peek(Key)->try case ets:lookup(?MODULE,Key) of
    [{_,none}]->none;[{_,{R,S}}]->{R,S};[]->pending end catch error:badarg->none end.
watched(Key)->try ets:member(?MODULE,{watch,Key}) catch error:badarg->false end.
environment(X,Y)->try case ets:lookup(?MODULE,{environment,X div 32,Y div 32}) of
    [{_,B}]->yonder_habitat:environment_cell(B,(Y rem 32)*32+X rem 32);[]->none end catch error:badarg->none end.
footing(X,Y)->case peek({X div 32,Y div 32}) of
    {_,S}->binary:at(S,(Y rem 32)*32+X rem 32);_->0 end.
footing(X,Y,Corners)->case peek({X div 32,Y div 32}) of
    {_,S}->binary:at(S,(Y rem 32)*32+X rem 32);
    %% An editor-painted material need not opt a legacy map into succession.
    %% Match the client's physical tile anchor; read only its resident corner.
    _->yonder:material_id(yonder_map:corner_material(yonder_terrain:get({X,Y},Corners))) end.
publish(Key,Revision,Packet)->case whereis(?MODULE) of
    undefined->{error,unavailable};_->gen_server:call(?MODULE,{publish,Key,Revision,Packet}) end.
status()->gen_server:call(?MODULE,status).
pressure()->try ets:lookup(?MODULE,pressure) of
    [{_,Value}]->Value;_->false catch error:badarg->false end.
publish_pressure(S)->
    %% Terrain eviction needs the ecology ledger's headroom as well as its
    %% own page budget. Readers never wait on this gen_server, and releasing
    %% a page clears pressure immediately instead of forcing extra evictions.
    ets:insert(?MODULE,{pressure,maps:get(charged,S)>?LIMIT*3 div 4}),S.
init([])->
    ets:new(?MODULE,[named_table,protected,set,{read_concurrency,true}]),
    yonder_road_traffic:init(),
    BaseCharge=?WORKER+yonder_ecology_history:charge()+yonder_ecology_query:charge(),
    yonder_metrics:maximum(ecology_cache_charge,BaseCharge),
    publish_pressure(#{charged=>BaseCharge}),
    erlang:send_after(50,self(),dispatch),
    {ok,#{pages=>#{},owners=>#{},pending=>#{},waiting=>#{},wait_sequence=>0,action_reads=>#{},actions=>#{},charged=>BaseCharge}}.
handle_call({action,Token,X,Y,Now},{Pid,_},S)->
    Key={Pid,Token},Actions=maps:get(actions,S,#{}),
    case maps:find(Key,Actions) of
        {ok,#{result:=Result}}->{reply,{ready,Result},drop_action(Key,S)};
        {ok,_}->{reply,waiting,S};
        error->case map_size(Actions)<64 andalso maps:get(charged,S)+?ACTION=< ?LIMIT of
            false->{reply,{error,ecology_budget},S};
            true->C=maps:get(context,yonder_router:boot()),
                Q={runtime,maps:get(runtime_epoch,C),{ecology_action_cell,maps:get(world,C),maps:get(generation,C),
                    X div 32,Y div 32,(Y rem 32)*32+X rem 32,Now}},
                case yonder_db_pool:submit(Q) of
                    {ok,_,Ref}->Charge=maps:get(charged,S)+?ACTION,
                        yonder_metrics:maximum(ecology_cache_charge,Charge),
                        {reply,waiting,publish_pressure(S#{charged=>Charge,actions=>Actions#{Key=>#{expires=>erlang:monotonic_time(millisecond)+3000}},
                            action_reads=>(maps:get(action_reads,S,#{}))#{Ref=>Key}})};
                    {error,E}->{reply,{error,E},S}
                end
        end
    end;
handle_call({unwatch,Pid,Key},_,S)->{reply,ok,release(Pid,Key,S)};
handle_call(status,_,S)->{reply,#{charged=>maps:get(charged,S),limit=>?LIMIT,
    pages=>map_size(maps:get(pages,S)),pending=>map_size(maps:get(pending,S))},S};
handle_call({watch,Key},{Pid,_},S)->
    Pages=maps:get(pages,S),P=maps:get(Key,Pages,#{owners=>#{},ready=>false}),
    Owners=maps:get(owners,P),Cost=case maps:is_key(Pid,Owners) of true->0;false->?OWNER end+
        case maps:is_key(Key,Pages) of true->0;false->?PAGE end,
    case maps:get(charged,S)+Cost+?READ=< ?LIMIT andalso (maps:is_key(Pid,Owners) orelse map_size(Owners)<32) of
        false->{reply,{error,ecology_budget},S};
        true->ets:insert(?MODULE,{{watch,Key},true}),yonder_road_traffic:admit(Key),All=maps:get(owners,S),Own=case maps:find(Pid,All) of
            {ok,V}->V;error->#{monitor=>monitor(process,Pid),keys=>#{}} end,
            yonder_metrics:maximum(ecology_cache_charge,maps:get(charged,S)+Cost),
            Next=publish_pressure(S#{charged=>maps:get(charged,S)+Cost,pages=>Pages#{Key=>P#{owners=>Owners#{Pid=>true}}},
                owners=>All#{Pid=>Own#{keys=>(maps:get(keys,Own))#{Key=>true}}}}),
            {reply,ok,case maps:get(ready,P) of true->Next;false->enqueue(Key,Next) end}
    end;
handle_call({publish,Key,Revision,Packet},_,S)->
    %% Unloaded chunks require neither a cache entry nor a region activation.
    case maps:find(Key,maps:get(pages,S)) of
        error->
            %% Client subscriptions outlive server terrain residency. Deliver
            %% the durable notice even when no regional owner holds the page.
            broadcast(Key,Packet),{reply,ok,S};
        {ok,P}->
            Current=case peek(Key) of {_,_}=Existing->Existing;_->none end,
            case case Current of {CR,_} when CR>=Revision->{error,stale_snapshot};
                _->yonder_ecology:apply_packet(Current,Packet) end of
                {ok,V}->ets:insert(?MODULE,{Key,V}),broadcast(Key,Packet),
                    [Pid!{ecology_ready,Key}||Pid<-maps:keys(maps:get(owners,P))],
                    Next=S#{pages=>(maps:get(pages,S))#{Key=>P#{ready=>true,refresh=>false}}},
                    {reply,ok,case maps:get(environment_ready,P,false) of
                        true->Next#{waiting=>maps:remove(Key,maps:get(waiting,Next))};
                        false->enqueue(Key,Next) end};
                {error,stale_snapshot}->
                    %% A foreground snapshot read may see this commit before
                    %% its durable notice reaches the publisher. Cache freshness
                    %% says nothing about retained subscribers' revisions: they
                    %% still need the notice even though no cache write is due.
                    %% Clients ignore duplicate revisions; outboxes coalesce.
                    broadcast(Key,Packet),{reply,ok,S};
                _->
                    %% Keep the resident classification until the bounded
                    %% snapshot read completes; never discard physical pages.
                    {reply,{error,snapshot_required},enqueue(Key,S#{pages=>(maps:get(pages,S))#{Key=>P#{ready=>false,refresh=>true}}})}
            end
    end;
handle_call(_,_,S)->{reply,{error,unknown},S}.
handle_cast({unwatch,Pid,Key},S)->{noreply,release(Pid,Key,S)};
handle_cast(_,S)->{noreply,S}.
handle_info(dispatch,S)->
    erlang:send_after(50,self(),dispatch),
    Candidates=candidates(S),
    Now=erlang:monotonic_time(millisecond),
    Expired=[K||{K,#{result:=_,expires:=At}}<-maps:to_list(maps:get(actions,S,#{})),At<Now],
    Clean=lists:foldl(fun drop_action/2,S,Expired),
    Next=lists:foldl(fun request/2,Clean,Candidates),
    publish_pressure(Next),{noreply,Next};
handle_info({yonder_db,Ref,Reply},S) when is_map_key(Ref,map_get(action_reads,S))->
    Reads=maps:get(action_reads,S),Key=maps:get(Ref,Reads),Actions=maps:get(actions,S),
    Entry=maps:get(Key,Actions),
    %% Pending reservations survive cancellation/expiry until the driver reply
    %% is released. Ready entries expire, so abandoned actions retain no cache.
    Value=case erlang:external_size(Reply)=<1024 of true->Reply;false->{error,read_size_budget} end,
    Next=S#{action_reads=>maps:remove(Ref,Reads),actions=>Actions#{Key=>Entry#{result=>Value}}},
    case maps:get(expires,Entry)<erlang:monotonic_time(millisecond) of
        true->{noreply,drop_action(Key,Next)};false->{noreply,Next} end;
handle_info({yonder_db,Ref,{ok,#{packet:=Packet,environment:=Environment}}},S) when byte_size(Environment)=:=1024->
    case maps:find(Ref,maps:get(pending,S)) of
        {ok,{X,Y}=Key}->case maps:is_key(Key,maps:get(pages,S)) of
            true->ets:insert(?MODULE,{{environment,X,Y},binary:copy(Environment)});false->ok end;
        _->ok end,
    handle_info({yonder_db,Ref,{ok,Packet}},S);
handle_info({yonder_db,Ref,Reply},S)->
    case maps:take(Ref,maps:get(pending,S)) of
        error->{noreply,S};
        {Key,Rest}->Next=publish_pressure(S#{pending=>Rest,charged=>maps:get(charged,S)-?READ}),
            case maps:find(Key,maps:get(pages,Next)) of
                error->{noreply,Next};
                {ok,P}->case decode(Reply) of
                    error->case maps:is_key(Key,maps:get(waiting,Next)) of
                        true->{noreply,retry(Key,Next)};
                        false->{noreply,Next} end;
                    Value->
                        %% A publication may have overtaken this snapshot.
                        Install=case {peek(Key),Value} of {{R,_},{Old,_}} when R>Old->false;_->true end,
                        case Install of true->ets:insert(?MODULE,{Key,Value});false->ok end,
                        [Pid!{ecology_ready,Key}||Pid<-maps:keys(maps:get(owners,P))],
                        %% Initial streams send their own snapshot after page
                        %% readiness. Reloading an unchanged server page must
                        %% not rebroadcast it to every retained client chunk.
                        case {maps:get(refresh,P,false),peek(Key)} of
                            {true,{R1,S1}}->broadcast(Key,<<1,0,R1:64/little,S1/binary>>);
                            _->ok end,
                        {noreply,Next#{pages=>(maps:get(pages,Next))#{Key=>P#{ready=>true,refresh=>false,environment_ready=>true}},waiting=>maps:remove(Key,maps:get(waiting,Next))}}
                end
            end
    end;
handle_info({traffic_drained,Key},S)->
    case maps:find(Key,maps:get(pages,S)) of
        {ok,#{owners:=Owners}} when map_size(Owners)=:=0->
            case yonder_road_traffic:pending(Key) of
                true->{noreply,S};false->drop_page(Key),
                    {noreply,publish_pressure(S#{pages=>maps:remove(Key,maps:get(pages,S)),charged=>maps:get(charged,S)-?PAGE})} end;
        _->{noreply,S} end;
handle_info({'DOWN',M,process,Pid,_},S)->case maps:find(Pid,maps:get(owners,S)) of
    {ok,#{monitor:=M,keys:=Keys}}->{noreply,lists:foldl(fun(K,A)->release(Pid,K,A) end,S,maps:keys(Keys))};
    _->{noreply,S} end;
handle_info(_,S)->{noreply,S}.
request({X,Y}=Key,S)->
    C=maps:get(context,yonder_router:boot()),
    case maps:get(charged,S)+?READ=< ?LIMIT of
        false->S;
        true->Q={runtime,maps:get(runtime_epoch,C),{ecology_surface_context,maps:get(world,C),maps:get(generation,C),X,Y}},
            case yonder_db_pool:submit(Q) of
                {ok,_,Ref}->Next=publish_pressure(S#{pending=>(maps:get(pending,S))#{Ref=>Key},charged=>maps:get(charged,S)+?READ}),
                    yonder_metrics:maximum(ecology_cache_charge,maps:get(charged,Next)),Next;
                _->retry(Key,S) end
    end.
%% New views must not repeatedly overtake a movement page already waiting
%% for its authoritative surface. Keep one arrival order per admitted page;
%% repeated watches preserve it, while failed reads retry behind other work.
enqueue(Key,#{waiting:=Waiting}=S)->
    case maps:is_key(Key,Waiting) of
        true->S;
        false->Sequence=maps:get(wait_sequence,S,0)+1,
            S#{waiting=>Waiting#{Key=>Sequence},wait_sequence=>Sequence}
    end.
retry(Key,S)->enqueue(Key,S#{waiting=>maps:remove(Key,maps:get(waiting,S))}).
candidates(S)->
    Pending=maps:get(pending,S),InFlight=maps:values(Pending),
    Ordered=lists:sort([{Order,K}||{K,Order}<-maps:to_list(maps:get(waiting,S)),
        not lists:member(K,InFlight)]),
    [K||{_,K}<-lists:sublist(Ordered,max(0,8-map_size(Pending)))].
decode(not_found)->none;
decode({ok,Packet})->case yonder_ecology:apply_packet(none,Packet) of {ok,V}->V;_->error end;
decode(_)->error.
broadcast({X,Y}=Key,Packet)->
    Pids=yonder_router:subscribers([Key]),
    yonder_session:push_many(Pids,{ecology,X,Y,Packet}).
release(Pid,Key,S)->
    All=maps:get(owners,S),Pages=maps:get(pages,S),
    case maps:find(Pid,All) of
        {ok,#{keys:=Keys,monitor:=M}=Own} when is_map_key(Key,Keys)->
            P=maps:get(Key,Pages),Left=maps:remove(Pid,maps:get(owners,P)),
            {NextPages,Freed}=case map_size(Left) of
                0->case yonder_road_traffic:pending(Key) of
                    true->{Pages#{Key=>P#{owners=>Left}},?OWNER};
                    false->drop_page(Key),{maps:remove(Key,Pages),?PAGE+?OWNER} end;
                _->{Pages#{Key=>P#{owners=>Left}},?OWNER} end,
            OwnKeys=maps:remove(Key,Keys),NextOwners=case map_size(OwnKeys) of
                0->demonitor(M,[flush]),maps:remove(Pid,All);
                _->All#{Pid=>Own#{keys=>OwnKeys}} end,
            publish_pressure(S#{pages=>NextPages,owners=>NextOwners,charged=>maps:get(charged,S)-Freed,waiting=>case map_size(Left) of 0->maps:remove(Key,maps:get(waiting,S));_->maps:get(waiting,S) end});
        _->S
    end.
terminate(_,_) -> ok.

drop_page({X,Y}=Key)->
    ets:delete(?MODULE,{watch,Key}),ets:delete(?MODULE,{environment,X,Y}),
    ets:delete(?MODULE,Key),yonder_road_traffic:remove(Key).

drop_action(Key,S)->publish_pressure(S#{actions=>maps:remove(Key,maps:get(actions,S)),charged=>maps:get(charged,S)-?ACTION}).

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").

pressure_tracks_current_charge_test()->
    {ok,S0}=init([]),
    try
        publish_pressure(#{charged=>?LIMIT*3 div 4}),?assertNot(pressure()),
        publish_pressure(#{charged=>?LIMIT*3 div 4+1}),?assert(pressure()),
        publish_pressure(#{charged=>?WORKER}),?assertNot(pressure()),
        {reply,ok,S1}=handle_call({watch,{1,1}},{self(),make_ref()},
            S0#{charged=>?LIMIT*3 div 4-?OWNER}),
        ?assert(pressure()),
        {reply,ok,_}=handle_call({unwatch,self(),{1,1}},none,S1),
        ?assertNot(pressure())
    after ets:delete(?MODULE) end,
    ?assertNot(pressure()).


fifo_survives_repeated_view_reads_test()->
    %% Refill every selected key immediately, as streaming actors repeatedly
    %% enter new views. Unordered map-head dispatch picks the same eight keys
    %% forever in this fixture; FIFO must service the entire older backlog.
    Keys=maps:keys(maps:from_list([{{I,0},true}||I<-lists:seq(1,48)])),
    S0=#{waiting=>#{},pending=>#{},wait_sequence=>0},
    S1=lists:foldl(fun enqueue/2,S0,Keys),
    ?assertEqual(S1,lists:foldl(fun enqueue/2,S1,lists:reverse(Keys))),
    {Seen,S2}=lists:foldl(fun(_,{Done,S})->
        Batch=candidates(S),
        {Done++Batch,lists:foldl(fun retry/2,S,Batch)}
    end,{[],S1},lists:seq(1,6)),
    ?assertEqual(Keys,Seen),
    ?assertEqual(48,map_size(maps:get(waiting,S2))),
    ?assertEqual(lists:sublist(Keys,8),candidates(S2)).

fifo_respects_inflight_limit_test()->
    Keys=[{I,0}||I<-lists:seq(1,16)],
    S0=lists:foldl(fun enqueue/2,#{waiting=>#{},pending=>#{},wait_sequence=>0},Keys),
    Pending=maps:from_list([{make_ref(),K}||K<-lists:sublist(Keys,3)]),
    ?assertEqual(lists:sublist(Keys,4,5),candidates(S0#{pending=>Pending})),
    Full=maps:from_list([{make_ref(),K}||K<-lists:sublist(Keys,8)]),
    ?assertEqual([],candidates(S0#{pending=>Full})).

failed_read_retries_after_older_waiters_test()->
    Tab=ets:new(?MODULE,[named_table,public,set]),
    try
    First={1,0},Second={2,0},Ref=make_ref(),
    S0=lists:foldl(fun enqueue/2,#{waiting=>#{},pending=>#{Ref=>First},
        wait_sequence=>0,charged=>?READ,action_reads=>#{},
        pages=>#{First=>#{owners=>#{},ready=>false}}},[First,Second]),
    {noreply,S1}=handle_info({yonder_db,Ref,{error,storage_busy}},S0),
    ?assertEqual([Second,First],candidates(S1)),
    ?assertEqual(0,maps:get(charged,S1)),
    ?assertEqual(#{},maps:get(pending,S1)),
    %% A released page must not be recreated by a late failed completion.
    {noreply,S2}=handle_info({yonder_db,Ref,{error,storage_busy}},
        S0#{pages=>#{},waiting=>maps:remove(First,maps:get(waiting,S0))}),
    ?assertEqual([Second],candidates(S2)),
    ?assertEqual(0,maps:get(charged,S2)),
    %% A publication or final unwatch can remove the wait while a read is
    %% still in flight. Its failure must not recreate abandoned work.
    {noreply,S3}=handle_info({yonder_db,Ref,{error,storage_busy}},
        S0#{waiting=>maps:remove(First,maps:get(waiting,S0))}),
    ?assertEqual([Second],candidates(S3)),
    ?assertEqual(0,maps:get(charged,S3))
    after ets:delete(Tab) end.
-endif.
