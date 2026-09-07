-module(yonder_smoke).
-export([run/0, run/2]).

run() ->
    run(<<"alice">>, <<"alice">>).

run(User, Pass) ->
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, 4000, [binary, {active, false}, {packet, 0}]),
    Buf0 = <<>>,
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({handshake, yonder_proto:protocol_version()})),
    {100, Buf1} = recv_id(Sock, Buf0),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({login, User, Pass})),
    {LoginIds, Buf2} = drain_ids(Sock, Buf1, 8),
    true = lists:member(101, LoginIds),
    true = lists:member(103, LoginIds),
    Buf3 = lists:foldl(
        fun(I, B) ->
            ok = gen_tcp:send(Sock, yonder_proto:encode_client(forage)),
            {_, B1} = drain_ids(Sock, B, 4),
            timer:sleep(5200),
            lists:foreach(fun(Step) ->
                ok = gen_tcp:send(Sock, yonder_proto:encode_client({move_intent, I*32+Step, 0.0, 1, 0})),
                timer:sleep(50)
            end, lists:seq(1,22)),
            ok = gen_tcp:send(Sock, yonder_proto:encode_client({move_intent, I*32+23, 0.0, 0, 0})),
            {_, B2} = drain_ids(Sock, B1, 4),
            B2
        end,
        Buf2,
        lists:seq(1, 16)
    ),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client(craft_wall)),
    {CraftIds, Buf4} = drain_ids(Sock, Buf3, 6),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({select_item, 0})),
    {_, Buf5} = drain_ids(Sock, Buf4, 2),
    Cx = 256,
    ok = gen_tcp:send(Sock, yonder_proto:encode_client({place_wall, {h, Cx, Cx}})),
    {PlaceIds, Buf6} = drain_ids(Sock, Buf5, 4),
    ok = gen_tcp:send(Sock, yonder_proto:encode_client(drop_selected)),
    {DropIds, _} = drain_ids(Sock, Buf6, 4),
    gen_tcp:close(Sock),
    io:format("smoke login=~p craft=~p place=~p drop=~p~n", [LoginIds, CraftIds, PlaceIds, DropIds]),
    #{login => LoginIds, craft => CraftIds, place => PlaceIds, drop => DropIds}.

recv_id(Sock, Buf) ->
    case Buf of
        <<Len:32/little, Rest/binary>> when byte_size(Rest) >= Len, Len >= 2 ->
            <<Frame:Len/binary, Tail/binary>> = Rest,
            <<MsgId:16/little, _/binary>> = Frame,
            {MsgId, Tail};
        _ ->
            case gen_tcp:recv(Sock, 0, 5000) of
                {ok, More} -> recv_id(Sock, <<Buf/binary, More/binary>>);
                {error, timeout} -> {timeout, Buf};
                {error, Reason} -> {error, Reason, Buf}
            end
    end.

drain_ids(Sock, Buf, N) ->
    drain_ids(Sock, Buf, N, []).

drain_ids(_Sock, Buf, N, Acc) when N =< 0 ->
    {lists:reverse(Acc), Buf};
drain_ids(Sock, Buf, N, Acc) ->
    case recv_id(Sock, Buf) of
        {Id, Buf1} when is_integer(Id) ->
            drain_ids(Sock, Buf1, N - 1, [Id | Acc]);
        {timeout, Buf1} ->
            {lists:reverse(Acc), Buf1};
        {error, _, Buf1} ->
            {lists:reverse(Acc), Buf1}
    end.
