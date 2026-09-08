-module(yonder_read_cache).
-behaviour(gen_server).
-export([start_link/0,submit/1,invalidate/1,status/0]).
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
handle_info(Message,S)->
    {Effects,R}=yonder_reads:handle(Message,maps:get(reads,S)),
    lists:foreach(fun({ready,{Pid,Ref},Value})->reply(Pid,Ref,Value,S) end,Effects),{noreply,S#{reads=>R}}.
reply(Pid,Ref,Value,S)->atomics:sub(maps:get(admission,S),1,1),Pid!{yonder_cache,Ref,Value}.
terminate(_,_) -> ok.
