-module(yonder_world).
-behaviour(gen_server).

-export([start_link/0]).
-export([
    join/2,
    leave/1,
    move/4,
    forage/1,
    chat/2,
    craft_wall/1,
    drop_selected/1,
    place_wall/2,
    dig/1,
    select_item/2,
    context_query/3,
    context_act/3,
    is_enclosed/2,
    give/4,
    hurt/3,
    hurt/4,
    set_condition/3,
    kill/1,
    set_hour/1,
    set_date/3,
    set_moon/1,
    set_weather/1,
    set_weather/2,
    put_weather/3,
    put_weather/4
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(MOVE_SPEED, 1.0).
-define(PLACE_RANGE, 2.0).
-define(KNAP_DAMAGE, 10).
-define(DIG_WEAR, 1).
-define(CHOP_WEAR, 1).

-record(state, {
    width,
    height,
    spawn_x,
    spawn_y,
    corners,
    walls,
    items,
    trees = #{},
    forage_until = #{},
    players = #{},
    names = #{},
    sessions = #{},
    aoi,
    walls_by_chunk = #{},
    items_by_chunk = #{},
    trees_by_chunk = #{},
    tree_at = #{},
    tree_occupancy = [],
    climate,
    buried = #{},
    motion,
    motion_tick_us,
    container_viewers = #{},
    chunk_viewers = #{},
    forage_expiry,
    terrain_cache,
    dirty_poses = #{},
    far_poses = #{},
    pose_far = false,
    pose_work = [],
    streams,
    stream_running = false,
    checkpoints = none
}).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

join(SessionPid, Username) ->
    gen_server:call(?MODULE, {join, SessionPid, Username}).

leave(PlayerId) ->
    gen_server:cast(?MODULE, {leave, PlayerId}).

move(PlayerId, Yaw, Fwd, Strafe) ->
    gen_server:cast(?MODULE, {move, PlayerId, Yaw, Fwd, Strafe}).

forage(PlayerId) ->
    gen_server:call(?MODULE, {forage, PlayerId}).

chat(PlayerId, Text) ->
    gen_server:call(?MODULE, {chat, PlayerId, Text}).

craft_wall(PlayerId) ->
    gen_server:call(?MODULE, {craft, PlayerId}).

drop_selected(PlayerId) ->
    gen_server:call(?MODULE, {drop, PlayerId}).

place_wall(PlayerId, Edge) ->
    gen_server:call(?MODULE, {place, PlayerId, Edge}).

dig(PlayerId) ->
    gen_server:call(?MODULE, {dig, PlayerId}).

select_item(PlayerId, Slot) ->
    gen_server:call(?MODULE, {select, PlayerId, Slot}).

context_query(PlayerId, Token, WireTarget) ->
    gen_server:call(?MODULE, {context_query, PlayerId, Token, WireTarget}).

context_act(PlayerId, Act, WireTarget) ->
    gen_server:call(?MODULE, {context_act, PlayerId, Act, WireTarget}).

is_enclosed(Tx, Ty) ->
    gen_server:call(?MODULE, {enclosed, Tx, Ty}).

%% Shell/debug: add an item to a player. Pushes inventory if they are online.
give(Username, Type, Quality, Weight) ->
    gen_server:call(?MODULE, {give, Username, Type, Quality, Weight}).

hurt(Username, Part, Amount) ->
    gen_server:call(?MODULE, {hurt, Username, Part, Amount, undefined}).

hurt(Username, Part, Type, Amount) ->
    gen_server:call(?MODULE, {hurt, Username, Part, Amount, Type}).

set_condition(Username, Key, Value) ->
    gen_server:call(?MODULE, {set_condition, Username, Key, Value}).

kill(Username) ->
    gen_server:call(?MODULE, {kill, Username}).

%% Shell/debug: 0 = midnight, 12 = noon. Broadcasts climate immediately.
%% Keeps the calendar day (moon phase) unchanged.
set_hour(Hour) ->
    gen_server:call(?MODULE, {set_hour, Hour}).

%% Shell/debug: year >= 1, month 1–8, day 1–24. Keeps time of day.
set_date(Year, Month, Day) ->
    gen_server:call(?MODULE, {set_date, Year, Month, Day}).

%% Shell/debug: new | full | first_quarter | last_quarter | 0.0–1.0.
set_moon(Spec) ->
    gen_server:call(?MODULE, {set_moon, Spec}).

%% Shell/debug: clear | rain | fog | wind | natural. Map-wide. Broadcasts immediately.
set_weather(Kind) ->
    set_weather(Kind, 180).

set_weather(Kind, Intensity) ->
    gen_server:call(?MODULE, {set_weather, Kind, Intensity}).

%% Shell/debug: stationary front on that player (or their saved position).
put_weather(Username, Kind, Radius) ->
    put_weather(Username, Kind, Radius, 180).

put_weather(Username, Kind, Radius, Intensity) ->
    gen_server:call(?MODULE, {put_weather, Username, Kind, Radius, Intensity}).

init([]) ->
    Name = application:get_env(yonder,world_name,<<"development">>),
    case yonder_store:load_map() of
        {ok, #{width := W, height := H, spawn := {Sx, Sy, _Yaw}, corners := Base} = Loaded} ->
            {Walls, Items} = yonder_store:load_world(),
            Corners = Base,
            Trees = maps:get(trees, Loaded, #{}),
            Digest = maps:get(checksum, Loaded, <<>>),
            Hex = checksum_hex(Digest),
            logger:info("loaded PostgreSQL world ~s ~Bx~B spawn=(~.2f,~.2f) trees=~B sha256=~s",
                        [Name, W, H, Sx, Sy, maps:size(Trees), Hex]),
            Forage = yonder_store:load_forage_until(),
            erlang:send_after(1000, self(), expire_forage),
            erlang:send_after(50,self(),checkpoint_tick),
            Checkpoints = yonder_live_checkpoints:new(),
            erlang:send_after(50, self(), motion_tick),
            erlang:send_after(100, self(), pose_tick),
            erlang:send_after(yonder_climate:tick_ms(), self(), climate_tick),
            {ok, #state{
                checkpoints = Checkpoints,
                streams = yonder_streams:new(),
                terrain_cache = yonder_cache:new(16777216),
                motion = yonder_motion:new(), motion_tick_us = erlang:monotonic_time(microsecond),
                width = W, height = H, spawn_x = Sx, spawn_y = Sy,
                corners = Corners, walls = Walls, items = Items, trees = Trees,
                forage_until = Forage, forage_expiry = yonder_expiry:new(Forage),
                aoi = yonder_aoi:new(),
                walls_by_chunk = index_walls(Walls, W, H),
                items_by_chunk = index_items(Items),
                trees_by_chunk = index_trees(Trees),
                tree_at = yonder_map:index_trees_by_tile(Trees),
                tree_occupancy = yonder_map:tree_occupancy(Trees, W, H),
                climate = yonder_climate:new(W, H),
                buried = yonder_store:load_buried()
            }};
        {error, Reason} ->
            {stop, {world_load_failed, Name, Reason}}
    end.

handle_call(Request,From,State) ->
    case world_call(Request,From,State) of
        {await_transfer,Plan,Extra,Next} ->
            Context = #{from=>From,extra=>Extra,player=>maps:get(id,maps:get(before,Plan))},
            case yonder_store_pg:submit_transfer(Plan,Context) of
                {ok,_} -> {noreply,Next};
                {error,Reason} ->
                    logger:warning("transfer admission failed: ~p",[Reason]),
                    {reply,{error,<<"Transfer could not be saved; please try again">>},Next}
            end;
        Other -> Other
    end.

world_call(commit_status,_From,State) ->
    {reply,yonder_store_pg:commit_status(),State};
world_call(checkpoint_status, _From, #state{checkpoints=none}=State) ->
    {reply,disabled,State};
world_call(checkpoint_status, _From, State) ->
    {reply,yonder_live_checkpoints:status(State#state.checkpoints,erlang:monotonic_time(millisecond)),State};
world_call(stream_status, _From, State) ->
    {reply,#{jobs=>yonder_streams:size(State#state.streams),scheduled=>State#state.stream_running},State};
world_call(terrain_cache_status, _From, State) ->
    {reply,yonder_cache:status(State#state.terrain_cache),State};
world_call(motion_handle, _From, State) ->
    {reply, State#state.motion, State};
world_call({probe, Nonce}, _From, State) ->
    {reply, {ok, [{probe_reply, Nonce}]}, State};
world_call({session_join, SessionPid, Username}, From, State) ->
    case world_call({join, SessionPid, Username, staged}, From, State) of
        {reply, {ok, Id, Player, Snap, Distant, Climate, Chunks, Z}, Next} ->
            {reply, {ok, Id, Player, Snap, Distant, Climate, Chunks, Z, Next#state.motion}, Next};
        Other -> Other
    end;
world_call({join, SessionPid, Username}, From, State) ->
    world_call({join,SessionPid,Username,immediate},From,State);
world_call({join, SessionPid, Username, Mode}, _From, State) ->
    case maps:is_key(Username, State#state.names) of
        true ->
            {reply, {error, <<"Already online">>}, State};
        false ->
            Spawn = {State#state.spawn_x, State#state.spawn_y},
            Base0 = yonder_player:load_or_new(Username, Spawn),
            Id = maps:get(entity_id,Base0),
            {Bx, By} = yonder_map:clamp_pos(
                maps:get(x, Base0), maps:get(y, Base0),
                State#state.width, State#state.height
            ),
            Base = Base0#{x := Bx, y := By},
            Pos = {maps:get(x, Base), maps:get(y, Base)},
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Base), maps:get(y, Base),
                State#state.width, State#state.height
            )),
            NearbyIds = nearby_player_ids(State, Pos, undefined),
            StateSettled = case Mode of
                staged -> State;
                immediate -> lists:foldl(fun(C,St)->settle_chunk_items(St,C) end,
                    State,sets:to_list(Wanted))
            end,
            {Base1, _} = settle_player_items(Base),
            %% Recovery decay must commit before the resulting inventory is
            %% published as the joining player's authoritative state.
            case yonder_player:save(Base1) of
                {error,_} -> {reply,{error,<<"Recovery storage unavailable; please rejoin">>},StateSettled};
                ok ->
            Player0 = Base1#{
                id => Id,
                session => SessionPid,
                username => Username,
                chunks => Wanted,
                streaming => Mode =:= staged,
                stream_ready => false,
                seen => sets:from_list(NearbyIds),
                open_container => none
            },
            erlang:monitor(process, SessionPid),
            NearbyPubs = [public_with_z(StateSettled, Oid) || Oid <- NearbyIds],
            Snap = snapshot(StateSettled, NearbyPubs),
            {Distant1,Chunks,StateChunks} = case Mode of
                staged -> {deferred,[],StateSettled};
                immediate ->
                    {InitialChunks,St} = lists:mapfoldl(fun(C,A)->chunk_msg(A,C) end,
                        StateSettled,prioritise_chunks(sets:to_list(Wanted),Pos)),
                    {distant_msg(StateSettled),InitialChunks,St}
            end,
            Z = yonder_player:z(
                Player0, StateSettled#state.corners, StateSettled#state.width,
                StateSettled#state.height
            ),
            Climate = yonder_climate:msg(StateSettled#state.climate),
            {PJoin, _} = touch_condition(StateSettled, Player0, fun(C) -> C end),
            State1 = StateChunks#state{
                players = (StateSettled#state.players)#{Id => PJoin},
                chunk_viewers = yonder_viewers:update_set(StateSettled#state.chunk_viewers,
                    Id,sets:new(),Wanted),
                names = (StateSettled#state.names)#{Username => Id},
                sessions = (StateSettled#state.sessions)#{SessionPid => Id},
                aoi = yonder_aoi:insert(
                    StateSettled#state.aoi, Id, maps:get(x, PJoin), maps:get(y, PJoin)
                )
            },
            {State1b, PJoin1} = schedule_followup(State1, PJoin),
            JoinMsg = {player_joined, Id, maps:get(x, PJoin1), maps:get(y, PJoin1),
                       Z, maps:get(yaw, PJoin1), Username},
            State2 = lists:foldl(
                fun(Oid, Acc) ->
                    Other = maps:get(Oid, Acc#state.players),
                    yonder_session:push(maps:get(session, Other), JoinMsg),
                    Seen1 = sets:add_element(Id, maps:get(seen, Other, sets:new())),
                    put_player(Acc, Other#{seen := Seen1})
                end,
                State1b,
                NearbyIds
            ),
            {reply, {ok, Id, PJoin1, Snap, Distant1, Climate, Chunks, Z}, State2}
            end
    end;
world_call({forage, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_forage(State, Player) end);
world_call({chat, PlayerId, Text}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_chat(State, Player, Text) end);
world_call({craft, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_craft(State, Player) end)
    end);
world_call({drop, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_drop(State, Player) end)
    end);
world_call({place, PlayerId, Edge}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_place(State, Player, Edge) end)
    end);
world_call({dig, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_dig(State, Player) end)
    end);
world_call({select, PlayerId, Slot}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        P1 = yonder_player:select(Player, Slot),
        case commit_economy(State,yonder_economy:plan(Player,P1,[{inventory,P1}])) of
            {ok,Msgs,State1} -> {reply,{ok,Msgs},State1};
            {error,Reason,State1} -> {reply,{error,Reason},State1}
        end
    end);
world_call({context_query, PlayerId, Token, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        Acts = yonder_context:actions(world_view(State), Player, Target),
        {reply, {ok, [{context_menu, Token, Acts}]}, State}
    end);
world_call({context_act, PlayerId, Act, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        do_context_act(State, Player, Act, Target)
    end);
world_call({enclosed, Tx, Ty}, _From, State) ->
    {reply, yonder_map:is_enclosed(
        State#state.walls, Tx, Ty, State#state.width, State#state.height
    ), State};
world_call({give, Username, Type, Quality, Weight}, _From, State) ->
    Item = yonder_item:new(yonder_store:next_item_id(), Type, Quality, Weight),
    case lookup_named(State,Username) of
        {error,Reason} -> {reply,{error,Reason},State};
        {offline,P0} ->
            P1 = yonder_player:add_item(P0, Item),
            case yonder_player:save(P1) of
                ok -> {reply,{ok,offline,Item},State};
                {error,Reason} -> {reply,{error,Reason},State}
            end;
        {online,Player} ->
            P1 = yonder_player:add_item(Player, Item),
            Text = iolist_to_binary(
                io_lib:format(
                    "You are given a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Item), maps:get(quality, Item),
                     yonder_item:weight(Item)]
                )
            ),
            case commit_economy(State,yonder_economy:plan(Player,P1,[{inventory,P1},{log,Text}])) of
                {ok,Msgs,State1} -> notify_owner(P1,Msgs),{reply,{ok,Item},State1};
                {error,Reason,State1} -> {reply,{error,Reason},State1}
            end
    end;
world_call({hurt, Username, Part, Amount, Type}, _From, State) ->
    debug_hurt(State, Username, Part, Amount, Type);
world_call({set_condition, Username, Key, Value}, _From, State) ->
    debug_set_condition(State, Username, Key, Value);
world_call({kill, Username}, _From, State) ->
    debug_kill(State, Username);
world_call({set_hour, Hour}, _From, State) ->
    Clim = yonder_climate:set_hour(State#state.climate, Hour),
    {reply, ok, apply_climate(State, Clim)};
world_call({set_date, Year, Month, Day}, _From, State) ->
    Clim = yonder_climate:set_date(State#state.climate, Year, Month, Day),
    {reply, yonder_climate:calendar(Clim), apply_climate(State, Clim)};
world_call({set_moon, Spec}, _From, State) ->
    Clim = yonder_climate:set_moon(State#state.climate, Spec),
    {reply, yonder_climate:calendar(Clim), apply_climate(State, Clim)};
world_call({set_weather, Kind, Intensity}, _From, State) ->
    Clim = yonder_climate:set_weather(State#state.climate, Kind, Intensity),
    {reply, ok, apply_climate(State, Clim)};
world_call({put_weather, Username, Kind, Radius, Intensity}, _From, State) ->
    {X, Y} = debug_player_xy(State, Username),
    Clim = yonder_climate:put_front(State#state.climate, Kind, X, Y, Radius, Intensity),
    {reply, {ok, X, Y, Radius, Intensity}, apply_climate(State, Clim)};
world_call(_Req, _From, State) ->
    {reply, {error, unknown}, State}.

handle_cast({stream_ready,Id,Sid}, State) ->
    case maps:get(Id,State#state.players,undefined) of
        #{session:=Sid,streaming:=true,stream_ready:=false}=Player ->
            Chunks = prioritise_chunks(sets:to_list(maps:get(chunks,Player)),
                {maps:get(x,Player),maps:get(y,Player)}),
            Next = put_player(State,Player#{stream_ready:=true}),
            {noreply,kick_stream(Next#state{
                streams=yonder_streams:start(Next#state.streams,Id,Chunks)})};
        _ -> {noreply,State}
    end;
handle_cast({leave, PlayerId}, State) ->
    {noreply, do_leave(State, PlayerId)};
%% Debug/probe API; TCP sessions replace ETS slots directly and never cast per packet.
handle_cast({move, Id, Yaw, Fwd, Strafe}, State) ->
    case maps:get(Id, State#state.players, undefined) of
        #{session := Session} ->
            Seq = erlang:unique_integer([positive]) band 16#ffffffff,
            yonder_motion:submit(State#state.motion, Id, Session, Seq, Yaw, Fwd, Strafe,
                                 erlang:monotonic_time(microsecond));
        _ -> ok
    end,
    {noreply, State};
handle_cast({metrics_probe, Pid, Ref, Sent}, State) ->
    Pid ! {metrics_probe, Ref, Sent},
    {noreply, State};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(checkpoint_tick, #state{checkpoints=none}=State) -> {noreply,State};
handle_info(checkpoint_tick, State) ->
    CP = yonder_live_checkpoints:tick(State#state.checkpoints,State#state.players,
        erlang:monotonic_time(millisecond)),
    erlang:send_after(50,self(),checkpoint_tick),
    {noreply,State#state{checkpoints=CP}};
handle_info({yonder_db,_,_}=Reply,State) ->
    {noreply,commit_message(Reply,checkpoint_message(Reply,State))};
handle_info(stream_chunk, State) ->
    {noreply,stream_one(State#state{stream_running=false})};
handle_info(expire_forage, State) ->
    Now = erlang:system_time(millisecond),
    Expired = yonder_expiry:due(State#state.forage_expiry, Now, 128),
    Forage = case yonder_store:expire_forage(Expired,Now) of
        ok -> maps:without(Expired,State#state.forage_until);
        {error,_} ->
            lists:foreach(fun(XY) ->
                Until=maps:get(XY,State#state.forage_until),
                yonder_expiry:replace(State#state.forage_expiry,XY,Until,Until)
            end,Expired),
            State#state.forage_until
    end,
    erlang:send_after(1000, self(), expire_forage),
    {noreply, State#state{forage_until = Forage}};
handle_info(pose_tick, State) ->
    %% Start one bounded publication pass. Continuations yield back to the
    %% mailbox between slices so movement/commands are not behind a crowd fold.
    Next = case State#state.pose_work of
        [] ->
            Far = not State#state.pose_far,
            Pending = case Far of
                true -> maps:merge(State#state.far_poses,State#state.dirty_poses);
                false -> State#state.dirty_poses
            end,
            publish_slice(State#state{pose_work=maps:keys(Pending),pose_far=Far});
        _ -> State
    end,
    erlang:send_after(100,self(),pose_tick),
    {noreply,Next};
handle_info(continue_poses, State) ->
    {noreply,publish_slice(State)};
handle_info(motion_tick, State) ->
    Now = erlang:monotonic_time(microsecond),
    Start = max(State#state.motion_tick_us, Now-100000),
    State1 = lists:foldl(fun(Entry, Acc) -> motion_step(Entry, Start, Now, Acc) end,
                        State, ets:tab2list(State#state.motion)),
    yonder_metrics:observe(motion_tick, erlang:monotonic_time(microsecond)-Now),
    erlang:send_after(max(1, 50-(erlang:monotonic_time(microsecond)-Now) div 1000),
                      self(), motion_tick),
    {noreply, State1#state{motion_tick_us = Now}};
handle_info({retry_commit,Token},State) ->
    case yonder_store_pg:retry_commit(Token) of
        ok -> ok;
        {error,not_retryable} -> ok;
        {error,_} -> erlang:send_after(1000,self(),{retry_commit,Token})
    end,
    {noreply,State};
handle_info({'DOWN', _Ref, process, Pid, _Reason}=Message, State) ->
    Next=commit_message(Message,checkpoint_message(Message,State)),
    {noreply, do_leave(Next, maps:get(Pid, Next#state.sessions, undefined))};
handle_info({action_complete, PlayerId, Seq}, State) ->
    {noreply, complete_action(State, PlayerId, Seq)};
handle_info({condition_tick, PlayerId}, State) ->
    {noreply, do_condition_tick(State, PlayerId)};
handle_info(climate_tick, State) ->
    Clim = yonder_climate:tick(State#state.climate, yonder_climate:tick_ms()),
    broadcast_all(State, yonder_climate:msg(Clim)),
    erlang:send_after(yonder_climate:tick_ms(), self(), climate_tick),
    {noreply, State#state{climate = Clim}};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_Old, State, _Extra) ->
    {ok, State}.

checkpoint_message(_Message,#state{checkpoints=none}=State) -> State;
checkpoint_message(Message,State) ->
    State#state{checkpoints=yonder_live_checkpoints:handle(Message,State#state.checkpoints,
        erlang:monotonic_time(millisecond))}.

step_move(State, PlayerId, Yaw, Fwd, Strafe, Dt) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        #{leaving:=true} -> State;
        Player ->
            {PAdv, OldC} = touch_condition(State, Player, fun(C) -> C end),
            case maps:get(pending_death,PAdv,false) orelse yonder_condition:is_dead(maps:get(condition, PAdv, #{})) of
                true ->
                    death_state(do_respawn(State,PAdv));
                false ->
                    X0 = maps:get(x, PAdv),
                    Y0 = maps:get(y, PAdv),
                    P1 = apply_move(PAdv, Yaw, Fwd, Strafe, State, Dt),
                    X1 = maps:get(x, P1),
                    Y1 = maps:get(y, P1),
                    State1 = put_player(State, P1),
                    State2 = State1#state{
                        aoi = yonder_aoi:move(State1#state.aoi, PlayerId, X0, Y0, X1, Y1)
                    },
                    State3 = case yonder_map:chunk_of(X0, Y0) =:= yonder_map:chunk_of(X1, Y1) of
                        true -> State2;
                        false -> refresh_chunks(State2, PlayerId)
                    end,
                    State4 = State3#state{dirty_poses=(State3#state.dirty_poses)#{PlayerId=>true}},
                    P2 = maps:get(PlayerId, State4#state.players),
                    {State5, P3} = schedule_followup(State4, P2),
                    {State6, P4} = maybe_close_container(State5, P3),
                    maybe_push_condition(OldC, P4),
                    Moving = clamp_dir(Fwd) /= 0.0 orelse clamp_dir(Strafe) /= 0.0,
                    case {Moving, maps:get(busy, P4, none)} of
                        {true, #{consume := _}} ->
                            {Msgs, State7} = finish_consume(State6, P4, cancel),
                            notify_owner(P4, Msgs),
                            State7;
                        _ ->
                            State6
                    end
            end
    end.

publish_slice(State) ->
    Started = erlang:monotonic_time(microsecond),
    Batch = lists:sublist(State#state.pose_work,16),
    Rest = lists:nthtail(length(Batch),State#state.pose_work),
    {Next,Pending} = lists:foldl(fun(Id,{St,Acc}) ->
        Near = maps:is_key(Id,St#state.dirty_poses),
        Far = St#state.pose_far,
        FarPending = case Far of
            true -> maps:remove(Id,St#state.far_poses);
            false -> (St#state.far_poses)#{Id=>true}
        end,
        {New,Visible,Msg} = update_player_aoi(St#state{
            dirty_poses=maps:remove(Id,St#state.dirty_poses),far_poses=FarPending},Id),
        Sids = pose_recipients(New,Visible,Msg,Near,Far),
        case Msg of
            none -> {New#state{far_poses=maps:remove(Id,New#state.far_poses)},Acc};
            _ ->
                Prepared = {Msg,yonder_proto:encode(Msg)},
                {New,lists:foldl(fun(Sid,A) -> A#{Sid=>[Prepared|maps:get(Sid,A,[])]} end,Acc,Sids)}
        end
    end,{State#state{pose_work=Rest},#{}},Batch),
    maps:foreach(fun(Sid,Rows) ->
        Viewer = maps:get(maps:get(Sid,Next#state.sessions),Next#state.players),
        Seen = maps:get(seen,Viewer),
        %% A later visibility transition in this slice may have removed an
        %% earlier candidate. Never enqueue that pose after its reliable leave.
        Current = [Row || {{player_moved,Id,_,_,_,_},_}=Row <- Rows,sets:is_element(Id,Seen)],
        case Current of [] -> ok; _ -> yonder_session:push_poses(Sid,lists:reverse(Current)) end
    end,Pending),
    case Rest of [] -> ok; _ -> self() ! continue_poses end,
    yonder_metrics:observe(pose_tick,erlang:monotonic_time(microsecond)-Started),
    Next.

%% Tile coordinates are two metres per tile. Keep the outer tier pending
%% independently: clearing the near tier must not lose the final stopped pose.
pose_recipients(_State,[],_Msg,_Near,_Far) -> [];
pose_recipients(State,Sids,{player_moved,_,X,Y,_,_},Near,Far) ->
    [Sid || Sid <- Sids,
        Viewer <- [maps:get(maps:get(Sid,State#state.sessions),State#state.players)],
        case yonder_map:in_range({X,Y},{maps:get(x,Viewer),maps:get(y,Viewer)},12.5) of
            %% An observer may have crossed into the near tier since the
            %% last pass. The final outer-tier flush includes it as well.
            true -> Near orelse Far;
            false -> Far
        end].

motion_step({Id, Session, Seq, Yaw, Fwd, Strafe, Received} = Entry, Start, Now, State) ->
    case maps:get(Id, State#state.players, undefined) of
        #{session := Session} = Previous ->
            StepStart = erlang:monotonic_time(microsecond),
            Dt = yonder_motion:step_seconds(maps:get(moving, Previous, false), Start, Now, Received),
            State1 = step_move(State, Id, Yaw, Fwd, Strafe, Dt),
            P = maps:get(Id, State1#state.players),
            Z = yonder_player:z(P, State1#state.corners, State1#state.width, State1#state.height),
            yonder_session:push(Session,{player_moved,Id,maps:get(x,P),maps:get(y,P),Z,maps:get(yaw,P)}),
            case maps:get(acked_seq, P, none) =:= Seq of
                false ->
                    yonder_session:push(Session, {input_ack, Seq, maps:get(x,P), maps:get(y,P), Z, maps:get(yaw,P)}),
                    yonder_metrics:add(movement_acknowledged),
                    yonder_metrics:observe(input_to_simulation, erlang:monotonic_time(microsecond)-Received);
                true -> ok
            end,
            Inactive = Now-Received >= 250000 orelse (Fwd =:= 0 andalso Strafe =:= 0),
            case Inactive of
                true -> ets:delete_object(State#state.motion, Entry);
                false -> ok
            end,
            yonder_metrics:observe(movement_processing, erlang:monotonic_time(microsecond)-StepStart),
            put_player(State1, P#{acked_seq => Seq, moving => not Inactive});
        _ -> ets:delete_object(State#state.motion, Entry), State
    end.

with_player(State, PlayerId, Fun) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined -> {reply, {error, <<"Not in world">>}, State};
        #{pending_death:=true} -> {reply,{error,<<"Waiting for recovery storage">>},State};
        Player ->
            case yonder_store_pg:pending_player(PlayerId) of
                true -> {reply,{error,<<"Waiting for transfer storage">>},State};
                false -> Fun(Player)
            end
    end.

put_player(State, #{id := Id, username := Name} = Player) ->
    Old = maps:get(open_container, maps:get(Id,State#state.players,#{}), none),
    Viewers = yonder_viewers:update(State#state.container_viewers, Id, Old,
                                    maps:get(open_container,Player,none)),
    CP = case State#state.checkpoints of
        none -> none;
        Current -> yonder_live_checkpoints:register(Current,Player)
    end,
    State#state{
        checkpoints = CP,
        container_viewers = Viewers,
        chunk_viewers = yonder_viewers:update_set(State#state.chunk_viewers,Id,
            maps:get(chunks,maps:get(Id,State#state.players,#{}),sets:new()),
            maps:get(chunks,Player,sets:new())),
        players = (State#state.players)#{Id => Player},
        names = (State#state.names)#{Name => Id}
    }.

debug_player_xy(State, Username) ->
    case maps:get(Username, State#state.names, undefined) of
        undefined ->
            case yonder_store:load_player(Username) of
                none -> {State#state.spawn_x,State#state.spawn_y};
                {ok,P} -> {maps:get(x,P),maps:get(y,P)}
            end;
        Id ->
            P = maps:get(Id, State#state.players),
            {maps:get(x, P), maps:get(y, P)}
    end.

do_leave(State, undefined) ->
    State;
do_leave(State,PlayerId) ->
    case yonder_store_pg:pending_player(PlayerId) of
        true ->
            %% Keep identity and inventory fenced until the durable outcome is
            %% known. A replacement login cannot attach to this pending player.
            yonder_motion:remove(State#state.motion,PlayerId),
            Player=maps:get(PlayerId,State#state.players),
            put_player(State,Player#{leaving=>true});
        false -> leave_ready(State,PlayerId)
    end.
leave_ready(State, PlayerId) ->
    yonder_motion:remove(State#state.motion, PlayerId),
    case maps:take(PlayerId, State#state.players) of
        error ->
            State;
        {Player, Players} ->
            {PAdv, _} = touch_condition(State, Player, fun(C) ->
                yonder_condition:set_blocked(C, false)
            end),
            cancel_busy(PAdv),
            cancel_condition_timer(PAdv),
            PSave = PAdv#{busy => none, condition_timer => none},
            yonder_player:save(PSave),
            Names = maps:remove(maps:get(username, Player), State#state.names),
            Sessions = maps:remove(maps:get(session, Player), State#state.sessions),
            Aoi = yonder_aoi:delete(
                State#state.aoi, PlayerId, maps:get(x, Player), maps:get(y, Player)
            ),
            State1 = State#state{
                players = Players, names = Names, sessions = Sessions, aoi = Aoi,
                checkpoints = case State#state.checkpoints of none->none;
                    CP->yonder_live_checkpoints:remove(CP,PlayerId) end,
                dirty_poses = maps:remove(PlayerId,State#state.dirty_poses),
                far_poses = maps:remove(PlayerId,State#state.far_poses),
                streams = yonder_streams:remove(State#state.streams,PlayerId),
                chunk_viewers = yonder_viewers:update_set(State#state.chunk_viewers,PlayerId,
                    maps:get(chunks,Player,sets:new()),sets:new()),
                container_viewers = yonder_viewers:update(State#state.container_viewers, PlayerId,
                    maps:get(open_container,Player,none),none)
            },
            LeftMsg = {player_left, PlayerId},
            lists:foldl(
                fun(Oid, Acc) ->
                    case maps:get(Oid, Acc#state.players, undefined) of
                        undefined ->
                            Acc;
                        Other ->
                            yonder_session:push(maps:get(session, Other), LeftMsg),
                            Seen1 = sets:del_element(PlayerId, maps:get(seen, Other, sets:new())),
                            put_player(Acc, Other#{seen := Seen1})
                    end
                end,
                State1,
                sets:to_list(maps:get(seen, Player, sets:new()))
            )
    end.

%% Only the simulation scheduler supplies elapsed time; packet rate cannot add steps.
apply_move(Player, Yaw, Fwd, Strafe, State, Dt) ->
    Now = erlang:monotonic_time(microsecond),
    Fn = clamp_dir(Fwd),
    Sn = clamp_dir(Strafe),
    Speed = yonder_condition:move_speed(maps:get(condition, Player, yonder_condition:new())),
    Dx = (math:sin(Yaw) * Fn + math:cos(Yaw) * Sn) * Speed * Dt,
    Dy = (math:cos(Yaw) * Fn - math:sin(Yaw) * Sn) * Speed * Dt,
    {X1, Y1} = yonder_map:clamp_pos(
        maps:get(x, Player) + Dx, maps:get(y, Player) + Dy,
        State#state.width, State#state.height
    ),
    Player#{x := X1, y := Y1, yaw := Yaw, last_move_us := Now,
            moving => Fn /= 0.0 orelse Sn /= 0.0}.

clamp_dir(V) when V > 0 -> 1.0;
clamp_dir(V) when V < 0 -> -1.0;
clamp_dir(_) -> 0.0.

do_forage(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    start_forage(State, Player, Tx, Ty).

do_context_act(State, Player, 0, _Target) ->
    stop_action(State, Player);
do_context_act(State, Player, 1, Target) ->
    {State1, Player1, Extra} = settle_examine(State, Player, Target),
    case yonder_context:can_examine(world_view(State1), Player1, Target) of
        false ->
            {reply, {error, <<"Too far away">>}, State1};
        true ->
            Text = yonder_context:examine(world_view(State1), Player1, Target),
            {reply, {ok, [{log, Text} | Extra]}, State1}
    end;
do_context_act(State, Player, 2, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> drop_item_id(State, Player, Id) end);
do_context_act(State, Player, 3, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_combine(State, Player, Id) end);
do_context_act(State, Player, 4, Target) ->
    case yonder_context:forage_tile(world_view(State), Player, Target) of
        {ok, Tx, Ty} ->
            start_forage(State, Player, Tx, Ty);
        error ->
            case yonder_context:primary_tile(Target) of
                {ok, Tx, Ty} ->
                    start_forage(State, Player, Tx, Ty);
                error ->
                    {reply, {error, <<"Nothing to forage here">>}, State}
            end
    end;
do_context_act(State, Player, 5, {item, Id}) ->
    reject_if_busy(State, Player, fun() -> do_take_ground(State, Player, Id) end);
do_context_act(State, Player, 5, {contained, Id}) ->
    reject_if_busy(State, Player, fun() -> do_take_contained(State, Player, Id) end);
do_context_act(State, Player, 6, Target) ->
    reject_if_busy(State, Player, fun() -> do_open(State, Player, Target) end);
do_context_act(State, Player, 7, Target) ->
    reject_if_busy(State, Player, fun() ->
        case yonder_context:place_edge(world_view(State), Player, Target) of
            {ok, Edge} ->
                do_place(State, Player, Edge);
            none ->
                {reply, {error, <<"Cannot place there">>}, State}
        end
    end);
do_context_act(State, Player, 8, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_knap(State, Player, Id) end);
do_context_act(State, Player, 9, Target) ->
    case yonder_context:dig_tile(world_view(State), Player, Target) of
        {ok, Tx, Ty} ->
            start_dig(State, Player, Tx, Ty);
        error ->
            {reply, {error, dig_fail_reason(world_view(State), Player, Target)}, State}
    end;
do_context_act(State, Player, 10, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_eat(State, Player, Id) end);
do_context_act(State, Player, 11, Target) ->
    reject_if_busy(State, Player, fun() ->
        case yonder_context:drink_tile(world_view(State), Player, Target) of
            {ok, _Tx, _Ty} ->
                do_drink(State, Player);
            error ->
                {reply, {error, <<"Nothing to drink here">>}, State}
        end
    end);
do_context_act(State, Player, 12, {item, Id}) ->
    reject_if_busy(State, Player, fun() -> start_bury(State, Player, Id) end);
do_context_act(State, Player, 13, {tree, Id}) ->
    start_chop_tree(State, Player, Id);
do_context_act(State, Player, 13, {item, Id}) ->
    start_chop_felled(State, Player, Id);
do_context_act(State, Player, Act, {inv, Id}) ->
    case yonder_craft:recipe_by_action(Act) of
        none ->
            {reply, {error, <<"Unknown action">>}, State};
        _Recipe ->
            reject_if_busy(State, Player, fun() ->
                case yonder_craft:can_craft(Player, Act, Id) of
                    {error, Reason} ->
                        {reply, {error, Reason}, State};
                    ok ->
                        {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                        start_or_run(State, Player, Act, {craft, Act, Id, ToolId})
                end
            end)
    end;
do_context_act(State, _Player, _, _) ->
    {reply, {error, <<"Unknown action">>}, State}.

reject_if_busy(State, Player, Fun) ->
    case maps:get(busy, Player, none) of
        none -> Fun();
        _ -> {reply, {error, <<"You are busy">>}, State}
    end.

cancel_busy(#{busy := #{ref := Ref}}) ->
    erlang:cancel_timer(Ref),
    ok;
cancel_busy(_) ->
    ok.

cancel_condition_timer(#{condition_timer := Ref}) when Ref =/= none ->
    erlang:cancel_timer(Ref),
    ok;
cancel_condition_timer(_) ->
    ok.

start_or_run(State, Player, Act, Job) ->
    case {yonder_context:duration_ms(Act, Player), maps:get(busy, Player, none)} of
        {0, _} ->
            pack_job(run_job(State, Player, Job));
        {_, Busy} when Busy =/= none ->
            {reply, {error, <<"You are busy">>}, State};
        {Ms, _} ->
            start_timed(State, Player, Act, Job, Ms)
    end.

start_timed(State, Player, Act, Job, Ms) ->
    Rate = yonder_condition:stamina_drain_rate(Act),
    {PCost, _} = touch_condition(State, Player, fun(C) ->
        yonder_condition:set_blocked(C, true, Rate)
    end),
    Seq = maps:get(action_seq, PCost, 0) + 1,
    Id = maps:get(id, PCost),
    Ref = erlang:send_after(Ms, self(), {action_complete, Id, Seq}),
    PBusy = PCost#{
        busy => #{seq => Seq, action_id => Act, job => Job, ref => Ref},
        action_seq => Seq
    },
    {State1, P1} = schedule_followup(State, PBusy),
    Label = yonder_context:action_label(Act),
    {reply, {ok, [{action_started, Act, Ms, Label}, {player_condition, P1}]}, State1}.

complete_action(State, PlayerId, Seq) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        #{busy := #{seq := Seq, job := {consume, _}}} = Player ->
            {Msgs, State1} = finish_consume(State, Player, complete),
            notify_owner(Player, Msgs),
            State1;
        #{busy := #{seq := Seq, job := Job, action_id := Act}} = Player ->
            PClear = Player#{busy := none},
            {PUnblock, _} = touch_condition(State, PClear, fun(C) ->
                yonder_condition:set_blocked(C, false)
            end),
            State1 = put_player(State, PUnblock),
            {Status, Msgs, State2} = case run_job(State1, PUnblock, Job) of
                {ok, M, S} -> {0, M, S};
                {error, Reason, S} -> {1, [{error, Reason}], S}
            end,
            PAfter = maps:get(PlayerId, State2#state.players, PUnblock),
            {State3, P3} = schedule_followup(State2, PAfter),
            case P3 of
                #{session := Sid} ->
                    yonder_session:push(Sid, {action_done, Act, Status}),
                    lists:foreach(fun(M) -> yonder_session:push(Sid, M) end, Msgs),
                    yonder_session:push(Sid, {player_condition, P3});
                _ ->
                    ok
            end,
            State3;
        _ ->
            State
    end.

pack_job({ok, Msgs, State}) ->
    {reply, {ok, Msgs}, State};
pack_job({error, Reason, State}) ->
    {reply, {error, Reason}, State}.

run_job(State, Player, {forage_tile, Tx, Ty}) ->
    finish_forage_tile(State, Player, Tx, Ty);
run_job(State, Player, {craft, Act, TargetId, ToolId}) ->
    finish_craft(State, Player, Act, TargetId, ToolId);
run_job(State, Player, {dig_tile, Tx, Ty, ToolId}) ->
    finish_dig(State, Player, Tx, Ty, ToolId);
run_job(State, Player, {bury, Id, ToolId}) ->
    finish_bury(State, Player, Id, ToolId);
run_job(State, Player, {chop_tree, TreeId, ToolId}) ->
    finish_chop_tree(State, Player, TreeId, ToolId);
run_job(State, Player, {chop_felled, ItemId, ToolId}) ->
    finish_chop_felled(State, Player, ItemId, ToolId).

start_forage(State, Player, Tx, Ty) ->
    case maps:get(busy, Player, none) of
        none ->
            case yonder_map:tile_reach(
                maps:get(x, Player), maps:get(y, Player), Tx, Ty,
                State#state.width, State#state.height
            ) of
                false ->
                    {reply, {error, <<"Too far to forage">>}, State};
                true ->
                    Face = yonder_map:face_material(State#state.corners, Tx, Ty),
                    case yonder_map:forageable(Face) of
                        false ->
                            {reply, {error, <<"Nothing to forage here">>}, State};
                        true ->
                            case yonder_context:exhausted(world_view(State), Tx, Ty) of
                                true ->
                                    {reply, {error, <<"This area is exhausted">>}, State};
                                false ->
                                    case reserve_forage(State,Player,Tx,Ty) of
                                        {ok,_,Reserved} ->
                                            Current = maps:get(maps:get(id,Player),Reserved#state.players),
                                            start_or_run(Reserved,Current,4,{forage_tile,Tx,Ty});
                                        Error -> pack_job(Error)
                                    end
                            end
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

reserve_forage(State,Player,Tx,Ty) ->
    case yonder_context:exhaust_ms() of
        Ms when is_integer(Ms), Ms > 0 ->
            Until = erlang:system_time(millisecond)+Ms,
            Old = maps:get({Tx,Ty},State#state.forage_until,none),
            Plan = (yonder_economy:plan(Player,Player,[]))#{cooldowns=>[{{Tx,Ty},Old,Until}]},
            commit_economy(State,Plan);
        _ -> {ok,[],State}
    end.

finish_forage_tile(State, Player, Tx, Ty) ->
    Face = yonder_map:face_material(State#state.corners, Tx, Ty),
    InReach = yonder_map:tile_reach(
        maps:get(x, Player), maps:get(y, Player), Tx, Ty,
        State#state.width, State#state.height
    ),
    case yonder_map:forageable(Face) andalso InReach of
        false ->
            {error, <<"Nothing to forage here">>, State};
        true ->
            Skill = maps:get(foraging, maps:get(skills, Player)),
            Skill1 = yonder_craft:tick_skill(Skill),
            Skills0 = maps:get(skills, Player),
            P0 = Player#{skills := Skills0#{foraging := Skill1}},
            case yonder_craft:forage_find() of
                empty ->
                    commit_economy(State,yonder_economy:plan(Player,P0,
                        [{skills,P0},{log,<<"You find nothing.">>}]));
                Type ->
                    Ql = yonder_craft:roll_quality(Skill),
                    W = yonder_item:roll_weight(Type),
                    Item = yonder_item:new(yonder_store:next_item_id(), Type, Ql, W),
                    P1 = yonder_player:add_item(P0, Item),
                    Text = iolist_to_binary(
                        io_lib:format(
                            "You forage a ~s, QL ~.1f, ~.2f kg",
                            [yonder_item:display_name(Item), Ql, W]
                        )
                    ),
                    commit_economy(State,yonder_economy:plan(Player,P1,
                        [{inventory,P1},{skills,P1},{log,Text}]))
            end
    end.

world_view(State) ->
    #{
        corners => State#state.corners,
        walls => State#state.walls,
        items => State#state.items,
        trees => State#state.trees,
        tree_at => State#state.tree_at,
        players => State#state.players,
        width => State#state.width,
        height => State#state.height,
        forage_until => State#state.forage_until
    }.

do_chat(State, Player, Text) ->
    case sanitize_chat(Text) of
        error ->
            {reply, {ok, []}, State};
        {ok, Clean} ->
            Name = maps:get(username, Player),
            broadcast_local(State, {maps:get(x, Player), maps:get(y, Player)},
                            {chat, Name, Clean}),
            {reply, {ok, []}, State}
    end.

sanitize_chat(Bin) when is_binary(Bin) ->
    Ascii = << <<C>> || <<C>> <= Bin, C >= 32, C =< 126 >>,
    case byte_size(Ascii) of
        0 -> error;
        N when N > 180 -> {ok, binary:part(Ascii, 0, 180)};
        _ -> {ok, Ascii}
    end;
sanitize_chat(_) ->
    error.

do_craft(State, Player) ->
    case yonder_craft:craft_wall(Player) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, WallQl, Remaining, Carp1, WallW} ->
            Item = yonder_item:new(yonder_store:next_item_id(), wooden_wall, WallQl, WallW),
            Skills1 = maps:get(skills, Player),
            P0 = yonder_player:clamp_selected(Player#{
                inventory := Remaining ++ [Item],
                skills := Skills1#{carpentry := Carp1}
            }),
            {P1, _} = stamina_plan(State, P0, 5),
            Text = iolist_to_binary(
                io_lib:format("You craft a wooden wall, QL ~.1f", [WallQl])
            ),
            Plan = (yonder_economy:plan(Player,P1,
                [{inventory,P1},{skills,P1},{player_condition,P1},{log,Text}]))#{condition_changed=>true},
            pack_job(commit_economy(State,Plan))
    end.

do_drop(State, Player) ->
    case yonder_player:selected_item(Player) of
        none ->
            {reply, {error, <<"Nothing selected">>}, State};
        {ok, #{id := Id}} ->
            drop_item_id(State, Player, Id)
    end.

drop_item_id(State, Player, Id) ->
    case yonder_player:item_by_id(Player, Id) of
        none ->
            {reply, {error, <<"No such item">>}, State};
        {ok, Item} ->
            case yonder_map:fillable(maps:get(type, Item)) of
                true ->
                    do_fill_drop(State, Player, Item);
                false ->
                    spawn_ground_drop(State, Player, Item)
            end
    end.

spawn_ground_drop(State, Player, Item) ->
    commit_transfer(State, yonder_transfer:drop(Player, maps:get(id,Item), drop_pose(State,Player)), []).

%% Each 20 kg of dirt/peat/sand raises the nearest corner by one height step.
%% Leftover mass stays in inventory; piles under 20 kg drop as ground items.
do_fill_drop(State, Player, Item) ->
    Px = maps:get(x, Player),
    Py = maps:get(y, Player),
    {Cx, Cy} = yonder_map:nearest_corner(
        Px, Py, State#state.width, State#state.height
    ),
    H = yonder_map:corner_height(maps:get({Cx, Cy}, State#state.corners)),
    W = yonder_item:weight(Item),
    Units = yonder_map:fill_units(W, H),
    case Units of
        0 ->
            spawn_ground_drop(State, Player, Item);
        N ->
            UsedKg = N * yonder_map:dig_kg(),
            Left = W - UsedKg,
            Mat = maps:get(type, Item),
            Id = maps:get(id, Item),
            case consume_fill_mass(Player, Id, Item, Left) of
                {error, Reason} ->
                    {reply, {error, Reason}, State};
                {ok, P1} ->
                    {_NewH, _NewMat, Corners} =
                        yonder_map:apply_fill(State#state.corners, Cx, Cy, Mat, N),
                    Text = iolist_to_binary(
                        io_lib:format(
                            "You dump ~.2f kg of ~s, raising the ground.",
                            [UsedKg, yonder:item_name(Mat)]
                        )
                    ),
                    Plan = yonder_economy:terrain(
                        yonder_economy:plan(Player,P1,[{inventory,P1},{log,Text}]),
                        {Cx,Cy},maps:get({Cx,Cy},State#state.corners),maps:get({Cx,Cy},Corners)),
                    pack_job(commit_economy(State,Plan))
            end
    end.

consume_fill_mass(Player, Id, Item, Left) ->
    case Left + 1.0e-9 < yonder_item:min_weight() of
        true ->
            case yonder_player:take_id(Player, Id) of
                {error, Reason} -> {error, Reason};
                {ok, _, P1} -> {ok, P1}
            end;
        false ->
            yonder_player:replace_id(Player, Id, Item#{weight => Left})
    end.

do_combine(State, Player, TargetId) ->
    case yonder_player:selected_item(Player) of
        {ok, Keep} ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, Add} ->
                    case yonder_item:combine(Keep, Add) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        {ok, Merged} ->
                            {ok, _, P1} = yonder_player:take_id(Player, TargetId),
                            {ok, P2} = yonder_player:replace_id(P1, maps:get(id, Keep), Merged),
                            {ok, Item} = yonder_player:item_by_id(P2, maps:get(id, Keep)),
                            Text = iolist_to_binary(
                                io_lib:format(
                                    "You combine them into a ~s, QL ~.1f, ~.2f kg.",
                                    [yonder_item:display_name(Item), maps:get(quality, Item),
                                     yonder_item:weight(Item)]
                                )
                            ),
                            pack_job(commit_economy(State,yonder_economy:plan(
                                Player,P2,[{inventory,P2},{log,Text}])))
                    end;
                none ->
                    {reply, {error, <<"No such item">>}, State}
            end;
        _ ->
            {reply, {error, <<"Activate an item first">>}, State}
    end.

do_knap(State, Player, TargetId) ->
    case yonder_craft:knap_knife(Player, TargetId) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, KnifeQl, Forage1} ->
            {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
            case yonder_player:take_id(Player, TargetId) of
                {error, Reason} ->
                    {reply, {error, Reason}, State};
                {ok, _Target, P1} ->
                    Knife = yonder_item:new(
                        yonder_store:next_item_id(), crude_knife, KnifeQl
                    ),
                    P2 = yonder_player:add_item(P1, Knife),
                    {ok, WearText, P3} = yonder_player:apply_damage_id(P2, ToolId, ?KNAP_DAMAGE),
                    Skills1 = maps:get(skills, P3),
                    P4 = P3#{skills := Skills1#{foraging := Forage1}},
                    {P5, _} = stamina_plan(State, P4, 8),
                    Text0 = iolist_to_binary(
                        io_lib:format(
                            "You chip a ~s, QL ~.1f, ~.2f kg.",
                            [yonder_item:display_name(Knife), KnifeQl, yonder_item:weight(Knife)]
                        )
                    ),
                    Text = case WearText of
                        <<>> -> Text0;
                        _ -> <<Text0/binary, " ", WearText/binary>>
                    end,
                    Plan = (yonder_economy:plan(Player,P5,
                        [{inventory,P5},{skills,P5},{player_condition,P5},{log,Text}]))#{condition_changed=>true},
                    pack_job(commit_economy(State,Plan))
            end
    end.

finish_craft(State, Player, Act, TargetId, ToolId) ->
    case yonder_craft:try_craft(Player, Act, TargetId) of
        {error, Reason} ->
            {error, Reason, State};
        {ok, success, P1, Product, Meta} ->
            Type = maps:get(type, Product),
            Item = yonder_item:new(
                yonder_store:next_item_id(),
                Type,
                maps:get(quality, Product),
                maps:get(weight, Product),
                maps:get(material, Product, yonder_item:default_material(Type))
            ),
            P2 = yonder_player:add_item(P1, Item),
            {ok, WearText, P3} = wear_tool(P2, ToolId, Meta),
            Text0 = iolist_to_binary(
                io_lib:format(
                    "You create a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Item), maps:get(quality, Item),
                     yonder_item:weight(Item)]
                )
            ),
            commit_economy(State,yonder_economy:plan(Player,P3,
                [{inventory,P3},{skills,P3},{log,join_log(Text0,WearText)}]));
        {ok, fail, P1, Meta} ->
            {ok, WearText, P2} = wear_tool(P1, ToolId, Meta),
            Recipe = maps:get(recipe, Meta),
            MatName = yonder:item_name(maps:get(material, Recipe)),
            Text0 = case maps:get(ruined, Meta, false) of
                true ->
                    iolist_to_binary(
                        io_lib:format("You fail to create a ~s. The ~s is ruined.",
                                      [yonder:item_name(maps:get(product, Recipe)), MatName])
                    );
                false ->
                    iolist_to_binary(
                        io_lib:format("You fail to create a ~s. The ~s is damaged.",
                                      [yonder:item_name(maps:get(product, Recipe)), MatName])
                    )
            end,
            commit_economy(State,yonder_economy:plan(Player,P2,
                [{inventory,P2},{skills,P2},{log,join_log(Text0,WearText)}]))
    end.

wear_tool(Player, none, _) ->
    {ok, <<>>, Player};
wear_tool(Player, ToolId, #{recipe := Recipe}) ->
    yonder_player:apply_damage_id(Player, ToolId, maps:get(tool_wear, Recipe, 0));
wear_tool(Player, _, _) ->
    {ok, <<>>, Player}.

join_log(Text, <<>>) -> Text;
join_log(Text, Extra) -> <<Text/binary, " ", Extra/binary>>.

do_place(State, Player, Edge) ->
    case yonder_map:edge_valid(Edge, State#state.width, State#state.height) of
        false ->
            {reply, {error, <<"Invalid edge">>}, State};
        true ->
            do_place_valid(State, Player, Edge)
    end.

do_place_valid(State, Player, Edge) ->
    case maps:is_key(Edge, State#state.walls) of
        true ->
            {reply, {error, <<"A wall already occupies that edge">>}, State};
        false ->
            case yonder_player:selected_item(Player) of
                none ->
                    {reply, {error, <<"Nothing selected">>}, State};
                {ok, #{type := T}} when T =/= wooden_wall ->
                    {reply, {error, <<"Select a wooden wall to place">>}, State};
                {ok, _} ->
                    {Mx, My} = yonder_map:edge_midpoint(Edge),
                    case yonder_map:in_range({maps:get(x, Player), maps:get(y, Player)}, {Mx, My}, ?PLACE_RANGE) of
                        false ->
                            {reply, {error, <<"Too far from that edge">>}, State};
                        true ->
                            case yonder_player:take_selected(Player) of
                                {error, Reason} ->
                                    {reply, {error, Reason}, State};
                                {ok, Item, P1} ->
                                    Q = maps:get(quality, Item),
                                    Type = maps:get(type, Item),
                                    Plan = yonder_economy:place_wall(Player,P1,{Edge,Type,Q}),
                                    pack_job(commit_economy(State,Plan))
                            end
                    end
            end
    end.

do_dig(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    start_dig(State, Player, Tx, Ty).

start_dig(State, Player, Tx, Ty) ->
    case maps:get(busy, Player, none) of
        none ->
            case yonder_context:check_dig(world_view(State), Player, Tx, Ty) of
                {error, Reason} ->
                    {reply, {error, Reason}, State};
                ok ->
                    {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                    start_or_run(State, Player, 9, {dig_tile, Tx, Ty, ToolId})
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

dig_fail_reason(World, Player, {tile, Tx, Ty}) ->
    case yonder_context:check_dig(World, Player, Tx, Ty) of
        {error, Reason} -> Reason;
        ok -> <<"Cannot dig there">>
    end;
dig_fail_reason(_, _, _) ->
    <<"Cannot dig there">>.

finish_dig(State, Player, Tx, Ty, ToolId) ->
    case yonder_context:check_dig(world_view(State), Player, Tx, Ty) of
        {error, Reason} ->
            {error, Reason, State};
        ok ->
            case still_shovel(Player, ToolId) of
                false ->
                    {error, <<"Activate a shovel first">>, State};
                true ->
                    apply_finished_dig(State, Player, Tx, Ty, ToolId)
            end
    end.

still_shovel(Player, ToolId) ->
    case yonder_player:item_by_id(Player, ToolId) of
        {ok, #{type := shovel}} -> true;
        _ -> false
    end.

still_hatchet(Player, ToolId) ->
    case yonder_player:item_by_id(Player, ToolId) of
        {ok, #{type := hatchet}} -> true;
        _ -> false
    end.

start_chop_tree(State, Player, Id) ->
    case maps:get(busy, Player, none) of
        none ->
            case maps:get(Id, State#state.trees, undefined) of
                undefined ->
                    {reply, {error, <<"Nothing to chop">>}, State};
                Tree ->
                    case yonder_context:check_chop_tree(world_view(State), Player, Tree) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        ok ->
                            {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                            start_or_run(State, Player, 13, {chop_tree, Id, ToolId})
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

start_chop_felled(State, Player, Id) ->
    case maps:get(busy, Player, none) of
        none ->
            case maps:get(Id, State#state.items, undefined) of
                undefined ->
                    {reply, {error, <<"Nothing to chop">>}, State};
                Item ->
                    case yonder_context:check_chop_felled(world_view(State), Player, Item) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        ok ->
                            {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                            start_or_run(State, Player, 13, {chop_felled, Id, ToolId})
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

finish_chop_tree(State, Player, TreeId, ToolId) ->
    case maps:get(TreeId, State#state.trees, undefined) of
        undefined ->
            {error, <<"Nothing to chop">>, State};
        Tree0 ->
            Tree = yonder_wood:ensure_stats(Tree0),
            case yonder_context:check_chop_tree(world_view(State), Player, Tree) of
                {error, Reason} ->
                    {error, Reason, State};
                ok ->
                    case still_hatchet(Player, ToolId) of
                        false ->
                            {error, <<"Activate a hatchet first">>, State};
                        true ->
                            apply_chop_tree(State, Player, Tree, ToolId)
                    end
            end
    end.

finish_chop_felled(State, Player, ItemId, ToolId) ->
    case maps:get(ItemId, State#state.items, undefined) of
        #{type := felled_tree} = Item ->
            case yonder_context:check_chop_felled(world_view(State), Player, Item) of
                {error, Reason} ->
                    {error, Reason, State};
                ok ->
                    case still_hatchet(Player, ToolId) of
                        false ->
                            {error, <<"Activate a hatchet first">>, State};
                        true ->
                            apply_chop_felled(State, Player, Item, ToolId)
                    end
            end;
        _ ->
            {error, <<"Nothing to chop">>, State}
    end.

tick_woodcutting(Player, Skill1) ->
    Skills1 = maps:get(skills, Player),
    Player#{skills := Skills1#{woodcutting := Skill1}}.

apply_chop_tree(State, Player, Tree, ToolId) ->
    Skill = maps:get(woodcutting, maps:get(skills, Player, #{}), 1.0),
    ToolQl = case yonder_player:item_by_id(Player, ToolId) of
        {ok, Hatchet} -> yonder_craft:effective_ql(Hatchet);
        _ -> 1.0
    end,
    Kind = case yonder_wood:is_stump(Tree) of
        true -> stump;
        false -> tree
    end,
    Amount = yonder_wood:chop_damage(Skill, ToolQl, Kind),
    Tree1 = yonder_wood:apply_chop_damage(Tree, Amount),
    P1 = tick_woodcutting(Player, yonder_craft:tick_skill(Skill)),
    {ok, WearText, P2} = yonder_player:apply_damage_id(P1, ToolId, ?CHOP_WEAR),
    {NewTree,Ground,Events,Text} = case {Kind, maps:get(damage,Tree1) >= 100} of
        {stump,true} -> {gone,[],[],<<"You destroy the stump.">>};
        {tree,true} -> fell_outcome(Tree1,ToolQl,Skill);
        {stump,false} -> {Tree1,[],[],<<"You chop the stump.">>};
        {tree,false} -> {Tree1,[],[],<<"You chop the pine tree.">>}
    end,
    Plan = yonder_economy:plan(Player,P2,
        [{inventory,P2},{skills,P2},{log,join_log(Text,WearText)}]),
    commit_economy(State,Plan#{trees=>[{Tree,NewTree}],ground=>Ground,events=>Events,
        expected_ground=>[{maps:get(id,I),absent} || {put,I}<-Ground]}).

%% Materialize the new identity and quality once, before storage admission.
fell_outcome(Tree, ToolQl, Skill) ->
    Mass = yonder_wood:mass(Tree),
    Ql = yonder_wood:fell_quality(Skill,yonder_wood:quality(Tree),ToolQl),
    Stump = Tree#{stage:=yonder_wood:stump_stage(),damage:=0},
    Ox = max(0.05,min(0.95,maps:get(ox,Tree,0.5)+0.22)),
    Felled = (yonder_item:new(yonder_store:next_item_id(),felled_tree,Ql,Mass,
        yonder_wood:wood_material(Tree)))#{tile_x=>maps:get(tile_x,Tree),tile_y=>maps:get(tile_y,Tree),
            ox=>Ox,oy=>maps:get(oy,Tree,0.5)},
    Text = iolist_to_binary(io_lib:format(
        "The ~s tree falls. A stump remains. QL ~.1f, ~.2f kg.",
        [yonder_wood:species_name(Tree),Ql,Mass])),
    {Stump,[{put,Felled}],[{spawn,Felled}],Text}.

apply_chop_felled(State, Player, Item, ToolId) ->
    Skill = maps:get(woodcutting, maps:get(skills, Player, #{}), 1.0),
    ToolQl = case yonder_player:item_by_id(Player, ToolId) of
        {ok, Hatchet} -> yonder_craft:effective_ql(Hatchet);
        _ -> 1.0
    end,
    Remain = yonder_item:weight(Item),
    P1 = tick_woodcutting(Player, yonder_craft:tick_skill(Skill)),
    {ok, WearText, P2} = yonder_player:apply_damage_id(P1, ToolId, ?CHOP_WEAR),
    MinW = yonder_item:min_weight(),
    {Ground,Events,Text} = case Remain < MinW of
        true ->
            {[{delete,maps:get(id,Item)}],[{remove,Item}],<<"The felled tree is gone.">>};
        false ->
            Take = max(MinW, yonder_wood:log_kg(Remain)),
            Take1 = min(Take, Remain),
            Ql = yonder_wood:log_quality(Skill, maps:get(quality, Item, 1.0), ToolQl),
            Tx = maps:get(tile_x, Item),
            Ty = maps:get(tile_y, Item),
            Ox = max(0.05, min(0.95, maps:get(ox, Item, 0.5) + 0.08)),
            Oy = maps:get(oy, Item, 0.5),
            Log = (yonder_item:new(
                yonder_store:next_item_id(), log, Ql, Take1,
                yonder_item:material(Item)
            ))#{
                tile_x => Tx, tile_y => Ty, ox => Ox, oy => Oy
            },
            Left = Remain - Take1,
            {Trunk,TrunkEvents} = case Left < MinW of
                true -> {[{delete,maps:get(id,Item)}],[{remove,Item}]};
                false -> {[{put,Item#{weight:=Left}}],[]}
            end,
            LogText = iolist_to_binary(
                io_lib:format("You chop a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Log), Ql, Take1])
            ),
            {Trunk++[{put,Log}],TrunkEvents++[{spawn,Log}],LogText}
    end,
    Id = maps:get(id,Item),
    Expected = [{Id,Item}|[{maps:get(id,I),absent} || {put,I}<-Ground,maps:get(id,I) =/= Id]],
    Plan = yonder_economy:plan(Player,P2,[{inventory,P2},{skills,P2},{log,join_log(Text,WearText)}]),
    commit_economy(State,Plan#{expected_ground=>Expected,ground=>Ground,events=>Events}).

apply_tree_update(State, Tree) ->
    Id = maps:get(id, Tree),
    Old = maps:get(Id, State#state.trees, undefined),
    Index0 = case Old of
        undefined -> State#state.trees_by_chunk;
        _ -> drop_tree_index(State#state.trees_by_chunk, Id, Old)
    end,
    Tx = maps:get(tile_x, Tree),
    Ty = maps:get(tile_y, Tree),
    State1 = State#state{
        trees = (State#state.trees)#{Id => Tree},
        trees_by_chunk = add_tree_index(Index0, Id, Tree),
        tree_at = (State#state.tree_at)#{{Tx, Ty} => Id}
    },
    Msg = case Old of
        undefined -> {tree_spawned, Tree};
        _ -> {tree_updated, Tree}
    end,
    broadcast_object(State1, {Tx, Ty}, Msg),
    State1.

apply_tree_removal(State, Tree) ->
    Id = maps:get(id, Tree),
    Tx = maps:get(tile_x, Tree, 0),
    Ty = maps:get(tile_y, Tree, 0),
    Occ = yonder_map:adjust_tree_occupancy(
        State#state.tree_occupancy, State#state.width, State#state.height, Tx, Ty, -1
    ),
    State1 = State#state{
        trees = maps:remove(Id, State#state.trees),
        trees_by_chunk = drop_tree_index(State#state.trees_by_chunk, Id, Tree),
        tree_at = maps:remove({Tx, Ty}, State#state.tree_at),
        tree_occupancy = Occ
    },
    broadcast_object(State1, {Tx, Ty}, {tree_removed, Id}),
    State1.

apply_finished_dig(State, Player, Tx, Ty, ToolId) ->
    Px = maps:get(x, Player),
    Py = maps:get(y, Player),
    {ok, {Cx, Cy}} = yonder_map:open_dig_corner(State#state.corners, Px, Py, Tx, Ty),
    {_NewH, _NewMat, ItemType, Corners} =
        yonder_map:apply_dig(State#state.corners, Cx, Cy),
    Skill = maps:get(digging, maps:get(skills, Player)),
    ToolQl = case yonder_player:item_by_id(Player, ToolId) of
        {ok, Shovel} -> yonder_craft:effective_ql(Shovel);
        _ -> 1.0
    end,
    Ql = yonder_craft:roll_quality(Skill, ToolQl),
    Skill1 = yonder_craft:tick_skill(Skill),
    W = yonder_map:dig_kg(),
    Item = yonder_item:new(yonder_store:next_item_id(), ItemType, Ql, W),
    P1 = yonder_player:add_item(Player, Item),
    Skills1 = maps:get(skills, P1),
    P2 = P1#{skills := Skills1#{digging := Skill1}},
    {ok, WearText, P3} = yonder_player:apply_damage_id(P2, ToolId, ?DIG_WEAR),
    Text0 = iolist_to_binary(
        io_lib:format(
            "You dig up ~.2f kg of ~s, QL ~.1f.",
            [W, yonder_item:display_name(Item), Ql]
        )
    ),
    Plan0 = yonder_economy:terrain(yonder_economy:plan(Player,P3,
        [{inventory,P3},{skills,P3},{log,join_log(Text0,WearText)}]),
        {Cx,Cy},maps:get({Cx,Cy},State#state.corners),maps:get({Cx,Cy},Corners)),
    Buried = case maps:get({Tx,Ty},State#state.buried,[]) of [] -> none; [Oldest|_] -> Oldest end,
    %% IDs and random outcomes are materialized once before transaction retry.
    SkeletonId = case Buried of none -> 0; _ -> yonder_store:next_item_id() end,
    case yonder_economy:unearth(Plan0,Buried,erlang:system_time(millisecond),SkeletonId) of
        {ok,Plan} -> commit_economy(State,Plan);
        {error,Reason} -> {error,Reason,State}
    end.

snapshot(State, Players) ->
    #{
        width => State#state.width,
        height => State#state.height,
        chunk_size => yonder_map:chunk_size(),
        water_height => yonder_map:water_height(),
        players => Players
    }.

chunk_msg(State, {Cx, Cy} = Chunk) ->
    {Ox, Oy, Tw, Th} = yonder_map:chunk_rect(
        Cx, Cy, State#state.width, State#state.height
    ),
    Walls = maps:to_list(maps:get(Chunk, State#state.walls_by_chunk, #{})),
    ItemIds = maps:keys(maps:get(Chunk, State#state.items_by_chunk, #{})),
    Items = [
        maps:get(Id, State#state.items)
        || Id <- ItemIds, maps:is_key(Id, State#state.items)
    ],
    TreeIds = maps:keys(maps:get(Chunk, State#state.trees_by_chunk, #{})),
    Trees = [
        maps:get(Id, State#state.trees)
        || Id <- TreeIds, maps:is_key(Id, State#state.trees)
    ],
    {Packed,Cache} = packed_chunk(State,Chunk,Ox,Oy,Tw,Th),
    {{chunk_data, #{
        x => Cx, y => Cy, tw => Tw, th => Th,
        corners => Packed,
        walls => Walls, items => Items, trees => Trees
    }},State#state{terrain_cache=Cache}}.

packed_chunk(State,Chunk,Ox,Oy,Tw,Th) ->
    case yonder_cache:get(State#state.terrain_cache,Chunk) of
        {hit,Packed,Cache} ->
            yonder_metrics:add(terrain_cache_hits), {Packed,Cache};
        {miss,Cache} ->
            yonder_metrics:add(terrain_cache_misses),
            Packed = yonder_proto:encode_corner_list(
                yonder_map:chunk_corners(State#state.corners,Ox,Oy,Tw,Th)),
            {_,Next} = yonder_cache:put(Cache,Chunk,Packed),
            {Packed,Next}
    end.

invalidate_terrain(State,Terrain) ->
    lists:foldl(fun({{X,Y},_,_},Cache) ->
        lists:foldl(fun(C,Acc) -> yonder_cache:invalidate(Acc,C) end,Cache,
            yonder_map:chunks_for_corner(X,Y,State#state.width,State#state.height))
    end,State#state.terrain_cache,Terrain).

prioritise_chunks(Chunks,{X,Y}) ->
    {Cx,Cy} = yonder_map:chunk_of(X,Y),
    [C || {_,C} <- lists:sort([{(I-Cx)*(I-Cx)+(J-Cy)*(J-Cy),{I,J}} || {I,J} <- Chunks])].

refresh_chunks(State, PlayerId) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        Player ->
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Player), maps:get(y, Player),
                State#state.width, State#state.height
            )),
            Have = maps:get(chunks, Player, sets:new()),
            Sid = maps:get(session, Player),
            Added = sets:to_list(sets:subtract(Wanted,Have)),
            Ordered = prioritise_chunks(sets:to_list(Wanted),
                {maps:get(x,Player),maps:get(y,Player)}),
            State2 = case {maps:get(streaming,Player,false),maps:get(stream_ready,Player,false)} of
                {true,true} -> kick_stream(State#state{streams=
                    yonder_streams:update(State#state.streams,PlayerId,Ordered,Added)});
                {true,false} -> State;
                {false,_} ->
                    lists:foldl(fun(C,St) ->
                        Settled = settle_chunk_items(St,C),
                        {Msg,Next} = chunk_msg(Settled,C),
                        yonder_session:push(Sid,Msg), Next
                    end,State,[C || C<-Ordered,lists:member(C,Added)])
            end,
            lists:foreach(
                fun({Cx, Cy}) -> yonder_session:push(Sid, {chunk_unload, Cx, Cy}) end,
                sets:to_list(sets:subtract(Have, Wanted))
            ),
            put_player(State2, Player#{chunks := Wanted})
    end.

kick_stream(#state{stream_running=true}=State) -> State;
kick_stream(State) ->
    case yonder_streams:size(State#state.streams) of
        0 -> State;
        _ -> self() ! stream_chunk, State#state{stream_running=true}
    end.
stream_one(State) ->
    case yonder_streams:next(State#state.streams) of
        none -> State;
        {Id,Request,Streams} ->
            Next = State#state{streams=Streams},
            case maps:get(Id,Next#state.players,undefined) of
                undefined -> kick_stream(Next#state{streams=yonder_streams:remove(Streams,Id)});
                #{session:=Sid} ->
                    Started = erlang:monotonic_time(microsecond),
                    Result = case Request of
                        {chunk,C} ->
                            Settled = settle_chunk_items(Next,C),
                            {Msg,Loaded} = chunk_msg(Settled,C),
                            yonder_session:push(Sid,Msg), Loaded;
                        distant ->
                            yonder_session:push(Sid,{distant_terrain,distant_msg(Next)}), Next
                    end,
                    yonder_metrics:observe(stream_chunk,erlang:monotonic_time(microsecond)-Started),
                    kick_stream(Result)
            end
    end.
distant_msg(State) ->
    Grid = yonder_map:distant_grid(State#state.corners,State#state.width,State#state.height),
    Grid#{tree_occupancy=>State#state.tree_occupancy}.

broadcast_object(State,{Tx,Ty},Msg) ->
    broadcast_chunks(State,[yonder_map:chunk_of(Tx,Ty)],Msg).
broadcast_chunks(State,Chunks,Msg) ->
    Ids = yonder_viewers:members_many(State#state.chunk_viewers,Chunks),
    Sessions = [Sid || Id <- Ids, #{session:=Sid} <- [maps:get(Id,State#state.players)]],
    yonder_session:push_many(Sessions,Msg).

broadcast_local(State, Pos, Msg) ->
    lists:foreach(
        fun(Id) ->
            case maps:get(Id, State#state.players, undefined) of
                #{session := Sid} -> yonder_session:push(Sid, Msg);
                _ -> ok
            end
        end,
        nearby_player_ids(State, Pos, undefined)
    ).

%% Rare timer (climate), not per-move. O(online players).
broadcast_all(State, Msg) ->
    maps:fold(
        fun(_Id, Player, ok) ->
            case Player of
                #{session := Sid} -> yonder_session:push(Sid, Msg);
                _ -> ok
            end,
            ok
        end,
        ok,
        State#state.players
    ).

%% Debug hour/weather/date jumps. The 5 s climate tick does not fold players.
apply_climate(State0, Clim) ->
    State = State0#state{climate = Clim},
    broadcast_all(State, yonder_climate:msg(Clim)),
    Players = State#state.players,
    maps:fold(
        fun(_Id, Player, St) ->
            Ambient = yonder_climate:ambient_temperature(
                Clim,
                maps:get(x, Player, 0.0),
                maps:get(y, Player, 0.0)
            ),
            {P1, _} = touch_condition(St, Player, fun(C) ->
                yonder_condition:apply_ambient(C, Ambient)
            end),
            push_condition(P1),
            put_player(St, P1)
        end,
        State,
        Players
    ).

nearby_player_ids(State, {X, Y} = Pos, ExceptId) ->
    R = yonder_map:local_range(),
    [
        Id
        || Id <- yonder_aoi:occupants_near(
            State#state.aoi, X, Y, ExceptId,
            State#state.width, State#state.height
        ),
           begin
               P = maps:get(Id, State#state.players, undefined),
               P =/= undefined andalso
                   yonder_map:in_range(Pos, {maps:get(x, P), maps:get(y, P)}, R)
           end
    ].

public_with_z(State, Id) ->
    P = maps:get(Id, State#state.players),
    Z = yonder_player:z(P, State#state.corners, State#state.width, State#state.height),
    (yonder_player:public(P))#{z => Z}.

refresh_player_aoi(State, MoverId) ->
    {Next,Recipients,Msg} = update_player_aoi(State,MoverId),
    case Msg of none -> ok; _ -> yonder_session:push_many(Recipients,Msg) end,
    Next.

update_player_aoi(State, MoverId) ->
    case maps:get(MoverId, State#state.players, undefined) of
        undefined ->
            {State,[],none};
        Mover ->
            MPos = {maps:get(x, Mover), maps:get(y, Mover)},
            MZ = yonder_player:z(Mover, State#state.corners, State#state.width, State#state.height),
            OldSeen = maps:get(seen, Mover, sets:new()),
            Nearby = nearby_player_ids(State, MPos, MoverId),
            NearbySet = sets:from_list(Nearby),
            MovedMsg = {player_moved, MoverId, maps:get(x, Mover), maps:get(y, Mover),
                        MZ, maps:get(yaw, Mover)},
            JoinMover = {player_joined, MoverId, maps:get(x, Mover), maps:get(y, Mover),
                         MZ, maps:get(yaw, Mover), maps:get(username, Mover)},
            MSid = maps:get(session, Mover),
            Entered = [Id || Id <- Nearby, not sets:is_element(Id, OldSeen)],
            Left = [Id || Id <- sets:to_list(OldSeen), not sets:is_element(Id, NearbySet)],
            Stayed = [Id || Id <- Nearby, sets:is_element(Id, OldSeen)],
            State1 = lists:foldl(
                fun(Oid, Acc) -> aoi_enter(Acc, MoverId, Mover, Oid, JoinMover) end,
                State,
                Entered
            ),
            Recipients = [maps:get(session, Other) || Oid <- Stayed,
                Other <- [maps:get(Oid, State1#state.players, undefined)], is_map(Other)],
            State2 = lists:foldl(
                fun(Oid, Acc) -> aoi_exit(Acc, MoverId, MSid, Oid) end,
                State1,
                Left
            ),
            Next = case {Entered,Left} of
                {[],[]} -> State2;
                _ ->
                    Mover1 = maps:get(MoverId,State2#state.players),
                    put_player(State2,Mover1#{seen := NearbySet})
            end,
            {Next,Recipients,MovedMsg}
    end.

aoi_enter(State, MoverId, Mover, Oid, JoinMover) ->
    case maps:get(Oid, State#state.players, undefined) of
        undefined ->
            State;
        Other ->
            OZ = yonder_player:z(Other, State#state.corners, State#state.width, State#state.height),
            JoinOther = {player_joined, Oid, maps:get(x, Other), maps:get(y, Other),
                         OZ, maps:get(yaw, Other), maps:get(username, Other)},
            yonder_session:push(maps:get(session, Other), JoinMover),
            yonder_session:push(maps:get(session, Mover), JoinOther),
            OSeen1 = sets:add_element(MoverId, maps:get(seen, Other, sets:new())),
            put_player(State, Other#{seen := OSeen1})
    end.

aoi_exit(State, MoverId, MSid, Oid) ->
    case maps:get(Oid, State#state.players, undefined) of
        undefined ->
            State;
        Other ->
            yonder_session:push(maps:get(session, Other), {player_left, MoverId}),
            yonder_session:push(MSid, {player_left, Oid}),
            OSeen1 = sets:del_element(MoverId, maps:get(seen, Other, sets:new())),
            put_player(State, Other#{seen := OSeen1})
    end.

index_walls(Walls, W, H) ->
    maps:fold(
        fun(Edge, Val, Acc) -> add_wall_index(Acc, Edge, Val, W, H) end,
        #{},
        Walls
    ).

add_wall_index(Index, Edge, Val, W, H) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:get(C, Acc, #{}),
            Acc#{C => Cell#{Edge => Val}}
        end,
        Index,
        yonder_map:chunks_for_wall(Edge, W, H)
    ).

index_items(Items) ->
    maps:fold(
        fun(Id, Item, Acc) -> add_item_index(Acc, Id, Item) end,
        #{},
        Items
    ).

add_item_index(Index, Id, #{tile_x := Tx, tile_y := Ty}) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:get(C, Acc, #{}),
            Acc#{C => Cell#{Id => true}}
        end,
        Index,
        yonder_map:chunks_for_item(Tx, Ty)
    ).

drop_item_index(Index, Id, #{tile_x := Tx, tile_y := Ty}) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:remove(Id, maps:get(C, Acc, #{})),
            case maps:size(Cell) of
                0 -> maps:remove(C, Acc);
                _ -> Acc#{C => Cell}
            end
        end,
        Index,
        yonder_map:chunks_for_item(Tx, Ty)
    ).

index_trees(Trees) ->
    maps:fold(
        fun(Id, Tree, Acc) -> add_tree_index(Acc, Id, Tree) end,
        #{},
        Trees
    ).

add_tree_index(Index, Id, #{tile_x := Tx, tile_y := Ty}) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:get(C, Acc, #{}),
            Acc#{C => Cell#{Id => true}}
        end,
        Index,
        yonder_map:chunks_for_item(Tx, Ty)
    ).

drop_tree_index(Index, Id, #{tile_x := Tx, tile_y := Ty}) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:remove(Id, maps:get(C, Acc, #{})),
            case maps:size(Cell) of
                0 -> maps:remove(C, Acc);
                _ -> Acc#{C => Cell}
            end
        end,
        Index,
        yonder_map:chunks_for_item(Tx, Ty)
    ).

touch_condition(State, Player, Fun) ->
    Now = erlang:monotonic_time(microsecond),
    Cond0 = maps:get(condition, Player, yonder_condition:new()),
    Last = maps:get(last_condition_us, Cond0, Now),
    Dt = max(0.0, (Now - Last) / 1000000.0),
    Ambient = yonder_climate:ambient_temperature(
        State#state.climate,
        maps:get(x, Player, 0.0),
        maps:get(y, Player, 0.0)
    ),
    Swimming = yonder_map:swimming(
        State#state.corners,
        maps:get(x, Player, 0.0),
        maps:get(y, Player, 0.0),
        State#state.width,
        State#state.height
    ),
    Moving = maps:get(moving, Player, false) =:= true,
    Cond1 = Fun(yonder_condition:advance(Cond0, Dt, Ambient, #{
        swimming => Swimming,
        moving => Moving
    })),
    {Player1, Cond2} = sip_busy(Player#{condition => Cond1}, Dt),
    Cond3 = Cond2#{last_condition_us => Now},
    Advanced = Player1#{condition=>Cond3},
    %% Small sips can change nutrition while inventory mass rounds to the same
    %% encoded quantity. Those benefits still require a durable transition.
    case maps:get(inventory,Player) =:= maps:get(inventory,Advanced) andalso Cond2 =:= Cond1 of
        true -> {Advanced,Cond0};
        false ->
            %% A sip's nutrition and mass reduction become visible together.
            %% On failure, advance ordinary physiology but withhold the sip.
            case yonder_store:commit_economy(yonder_economy:plan(Player,Advanced,[])) of
                ok -> {Advanced,Cond0};
                {error,Reason} ->
                    logger:warning("consumption progress commit failed: ~p",[Reason]),
                    {Player#{condition=>Cond1#{last_condition_us=>Now}},Cond0}
            end
    end.

sip_busy(Player, Dt) ->
    case maps:get(busy, Player, none) of
        #{consume := Cons} = Busy ->
            C = maps:get(condition, Player),
            {C1, Cons1} = yonder_condition:sip(C, Cons, Dt),
            P1 = Player#{condition := C1, busy := Busy#{consume := Cons1}},
            {apply_consume_mass(P1, Cons1), C1};
        _ ->
            {Player, maps:get(condition, Player)}
    end.

schedule_followup(State, Player) ->
    Id = maps:get(id, Player),
    Want = followup_interval(Player),
    OldRef = maps:get(condition_timer, Player, none),
    OldMs = maps:get(condition_timer_ms, Player, none),
    case {OldRef, OldMs} of
        {Ref, Want} when Ref =/= none ->
            {put_player(State, Player), Player};
        {none, _} ->
            start_followup(State, Player, Id, Want);
        {Ref, _} ->
            erlang:cancel_timer(Ref),
            start_followup(State, Player#{condition_timer => none}, Id, Want)
    end.

followup_interval(Player) ->
    case yonder_condition:needs_followup(maps:get(condition, Player, #{}))
        orelse is_consuming(Player)
    of
        true -> yonder_condition:followup_ms();
        false -> yonder_condition:idle_followup_ms()
    end.

start_followup(State, Player, Id, Ms) ->
    Ref = erlang:send_after(Ms, self(), {condition_tick, Id}),
    P1 = Player#{condition_timer => Ref, condition_timer_ms => Ms},
    {put_player(State, P1), P1}.

is_consuming(#{busy := #{consume := _}}) -> true;
is_consuming(_) -> false.

stamina_plan(State, Player, Act) ->
    touch_condition(State, Player, fun(C) ->
        yonder_condition:consume_stamina(C, yonder_condition:stamina_cost(Act))
    end).

maybe_push_condition(OldC, Player) ->
    NewC = maps:get(condition, Player, #{}),
    case yonder_condition:display_key(OldC) =/= yonder_condition:display_key(NewC)
        orelse yonder_condition:stamina_zero(OldC) =/= yonder_condition:stamina_zero(NewC)
    of
        true -> push_condition(Player);
        false -> ok
    end.

push_condition(#{session := Sid} = Player) ->
    yonder_session:push(Sid, {player_condition, #{condition => maps:get(condition, Player)}});
push_condition(_) ->
    ok.

do_condition_tick(State, PlayerId) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        Player ->
            P0 = Player#{condition_timer => none},
            {P1, _} = touch_condition(State, P0, fun(C) -> C end),
            {PInv, InvMsgs} = settle_player_items(P1),
            case maps:get(pending_death,PInv,false) orelse yonder_condition:is_dead(maps:get(condition, PInv, #{})) of
                true ->
                    death_state(do_respawn(State,PInv));
                false ->
                    State1 = put_player(State, PInv),
                    case consume_finished(PInv) of
                        true ->
                            {Msgs, State2} = finish_consume(State1, PInv, satiated),
                            notify_owner(PInv, Msgs ++ InvMsgs),
                            State2;
                        false ->
                            {State2, P2} = schedule_followup(State1, PInv),
                            push_condition(P2),
                            maybe_push_consume_inv(P2),
                            notify_owner(P2, InvMsgs),
                            State2
                    end
            end
    end.

do_eat(State, Player, Id) ->
    case yonder_player:item_by_id(Player, Id) of
        none ->
            {reply, {error, <<"No such item">>}, State};
        {ok, #{type := Type} = Item} ->
            case yonder_condition:is_food(Type) of
                false ->
                    {reply, {error, <<"That is not edible">>}, State};
                true ->
                    {P0, _} = touch_condition(State, Player, fun(C) -> C end),
                    W = yonder_item:weight(Item),
                    Ql = yonder_craft:effective_ql(Item),
                    case yonder_condition:consume_plan(maps:get(condition, P0), Type, W, Ql) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        {ok, Cons, Ms} ->
                            begin_consume(State, P0, 10, Type, Cons#{item_id => Id}, Ms)
                    end
            end
    end.

do_drink(State, Player) ->
    {P0, _} = touch_condition(State, Player, fun(C) -> C end),
    case yonder_condition:consume_plan(maps:get(condition, P0), tile_water) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, Cons, Ms} ->
            begin_consume(State, P0, 11, tile_water, Cons, Ms)
    end.

begin_consume(State, Player, Act, Type, Cons, Ms) ->
    Seq = maps:get(action_seq, Player, 0) + 1,
    Id = maps:get(id, Player),
    Ref = erlang:send_after(Ms, self(), {action_complete, Id, Seq}),
    PBusy = Player#{
        busy => #{
            seq => Seq,
            action_id => Act,
            job => {consume, Type},
            ref => Ref,
            consume => Cons
        },
        action_seq => Seq
    },
    {State1, P1} = schedule_followup(State, PBusy),
    Label = consume_label(Type),
    {reply, {ok, [{action_started, Act, Ms, Label}, {player_condition, P1}]}, State1}.

finish_consume(State, Player, Mode) ->
    case maps:get(busy, Player, none) of
        #{consume := Cons, action_id := Act, ref := Ref, job := {consume, Type}} ->
            {P1, _} = touch_condition(State, Player, fun(C) -> C end),
            Cons1 = case maps:get(busy, P1, none) of
                #{consume := Cns} -> Cns;
                _ -> Cons
            end,
            P2 = case Mode of
                complete ->
                    C0 = maps:get(condition, P1),
                    {C1, Cons2} = yonder_condition:sip(C0, Cons1, 1.0e9),
                    apply_consume_mass(P1#{condition := C1, busy := none}, Cons2);
                _ ->
                    P1#{busy := none}
            end,
            Plan = yonder_economy:plan(P1,P2,[]),
            case yonder_store:commit_economy(Plan) of
                ok ->
                    erlang:cancel_timer(Ref),
                    {State1,P3} = schedule_followup(put_player(State,P2),P2),
                    Status = case Mode of cancel -> 1; _ -> 0 end,
                    Msgs0 = [{action_done,Act,Status},{player_condition,P3},{log,consume_log(Type,Mode)}],
                    Msgs = case maps:get(item_id,Cons,none) of
                        ItemId when is_integer(ItemId) -> [{inventory,P3}|Msgs0];
                        _ -> Msgs0
                    end,
                    {Msgs,State1};
                {error,Reason} ->
                    logger:warning("consumption completion commit failed: ~p",[Reason]),
                    erlang:cancel_timer(Ref),
                    Stopped = P1#{busy=>none},
                    {State1,P3} = schedule_followup(put_player(State,Stopped),Stopped),
                    {[{action_done,Act,1},{inventory,P3},{player_condition,P3},
                      {error,<<"Consumption could not be saved; please try again">>}],State1}
            end;
        _ ->
            {[], State}
    end.

stop_action(State, Player) ->
    case maps:get(busy, Player, none) of
        none ->
            {reply, {ok, []}, State};
        #{consume := _} ->
            {Msgs, State1} = finish_consume(State, Player, cancel),
            {reply, {ok, Msgs}, State1};
        #{ref := Ref, action_id := Act} ->
            erlang:cancel_timer(Ref),
            {P1, _} = touch_condition(State, Player#{busy := none}, fun(C) ->
                yonder_condition:set_blocked(C, false)
            end),
            {State1, P2} = schedule_followup(put_player(State, P1), P1),
            {reply, {ok, [{action_done, Act, 1}, {player_condition, P2}, {log, <<"You stop.">>}]},
             State1}
    end.

consume_finished(#{busy := #{consume := Cons}, condition := C}) ->
    yonder_condition:consume_done(C, Cons);
consume_finished(_) ->
    false.

notify_owner(#{session := Sid}, Msgs) ->
    lists:foreach(fun(M) -> yonder_session:push(Sid, M) end, Msgs);
notify_owner(_, _) ->
    ok.

maybe_push_consume_inv(#{session := Sid, busy := #{consume := #{item_id := _}}} = Player) ->
    yonder_session:push(Sid, {inventory, Player});
maybe_push_consume_inv(_) ->
    ok.

apply_consume_mass(Player, #{kind := item, item_id := Id, mass_left := Left})
  when is_integer(Id) ->
    case yonder_player:item_by_id(Player, Id) of
        {ok, Item} ->
            case consume_fill_mass(Player, Id, Item, Left) of
                {ok, P1} -> P1;
                {error, _} -> Player
            end;
        none ->
            Player
    end;
apply_consume_mass(Player, _) ->
    Player.

consume_label(tile_water) -> <<"Drink">>;
consume_label(Type) -> yonder_condition:eat_label(Type).

consume_log(_Type, cancel) ->
    <<"You stop.">>;
consume_log(tile_water, _) ->
    <<"You drink.">>;
consume_log(Type, _) ->
    Verb = string:lowercase(binary_to_list(yonder_condition:eat_label(Type))),
    Name = yonder:item_name(Type),
    iolist_to_binary(["You ", Verb, " the ", Name, "."]).

death_state({ok,State,_}) -> State;
death_state({error,_,State}) -> State.
death_reply({ok,State,_}) -> {reply,dead,State};
death_reply({error,Reason,State}) -> {reply,{error,Reason},State}.

do_respawn(State,Player) ->
    Now = erlang:monotonic_time(microsecond),
    case maps:get(death_retry_us,Player,Now) > Now of
        true -> {error,<<"Waiting for recovery storage">>,put_player(State,Player)};
        false ->
            case yonder_store_pg:pending_player(maps:get(id,Player)) of
                true -> defer_death(State,Player,Now);
                false -> respawn_ready(State,Player,Now)
            end
    end.
respawn_ready(State,Player,Now) ->
    {Plan,After,Corpse} = death_plan(State,Player),
    case yonder_store:commit_economy(Plan) of
        {error,Reason} ->
            logger:warning("death commit failed: ~p",[Reason]),
            defer_death(State,Player,Now);
        ok ->
            cancel_busy(Player), cancel_condition_timer(Player),
            case maps:get(open_container,Player,none) of
                none -> ok;
                Cid -> notify_owner(Player,[{container_closed,Cid}])
            end,
            Id = maps:get(id,After), X = maps:get(x,After), Y = maps:get(y,After),
            Aoi = yonder_aoi:move(State#state.aoi,Id,maps:get(x,Player),maps:get(y,Player),X,Y),
            State1 = put_player(State#state{aoi=Aoi},After),
            State2 = apply_ground_effects(State1,[{put,Corpse}],[{spawn,Corpse}]),
            State3 = refresh_player_aoi(refresh_chunks(State2,Id),Id),
            Current = maps:get(Id,State3#state.players),
            {State4,P1} = schedule_followup(State3,Current),
            Z = yonder_player:z(P1,State#state.corners,State#state.width,State#state.height),
            notify_owner(P1,[{player_respawned,X,Y,Z,maps:get(yaw,P1)},
                {player_condition,P1},{inventory,P1},{log,<<"You collapse.">>}]),
            {ok,State4,P1}
    end.

defer_death(State,Player,Now) ->
    cancel_busy(Player), cancel_condition_timer(Player),
    Id = maps:get(id,Player),
    Ref = erlang:send_after(1000,self(),{condition_tick,Id}),
    Pending = Player#{busy=>none,pending_death=>true,death_retry_us=>Now+1000000,
        condition_timer=>Ref,condition_timer_ms=>1000},
    {error,<<"Death could not be saved; recovery will retry">>,put_player(State,Pending)}.

death_plan(State,Player) ->
    Spawn = yonder_map:clamp_pos(State#state.spawn_x,State#state.spawn_y,State#state.width,State#state.height),
    yonder_death:plan(Player,yonder_store:next_item_id(),drop_pose(State,Player),Spawn,
        erlang:system_time(millisecond),erlang:monotonic_time(microsecond)).

debug_hurt(State, Username, Part, Amount, Type) ->
    Context = case Type of
        undefined -> #{};
        _ -> #{type => Type}
    end,
    case yonder_condition:part_from_atom(Part) of
        none ->
            {reply, {error, unknown_part}, State};
        {ok, PartAtom} ->
            case lookup_named(State, Username) of
                {error,Reason} -> {reply,{error,Reason},State};
                {offline, P0} ->
                    case yonder_condition:apply_damage(
                        maps:get(condition, P0, yonder_condition:new()),
                        PartAtom, Amount, Context
                    ) of
                        {ok, C} ->
                            {reply,yonder_player:save(P0#{condition=>C}),State};
                        {dead, C} ->
                            death_reply(offline_respawn(State,P0#{condition=>C}))
                    end;
                {online, Player} ->
                    {P1, _} = touch_condition(State, Player, fun(C) -> C end),
                    case yonder_condition:apply_damage(
                        maps:get(condition, P1), PartAtom, Amount, Context
                    ) of
                        {ok, C} ->
                            P2 = P1#{condition => C},
                            {State1, P3} = schedule_followup(State, P2),
                            push_condition(P3),
                            {reply, ok, State1};
                        {dead, C} ->
                            death_reply(do_respawn(State,P1#{condition=>C}))
                    end
            end
    end.

debug_set_condition(State, Username, Key, Value) ->
    case condition_key(Key) of
        none ->
            {reply, {error, unknown_field}, State};
        Field ->
            Put = fun(C) ->
                case Field of
                    nutrition_reserve ->
                        Max = yonder_condition:cfg(max_nutrition_reserve),
                        C#{nutrition_reserve => max(0.0, min(Max, float_num(Value)))};
                    _ ->
                        C#{Field => max(0.0, min(100.0, float_num(Value)))}
                end
            end,
            case lookup_named(State, Username) of
                {error,Reason} -> {reply,{error,Reason},State};
                {offline, P0} ->
                    C1 = Put(maps:get(condition, P0, yonder_condition:new())),
                    {reply,yonder_player:save(P0#{condition=>C1}),State};
                {online, Player} ->
                    {P1, _} = touch_condition(State, Player, Put),
                    {State1, P2} = schedule_followup(State, P1),
                    push_condition(P2),
                    {reply, ok, State1}
            end
    end.

debug_kill(State, Username) ->
    case lookup_named(State, Username) of
        {error,Reason} -> {reply,{error,Reason},State};
        {offline, P0} ->
            death_reply(offline_respawn(State,P0));
        {online, Player} ->
            {P1, _} = touch_condition(State, Player, fun(C) -> C end),
            death_reply(do_respawn(State,P1))
    end.

lookup_named(State, Username) ->
    User = case Username of
        B when is_binary(B) -> B;
        L when is_list(L) -> unicode:characters_to_binary(L);
        A when is_atom(A) -> atom_to_binary(A, utf8)
    end,
    case maps:get(User, State#state.names, undefined) of
        undefined ->
            case yonder_store:load_player(User) of
                none -> {error,unknown_player};
                {ok,Data} ->
                    P=maps:merge(yonder_player:new(User,{State#state.spawn_x,State#state.spawn_y}),Data),
                    {offline,P#{condition=>yonder_condition:from_store(maps:get(condition,Data,#{}))}}
            end;
        Id ->
            {online, maps:get(Id, State#state.players)}
    end.

offline_respawn(State,Player) ->
    {Plan,After,Corpse} = death_plan(State,Player),
    case yonder_store:commit_economy(Plan) of
        ok -> {ok,apply_ground_effects(State,[{put,Corpse}],[{spawn,Corpse}]),After};
        {error,Reason} -> {error,{death_commit_failed,Reason},State}
    end.

condition_key(stamina) -> stamina;
condition_key(hunger) -> hunger;
condition_key(thirst) -> thirst;
condition_key(malnutrition) -> malnutrition;
condition_key(nutrition_reserve) -> nutrition_reserve;
condition_key(temperature) -> temperature;
condition_key(K) when is_list(K) ->
    try condition_key(list_to_existing_atom(K)) catch _:_ -> none end;
condition_key(K) when is_binary(K) ->
    try condition_key(binary_to_existing_atom(K, utf8)) catch _:_ -> none end;
condition_key(_) -> none.

float_num(V) when is_integer(V) -> float(V);
float_num(V) when is_float(V) -> V;
float_num(_) -> 0.0.

drop_pose(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    {Tx, Ty, maps:get(x, Player) - Tx, maps:get(y, Player) - Ty}.


remove_ground_item(State, Id) ->
    case maps:get(Id, State#state.items, undefined) of
        undefined ->
            State;
        Item ->
            Tx = maps:get(tile_x, Item, 0),
            Ty = maps:get(tile_y, Item, 0),
            State1 = State#state{
                items = maps:remove(Id, State#state.items),
                items_by_chunk = drop_item_index(State#state.items_by_chunk, Id, Item)
            },
            State2 = close_container_id(State1, Id),
            broadcast_object(State2, {Tx, Ty}, {item_removed, Id}),
            State2
    end.

put_ground_item(State, Item) ->
    Id = maps:get(id, Item),
    State#state{items = (State#state.items)#{Id => Item}}.

settle_chunk_items(State, Chunk) ->
    Ids = maps:keys(maps:get(Chunk, State#state.items_by_chunk, #{})),
    lists:foldl(fun(Id, St) -> settle_ground(St, Id) end, State, Ids).

settle_ground(State, Id) ->
    case maps:get(Id, State#state.items, undefined) of
        undefined ->
            State;
        Item ->
            Now = erlang:system_time(millisecond),
            case yonder_item:settle(Item, Now) of
                gone ->
                    case yonder_store:commit_ground_decay(Item,gone) of
                        ok -> remove_ground_item(State,Id);
                        {error,_} -> State
                    end;
                {scrap, Scrap} ->
                    settle_ground_commit(State,Item,world_pose(Scrap,Item));
                {ok, Item1} ->
                    Ground = world_pose(Item1, Item),
                    case item_vis(Item) =:= item_vis(Ground)
                        andalso yonder_item:last_decay_ms(Item) =:= yonder_item:last_decay_ms(Ground)
                    of
                        true ->
                            State;
                        false ->
                            settle_ground_commit(State,Item,Ground)
                    end
            end
    end.

settle_ground_commit(State,Old,New) ->
    case yonder_store:commit_ground_decay(Old,New) of
        ok ->
            State1 = put_ground_item(State,New),
            case item_vis(Old) =:= item_vis(New) of
                true -> State1;
                false -> refresh_container_viewers(State1,maps:get(id,Old),New)
            end;
        {error,_} -> State
    end.

world_pose(Item, From) ->
    Item#{
        tile_x => maps:get(tile_x, From),
        tile_y => maps:get(tile_y, From),
        ox => maps:get(ox, From, 0.5),
        oy => maps:get(oy, From, 0.5)
    }.

item_vis(Item) ->
    {maps:get(id, Item, undefined), maps:get(type, Item, undefined),
     yonder_item:damage(Item), [item_vis(C) || C <- yonder_item:contents(Item)]}.

settle_player_items(Player) ->
    Old = maps:get(inventory, Player, []),
    {P1, Logs} = yonder_player:settle_inventory(Player),
    New = maps:get(inventory, P1, []),
    VisChanged = item_vis_list(Old) =/= item_vis_list(New),
    {P2, Extra} = case maps:get(open_container, P1, none) of
        none ->
            {P1, []};
        Cid ->
            case yonder_player:item_by_id(P1, Cid) of
                {ok, C} when VisChanged ->
                    {P1, [container_msg(Cid, C)]};
                {ok, _} ->
                    {P1, []};
                none ->
                    WasInv = lists:any(
                        fun(I) -> maps:get(id, I, undefined) =:= Cid end,
                        Old
                    ),
                    case WasInv of
                        true ->
                            {P1#{open_container => none}, [{container_closed, Cid}]};
                        false ->
                            {P1, []}
                    end
            end
    end,
    InvMsgs = case VisChanged of
        true -> [{inventory, P2} | [{log, T} || T <- Logs]] ++ Extra;
        false -> Extra
    end,
    case Old =:= New of
        true ->
            {P2, InvMsgs};
        false ->
            case yonder_store:commit_economy(yonder_economy:plan(Player,P2,InvMsgs)) of
                ok -> {P2,InvMsgs};
                {error,_} -> {Player,[]}
            end
    end.

item_vis_list(Items) when is_list(Items) ->
    [item_vis(I) || I <- Items];
item_vis_list(_) ->
    [].

settle_examine(State, Player, {item, Id}) ->
    State1 = settle_ground(State, Id),
    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
    {State1, P1, []};
settle_examine(State, Player, {inv, _}) ->
    {P1, Msgs} = settle_player_items(Player),
    {put_player(State, P1), P1, Msgs};
settle_examine(State, Player, {contained, _}) ->
    case maps:get(open_container, Player, none) of
        none ->
            {State, Player, []};
        Cid ->
            case yonder_player:item_by_id(Player, Cid) of
                {ok, _} ->
                    {P1, Msgs} = settle_player_items(Player),
                    {put_player(State, P1), P1, Msgs};
                none ->
                    State1 = settle_ground(State, Cid),
                    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
                    {State1, P1, []}
            end
    end;
settle_examine(State, Player, _) ->
    {State, Player, []}.


do_take_ground(State, Player, Id) ->
    State1 = settle_ground(State, Id),
    case maps:get(Id, State1#state.items, undefined) of
        undefined -> {reply, {error, <<"Nothing there">>}, State1};
        Item -> commit_transfer(State1, yonder_transfer:take_ground(world_view(State1),Player,Item), [])
    end.

do_take_contained(State, Player, Id) ->
    case maps:get(open_container, Player, none) of
        none ->
            {reply, {error, <<"Nothing is open">>}, State};
        Cid ->
            case yonder_player:item_by_id(Player, Cid) of
                {ok, _} ->
                    {P1, InvMsgs} = settle_player_items(Player),
                    take_from_inv_container(put_player(State, P1), P1, Cid, Id, InvMsgs);
                none ->
                    State1 = settle_ground(State, Cid),
                    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
                    take_from_ground_container(State1, P1, Cid, Id)
            end
    end.

take_from_inv_container(State, Player, Cid, Id, Extra) ->
    commit_transfer(State, yonder_transfer:take_carried(Player,Cid,Id), Extra).

take_from_ground_container(State, Player, Cid, Id) ->
    case maps:get(Cid, State#state.items, undefined) of
        undefined -> {reply, {error, <<"Nothing there">>}, State};
        C -> commit_transfer(State, yonder_transfer:take_stored(world_view(State),Player,C,Id), [])
    end.

%% Submission is finalized by handle_call, which owns the caller's reply tag.
commit_transfer(State, {error,Reason}, _Extra) ->
    {reply,{error,Reason},State};
commit_transfer(State, {ok,Plan}, Extra) ->
    {await_transfer,Plan,Extra,State}.

commit_message(Message,State) ->
    lists:foldl(fun
        ({apply,_,Plan,_,#{from:=From,extra:=Extra,player:=Id}},St) ->
            Next=apply_transfer(St,Plan),
            Player=maps:get(Id,Next#state.players),
            %% Inventory serialization uses the current player too; a transfer
            %% must not send an obsolete pose/condition snapshot to its owner.
            Msgs=[case M of {inventory,_}->{inventory,Player}; _->M end ||
                M<-Extra++maps:get(messages,Plan)],
            gen_server:reply(From,{ok,Msgs}),
            finish_transfer_leave(Next,Id);
        ({failed,_,stale_runtime,_},_) -> exit(storage_owner_replaced);
        ({failed,_,Reason,#{from:=From,player:=Id}},St) ->
            logger:warning("transfer commit failed: ~p",[Reason]),
            gen_server:reply(From,{error,<<"Transfer could not be saved; please try again">>}),
            finish_transfer_leave(St,Id);
        ({uncertain,Token,_},St) ->
            erlang:send_after(1000,self(),{retry_commit,Token}),St;
        ({refresh,_,_},_) ->
            %% A receipt may predate later durable changes. Reuse the existing
            %% supervised recovery path instead of publishing a tentative plan.
            exit(storage_replay_requires_reload)
    end,State,yonder_store_pg:commit_message(Message)).
finish_transfer_leave(State,Id) ->
    case maps:get(Id,State#state.players) of
        #{leaving:=true} -> do_leave(State,Id);
        _ -> State
    end.

apply_transfer(State,#{player:=PlannedPlayer,ground:=Ground,events:=Events}=Plan) ->
    Current = maps:get(maps:get(id,PlannedPlayer),State#state.players),
    {ok,Player} = yonder_transfer:apply_player(Current,Plan),
    apply_ground_effects(put_player(State,Player),Ground,Events).

apply_ground_effects(State,Ground,Events) ->
    State1 = lists:foldl(fun
        ({put,Item},St) ->
            Id = maps:get(id,Item),
            St#state{items=(St#state.items)#{Id=>Item},
                items_by_chunk=add_item_index(St#state.items_by_chunk,Id,Item)};
        ({delete,Id},St) ->
            Item = maps:get(Id,St#state.items),
            St#state{items=maps:remove(Id,St#state.items),
                items_by_chunk=drop_item_index(St#state.items_by_chunk,Id,Item)}
    end,State,Ground),
    lists:foldl(fun
        ({spawn,Item},St) ->
            broadcast_object(St,{maps:get(tile_x,Item),maps:get(tile_y,Item)},{item_spawned,Item}), St;
        ({remove,Item},St) ->
            Id = maps:get(id,Item), St1 = close_container_id(St,Id),
            broadcast_object(St1,{maps:get(tile_x,Item),maps:get(tile_y,Item)},{item_removed,Id}), St1;
        ({container,Id,Item},St) -> refresh_container_viewers(St,Id,Item)
    end,State1,Events).

%% This live adapter is synchronous until the protocol/storage cutover. Its
%% completion is the only point allowed to update caches or publish effects.
commit_economy(State,#{player:=After}=Plan) ->
    case yonder_store:commit_economy(Plan) of
        {error,Reason} ->
            logger:warning("economic commit failed: ~p",[Reason]),
            {error,<<"Action could not be saved; please try again">>,State};
        ok ->
            Current = maps:get(maps:get(id,After),State#state.players),
            {ok,Applied} = yonder_economy:apply_player(Current,Plan),
            %% No messages can interleave with this synchronous commit. The
            %% future async path must apply a condition cost to current state.
            Player = case maps:get(condition_changed,Plan,false) of
                true -> Applied#{condition=>maps:get(condition,After)};
                false -> Applied
            end,
            Terrain = maps:get(terrain,Plan),
            Corners = lists:foldl(fun({XY,_,New},Acc) -> Acc#{XY=>New} end,
                State#state.corners,Terrain),
            Buried = lists:foldl(fun(Old,Acc) ->
                Key = {maps:get(tile_x,Old),maps:get(tile_y,Old)},
                [Old|Rest] = maps:get(Key,Acc),
                case Rest of [] -> maps:remove(Key,Acc); _ -> Acc#{Key=>Rest} end
            end,State#state.buried,maps:get(buried,Plan)),
            Buried1 = lists:foldl(fun(Item,Acc) ->
                Key = {maps:get(tile_x,Item),maps:get(tile_y,Item)},
                Acc#{Key=>maps:get(Key,Acc,[])++[Item]}
            end,Buried,maps:get(bury,Plan,[])),
            Walls = lists:foldl(fun({Edge,Type,Q},Acc) -> Acc#{Edge=>{Type,Q}} end,
                State#state.walls,maps:get(walls,Plan,[])),
            WallIndex = lists:foldl(fun({Edge,Type,Q},Acc) ->
                add_wall_index(Acc,Edge,{Type,Q},State#state.width,State#state.height)
            end,State#state.walls_by_chunk,maps:get(walls,Plan,[])),
            Cooldowns = lists:foldl(fun({XY,Old,New},Acc) ->
                yonder_expiry:replace(State#state.forage_expiry,XY,Old,New),Acc#{XY=>New}
            end,State#state.forage_until,maps:get(cooldowns,Plan,[])),
            State1 = put_player(State#state{corners=Corners,buried=Buried1,
                terrain_cache=invalidate_terrain(State,Terrain),
                walls=Walls,walls_by_chunk=WallIndex,forage_until=Cooldowns},Player),
            StateTrees = lists:foldl(fun
                ({Old,gone},St) -> apply_tree_removal(St,Old);
                ({_,New},St) -> apply_tree_update(St,New)
            end,State1,maps:get(trees,Plan,[])),
            State2 = apply_ground_effects(StateTrees,maps:get(ground,Plan),maps:get(events,Plan)),
            lists:foreach(fun({{X,Y},_,New}) ->
                broadcast_chunks(State2,yonder_map:chunks_for_corner(X,Y,State2#state.width,State2#state.height),
                    {corners_updated,[{X,Y,yonder_map:corner_height(New),yonder_map:corner_material(New)}]})
            end,Terrain),
            lists:foreach(fun({Edge,Type,Q}) ->
                broadcast_chunks(State2,yonder_map:chunks_for_wall(Edge,State2#state.width,State2#state.height),
                    {wall_placed,Edge,Type,Q})
            end,maps:get(walls,Plan,[])),
            %% Closing a removed container may have changed this player too.
            CurrentPlayer = maps:get(maps:get(id,Player),State2#state.players),
            {State3,_} = schedule_followup(State2,CurrentPlayer),
            {ok,maps:get(messages,Plan),State3}
    end.

do_open(State, Player, {item, Id}) ->
    State1 = settle_ground(State, Id),
    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
    case maps:get(Id, State1#state.items, undefined) of
        undefined ->
            {reply, {error, <<"Nothing there">>}, State1};
        Item ->
            open_container(State1, P1, Id, Item, true)
    end;
do_open(State, Player, {inv, Id}) ->
    {P1, Extra} = settle_player_items(Player),
    State1 = put_player(State, P1),
    case yonder_player:item_by_id(P1, Id) of
        {ok, Item} ->
            case open_container(State1, P1, Id, Item, false) of
                {reply, {ok, Msgs}, State2} ->
                    {reply, {ok, Extra ++ Msgs}, State2};
                Other ->
                    Other
            end;
        none ->
            {reply, {error, <<"No such item">>}, State1}
    end;
do_open(State, _Player, _) ->
    {reply, {error, <<"Nothing to open">>}, State}.

open_container(State, Player, Id, Item, NeedReach) ->
    case yonder_item:is_container(Item) of
        false ->
            {reply, {error, <<"That cannot be opened">>}, State};
        true ->
            InReach = (not NeedReach) orelse
                yonder_context:item_in_reach(world_view(State), Player, Item),
            case InReach of
                false ->
                    {reply, {error, <<"Too far away">>}, State};
                true ->
                    P1 = Player#{open_container => Id},
                    State1 = put_player(State, P1),
                    {reply, {ok, [container_msg(Id, Item)]}, State1}
            end
    end.

container_msg(Id, Item) ->
    {container, Id, yonder_item:display_name(Item), yonder_item:contents(Item)}.

start_bury(State, Player, Id) ->
    case yonder_player:selected_item(Player) of
        {ok, #{id := ToolId, type := shovel}} ->
            case maps:get(Id, State#state.items, undefined) of
                #{type := corpse} = Item ->
                    case yonder_context:item_in_reach(world_view(State), Player, Item) of
                        true ->
                            start_or_run(State, Player, 12, {bury, Id, ToolId});
                        false ->
                            {reply, {error, <<"Too far away">>}, State}
                    end;
                _ ->
                    {reply, {error, <<"Nothing to bury">>}, State}
            end;
        _ ->
            {reply, {error, <<"You need a shovel">>}, State}
    end.

finish_bury(State, Player, Id, ToolId) ->
    case still_shovel(Player,ToolId) of
        false -> {error,<<"Activate a shovel first">>,State};
        true ->
            case maps:get(Id,State#state.items,undefined) of
                #{type:=corpse}=Old ->
                    case yonder_context:item_in_reach(world_view(State),Player,Old) of
                        false -> {error,<<"Too far away">>,State};
                        true -> finish_bury_reachable(State,Player,Old,ToolId)
                    end;
                _ -> {error,<<"Nothing to bury">>,State}
            end
    end.

finish_bury_reachable(State,Player,Old,ToolId) ->
    case yonder_item:settle(Old,erlang:system_time(millisecond)) of
        {ok,#{type:=corpse}=Item} ->
            {ok,WearText,After} = yonder_player:apply_damage_id(Player,ToolId,?DIG_WEAR),
            Plan = yonder_economy:bury(Player,After,Old,Item),
            commit_economy(State,Plan#{messages=>[{inventory,After},
                {log,join_log(<<"You bury the corpse.">>,WearText)}]});
        gone ->
            %% Preserve corpse expiry, but publish its removal only after the
            %% cleanup commits. An expired corpse cannot consume shovel wear.
            Cleanup = (yonder_economy:bury(Player,Player,Old,Old))#{bury=>[]},
            case commit_economy(State,Cleanup) of
                {ok,_,State1} -> {error,<<"Nothing to bury">>,State1};
                Error -> Error
            end
    end.

maybe_close_container(State, Player) ->
    case maps:get(open_container, Player, none) of
        none ->
            {State, Player};
        Id ->
            case container_in_range(State, Player, Id) of
                true ->
                    {State, Player};
                false ->
                    close_player_container(State, Player, Id)
            end
    end.

container_in_range(State, Player, Id) ->
    case yonder_player:item_by_id(Player, Id) of
        {ok, _} ->
            true;
        none ->
            case maps:get(Id, State#state.items, undefined) of
                undefined ->
                    false;
                Item ->
                    yonder_context:item_in_reach(world_view(State), Player, Item)
            end
    end.

close_player_container(State, Player, Id) ->
    P1 = Player#{open_container => none},
    case maps:get(session, P1, undefined) of
        undefined -> ok;
        Sid -> yonder_session:push(Sid, {container_closed, Id})
    end,
    {put_player(State, P1), P1}.

close_container_id(State, Id) ->
    Ids = yonder_viewers:members(State#state.container_viewers, Id),
    lists:foldl(
        fun(Pid, St) ->
            case maps:get(Pid, St#state.players, undefined) of
                undefined ->
                    St;
                P ->
                    {St1, _} = close_player_container(St, P, Id),
                    St1
            end
        end,
        State,
        Ids
    ).

refresh_container_viewers(State, Id, Item) ->
    Msg = container_msg(Id, Item),
    lists:foreach(fun(Pid) ->
        case maps:get(Pid, State#state.players, undefined) of
            #{session := Sid} -> yonder_session:push(Sid, Msg);
            _ -> ok
        end
    end, yonder_viewers:members(State#state.container_viewers, Id)),
    State.

checksum_hex(Bin) when is_binary(Bin), byte_size(Bin) > 0 ->
    << <<(hex_digit(N bsr 4)), (hex_digit(N band 15))>> || <<N>> <= Bin >>;
checksum_hex(_) ->
    <<"unknown">>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + (N - 10).
