-module(yonder_bot).

-export([run/2, run/3]).

%% Connect as a second player from the server shell:
%%   yonder_bot:run(<<"bob">>, <<"bob">>).
run(User, Pass) ->
    run(User, Pass, [{host, {127, 0, 0, 1}}, {port, 4000}]).

run(User, Pass, Opts) ->
    Host = proplists:get_value(host, Opts, {127, 0, 0, 1}),
    Port = proplists:get_value(port, Opts, 4000),
    U = iolist_to_binary(User),
    P = iolist_to_binary(Pass),
    {ok, Sock} = gen_tcp:connect(Host, Port, [binary, {active, false}, {packet, 0}]),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({handshake, yonder_proto:protocol_version()})),
    {ok, _} = recv_frame(Sock, <<>>),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({login, U, P})),
    drain(Sock, 8),
    lists:foreach(
        fun(I) ->
            ok = gen_tcp:send(Sock, yonder_proto:encode_client(forage)),
            timer:sleep(5200),
            lists:foreach(fun(Step) ->
                ok = gen_tcp:send(Sock, yonder_proto:encode_client({move_intent, I*32+Step, 0.0, 1, 0})),
                timer:sleep(50)
            end, lists:seq(1,22)),
            ok = gen_tcp:send(Sock, yonder_proto:encode_client({move_intent, I*32+23, 0.0, 0, 0}))
        end,
        lists:seq(1, 16)
    ),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({select_item, 0})),
    drain(Sock, 2),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client(drop_selected)),
    drain(Sock, 4),
    io:format("yonder_bot ~s dropped an item and remains connected~n", [U]),
    spawn(fun() -> keep(Sock) end),
    ok.

keep(Sock) ->
    case gen_tcp:recv(Sock, 0, 60000) of
        {ok, _} -> keep(Sock);
        {error, _} -> ok
    end.

recv_frame(Sock, Buf) ->
    case Buf of
        <<Len:32/little, Rest/binary>> when byte_size(Rest) >= Len ->
            <<Payload:Len/binary, Tail/binary>> = Rest,
            {ok, Payload, Tail};
        _ ->
            {ok, More} = gen_tcp:recv(Sock, 0, 5000),
            recv_frame(Sock, <<Buf/binary, More/binary>>)
    end.

drain(_Sock, N) when N =< 0 ->
    ok;
drain(Sock, N) ->
    case gen_tcp:recv(Sock, 0, 400) of
        {ok, _} -> drain(Sock, N - 1);
        {error, timeout} -> ok;
        {error, _} -> ok
    end.
