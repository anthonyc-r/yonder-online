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
    give/4
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(MOVE_SPEED, 1.0).
-define(PLACE_RANGE, 2.0).
-define(KNAP_DAMAGE, 10).
-define(DIG_WEAR, 1).

-record(state, {
    width,
    height,
    corners,
    walls,
    items,
    forage_until = #{},
    players = #{},
    names = #{},
    next_id = 1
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

init([]) ->
    {Saved, Walls, Items} = yonder_store:load_world(),
    {W, H} = {yonder_map:width(), yonder_map:height()},
    Gen = yonder_map:generate(),
    Corners = case Saved of
        none -> Gen;
        _ -> maps:merge(Gen, Saved)
    end,
    {ok, #state{
        width = W, height = H, corners = Corners, walls = Walls, items = Items,
        forage_until = yonder_store:load_forage_until()
    }}.

handle_call({join, SessionPid, Username}, _From, State) ->
    case maps:is_key(Username, State#state.names) of
        true ->
            {reply, {error, <<"Already online">>}, State};
        false ->
            Id = State#state.next_id,
            Base = yonder_player:load_or_new(Username),
            Pos = {maps:get(x, Base), maps:get(y, Base)},
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Base), maps:get(y, Base)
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
            Chunks = [chunk_msg(State, C) || C <- sets:to_list(Wanted)],
            Z = yonder_player:z(Player0, State#state.corners),
            State1 = State#state{
                players = (State#state.players)#{Id => Player0},
                names = (State#state.names)#{Username => Id},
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
            {reply, {ok, Id, Player0, Snap, Chunks, Z}, State2}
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
    {reply, yonder_map:is_enclosed(State#state.walls, Tx, Ty), State};
handle_call({give, Username, Type, Quality, Weight}, _From, State) ->
    Item = yonder_item:new(yonder_store:next_item_id(), Type, Quality, Weight),
    case maps:get(Username, State#state.names, undefined) of
        undefined ->
            P0 = yonder_player:load_or_new(Username),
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
handle_call(_Req, _From, State) ->
    {reply, {error, unknown}, State}.

handle_cast({leave, PlayerId}, State) ->
    {noreply, do_leave(State, PlayerId)};
handle_cast({move, PlayerId, Yaw, Fwd, Strafe}, State) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            {noreply, State};
        Player ->
            P1 = apply_move(Player, Yaw, Fwd, Strafe, State#state.corners),
            State1 = put_player(State, P1),
            State2 = refresh_chunks(State1, PlayerId),
            {noreply, refresh_player_aoi(State2, PlayerId)}
    end;
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', _Ref, process, Pid, _Reason}, State) ->
    Id = maps:fold(
        fun(I, #{session := S}, _Acc) when S =:= Pid -> I;
           (_, _, Acc) -> Acc
        end,
        undefined,
        State#state.players
    ),
    {noreply, do_leave(State, Id)};
handle_info({action_complete, PlayerId, Seq}, State) ->
    {noreply, complete_action(State, PlayerId, Seq)};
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
            State1 = State#state{players = Players, names = Names},
            LeftMsg = {player_left, PlayerId},
            maps:fold(
                fun(_Oid, Other, Acc) ->
                    Seen = maps:get(seen, Other, sets:new()),
                    case sets:is_element(PlayerId, Seen) of
                        true ->
                            yonder_session:push(maps:get(session, Other), LeftMsg),
                            put_player(Acc, Other#{seen := sets:del_element(PlayerId, Seen)});
                        false ->
                            Acc
                    end
                end,
                State1,
                Players
            )
    end.

%% Integrate from the previous move packet. Zero axes still refresh the clock
%% so the next press does not get a huge catch-up step.
apply_move(Player, Yaw, Fwd, Strafe, Corners) ->
    Now = erlang:monotonic_time(microsecond),
    Last = maps:get(last_move_us, Player, Now),
    Dt = min(0.1, max(0.0, (Now - Last) / 1000000.0)),
    Fn = clamp_dir(Fwd),
    Sn = clamp_dir(Strafe),
    Dx = (math:sin(Yaw) * Fn + math:cos(Yaw) * Sn) * ?MOVE_SPEED * Dt,
    Dy = (math:cos(Yaw) * Fn - math:sin(Yaw) * Sn) * ?MOVE_SPEED * Dt,
    {X1, Y1} = yonder_map:clamp_pos(maps:get(x, Player) + Dx, maps:get(y, Player) + Dy, Corners),
    Player#{x := X1, y := Y1, yaw := Yaw, last_move_us := Now}.

clamp_dir(V) when V > 0 -> 1.0;
clamp_dir(V) when V < 0 -> -1.0;
clamp_dir(_) -> 0.0.

do_forage(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(maps:get(x, Player), maps:get(y, Player)),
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
    InReach = yonder_map:tile_reach(maps:get(x, Player), maps:get(y, Player), Tx, Ty),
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
            {Tx, Ty} = yonder_map:tile_of(maps:get(x, P1), maps:get(y, P1)),
            Ox = maps:get(x, P1) - Tx,
            Oy = maps:get(y, P1) - Ty,
            Ground = Taken#{tile_x => Tx, tile_y => Ty, ox => Ox, oy => Oy},
            yonder_store:save_ground_item(Ground),
            yonder_player:save(P1),
            Items = (State#state.items)#{maps:get(id, Taken) => Ground},
            State1 = put_player(State#state{items = Items}, P1),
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
    {Cx, Cy} = yonder_map:nearest_corner(Px, Py),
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
    case yonder_map:edge_valid(Edge) of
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
                                    State1 = put_player(State#state{walls = Walls}, P1),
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
    {Tx, Ty} = yonder_map:tile_of(maps:get(x, Player), maps:get(y, Player)),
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
        water_height_cm => yonder_map:water_height_cm(),
        players => Players
    }.

chunk_msg(State, {Cx, Cy}) ->
    {Ox, Oy, Tw, Th} = yonder_map:chunk_rect(Cx, Cy),
    Walls = [
        {E, V} || {E, V} <- maps:to_list(State#state.walls),
        yonder_map:wall_in_chunk(E, {Cx, Cy})
    ],
    Items = [
        I || I <- maps:values(State#state.items),
        item_in_rect(I, Ox, Oy, Tw, Th)
    ],
    {chunk_data, #{
        x => Cx, y => Cy, ox => Ox, oy => Oy, tw => Tw, th => Th,
        corners => State#state.corners, walls => Walls, items => Items
    }}.

item_in_rect(#{tile_x := Tx, tile_y := Ty}, Ox, Oy, Tw, Th) ->
    Tx >= Ox andalso Tx < Ox + Tw andalso Ty >= Oy andalso Ty < Oy + Th.

refresh_chunks(State, PlayerId) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        Player ->
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Player), maps:get(y, Player)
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
    R = yonder_map:local_range(),
    maps:foreach(
        fun(_Id, P) ->
            case yonder_map:in_range(Pos, {maps:get(x, P), maps:get(y, P)}, R) of
                true -> yonder_session:push(maps:get(session, P), Msg);
                false -> ok
            end
        end,
        State#state.players
    ).

nearby_player_ids(State, Pos, ExceptId) ->
    R = yonder_map:local_range(),
    maps:fold(
        fun(Id, _P, Acc) when Id =:= ExceptId -> Acc;
           (Id, P, Acc) ->
                case yonder_map:in_range(Pos, {maps:get(x, P), maps:get(y, P)}, R) of
                    true -> [Id | Acc];
                    false -> Acc
                end
        end,
        [],
        State#state.players
    ).

public_with_z(State, Id) ->
    P = maps:get(Id, State#state.players),
    Z = yonder_player:z(P, State#state.corners),
    (yonder_player:public(P))#{z => Z}.

refresh_player_aoi(State, MoverId) ->
    case maps:get(MoverId, State#state.players, undefined) of
        undefined ->
            State;
        Mover ->
            R = yonder_map:local_range(),
            MPos = {maps:get(x, Mover), maps:get(y, Mover)},
            MZ = yonder_player:z(Mover, State#state.corners),
            OldSeen = maps:get(seen, Mover, sets:new()),
            MovedMsg = {player_moved, MoverId, maps:get(x, Mover), maps:get(y, Mover),
                        MZ, maps:get(yaw, Mover)},
            JoinMover = {player_joined, MoverId, maps:get(x, Mover), maps:get(y, Mover),
                         MZ, maps:get(yaw, Mover), maps:get(username, Mover)},
            {NewSeen, State1} = maps:fold(
                fun(Oid, _Other, Acc) when Oid =:= MoverId ->
                        Acc;
                   (Oid, _Other0, {SeenAcc, StAcc}) ->
                        %% Re-read Other from StAcc in case earlier iterations updated seen.
                        Other = maps:get(Oid, StAcc#state.players),
                        OPos = {maps:get(x, Other), maps:get(y, Other)},
                        InRange = yonder_map:in_range(MPos, OPos, R),
                        WasIn = sets:is_element(Oid, OldSeen),
                        OSid = maps:get(session, Other),
                        MSid = maps:get(session, Mover),
                        case {InRange, WasIn} of
                            {true, false} ->
                                OZ = yonder_player:z(Other, StAcc#state.corners),
                                JoinOther = {player_joined, Oid, maps:get(x, Other),
                                             maps:get(y, Other), OZ, maps:get(yaw, Other),
                                             maps:get(username, Other)},
                                yonder_session:push(OSid, JoinMover),
                                yonder_session:push(MSid, JoinOther),
                                OSeen1 = sets:add_element(MoverId, maps:get(seen, Other, sets:new())),
                                St1 = put_player(StAcc, Other#{seen := OSeen1}),
                                {sets:add_element(Oid, SeenAcc), St1};
                            {true, true} ->
                                yonder_session:push(OSid, MovedMsg),
                                {sets:add_element(Oid, SeenAcc), StAcc};
                            {false, true} ->
                                yonder_session:push(OSid, {player_left, MoverId}),
                                yonder_session:push(MSid, {player_left, Oid}),
                                OSeen1 = sets:del_element(MoverId, maps:get(seen, Other, sets:new())),
                                St1 = put_player(StAcc, Other#{seen := OSeen1}),
                                {SeenAcc, St1};
                            {false, false} ->
                                {SeenAcc, StAcc}
                        end
                end,
                {sets:new(), State},
                State#state.players
            ),
            %% Echo authoritative pose to the mover for client prediction reconcile.
            yonder_session:push(maps:get(session, Mover), MovedMsg),
            Mover1 = maps:get(MoverId, State1#state.players),
            put_player(State1, Mover1#{seen := NewSeen})
    end.