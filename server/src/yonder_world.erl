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
    next_id = 1,
    climate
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
    Path = yonder_map:map_path(),
    case yonder_map:load(Path) of
        {ok, #{width := W, height := H, spawn := {Sx, Sy, _Yaw}, corners := Base} = Loaded} ->
            {Saved, Walls, Items} = yonder_store:load_world(),
            Corners = overlay_corners(Base, Saved, W, H),
            BaseTrees = maps:get(trees, Loaded, #{}),
            Trees = overlay_trees(BaseTrees, yonder_store:load_tree_overlays(), W, H),
            MaxTree = maps:fold(fun(Id, _, Acc) -> max(Id, Acc) end, 0, Trees),
            yonder_store:ensure_next_tree_id(MaxTree),
            Digest = maps:get(checksum, Loaded, <<>>),
            Hex = checksum_hex(Digest),
            logger:info("loaded map ~s ~Bx~B spawn=(~.2f,~.2f) trees=~B sha256=~s",
                        [Path, W, H, Sx, Sy, maps:size(Trees), Hex]),
            erlang:send_after(yonder_climate:tick_ms(), self(), climate_tick),
            {ok, #state{
                width = W, height = H, spawn_x = Sx, spawn_y = Sy,
                corners = Corners, walls = Walls, items = Items, trees = Trees,
                forage_until = yonder_store:load_forage_until(),
                aoi = yonder_aoi:new(),
                walls_by_chunk = index_walls(Walls, W, H),
                items_by_chunk = index_items(Items),
                trees_by_chunk = index_trees(Trees),
                tree_at = yonder_map:index_trees_by_tile(Trees),
                tree_occupancy = yonder_map:tree_occupancy(Trees, W, H),
                climate = yonder_climate:new(W, H)
            }};
        {error, Reason} ->
            {stop, {map_load_failed, Path, Reason}}
    end.

handle_call({join, SessionPid, Username}, _From, State) ->
    case maps:is_key(Username, State#state.names) of
        true ->
            {reply, {error, <<"Already online">>}, State};
        false ->
            Id = State#state.next_id,
            Spawn = {State#state.spawn_x, State#state.spawn_y},
            Base0 = yonder_player:load_or_new(Username, Spawn),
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
            Player0 = Base#{
                id => Id,
                session => SessionPid,
                username => Username,
                chunks => Wanted,
                seen => sets:from_list(NearbyIds)
            },
            erlang:monitor(process, SessionPid),
            NearbyPubs = [public_with_z(State, Oid) || Oid <- NearbyIds],
            Snap = snapshot(State, NearbyPubs),
            Distant = yonder_map:distant_grid(
                State#state.corners, State#state.width, State#state.height
            ),
            Distant1 = Distant#{tree_occupancy => State#state.tree_occupancy},
            Chunks = [chunk_msg(State, C) || C <- sets:to_list(Wanted)],
            Z = yonder_player:z(
                Player0, State#state.corners, State#state.width, State#state.height
            ),
            Climate = yonder_climate:msg(State#state.climate),
            State1 = State#state{
                players = (State#state.players)#{Id => Player0},
                names = (State#state.names)#{Username => Id},
                sessions = (State#state.sessions)#{SessionPid => Id},
                aoi = yonder_aoi:insert(
                    State#state.aoi, Id, maps:get(x, Player0), maps:get(y, Player0)
                ),
                next_id = Id + 1
            },
            JoinMsg = {player_joined, Id, maps:get(x, Player0), maps:get(y, Player0),
                       Z, maps:get(yaw, Player0), Username},
            State2 = lists:foldl(
                fun(Oid, Acc) ->
                    Other = maps:get(Oid, Acc#state.players),
                    yonder_session:push(maps:get(session, Other), JoinMsg),
                    Seen1 = sets:add_element(Id, maps:get(seen, Other, sets:new())),
                    put_player(Acc, Other#{seen := Seen1})
                end,
                State1,
                NearbyIds
            ),
            {reply, {ok, Id, Player0, Snap, Distant1, Climate, Chunks, Z}, State2}
    end;
handle_call({forage, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_forage(State, Player) end);
handle_call({chat, PlayerId, Text}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_chat(State, Player, Text) end);
handle_call({craft, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_craft(State, Player) end)
    end);
handle_call({drop, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_drop(State, Player) end)
    end);
handle_call({place, PlayerId, Edge}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_place(State, Player, Edge) end)
    end);
handle_call({dig, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_dig(State, Player) end)
    end);
handle_call({select, PlayerId, Slot}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        P1 = yonder_player:select(Player, Slot),
        yonder_player:save(P1),
        State1 = put_player(State, P1),
        {reply, {ok, [{inventory, P1}]}, State1}
    end);
handle_call({context_query, PlayerId, Token, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        Acts = yonder_context:actions(world_view(State), Player, Target),
        {reply, {ok, [{context_menu, Token, Acts}]}, State}
    end);
handle_call({context_act, PlayerId, Act, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        do_context_act(State, Player, Act, Target)
    end);
handle_call({enclosed, Tx, Ty}, _From, State) ->
    {reply, yonder_map:is_enclosed(
        State#state.walls, Tx, Ty, State#state.width, State#state.height
    ), State};
handle_call({give, Username, Type, Quality, Weight}, _From, State) ->
    Item = yonder_item:new(yonder_store:next_item_id(), Type, Quality, Weight),
    case maps:get(Username, State#state.names, undefined) of
        undefined ->
            P0 = yonder_player:load_or_new(
                Username, {State#state.spawn_x, State#state.spawn_y}
            ),
            P1 = yonder_player:add_item(P0, Item),
            yonder_player:save(P1),
            {reply, {ok, offline, Item}, State};
        Id ->
            Player = maps:get(Id, State#state.players),
            P1 = yonder_player:add_item(Player, Item),
            yonder_player:save(P1),
            State1 = put_player(State, P1),
            Sid = maps:get(session, P1),
            yonder_session:push(Sid, {inventory, P1}),
            Text = iolist_to_binary(
                io_lib:format(
                    "You are given a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Item), maps:get(quality, Item),
                     yonder_item:weight(Item)]
                )
            ),
            yonder_session:push(Sid, {log, Text}),
            {reply, {ok, Item}, State1}
    end;
handle_call({set_hour, Hour}, _From, State) ->
    Clim = yonder_climate:set_hour(State#state.climate, Hour),
    Msg = yonder_climate:msg(Clim),
    broadcast_all(State, Msg),
    {reply, ok, State#state{climate = Clim}};
handle_call({set_date, Year, Month, Day}, _From, State) ->
    Clim = yonder_climate:set_date(State#state.climate, Year, Month, Day),
    Msg = yonder_climate:msg(Clim),
    broadcast_all(State, Msg),
    {reply, yonder_climate:calendar(Clim), State#state{climate = Clim}};
handle_call({set_moon, Spec}, _From, State) ->
    Clim = yonder_climate:set_moon(State#state.climate, Spec),
    Msg = yonder_climate:msg(Clim),
    broadcast_all(State, Msg),
    {reply, yonder_climate:calendar(Clim), State#state{climate = Clim}};
handle_call({set_weather, Kind, Intensity}, _From, State) ->
    Clim = yonder_climate:set_weather(State#state.climate, Kind, Intensity),
    Msg = yonder_climate:msg(Clim),
    broadcast_all(State, Msg),
    {reply, ok, State#state{climate = Clim}};
handle_call({put_weather, Username, Kind, Radius, Intensity}, _From, State) ->
    {X, Y} = debug_player_xy(State, Username),
    Clim = yonder_climate:put_front(State#state.climate, Kind, X, Y, Radius, Intensity),
    Msg = yonder_climate:msg(Clim),
    broadcast_all(State, Msg),
    {reply, {ok, X, Y, Radius, Intensity}, State#state{climate = Clim}};
handle_call(_Req, _From, State) ->
    {reply, {error, unknown}, State}.

handle_cast({leave, PlayerId}, State) ->
    {noreply, do_leave(State, PlayerId)};
handle_cast({move, PlayerId, Yaw, Fwd, Strafe}, State) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            {noreply, State};
        Player ->
            X0 = maps:get(x, Player),
            Y0 = maps:get(y, Player),
            P1 = apply_move(Player, Yaw, Fwd, Strafe, State),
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
            {noreply, refresh_player_aoi(State3, PlayerId)}
    end;
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', _Ref, process, Pid, _Reason}, State) ->
    {noreply, do_leave(State, maps:get(Pid, State#state.sessions, undefined))};
handle_info({action_complete, PlayerId, Seq}, State) ->
    {noreply, complete_action(State, PlayerId, Seq)};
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

with_player(State, PlayerId, Fun) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined -> {reply, {error, <<"Not in world">>}, State};
        Player -> Fun(Player)
    end.

put_player(State, #{id := Id, username := Name} = Player) ->
    State#state{
        players = (State#state.players)#{Id => Player},
        names = (State#state.names)#{Name => Id}
    }.

debug_player_xy(State, Username) ->
    case maps:get(Username, State#state.names, undefined) of
        undefined ->
            P = yonder_player:load_or_new(
                Username, {State#state.spawn_x, State#state.spawn_y}
            ),
            {maps:get(x, P), maps:get(y, P)};
        Id ->
            P = maps:get(Id, State#state.players),
            {maps:get(x, P), maps:get(y, P)}
    end.

do_leave(State, undefined) ->
    State;
do_leave(State, PlayerId) ->
    case maps:take(PlayerId, State#state.players) of
        error ->
            State;
        {Player, Players} ->
            cancel_busy(Player),
            yonder_player:save(Player),
            Names = maps:remove(maps:get(username, Player), State#state.names),
            Sessions = maps:remove(maps:get(session, Player), State#state.sessions),
            Aoi = yonder_aoi:delete(
                State#state.aoi, PlayerId, maps:get(x, Player), maps:get(y, Player)
            ),
            State1 = State#state{
                players = Players, names = Names, sessions = Sessions, aoi = Aoi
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

%% Integrate from the previous move packet. Zero axes still refresh the clock
%% so the next press does not get a huge catch-up step.
apply_move(Player, Yaw, Fwd, Strafe, State) ->
    Now = erlang:monotonic_time(microsecond),
    Last = maps:get(last_move_us, Player, Now),
    Dt = min(0.1, max(0.0, (Now - Last) / 1000000.0)),
    Fn = clamp_dir(Fwd),
    Sn = clamp_dir(Strafe),
    Dx = (math:sin(Yaw) * Fn + math:cos(Yaw) * Sn) * ?MOVE_SPEED * Dt,
    Dy = (math:cos(Yaw) * Fn - math:sin(Yaw) * Sn) * ?MOVE_SPEED * Dt,
    {X1, Y1} = yonder_map:clamp_pos(
        maps:get(x, Player) + Dx, maps:get(y, Player) + Dy,
        State#state.width, State#state.height
    ),
    Player#{x := X1, y := Y1, yaw := Yaw, last_move_us := Now}.

clamp_dir(V) when V > 0 -> 1.0;
clamp_dir(V) when V < 0 -> -1.0;
clamp_dir(_) -> 0.0.

do_forage(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    start_forage(State, Player, Tx, Ty).

do_context_act(State, Player, 1, Target) ->
    Text = yonder_context:examine(world_view(State), Player, Target),
    {reply, {ok, [{log, Text}]}, State};
do_context_act(State, Player, 2, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> drop_item_id(State, Player, Id) end);
do_context_act(State, Player, 3, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_combine(State, Player, Id) end);
do_context_act(State, Player, 4, Target) ->
    case yonder_context:forage_tile(world_view(State), Player, Target) of
        {ok, Tx, Ty} ->
            start_forage(State, Player, Tx, Ty);
        error ->
            {reply, {error, <<"Nothing to forage here">>}, State}
    end;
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
    Seq = maps:get(action_seq, Player, 0) + 1,
    Id = maps:get(id, Player),
    Ref = erlang:send_after(Ms, self(), {action_complete, Id, Seq}),
    P1 = Player#{
        busy => #{seq => Seq, action_id => Act, job => Job, ref => Ref},
        action_seq => Seq
    },
    Label = yonder_context:action_label(Act),
    {reply, {ok, [{action_started, Act, Ms, Label}]}, put_player(State, P1)}.

complete_action(State, PlayerId, Seq) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        #{busy := #{seq := Seq, job := Job, action_id := Act}} = Player ->
            P1 = Player#{busy := none},
            State1 = put_player(State, P1),
            {Status, Msgs, State2} = case run_job(State1, P1, Job) of
                {ok, M, S} -> {0, M, S};
                {error, Reason, S} -> {1, [{error, Reason}], S}
            end,
            case maps:get(PlayerId, State2#state.players, undefined) of
                #{session := Sid} ->
                    yonder_session:push(Sid, {action_done, Act, Status}),
                    lists:foreach(fun(M) -> yonder_session:push(Sid, M) end, Msgs);
                _ ->
                    ok
            end,
            State2;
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
    finish_dig(State, Player, Tx, Ty, ToolId).

start_forage(State, Player, Tx, Ty) ->
    Face = yonder_map:face_material(State#state.corners, Tx, Ty),
    case maps:get(busy, Player, none) of
        none ->
            case yonder_map:forageable(Face) of
                false ->
                    {reply, {error, <<"Nothing to forage here">>}, State};
                true ->
                    case yonder_context:exhausted(world_view(State), Tx, Ty) of
                        true ->
                            {reply, {error, <<"This area is exhausted">>}, State};
                        false ->
                            start_or_run(exhaust_tile(State, Tx, Ty), Player, 4, {forage_tile, Tx, Ty})
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

exhaust_tile(State, Tx, Ty) ->
    case yonder_context:exhaust_ms() of
        Ms when is_integer(Ms), Ms > 0 ->
            Until = erlang:system_time(millisecond) + Ms,
            yonder_store:save_forage_exhaust({Tx, Ty}, Until),
            State#state{forage_until = (State#state.forage_until)#{{Tx, Ty} => Until}};
        _ ->
            State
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
                    yonder_player:save(P0),
                    State1 = put_player(State, P0),
                    {ok, [{skills, P0}, {log, <<"You find nothing.">>}], State1};
                Type ->
                    Ql = yonder_craft:roll_quality(Skill),
                    W = yonder_item:roll_weight(Type),
                    Item = yonder_item:new(yonder_store:next_item_id(), Type, Ql, W),
                    P1 = yonder_player:add_item(P0, Item),
                    yonder_player:save(P1),
                    State1 = put_player(State, P1),
                    Text = iolist_to_binary(
                        io_lib:format(
                            "You forage a ~s, QL ~.1f, ~.2f kg",
                            [yonder_item:display_name(Item), Ql, W]
                        )
                    ),
                    {ok, [{inventory, P1}, {skills, P1}, {log, Text}], State1}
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
            P1 = yonder_player:clamp_selected(Player#{
                inventory := Remaining ++ [Item],
                skills := Skills1#{carpentry := Carp1}
            }),
            yonder_player:save(P1),
            State1 = put_player(State, P1),
            Text = iolist_to_binary(
                io_lib:format("You craft a wooden wall, QL ~.1f", [WallQl])
            ),
            {reply, {ok, [{inventory, P1}, {skills, P1}, {log, Text}]}, State1}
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
    case yonder_player:take_id(Player, maps:get(id, Item)) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, Taken, P1} ->
            {Tx, Ty} = yonder_map:tile_of(
                maps:get(x, P1), maps:get(y, P1),
                State#state.width, State#state.height
            ),
            Ox = maps:get(x, P1) - Tx,
            Oy = maps:get(y, P1) - Ty,
            Ground = Taken#{tile_x => Tx, tile_y => Ty, ox => Ox, oy => Oy},
            yonder_store:save_ground_item(Ground),
            yonder_player:save(P1),
            ItemId = maps:get(id, Taken),
            Items = (State#state.items)#{ItemId => Ground},
            State1 = put_player(
                State#state{
                    items = Items,
                    items_by_chunk = add_item_index(State#state.items_by_chunk, ItemId, Ground)
                },
                P1
            ),
            Text = iolist_to_binary(
                io_lib:format(
                    "You drop a ~s, QL ~.1f",
                    [yonder_item:display_name(Taken), maps:get(quality, Taken)]
                )
            ),
            broadcast_local(State1, {Tx + 0.5, Ty + 0.5}, {item_spawned, Ground}),
            {reply, {ok, [{inventory, P1}, {log, Text}]}, State1}
    end.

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
                    {NewH, NewMat, Corners} =
                        yonder_map:apply_fill(State#state.corners, Cx, Cy, Mat, N),
                    yonder_store:save_corner({Cx, Cy}, maps:get({Cx, Cy}, Corners)),
                    yonder_player:save(P1),
                    State1 = put_player(State#state{corners = Corners}, P1),
                    Text = iolist_to_binary(
                        io_lib:format(
                            "You dump ~.2f kg of ~s, raising the ground.",
                            [UsedKg, yonder:item_name(Mat)]
                        )
                    ),
                    broadcast_local(
                        State1,
                        {float(Cx), float(Cy)},
                        {corners_updated, [{Cx, Cy, NewH, NewMat}]}
                    ),
                    {reply, {ok, [{inventory, P1}, {log, Text}]}, State1}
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
                            yonder_player:save(P2),
                            State1 = put_player(State, P2),
                            {ok, Item} = yonder_player:item_by_id(P2, maps:get(id, Keep)),
                            Text = iolist_to_binary(
                                io_lib:format(
                                    "You combine them into a ~s, QL ~.1f, ~.2f kg.",
                                    [yonder_item:display_name(Item), maps:get(quality, Item),
                                     yonder_item:weight(Item)]
                                )
                            ),
                            {reply, {ok, [{inventory, P2}, {log, Text}]}, State1}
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
                    yonder_player:save(P4),
                    State1 = put_player(State, P4),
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
                    {reply, {ok, [{inventory, P4}, {skills, P4}, {log, Text}]}, State1}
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
            yonder_player:save(P3),
            State1 = put_player(State, P3),
            Text0 = iolist_to_binary(
                io_lib:format(
                    "You create a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Item), maps:get(quality, Item),
                     yonder_item:weight(Item)]
                )
            ),
            {ok, [{inventory, P3}, {skills, P3}, {log, join_log(Text0, WearText)}], State1};
        {ok, fail, P1, Meta} ->
            {ok, WearText, P2} = wear_tool(P1, ToolId, Meta),
            yonder_player:save(P2),
            State1 = put_player(State, P2),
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
            {ok, [{inventory, P2}, {skills, P2}, {log, join_log(Text0, WearText)}], State1}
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
                                    yonder_store:save_wall(Edge, Type, Q),
                                    yonder_player:save(P1),
                                    Walls = (State#state.walls)#{Edge => {Type, Q}},
                                    State1 = put_player(
                                        State#state{
                                            walls = Walls,
                                            walls_by_chunk = add_wall_index(
                                                State#state.walls_by_chunk, Edge, {Type, Q},
                                                State#state.width, State#state.height
                                            )
                                        },
                                        P1
                                    ),
                                    Text = iolist_to_binary(
                                        io_lib:format("You place a wooden wall, QL ~.1f", [Q])
                                    ),
                                    broadcast_local(State1, {Mx, My},
                                                    {wall_placed, Edge, Type, Q}),
                                    {reply, {ok, [{inventory, P1}, {log, Text}]}, State1}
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

apply_finished_dig(State, Player, Tx, Ty, ToolId) ->
    Px = maps:get(x, Player),
    Py = maps:get(y, Player),
    {ok, {Cx, Cy}} = yonder_map:open_dig_corner(State#state.corners, Px, Py, Tx, Ty),
    {NewH, NewMat, ItemType, Corners} =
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
    yonder_store:save_corner({Cx, Cy}, maps:get({Cx, Cy}, Corners)),
    yonder_player:save(P3),
    State1 = put_player(State#state{corners = Corners}, P3),
    Text0 = iolist_to_binary(
        io_lib:format(
            "You dig up ~.2f kg of ~s, QL ~.1f.",
            [W, yonder_item:display_name(Item), Ql]
        )
    ),
    broadcast_local(
        State1,
        {float(Cx), float(Cy)},
        {corners_updated, [{Cx, Cy, NewH, NewMat}]}
    ),
    {ok, [{inventory, P3}, {skills, P3}, {log, join_log(Text0, WearText)}], State1}.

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
    {chunk_data, #{
        x => Cx, y => Cy, tw => Tw, th => Th,
        corners => yonder_map:chunk_corners(State#state.corners, Ox, Oy, Tw, Th),
        walls => Walls, items => Items, trees => Trees
    }}.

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
            lists:foreach(
                fun(C) -> yonder_session:push(Sid, chunk_msg(State, C)) end,
                sets:to_list(sets:subtract(Wanted, Have))
            ),
            lists:foreach(
                fun({Cx, Cy}) -> yonder_session:push(Sid, {chunk_unload, Cx, Cy}) end,
                sets:to_list(sets:subtract(Have, Wanted))
            ),
            put_player(State, Player#{chunks := Wanted})
    end.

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
    case maps:get(MoverId, State#state.players, undefined) of
        undefined ->
            State;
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
            lists:foreach(
                fun(Oid) ->
                    case maps:get(Oid, State1#state.players, undefined) of
                        #{session := OSid} ->
                            yonder_session:push(OSid, MovedMsg);
                        _ ->
                            ok
                    end
                end,
                Stayed
            ),
            State2 = lists:foldl(
                fun(Oid, Acc) -> aoi_exit(Acc, MoverId, MSid, Oid) end,
                State1,
                Left
            ),
            %% Echo authoritative pose to the mover for client prediction reconcile.
            yonder_session:push(MSid, MovedMsg),
            Mover1 = maps:get(MoverId, State2#state.players),
            put_player(State2, Mover1#{seen := NearbySet})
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

overlay_trees(Base, Overlays, W, H) ->
    ByTile0 = yonder_map:index_trees_by_tile(Base),
    {Trees, _} = maps:fold(
        fun(Id, gone, {Trees, ByTile}) ->
                vacate_tree(Id, Trees, ByTile);
           (Id, #{tile_x := Tx, tile_y := Ty} = T, {Trees, ByTile})
             when is_integer(Tx), is_integer(Ty), Tx >= 0, Ty >= 0, Tx < W, Ty < H ->
                Occupant = maps:get({Tx, Ty}, ByTile, undefined),
                case Occupant of
                    undefined ->
                        {Trees1, ByTile1} = vacate_tree(Id, Trees, ByTile),
                        {Trees1#{Id => T}, ByTile1#{{Tx, Ty} => Id}};
                    Id ->
                        {Trees#{Id => T}, ByTile};
                    _Other ->
                        logger:warning(
                            "dropping saved tree ~p: tile (~B,~B) occupied",
                            [Id, Tx, Ty]
                        ),
                        {Trees, ByTile}
                end;
           (Id, _T, Acc) ->
                logger:warning("dropping out-of-bounds saved tree ~p", [Id]),
                Acc
        end,
        {Base, ByTile0},
        Overlays
    ),
    Trees.

vacate_tree(Id, Trees, ByTile) ->
    case maps:take(Id, Trees) of
        {#{tile_x := Tx, tile_y := Ty}, Trees1} ->
            {Trees1, maps:remove({Tx, Ty}, ByTile)};
        error ->
            {Trees, ByTile}
    end.

overlay_corners(Base, none, _W, _H) ->
    Base;
overlay_corners(Base, Saved, W, H) ->
    maps:fold(
        fun({X, Y} = K, V, Acc) when is_integer(X), is_integer(Y),
                                     X >= 0, Y >= 0, X =< W, Y =< H ->
                Acc#{K => V};
           (K, _V, Acc) ->
                logger:warning("dropping out-of-bounds saved corner ~p", [K]),
                Acc
        end,
        Base,
        Saved
    ).

checksum_hex(Bin) when is_binary(Bin), byte_size(Bin) > 0 ->
    << <<(hex_digit(N bsr 4)), (hex_digit(N band 15))>> || <<N>> <= Bin >>;
checksum_hex(_) ->
    <<"unknown">>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + (N - 10).