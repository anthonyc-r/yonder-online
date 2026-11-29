-module(yonder_session).
-behaviour(ranch_protocol).

-export([start_link/3, init/3, push/2, push_many/2, push_poses/2]).

-record(state, {
    socket,
    transport,
    buf = <<>>,
    authed = false,
    handshaken = false,
    player_id,
    username,
    world,
    world_ref,
    motion,
    sequence = none,
    handoff = none,
    latest_motion = none,
    handoff_acked = none,
    handoff_stream = none,
    pending = none,
    pending_started = 0,
    pending_metric = action_request,
    pending_command = none,
    authentication = none,
    commands = {[], []},
    command_count = 0,
    command_bytes = 0,
    outbox,
    rate_at = 0,
    actions = 0,
    movements = 0,
    input_passive = false
}).

start_link(Ref, Transport, Opts) ->
    Pid = proc_lib:spawn_link(?MODULE, init, [Ref, Transport, Opts]),
    {ok, Pid}.

init(Ref, Transport, _Opts) ->
    {ok, Socket} = ranch:handshake(Ref),
    %% Initial terrain streams can temporarily fill the socket buffer on a WAN.
    %% Keep the byte limits, but allow a bounded network stall before closing
    %% an otherwise healthy client (100 ms caused load-test join disconnects).
    %% Four bounded driver messages avoid reconfiguring a port for every small
    %% movement packet. Set the software buffer last: sndbuf/recbuf otherwise
    %% enlarge it. At most 64 KiB of socket data can await this receiver.
    ok = Transport:setopts(Socket, [{active, 4}, {packet, 0}, binary, {nodelay, true}, {send_timeout, 1000},
        {send_timeout_close, true}, {sndbuf, 131072}, {recbuf, 65536}, {buffer, 16384}]),
    erlang:send_after(1000,self(),socket_metrics),
    erlang:send_after(10000,self(),login_deadline),
    loop(#state{socket = Socket, transport = Transport, outbox = yonder_outbox:register()}).

push(Pid, Msg) ->
    yonder_outbox:push(Pid, Msg).
push_many(Pids, Msg) -> yonder_outbox:push_many(Pids, Msg).
push_poses(Pid, Rows) -> yonder_outbox:push_poses(Pid, Rows).

loop(#state{socket = Socket, transport = Transport} = State) ->
    receive
        {movement_diagnostic,ReplyTo} when is_reference(ReplyTo) ->
            %% Local disposable-fixture observer only; never exposed over TCP.
            case application:get_env(yonder,movement_diagnostics,false) of
                true->ReplyTo!{movement_session,self(),movement_diagnostic(State)};
                false->ok
            end,
            loop(State);
        {handoff_prepare,Owner,Id,Ticket} when Owner=:=State#state.world,Id=:=State#state.player_id,State#state.handoff=:=none ->
            erlang:send_after(10000,self(),{handoff_deadline,Ticket}),
            Latest=case ets:lookup(State#state.motion,Id) of
                [{Id,_,Seq,Yaw,Fwd,Strafe,V,At}]->{Seq,Yaw,Fwd,Strafe,V,At}; []->none end,
            next_action(State#state{handoff={Ticket,waiting},latest_motion=Latest});
        {handoff_deadline,Ticket} when State#state.handoff=/=none,element(1,State#state.handoff)=:=Ticket ->
            yonder_metrics:add(handoff_deadline_disconnects),
            Transport:close(Socket),maybe_leave(State);
        {handoff_saved,Owner,Ticket,Stream,Acked} when Owner=:=State#state.world,State#state.handoff=:={Ticket,ready} ->
            Router=whereis(yonder_router),
            loop(start_request({session_join,self(),State#state.username},handoff,
                State#state{world=Router,handoff_acked=Acked,handoff_stream=Stream}));
        socket_metrics ->
            case Transport:getstat(Socket,[send_pend]) of
                {ok,[{send_pend,N}]} ->
                    put(socket_pending_upper,N),yonder_metrics:maximum(socket_pending_bytes_max,N);
                _ -> ok
            end,
            {_,Counters} = State#state.outbox,
            yonder_metrics:maximum(outbox_reserved_bytes_max,atomics:get(Counters,1)),
            erlang:send_after(1000,self(),socket_metrics),
            loop(State);
        login_deadline when State#state.authed =:= false ->
            Transport:close(Socket);
        flush_outbox when State#state.authed =:= false ->
            %% The join snapshot must precede any updates produced after it.
            %% Completion rearms this bounded outbox after initial publication.
            loop(State);
        flush_outbox ->
            case yonder_outbox:drain(State#state.outbox, 64) of
                [] -> ok;
                Bins -> send_binary(State, Bins)
            end,
            yonder_outbox:ready(State#state.outbox),
            loop(State);
        {retry_join_request,Kind} when State#state.pending=:=none,
                (Kind=:=join andalso State#state.authed=:=false) orelse
                (Kind=:=handoff andalso State#state.handoff=/=none) ->
            loop(start_request({session_join,self(),State#state.username},Kind,State));
        {retry_auth,Token} when State#state.authentication=/=none,
                element(1,State#state.authentication)=:=Token ->
            {Token,none,{Request,Continuation}}=State#state.authentication,
            auth_result({request,Request,Continuation},State#state{authentication=none});
        {yonder_db,Ref,Reply} when State#state.authentication=/=none,
                element(1,State#state.authentication)=:=Ref ->
            {Ref,Monitor,{Request,Continuation}}=State#state.authentication,
            demonitor(Monitor,[flush]),
            Result=case Reply of
                {error,R} when R=:=busy; R=:=unavailable -> {request,Request,Continuation};
                _->yonder_auth_pg:complete(Reply,Continuation)
            end,
            auth_result(Result,State#state{authentication=none});
        {'DOWN',Monitor,process,_,_} when State#state.authentication=/=none,
                element(2,State#state.authentication)=:=Monitor ->
            send(State,{login_fail,<<"Login storage unavailable; please try again">>}),
            Transport:close(Socket);
        {'DOWN', Ref, process, _, _} when Ref =:= State#state.world_ref ->
            Transport:close(Socket);
        {action_deadline, RequestId} when State#state.pending =/= none,
                element(1, State#state.pending) =:= RequestId ->
            yonder_metrics:add(action_request_timeouts),
            Transport:close(Socket), maybe_leave(State);
        continue_input ->
            continue_input(State);
        {push, Msg} ->
            send(State, Msg),
            loop(State);
        {tcp, Socket, Data} ->
            continue_input(State#state{buf = <<(State#state.buf)/binary, Data/binary>>});
        {tcp_passive, Socket} ->
            loop(arm_input(State#state{input_passive=true}));
        {tcp_closed, Socket} ->
            maybe_leave(State);
        {tcp_error, Socket, _Reason} ->
            maybe_leave(State);
        Other ->
            handle_response(Other, State)
    end.

continue_input(#state{socket = Socket, transport = Transport, buf = Buf} = State)
        when byte_size(Buf) > 131072 ->
    yonder_metrics:add(input_buffer_disconnects),
    Transport:close(Socket), maybe_leave(State);
continue_input(#state{socket = Socket, transport = Transport} = State) ->
    case handle_data(State) of
        {ok, State1} ->
            case State1#state.buf of
                <<Len:32/little, Rest/binary>> when byte_size(Rest) >= Len ->
                    self() ! continue_input;
                _ -> ok
            end,
            loop(arm_input(State1));
        {stop, State1} -> Transport:close(Socket), maybe_leave(State1)
    end.

arm_input(#state{input_passive=false}=State)->State;
arm_input(#state{buf= <<Len:32/little,Rest/binary>>}=State) when byte_size(Rest)>=Len->State;
arm_input(#state{socket=Socket,transport=Transport}=State)->
    ok=Transport:setopts(Socket,[{active,4}]),State#state{input_passive=false}.

handle_data(State) ->
    case yonder_proto:decode_frames(State#state.buf, 64) of
        {ok, Msgs, Rest} -> apply_msgs(Msgs, State#state{buf = Rest});
        {error, _} -> {stop, State}
    end.

apply_msgs([], State) ->
    {ok, State};
apply_msgs([Msg | Rest], State) ->
    case limited_msg(Msg, State) of
        {ok, State1} ->
            apply_msgs(Rest, State1);
        {stop, State1} ->
            {stop, State1}
    end.

limited_msg({move_intent,Seq,Yaw,Fwd,Strafe}, State) ->
    limited_msg({move_intent,Seq,Yaw,Fwd,Strafe,0},State);
limited_msg(Msg, State0) ->
    Now = erlang:monotonic_time(millisecond),
    State = case Now-State0#state.rate_at >= 1000 orelse State0#state.rate_at =:= 0 of
        true -> State0#state{rate_at = Now, actions = 0, movements = 0};
        false -> State0
    end,
    case Msg of
        {move_intent, _, _, _, _, _} when State#state.movements < 2000 ->
            handle_msg(Msg, State#state{movements = State#state.movements+1});
        {move_intent, _, _, _, _, _} ->
            yonder_metrics:add(input_rate_disconnects), {stop, State};
        _ when State#state.actions < 40 ->
            handle_msg(Msg, State#state{actions = State#state.actions+1});
        _ -> yonder_metrics:add(action_rate_disconnects), {stop, State}
    end.

handle_msg({handshake, Ver}, #state{handshaken = false} = State) ->
    Proto = yonder_proto:protocol_version(),
    case Ver of
        Proto ->
            send(State, {handshake_ok, Proto}),
            {ok, State#state{handshaken = true}};
        _ ->
            send(State, {error, <<"Unsupported protocol">>}),
            {stop, State}
    end;
handle_msg({login, User, Pass}, #state{authed = false, handshaken = true,
        pending = none,authentication=none} = State) ->
    begin_auth(yonder_auth_pg:start(User,Pass),State#state{username=User});
handle_msg(_Msg, #state{authed = false} = State) ->
    send(State, {error, <<"Login first">>}),
    {ok, State};
handle_msg({environment_recover,X,Y},#state{player_id=Id}=State)->world_action({environment_recover,Id,X,Y},State);
handle_msg({ecology_recover,X,Y},#state{player_id=Id}=State)->world_action({ecology_recover,Id,X,Y},State);
handle_msg({respawn,body},#state{player_id=Id}=State) ->
    world_action({respawn,Id,body},State);
handle_msg(respawn,#state{player_id=Id}=State) ->
    world_action({respawn,Id},State);
handle_msg({command,Wire,Revision,Inner},#state{player_id=Id}=State) ->
    world_action({command,Id,Wire,Revision,world_command(Inner,Id)},State);
handle_msg({move_intent,Seq,Yaw,Fwd,Strafe},State) ->
    handle_msg({move_intent,Seq,Yaw,Fwd,Strafe,0},State);
handle_msg({move_intent,Seq,Yaw,Fwd,Strafe,V},#state{handoff=H}=State) when H=/=none ->
    case yonder_motion:newer(Seq,State#state.sequence) of
        true->{ok,State#state{sequence=Seq,latest_motion={Seq,Yaw,Fwd,Strafe,V,erlang:monotonic_time(microsecond)}}};
        false->{ok,State}
    end;
handle_msg({move_intent, Seq, Yaw, Fwd, Strafe, V}, #state{player_id = Id} = State) ->
    yonder_metrics:add(movement_offered),
    case yonder_motion:newer(Seq, State#state.sequence) of
        true ->
            yonder_metrics:add(movement_accepted),
            case yonder_motion:submit(State#state.motion, Id, self(), Seq, Yaw, Fwd, Strafe, V,
                                      erlang:monotonic_time(microsecond)) of
                ok -> {ok, State#state{sequence = Seq}};
                {error, _} -> {stop, State}
            end;
        false -> yonder_metrics:add(movement_stale), {ok, State}
    end;
handle_msg({combat,Op,Seq,Target},#state{player_id=Id}=State) when Op<7 ->
    gen_server:cast(State#state.world,{combat_input,Id,self(),Op,Seq,Target}),{ok,State};
handle_msg({civic_context,A,T,Arg,Aux,Text},#state{player_id=Id}=State)
  when A=:=2200;A=:=2235;A=:=2236;A=:=2237->
    world_action({civic_context,Id,A,T,Arg,Aux,Text},State);
handle_msg({civic,Op,Target,Arg,Text},#state{player_id=Id}=State) when Op=:=0;Op=:=24 ->
    world_action({civic,Id,Op,Target,Arg,Text},State);
handle_msg({trade,Op,Tid,Rev,Item,Qty},#state{player_id=Id}=State) when Op=/=4->
    world_action({trade,Id,Op,Tid,Rev,Item,Qty},State);
handle_msg({document,Op,Target,Arg,Text},#state{player_id=Id}=State) when Op=:=0;Op=:=11;Op=:=12;Op=:=15->
    world_action({document,Id,Op,Target,Arg,Text},State);
handle_msg({container_command,0,Cid,_},#state{player_id=Id}=State)->
    world_action({container_command,Id,0,Cid,0},State);
handle_msg({probe, Nonce}, State) ->
    world_action({probe, Nonce}, State);
handle_msg({chat, Text}, #state{player_id = Id} = State) ->
    world_action({chat, Id, Text}, State);
handle_msg({context_query, Token, Target}, #state{player_id = Id} = State) ->
    world_action({context_query, Id, Token, Target}, State);
handle_msg({context_act, Act, Target}, #state{player_id = Id} = State) when Act=<1; Act>=1960,Act=<1975 ->
    world_action({context_act, Id, Act, Target}, State);
handle_msg(Msg, State) ->
    case yonder_proto:durable_command(Msg) of true->send(State,{error,<<"Command envelope required">>}); false->ok end,
    {ok, State}.

world_command({trade,Op,Tid,Rev,Item,Qty},Id)->{trade,Id,Op,Tid,Rev,Item,Qty};
world_command({container_transfer,Source,Target,Items},Id)->{container_transfer,Id,Source,Target,Items};
world_command({container_command,Op,Cid,Item},Id)->{container_command,Id,Op,Cid,Item};
world_command({pour_fluid,Source,Target,Type},Id)->{pour_fluid,Id,Source,Target,Type};
world_command({identity,A,Target,Tool,Text},Id)->{identity,Id,A,Target,Tool,Text};
world_command({document,Op,Target,Arg,Text},Id)->{document,Id,Op,Target,Arg,Text};
world_command({civic_context,A,T,Arg,Aux,Text},Id)->{civic_context,Id,A,T,Arg,Aux,Text};
world_command({civic,Op,Target,Arg,Text},Id)->{civic,Id,Op,Target,Arg,Text};
world_command({combat,Op,Seq,Target},Id)->{combat,Id,Op,Seq,Target};
world_command({animal_command,Op,Animal,Mate,Name},Id)->{animal_command,Id,Op,Animal,Mate,Name};
world_command(forage,Id)->{forage,Id};
world_command(craft_wall,Id)->{craft,Id};
world_command(drop_selected,Id)->{drop,Id};
world_command({drop_items,Ids},Id)->{drop_items,Id,Ids};
world_command({drop_pile,Ids},Id)->{drop_pile,Id,Ids};
world_command(dig,Id)->{dig,Id};
world_command({place_wall,Edge},Id)->{place,Id,Edge};
world_command({select_item,Slot},Id)->{select,Id,Slot};
world_command({context_act,Act,Target},Id)->{context_act,Id,Act,Target}.

begin_auth({request,Request,Continuation},State) ->
    case yonder_db_pool:submit(Request) of
        {ok,Pool,Ref} -> {ok,State#state{authentication={Ref,monitor(process,Pool),{Request,Continuation}}}};
        {error,R} when R=:=busy; R=:=unavailable ->
            Token=make_ref(),erlang:send_after(100,self(),{retry_auth,Token}),
            yonder_metrics:add(auth_storage_retries),
            {ok,State#state{authentication={Token,none,{Request,Continuation}}}};
        {error,_} -> send(State,{login_fail,<<"Login storage unavailable; please try again">>}),{stop,State}
    end;
begin_auth(ok,State) -> join_world(State);
begin_auth({error,Reason},State) -> send(State,{login_fail,Reason}),{stop,State}.
auth_result(Result,State) ->
    case begin_auth(Result,State) of
        {ok,Next} -> loop(Next);
        {stop,Next} -> (Next#state.transport):close(Next#state.socket),maybe_leave(Next)
    end.
join_world(#state{username=User}=State) ->
    case whereis(yonder_router) of
        World when is_pid(World) ->
            Ref=monitor(process,World),
            {ok,start_request({session_join,self(),User},join,State#state{world=World,world_ref=Ref})};
        _ -> send(State,{login_fail,<<"World unavailable; please rejoin">>}),{stop,State}
    end.

%% One call per session reaches the world at a time. Keep the small FIFO here
%% so select-then-act pipelines preserve ordering without blocking motion/output.
world_action(Command, #state{pending = none,handoff=none} = State) ->
    {ok, start_action(Command, State)};
world_action(Command, State) ->
    Cost = erlang:external_size(Command),
    case State#state.command_count < 16 andalso State#state.command_bytes + Cost =< 16384 of
        true ->
            {ok, State#state{commands = queue:in({Command, Cost}, State#state.commands),
                command_count = State#state.command_count + 1,
                command_bytes = State#state.command_bytes + Cost}};
        false ->
            yonder_metrics:add(action_admission_rejections),
            reply_action({error, <<"Too many pending actions; please wait">>}, State)
    end.

start_action(Command, State) -> start_request(Command, action, State).
start_request(Command, Kind, State) ->
    Sent=erlang:monotonic_time(microsecond),
    Request=case Kind of action->{timed_action,Sent,Command};_->Command end,
    RequestId = gen_server:send_request(State#state.world, Request),
    Timeout=case Kind of action->5000; _->10000 end,
    Timer = erlang:send_after(Timeout, self(), {action_deadline, RequestId}),
    State#state{pending = {RequestId, Timer, Kind},pending_started=erlang:monotonic_time(microsecond),
        pending_command=element(1,Command),
        pending_metric=case Command of {probe,_}->world_probe_request;_->action_request end}.

movement_diagnostic(State)->
    Age=case State#state.pending of none->0;_->(erlang:monotonic_time(microsecond)-State#state.pending_started) div 1000 end,
    case State#state.handoff=/=none orelse Age>=1000 of
        false->none;
        true->#{session=>true,player=>State#state.username,
            owner=>iolist_to_binary(io_lib:format("~p",[State#state.world])),
            handoff=>case State#state.handoff of {_,Phase}->Phase;_->none end,
            pending=>case State#state.pending of {_,_,Kind}->Kind;_->none end,
            pending_command=>case State#state.pending of none->none;_->State#state.pending_command end,
            pending_age_ms=>Age,queued_commands=>State#state.command_count,
            sequence=>State#state.sequence,handoff_acked=>State#state.handoff_acked,
            latest_sequence=>case State#state.latest_motion of {Seq,_,_,_,_,_}->Seq;_->none end}
    end.

handle_response(_Message, #state{pending = none} = State) -> loop(State);
handle_response(Message, #state{pending = {RequestId, Timer, Kind}} = State) ->
    case gen_server:check_response(Message, RequestId) of
        no_reply -> loop(State);
        {reply, Reply} ->
            case Kind of action->yonder_metrics:observe(State#state.pending_metric,erlang:monotonic_time(microsecond)-State#state.pending_started);_->ok end,
            erlang:cancel_timer(Timer, [{async, false}, {info, false}]),
            case complete_request(Kind, Reply, State#state{pending = none}) of
                {ok, Next} -> next_action(Next);
                {stop, Next} ->
                    (Next#state.transport):close(Next#state.socket), maybe_leave(Next)
            end;
        {error, _} ->
            (State#state.transport):close(State#state.socket), maybe_leave(State)
    end.

next_action(#state{handoff={Ticket,waiting},pending=none}=State)->
    State#state.world!{handoff_ready,State#state.player_id,self(),Ticket},
    loop(State#state{handoff={Ticket,ready}});
next_action(#state{handoff=H}=State) when H=/=none->loop(State);
next_action(State) ->
    case queue:out(State#state.commands) of
        {empty, _} -> loop(State);
        {{value, {Command, Cost}}, Rest} ->
            loop(start_action(Command, State#state{commands = Rest,
                command_count = State#state.command_count - 1,
                command_bytes = State#state.command_bytes - Cost}))
    end.

complete_request(Kind,{error,<<"Login busy; please rejoin">>},State) when Kind=:=join; Kind=:=handoff ->
    yonder_metrics:add(router_admission_retries),erlang:send_after(100,self(),{retry_join_request,Kind}),{ok,State};
complete_request(handoff,{ok,Id,Player0,_Snap,deferred,_Climate,[],_Z,Motion},State)->
    %% The speed override belongs to this session, not its durable character.
    %% Publish the source speed before resuming prediction in the new region.
    Player=Player0#{debug_speed=>element(6,State#state.handoff_stream)},
    Owner=maps:get(simulation_owner,Player),demonitor(State#state.world_ref,[flush]),
    Ref=monitor(process,Owner),
    send(State,{command_revision,maps:get(entity_revision,Player)}),
    send(State,{inventory,Player}),send(State,{skills,Player}),send(State,yonder_locomotion:message(Player)),
    send(State,{action_queue,0,yonder_mind:capacity(Player)}),
    send(State,{player_condition,Player}),send(State,yonder_world:combat_message(Player)),send(State,yonder_equipment:message(Player)),send(State,{burden,yonder_strength:refresh(Player)}),
    gen_server:cast(Owner,{resume_handoff,Id,self(),State#state.handoff_acked,State#state.latest_motion,State#state.handoff_stream}),
    {ok,State#state{world=Owner,world_ref=Ref,motion=Motion,handoff=none,latest_motion=none,handoff_acked=none,handoff_stream=none}};
complete_request(handoff,Reply,State)->
    yonder_metrics:add(handoff_join_failures),
    logger:warning("handoff join failed: ~p",[Reply]),{stop,State};
complete_request(action, Reply, State) -> reply_action(Reply, State);
complete_request(join, {error, Reason}, State) ->
    send(State, {login_fail, Reason}), {stop, State};
complete_request(join, {ok, Id, Player, Snap, deferred, Climate, [], Z, Motion}, State) ->
    Owner=maps:get(simulation_owner,Player),
    demonitor(State#state.world_ref,[flush]),OwnerRef=monitor(process,Owner),
    send(State, {login_ok, Id, maps:get(x, Player), maps:get(y, Player), Z, maps:get(yaw, Player)}),
    send(State, {zone_snapshot, Snap}),
    send(State, Climate),
    send(State, {inventory, Player}),
    lists:foreach(fun(M)->send(State,M) end,maps:get(welcome,Player,[])),
    send(State, {skills, Player}),send(State,yonder_locomotion:message(Player)),
    send(State, {action_queue,0,yonder_mind:capacity(Player)}),
    {World,Generation}=maps:get(command_scope,Player),
    send(State,{command_scope,World,Generation}),
    send(State, {command_revision,maps:get(entity_revision,Player)}),
    send(State, {player_condition, Player}),
    case maps:get(awaiting_respawn,Player,false) of true->send(State,yonder_death_reason:message(Player));false->ok end,
    send(State,yonder_world:combat_message(Player)),send(State,yonder_equipment:message(Player)),send(State,{burden,yonder_strength:refresh(Player)}),
    gen_server:cast(Owner,{stream_ready,Id,self()}),
    yonder_outbox:ready(State#state.outbox),
    {ok, State#state{authed = true, player_id = Id, motion = Motion,world=Owner,world_ref=OwnerRef}}.

reply_action({ok, Msgs}, State) ->
    lists:foreach(fun(M) -> send(State, M) end, Msgs),
    {ok, State};
reply_action({error, Reason}, State) ->
    send(State, {error, Reason}),
    {ok, State}.

send(State, Msg) -> send_binary(State, yonder_proto:encode(Msg)).

send_binary(#state{socket = Socket, transport = Transport}=State, Bin) ->
    Bytes=iolist_size(Bin),
    %% Only this session writes its socket. Bytes accepted since the last
    %% driver sample are an upper bound on pending output. Avoid a synchronous
    %% port-control round trip per tiny acknowledgement while preserving the
    %% existing pre-send 256 KiB check (and the same bounded send timeout).
    Upper=case get(socket_pending_upper) of undefined->0;N->N end,
    Pending=case Upper>262144 of
        false->Upper;
        true->await_socket_capacity(fun()->Transport:getstat(Socket,[send_pend]) end,
            erlang:monotonic_time(millisecond)+1000)
    end,
    put(socket_pending_upper,Pending+Bytes),
    case Transport:send(Socket, Bin) of
        ok -> yonder_metrics:add(replication_bytes, Bytes);
        {error, closed} ->
            %% A peer FIN can race a queued outbox flush. Apply the same logout
            %% path as tcp_closed instead of reporting a server send failure.
            yonder_metrics:add(socket_peer_closed),maybe_leave(State),exit(normal);
        {error, Reason} ->
            yonder_metrics:add(socket_send_disconnects),
            exit({socket_send, Reason})
    end.

%% A terrain burst may briefly exceed the high watermark on a healthy WAN.
%% Stop adding bytes while it drains, using the same bounded stall allowance
%% as send_timeout. The producer outbox retains its independent byte limit.
await_socket_capacity(Sample,Deadline)->
    case Sample() of
        {ok,[{send_pend,N}]} when N=<262144->N;
        {ok,[{send_pend,_}]}->
            Remaining=Deadline-erlang:monotonic_time(millisecond),
            case Remaining>0 of
                true->receive after min(10,Remaining)->await_socket_capacity(Sample,Deadline) end;
                false->yonder_metrics:add(slow_consumer_disconnects),exit(socket_backlog_limit)
            end;
        {error,closed}->exit(normal);
        {error,Reason}->exit({socket_stat,Reason})
    end.

maybe_leave(#state{player_id = Id, world = World}) when is_integer(Id), is_pid(World) ->
    gen_server:cast(World, {leave, Id}), ok;
maybe_leave(_) -> ok.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").

temporary_socket_backlog_test()->
    Samples=atomics:new(1,[]),
    Sample=fun()->
        N=case atomics:add_get(Samples,1,1) of 1->617000;2->390476;_->120000 end,
        {ok,[{send_pend,N}]}
    end,
    ?assertEqual(120000,await_socket_capacity(Sample,erlang:monotonic_time(millisecond)+1000)),
    ?assertEqual(3,atomics:get(Samples,1)).

stalled_socket_backlog_test()->
    Start=erlang:monotonic_time(millisecond),
    ?assertExit(socket_backlog_limit,await_socket_capacity(
        fun()->{ok,[{send_pend,617000}]} end,Start+30)),
    ?assert(erlang:monotonic_time(millisecond)-Start>=30).

closed_socket_backlog_test()->
    ?assertExit(normal,await_socket_capacity(fun()->{error,closed} end,
        erlang:monotonic_time(millisecond)+1000)).
-endif.
