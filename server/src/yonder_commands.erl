-module(yonder_commands).
-export([claiming_actor/2,pending_actor/2,new/0,request/3,handle/2,retry/2,activate/2,retire/2,active/2,actor/2,retire_actor/2,status/1,uuid/1]).

new()->#{queries=>#{},refs=>#{},monitors=>#{},active=>#{},bytes=>0}.
request(State,Query,Context)->
    Cost=erlang:external_size({Query,Context})*8+1024,
    case map_size(maps:get(queries,State))<64 andalso maps:get(bytes,State)+Cost=<1048576 of
        false->{error,busy,State};
        true->
            Token=make_ref(),Entry=#{query=>Query,context=>Context,cost=>Cost},
            case bind(State,Token,Entry) of
                {ok,Next}->{ok,Token,Next#{bytes=>maps:get(bytes,Next)+Cost}};
                {error,Reason}->{error,Reason,State}
            end
    end.
bind(State,Token,#{query:=Query}=Entry)->
    case yonder_db_pool:submit(yonder_store_pg:fenced(Query)) of
        {ok,Pool,Ref}->
            M=monitor(process,Pool),
            {ok,State#{queries=>(maps:get(queries,State))#{Token=>Entry#{ref=>Ref,monitor=>M}},
                refs=>(maps:get(refs,State))#{Ref=>Token},monitors=>(maps:get(monitors,State))#{M=>Token}}};
        {error,Reason}->{error,Reason}
    end.
handle({yonder_db,Ref,Reply},State)->
    case maps:find(Ref,maps:get(refs,State)) of error->{[],State}; {ok,Token}->complete(Token,Reply,State) end;
handle({'DOWN',M,process,_,_},State)->
    case maps:find(M,maps:get(monitors,State)) of error->{[],State}; {ok,Token}->complete(Token,{error,outcome_unknown},State) end;
handle(_,State)->{[],State}.
complete(Token,Reply,State)->
    #{ref:=Ref,monitor:=M,context:=Context,cost:=Cost}=E=maps:get(Token,maps:get(queries,State)),
    demonitor(M,[flush]),
    Unbound=State#{refs=>maps:remove(Ref,maps:get(refs,State)),monitors=>maps:remove(M,maps:get(monitors,State))},
    case Reply of
        {error,R} when R=:=outcome_unknown; R=:=database_error ->
            {[{retry_command,Token}],Unbound#{queries=>(maps:get(queries,State))#{Token=>maps:without([ref,monitor],E)}}};
        _->{[{command_result,Context,Reply}],Unbound#{queries=>maps:remove(Token,maps:get(queries,State)),bytes=>maps:get(bytes,State)-Cost}}
    end.
retry(Token,State)->
    case maps:find(Token,maps:get(queries,State)) of
        {ok,#{ref:=_}}->{ok,State};
        {ok,E}->case bind(State,Token,E) of {ok,Next}->{ok,Next}; {error,R}->{error,R,State} end;
        error->{ok,State}
    end.
active(State,Key)->maps:is_key(Key,maps:get(active,State)).
activate(State,{Key,Command})->State#{active=>(maps:get(active,State))#{Key=>Command}}.
actor(State,Id)->[Cmd || {{Actor,_},Cmd}<-maps:to_list(maps:get(active,State)),Actor=:=Id].
retire_actor(State,Id)->State#{active=>maps:filter(fun({Actor,_},_)->Actor=/=Id end,maps:get(active,State))}.
retire(State,Key)->State#{active=>maps:remove(Key,maps:get(active,State))}.
status(State)->#{queries=>map_size(maps:get(queries,State)),active=>map_size(maps:get(active,State)),bytes=>maps:get(bytes,State)}.
uuid(<<A:32,B:16,C:16,D:16,E:48>>)->
    iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).

pending_actor(State,Id)->
    actor(State,Id)=/=[] orelse lists:any(fun(#{context:=C})->
        maps:get(player,C,none)=:=Id orelse maps:get(actor,maps:get(command,C,#{}),none)=:=Id
    end,maps:values(maps:get(queries,State))).

%% Only admission queries block new writes; an accepted timed action can run
%% alongside normal physiology and checkpoints.
claiming_actor(State,Id)->
    lists:any(fun(#{context:=Context})->
        maps:get(phase,Context,none)=:=claim andalso
            maps:get(actor,maps:get(command,Context,#{}),none)=:=Id
    end,maps:values(maps:get(queries,State))).
