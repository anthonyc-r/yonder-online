-module(yonder_read_cache).
-behaviour(gen_server).
-export([start_link/0,submit/1,invalidate/1,invalidate_publish/2,invalidate_publish/3,status/0]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).

%% Shared committed-read cache. Both reads and invalidations reserve admission
%% before entering the mailbox, so producer count cannot defeat its byte budget.
%% Limit database fan-out across ALL regions, leaving the shared pool capacity
%% for authentication, handoffs and checkpoints while cold terrain is loading.
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
submit(Query)->
    case yonder_pg:valid_request(Query) andalso erlang:external_size(Query)=<2048 of
        true->admit(read,Query,1,512); false->{error,invalid_request}
    end.
invalidate(Resources) when is_list(Resources),length(Resources)=<512 ->
    case erlang:external_size(Resources)=<65536 of true->admit(invalidate,Resources,2,64); false->{error,invalid_request} end.
%% Publish replica dirtiness only after the shared cache barrier. Readers then
%% retire their local snapshot without invalidating other owners' newer reads.
invalidate_publish(Resources,Notice)->invalidate_publish(Resources,Notice,[]).
invalidate_publish(Resources,{Scene,Mode,Cooldowns}=Notice,Proposals)
        when length(Resources)=<512,length(Scene)=<512,length(Cooldowns)=<512,length(Proposals)=<4,
             (Mode=:=full orelse Mode=:=animal_deltas orelse Mode=:=object_deltas orelse Mode=:=loose_deltas)->
    Value={Resources,Notice,Proposals},
    case erlang:external_size(Value)=<65536 of
        true->admit(invalidate_publish,Value,2,64);
        false when Proposals=/=[]->invalidate_publish(Resources,Notice,[]);
        false->{error,invalid_request} end.

admit(Kind,Value,Slot,Limit)->
    try
        [{handle,Pid,A}]=ets:lookup(?MODULE,handle),
        case atomics:add_get(A,Slot,1)>Limit of
            true->atomics:sub(A,Slot,1),{error,busy};
            false->Ref=make_ref(),Pid!{Kind,self(),Ref,Value},{ok,Pid,Ref}
        end
    catch error:_-> {error,unavailable} end.
status()->gen_server:call(?MODULE,status).
init([])->
    A=atomics:new(2,[]),ets:new(?MODULE,[named_table,protected,set]),ets:insert(?MODULE,{handle,self(),A}),
    {ok,#{admission=>A,reads=>yonder_reads:new(#{jobs=>8,reply_bytes=>4194304})}}.
handle_call(status,_,S)->{reply,yonder_reads:status(maps:get(reads,S)),S};
handle_call(_,_,S)->{reply,{error,unknown},S}.
handle_cast(_,S)->{noreply,S}.
handle_info({read,Pid,Ref,Q},S)->
    case yonder_reads:request(maps:get(reads,S),Q,{Pid,Ref}) of
        {ready,Value,R}->reply(Pid,Ref,Value,S),{noreply,S#{reads=>R}};
        {waiting,R}->{noreply,S#{reads=>R}};
        {error,Reason,R}->reply(Pid,Ref,{error,Reason},S),{noreply,S#{reads=>R}}
    end;
handle_info({invalidate,Pid,Ref,Resources},S)->
    R=lists:foldl(fun(Resource,Acc)->yonder_reads:invalidate_resource(Acc,Resource) end,maps:get(reads,S),Resources),
    atomics:sub(maps:get(admission,S),2,1),Pid!{yonder_cache,Ref,invalidated},{noreply,S#{reads=>R}};
handle_info({invalidate_publish,Pid,Ref,{Resources,Notice}},S)->
    handle_info({invalidate_publish,Pid,Ref,{Resources,Notice,[]}},S);
handle_info({invalidate_publish,Pid,Ref,{Resources,{Scene,Mode,Cooldowns},Proposals}},S)->
    R=yonder_reads:invalidate_committed(maps:get(reads,S),Resources,Proposals),
    Revisions=maps:from_list([{terrain_key(Q),maps:get(revision,V)}||{Q,V}<-Proposals]),
    yonder_router:changed_committed(Scene,Mode,Pid,Revisions),
    yonder_router:changed_committed(Cooldowns,cooldown_only,Pid),
    atomics:sub(maps:get(admission,S),2,1),Pid!{yonder_cache,Ref,invalidated},{noreply,S#{reads=>R}};
handle_info(Message,S)->
    {Effects,R}=yonder_reads:handle(Message,maps:get(reads,S)),
    lists:foreach(fun({ready,{Pid,Ref},Value})->reply(Pid,Ref,Value,S) end,Effects),{noreply,S#{reads=>R}}.
reply(Pid,Ref,Value,S)->atomics:sub(maps:get(admission,S),1,1),Pid!{yonder_cache,Ref,Value}.
terrain_key({runtime,_,Q})->terrain_key(Q);
terrain_key({get_chunk,_,X,Y})->{X,Y}.
terminate(_,_) -> ok.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
cache_barrier_precedes_replica_publication_test()->
    Router=spawn(fun()->receive stop->ok end end),true=register(yonder_router,Router),
    Tables=[yonder_region_routes,yonder_overview_dirty,yonder_replica_dirty,yonder_chunk_readers],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    try
        ets:insert(yonder_region_routes,{content_revision,atomics:new(1,[])}),
        ets:insert(yonder_chunk_readers,{{2,3},self()}),
        Q={object_bundle,world,1,2,3},Resource={objects,world,2,3},
        Reads=yonder_reads:new(),{_,Cache}=yonder_cache:put(maps:get(cache,Reads),Q,{ok,old},Resource),
        A=atomics:new(2,[]),atomics:put(A,2,1),Ref=make_ref(),
        {noreply,Next}=handle_info({invalidate_publish,Router,Ref,{[Resource],{[Resource],object_deltas,[]}}},
            #{admission=>A,reads=>Reads#{cache=>Cache,pending=>#{Q=>#{invalid=>false}}}}),
        ?assertMatch({miss,_},yonder_cache:get(maps:get(cache,maps:get(reads,Next)),Q)),
        ?assertEqual(true,maps:get(invalid,maps:get(Q,maps:get(pending,maps:get(reads,Next))))),
        ?assertEqual(0,atomics:get(A,2)),
        ?assertEqual([{cache_invalidated,{animal_objects,2,3}}],yonder_router:invalidations()),
        %% Raw recovery must not be downgraded by a later committed notice.
        ets:insert(yonder_replica_dirty,{{self(),{animal_objects,2,3}},true}),
        yonder_router:changed_committed([Resource],object_deltas,Router),
        ?assertEqual([{animal_objects,2,3}],yonder_router:invalidations())
    after erase({yonder_router,invalidation_cursor}),unregister(yonder_router),Router!stop,
        [ets:delete(T)||T<-Tables] end.
-endif.
