%% Immutable build identity packaged by the release workflow, never environment supplied.
-module(yonder_release).
-export([identity/0, status_json/0]).

identity() ->
    Path = filename:join(code:priv_dir(yonder), "release.json"),
    case file:read_file(Path) of
        {ok, Bytes} -> json:decode(Bytes);
        {error, enoent} -> #{<<"schema">> => 1, <<"version">> => <<"development">>,
                             <<"source_commit">> => <<"unknown">>,
                             <<"protocol_version">> => yonder_proto:protocol_version()}
    end.

status_json() ->
    Identity = identity(),
    Ready = readiness(
        fun() -> is_pid(whereis(yonder_world)) andalso is_pid(whereis(yonder_db_pool))
                 andalso ranch:get_port(yonder_tcp) =:= 4000 end,
        %% request/1 is bounded to five seconds and health executes SELECT 1.
        %% A living pool process alone does not prove PostgreSQL is available.
        fun() -> yonder_db_pool:request(health) end),
    json:encode(Identity#{<<"ready">> => Ready,
                          <<"protocol_version">> => yonder_proto:protocol_version()}).

readiness(Services, Database) ->
    try Services() =:= true andalso Database() =:= ok
    catch _:_ -> false end.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").

readiness_requires_database_query_test() ->
    ?assert(readiness(fun() -> true end, fun() -> ok end)),
    ?assertNot(readiness(fun() -> true end, fun() -> {error, unavailable} end)),
    ?assertNot(readiness(fun() -> true end, fun() -> {error, outcome_unknown} end)).

readiness_handles_exceptions_test() ->
    ?assertNot(readiness(fun() -> true end, fun() -> exit(timeout) end)),
    ?assertNot(readiness(fun() -> error(listener_unavailable) end, fun() -> ok end)),
    ?assertNot(readiness(fun() -> false end, fun() -> error(should_not_query) end)).
-endif.
