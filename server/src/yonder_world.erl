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
    is_enclosed/2
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(MOVE_SPEED, 1.0).
-define(FORAGE_CD_US, 1000000).
-define(DIG_CD_US, 500000).
-define(PLACE_RANGE, 2.0).
-define(DIG_RANGE, 1.5).
-define(MIN_HEIGHT, -200).
-define(KNAP_DAMAGE, 10).

-record(state, {
    width,
    height,
    corners,
    walls,
    items,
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

init([]) ->
    {Saved, Walls, Items} = yonder_store:load_world(),
    {W, H} = {yonder_map:width(), yonder_map:height()},
    Gen = yonder_map:generate(),
    Corners = case Saved of
        none -> Gen;
        _ -> maps:merge(Gen, Saved)
    end,
    {ok, #state{width = W, height = H, corners = Corners, walls = Walls, items = Items}}.

handle_call({join, SessionPid, Username}, _From, State) ->
    case maps:is_key(Username, State#state.names) of
        true ->
            {reply, {error, <<"Already online">>}, State};
        false ->
            Id = State#state.next_id,
            Base = yonder_player:load_or_new(Username),
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Base), maps:get(y, Base)
            )),
            Player = Base#{id => Id, session => SessionPid, username => Username, chunks => Wanted},
            erlang:monitor(process, SessionPid),
            Others = public_players(State, Id),
            Snap = snapshot(State, Others),
            Chunks = [chunk_msg(State, C) || C <- sets:to_list(Wanted)],
            Z = yonder_player:z(Player, State#state.corners),
            State1 = State#state{
                players = (State#state.players)#{Id => Player},
                names = (State#state.names)#{Username => Id},
                next_id = Id + 1
            },
            broadcast(State, {player_joined, Id, maps:get(x, Player), maps:get(y, Player),
                              Z, maps:get(yaw, Player), Username}, undefined),
            {reply, {ok, Id, Player, Snap, Chunks, Z}, State1}
    end;
handle_call({forage, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_forage(State, Player) end);
handle_call({chat, PlayerId, Text}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_chat(State, Player, Text) end);
handle_call({craft, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_craft(State, Player) end);
handle_call({drop, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_drop(State, Player) end);
handle_call({place, PlayerId, Edge}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_place(State, Player, Edge) end);
handle_call({dig, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_dig(State, Player) end);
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
            Z = yonder_player:z(P1, State#state.corners),
            broadcast(State1, {player_moved, PlayerId, maps:get(x, P1), maps:get(y, P1),
                               Z, maps:get(yaw, P1)}, undefined),
            {noreply, refresh_chunks(State1, PlayerId)}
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
            yonder_player:save(Player),
            Names = maps:remove(maps:get(username, Player), State#state.names),
            State1 = State#state{players = Players, names = Names},
            broadcast(State1, {player_left, PlayerId}, undefined),
            State1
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
    do_forage_tile(State, Player, Tx, Ty).

do_context_act(State, Player, 1, Target) ->
    Text = yonder_context:examine(world_view(State), Player, Target),
    {reply, {ok, [{log, Text}]}, State};
do_context_act(State, Player, 2, {inv, Id}) ->
    drop_item_id(State, Player, Id);
do_context_act(State, Player, 4, Target) ->
    case yonder_context:forage_tile(world_view(State), Player, Target) of
        {ok, Tx, Ty} ->
            do_forage_tile(State, Player, Tx, Ty);
        error ->
            {reply, {error, <<"Nothing to forage here">>}, State}
    end;
do_context_act(State, Player, 7, Target) ->
    case yonder_context:place_edge(world_view(State), Player, Target) of
        {ok, Edge} ->
            do_place(State, Player, Edge);
        none ->
            {reply, {error, <<"Cannot place there">>}, State}
    end;
do_context_act(State, Player, 8, {inv, Id}) ->
    do_knap(State, Player, Id);
do_context_act(State, _Player, _, _) ->
    {reply, {error, <<"Unknown action">>}, State}.

world_view(State) ->
    #{
        corners => State#state.corners,
        walls => State#state.walls,
        items => State#state.items,
        players => State#state.players,
        width => State#state.width,
        height => State#state.height
    }.

do_forage_tile(State, Player, Tx, Ty) ->
    Now = erlang:monotonic_time(microsecond),
    Last = maps:get(last_forage_us, Player),
    TooSoon = Last =/= 0 andalso Now - Last < ?FORAGE_CD_US,
    case TooSoon of
        true ->
            {reply, {error, <<"Too soon to forage">>}, State};
        false ->
            Face = yonder_map:face_material(State#state.corners, Tx, Ty),
            case yonder_map:forageable(Face) of
                false ->
                    {reply, {error, <<"Nothing to forage here">>}, State};
                true ->
                    Skill = maps:get(foraging, maps:get(skills, Player)),
                    Skill1 = yonder_craft:tick_skill(Skill),
                    Skills0 = maps:get(skills, Player),
                    P0 = Player#{
                        last_forage_us := Now,
                        skills := Skills0#{foraging := Skill1}
                    },
                    case yonder_craft:forage_find() of
                        empty ->
                            yonder_player:save(P0),
                            State1 = put_player(State, P0),
                            {reply, {ok, [{skills, P0}, {log, <<"You find nothing.">>}]}, State1};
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
                            {reply, {ok, [{inventory, P1}, {skills, P1}, {log, Text}]}, State1}
                    end
            end
    end.

do_chat(State, Player, Text) ->
    case sanitize_chat(Text) of
        error ->
            {reply, {ok, []}, State};
        {ok, Clean} ->
            Name = maps:get(username, Player),
            broadcast(State, {chat, Name, Clean}, undefined),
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
    case yonder_player:take_id(Player, Id) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, Item, P1} ->
            {Tx, Ty} = yonder_map:tile_of(maps:get(x, P1), maps:get(y, P1)),
            Ox = maps:get(x, P1) - Tx,
            Oy = maps:get(y, P1) - Ty,
            Ground = Item#{tile_x => Tx, tile_y => Ty, ox => Ox, oy => Oy},
            yonder_store:save_ground_item(Ground),
            yonder_player:save(P1),
            Items = (State#state.items)#{maps:get(id, Item) => Ground},
            State1 = put_player(State#state{items = Items}, P1),
            Text = iolist_to_binary(
                io_lib:format(
                    "You drop a ~s, QL ~.1f",
                    [yonder_item:display_name(Item), maps:get(quality, Item)]
                )
            ),
            broadcast_chunks(State1, yonder_map:chunks_for_item(Tx, Ty), {item_spawned, Ground}),
            {reply, {ok, [{inventory, P1}, {log, Text}]}, State1}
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
                                    broadcast_chunks(State1, yonder_map:chunks_for_wall(Edge),
                                                     {wall_placed, Edge, Type, Q}),
                                    {reply, {ok, [{inventory, P1}, {log, Text}]}, State1}
                            end
                    end
            end
    end.

do_dig(State, Player) ->
    Now = erlang:monotonic_time(microsecond),
    Last = maps:get(last_dig_us, Player),
    TooSoon = Last =/= 0 andalso Now - Last < ?DIG_CD_US,
    case TooSoon of
        true ->
            {reply, {error, <<"Too soon to dig">>}, State};
        false ->
            {Cx, Cy} = yonder_map:nearest_corner(maps:get(x, Player), maps:get(y, Player)),
            case yonder_map:in_range({maps:get(x, Player), maps:get(y, Player)}, {float(Cx), float(Cy)}, ?DIG_RANGE) of
                false ->
                    {reply, {error, <<"Too far from a corner">>}, State};
                true ->
                    {H, _Mat} = maps:get({Cx, Cy}, State#state.corners),
                    case H =< ?MIN_HEIGHT of
                        true ->
                            {reply, {error, <<"The ground is too low">>}, State};
                        false ->
                            {NewH, NewMat, ItemType, Corners} =
                                yonder_map:apply_dig(State#state.corners, Cx, Cy),
                            Skill = maps:get(digging, maps:get(skills, Player)),
                            Ql = yonder_craft:roll_quality(Skill),
                            Skill1 = yonder_craft:tick_skill(Skill),
                            W = yonder_item:roll_weight(ItemType),
                            Item = yonder_item:new(yonder_store:next_item_id(), ItemType, Ql, W),
                            P1 = yonder_player:add_item(Player, Item),
                            Skills1 = maps:get(skills, P1),
                            P2 = P1#{
                                last_dig_us := Now,
                                skills := Skills1#{digging := Skill1}
                            },
                            yonder_store:save_corner({Cx, Cy}, NewH, NewMat),
                            yonder_player:save(P2),
                            State1 = put_player(State#state{corners = Corners}, P2),
                            Text = iolist_to_binary(
                                io_lib:format(
                                    "You dig up 1 ~s, QL ~.1f, ~.2f kg",
                                    [yonder_item:display_name(Item), Ql, W]
                                )
                            ),
                            broadcast_chunks(
                                State1,
                                yonder_map:chunks_for_corner(Cx, Cy),
                                {corners_updated, [{Cx, Cy, NewH, NewMat}]}
                            ),
                            {reply, {ok, [{inventory, P2}, {skills, P2}, {log, Text}]}, State1}
                    end
            end
    end.

snapshot(State, Players) ->
    #{
        width => State#state.width,
        height => State#state.height,
        chunk_size => yonder_map:chunk_size(),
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

broadcast_chunks(State, Chunks, Msg) ->
    Need = sets:from_list(Chunks),
    maps:foreach(
        fun(_Id, #{session := Sid, chunks := Have}) ->
                case sets:is_disjoint(Need, Have) of
                    true -> ok;
                    false -> yonder_session:push(Sid, Msg)
                end;
           (_Id, #{session := Sid}) ->
                yonder_session:push(Sid, Msg)
        end,
        State#state.players
    ).

public_players(State, ExceptId) ->
    maps:fold(
        fun(Id, _P, Acc) when Id =:= ExceptId -> Acc;
           (_Id, P, Acc) ->
                Z = yonder_player:z(P, State#state.corners),
                Pub = yonder_player:public(P),
                [Pub#{z => Z} | Acc]
        end,
        [],
        State#state.players
    ).

broadcast(State, Msg, _Except) ->
    maps:foreach(
        fun(_Id, #{session := Sid}) ->
            yonder_session:push(Sid, Msg)
        end,
        State#state.players
    ).
