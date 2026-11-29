#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main(Args) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),
    {ok,_} = application:ensure_all_started(epgsql),
    Connection = #{host=>env("PGHOST","127.0.0.1"),port=>list_to_integer(env("PGPORT","5432")),
        username=>env("PGUSER",env("USER","yonder")),database=>env("PGDATABASE","yonder"),
        password=>env("PGPASSWORD",""),timeout=>5000,application_name=>"yonder-admin"},
    case epgsql:connect(Connection) of
        {ok,C} ->
            try
                {ok,_,_} = epgsql:squery(C,"SET synchronous_commit = on"),
                {ok,_,_} = epgsql:squery(C,"SET lock_timeout = '5s'"),
                run(C,Args)
            catch _:_ -> emit(#{ok=>false,error=><<"administrative operation failed; inspect database state before retrying">>}),halt(1)
            after epgsql:close(C) end;
        _ -> emit(#{ok=>false,error=><<"database connection failed">>}),halt(1)
    end.

run(C,["migrate"]) -> result(yonder_pg:migrate(C));
run(C,["ready"]) -> result(yonder_pg:ready(C));
run(C,Args) ->
    case yonder_pg:ready(C) of ok -> command(C,Args); Error -> result(Error) end.
command(C,["prepare",Name,Path]) ->
    case yonder_world_admin:prepare(C,list_to_binary(Name),Path) of
        {ok,Id,Counts} -> emit(Counts#{ok=>true,world_id=>Id,active=>false});
        Error -> result(Error)
    end;
command(C,["fishing-habitats",Id])->result(yonder_fishing_habitat:backfill(C,list_to_binary(Id)));
command(C,["fishing-habitats",Id,Path])->result(yonder_fishing_habitat:import(C,list_to_binary(Id),Path));
command(C,["publish",Id]) -> result(yonder_world_admin:publish(C,list_to_binary(Id)));
command(C,["list",After]) -> emit(#{ok=>true,worlds=>yonder_world_admin:list(C,list_to_binary(After))});
command(C,["reset",Old,Generation,Replacement]) ->
    W = list_to_binary(Old), G = list_to_integer(Generation), R = list_to_binary(Replacement),
    case yonder_world_admin:begin_reset(C,W,G,R) of
        {ok,Snapshot} ->
            emit(#{ok=>true,snapshot=>Snapshot}),
            %% Only the wrapper that has fsynced a successful archive sends commit.
            case io:get_line("") of
                "commit\n" -> result(yonder_world_admin:commit_reset(C,W,G,R));
                _ -> yonder_world_admin:abort_reset(C),result({error,reset_aborted})
            end;
        Error -> result(Error)
    end;
command(_,_) -> result({error,bad_arguments}).
result(ok) -> emit(#{ok=>true});
result({error,Reason}) when is_atom(Reason) -> emit(#{ok=>false,error=>atom_to_binary(Reason)}),halt(1).
emit(Value) -> io:format("~s~n",[json:encode(Value)]).
env(Key,Default) -> case os:getenv(Key) of false -> Default; Value -> Value end.
