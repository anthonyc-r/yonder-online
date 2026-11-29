-module(yonder_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_Type, _Args) ->
    %% Stored terms are decoded with [safe], which requires their atoms to
    %% exist already. Load the finite application vocabulary before any worker
    %% reads persisted state; a fresh VM may encounter animals before their AI.
    {ok, Modules} = application:get_key(yonder, modules),
    ok = code:ensure_modules_loaded(Modules),
    {ok, Pid} = yonder_sup:start_link(),
    Port = application:get_env(yonder, port, 4000),
    Ip = application:get_env(yonder, ip, {127, 0, 0, 1}),
    Backend=application:get_env(yonder,tcp_backend,inet),
    true=(Backend=:=inet orelse Backend=:=socket),
    {ok, _} = ranch:start_listener(
        yonder_tcp,
        ranch_tcp,
        #{num_acceptors => 8, socket_opts => [{inet_backend,Backend},{port, Port}, {ip, Ip}, {nodelay, true}]},
        yonder_session,
        []
    ),
    io:format("Yonder listening on ~p:~p~n", [Ip, Port]),
    {ok, Pid}.

stop(_State) ->
    ranch:stop_listener(yonder_tcp),
    ok.
