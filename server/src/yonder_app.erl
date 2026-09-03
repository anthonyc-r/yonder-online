-module(yonder_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_Type, _Args) ->
    ok = yonder_store:init(),
    {ok, Pid} = yonder_sup:start_link(),
    Port = application:get_env(yonder, port, 4000),
    Ip = application:get_env(yonder, ip, {127, 0, 0, 1}),
    {ok, _} = ranch:start_listener(
        yonder_tcp,
        ranch_tcp,
        #{num_acceptors => 8, socket_opts => [{port, Port}, {ip, Ip}, {nodelay, true}]},
        yonder_session,
        []
    ),
    io:format("Yonder listening on ~p:~p~n", [Ip, Port]),
    {ok, Pid}.

stop(_State) ->
    ranch:stop_listener(yonder_tcp),
    ok.
