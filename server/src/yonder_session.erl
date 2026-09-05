-module(yonder_session).
-behaviour(ranch_protocol).

-export([start_link/3, init/3, push/2]).

-record(state, {
    socket,
    transport,
    buf = <<>>,
    authed = false,
    player_id,
    username
}).

start_link(Ref, Transport, Opts) ->
    Pid = proc_lib:spawn_link(?MODULE, init, [Ref, Transport, Opts]),
    {ok, Pid}.

init(Ref, Transport, _Opts) ->
    {ok, Socket} = ranch:handshake(Ref),
    ok = Transport:setopts(Socket, [{active, once}, {packet, 0}, binary, {nodelay, true}]),
    loop(#state{socket = Socket, transport = Transport}).

push(Pid, Msg) ->
    Pid ! {push, Msg}.

loop(#state{socket = Socket, transport = Transport} = State) ->
    receive
        {push, Msg} ->
            send(State, Msg),
            loop(State);
        {tcp, Socket, Data} ->
            case handle_data(State#state{buf = <<(State#state.buf)/binary, Data/binary>>}) of
                {ok, State1} ->
                    ok = Transport:setopts(Socket, [{active, once}]),
                    loop(State1);
                {stop, State1} ->
                    Transport:close(Socket),
                    maybe_leave(State1)
            end;
        {tcp_closed, Socket} ->
            maybe_leave(State);
        {tcp_error, Socket, _Reason} ->
            maybe_leave(State);
        _Other ->
            loop(State)
    end.

handle_data(State) ->
    case yonder_proto:decode_frames(State#state.buf) of
        {ok, Msgs, Rest} ->
            apply_msgs(Msgs, State#state{buf = Rest});
        {error, _} ->
            send(State, {error, <<"Bad packet">>}),
            {stop, State}
    end.

apply_msgs([], State) ->
    {ok, State};
apply_msgs([Msg | Rest], State) ->
    case handle_msg(Msg, State) of
        {ok, State1} ->
            apply_msgs(Rest, State1);
        {stop, State1} ->
            {stop, State1}
    end.

handle_msg({handshake, Ver}, State) ->
    Proto = yonder_proto:protocol_version(),
    case Ver of
        Proto ->
            send(State, {handshake_ok, Proto}),
            {ok, State};
        _ ->
            send(State, {error, <<"Unsupported protocol">>}),
            {stop, State}
    end;
handle_msg({login, User, Pass}, #state{authed = false} = State) ->
    case yonder_auth:login(User, Pass) of
        {error, Reason} ->
            send(State, {login_fail, Reason}),
            {stop, State};
        ok ->
            case yonder_world:join(self(), User) of
                {error, Reason} ->
                    send(State, {login_fail, Reason}),
                    {stop, State};
                {ok, Id, Player, Snap, Distant, Climate, Chunks, Z} ->
                    send(State, {login_ok, Id, maps:get(x, Player), maps:get(y, Player),
                                 Z, maps:get(yaw, Player)}),
                    send(State, {zone_snapshot, Snap}),
                    send(State, {distant_terrain, Distant}),
                    send(State, Climate),
                    lists:foreach(fun(C) -> send(State, C) end, Chunks),
                    send(State, {inventory, Player}),
                    send(State, {skills, Player}),
                    send(State, {player_condition, Player}),
                    {ok, State#state{authed = true, player_id = Id, username = User}}
            end
    end;
handle_msg(_Msg, #state{authed = false} = State) ->
    send(State, {error, <<"Login first">>}),
    {ok, State};
handle_msg({move_intent, Yaw, Fwd, Strafe}, #state{player_id = Id} = State) ->
    yonder_world:move(Id, Yaw, Fwd, Strafe),
    {ok, State};
handle_msg(forage, #state{player_id = Id} = State) ->
    reply_action(yonder_world:forage(Id), State);
handle_msg(craft_wall, #state{player_id = Id} = State) ->
    reply_action(yonder_world:craft_wall(Id), State);
handle_msg(drop_selected, #state{player_id = Id} = State) ->
    reply_action(yonder_world:drop_selected(Id), State);
handle_msg({place_wall, Edge}, #state{player_id = Id} = State) ->
    reply_action(yonder_world:place_wall(Id, Edge), State);
handle_msg(dig, #state{player_id = Id} = State) ->
    reply_action(yonder_world:dig(Id), State);
handle_msg({select_item, Slot}, #state{player_id = Id} = State) ->
    reply_action(yonder_world:select_item(Id, Slot), State);
handle_msg({chat, Text}, #state{player_id = Id} = State) ->
    reply_action(yonder_world:chat(Id, Text), State);
handle_msg({context_query, Token, Target}, #state{player_id = Id} = State) ->
    reply_action(yonder_world:context_query(Id, Token, Target), State);
handle_msg({context_act, Act, Target}, #state{player_id = Id} = State) ->
    reply_action(yonder_world:context_act(Id, Act, Target), State);
handle_msg(_, State) ->
    {ok, State}.

reply_action({ok, Msgs}, State) ->
    lists:foreach(fun(M) -> send(State, M) end, Msgs),
    {ok, State};
reply_action({error, Reason}, State) ->
    send(State, {error, Reason}),
    {ok, State}.

send(#state{socket = Socket, transport = Transport}, Msg) ->
    try Transport:send(Socket, yonder_proto:encode(Msg)) of
        ok -> ok;
        {error, _} -> ok
    catch
        _:_ -> ok
    end.

maybe_leave(#state{player_id = Id}) when is_integer(Id) ->
    yonder_world:leave(Id),
    ok;
maybe_leave(_) ->
    ok.
