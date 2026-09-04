-module(yonder_map).

-export([
    width/0,
    height/0,
    generate/0,
    generated_rock_cm/2,
    corner_height/1,
    corner_material/1,
    corner_rock/1,
    face_material/3,
    nearest_corner/2,
    height_at/3,
    edge_midpoint/1,
    nearest_edge/3,
    dist2/2,
    in_range/3,
    clamp_pos/3,
    is_enclosed/3,
    tile_of/2,
    forageable/1,
    tile_in_map/2,
    tile_reach/4,
    diggable/1,
    fillable/1,
    dig_item_type/1,
    dig_kg/0,
    height_step_cm/0,
    min_height_cm/0,
    max_height_cm/0,
    apply_dig/3,
    apply_fill/5,
    tile_nearest_corner/4,
    open_dig_corner/5,
    fill_units/2,
    edge_valid/1,
    can_place/2,
    chunk_size/0,
    water_height_cm/0,
    underwater/1,
    interest_radius/0,
    chunk_of/2,
    chunk_rect/2,
    interest_chunks/2,
    wall_in_chunk/2,
    chunks_for_corner/2,
    chunks_for_wall/1,
    chunks_for_item/2,
    local_range/0,
    aoi_cell_size/0,
    aoi_cell/2,
    aoi_cells_near/2
]).

-define(WIDTH, 512).
-define(HEIGHT, 512).
-define(CHUNK, 32).
-define(INTEREST, 4).
-define(LOCAL_RANGE, 25.0).
-define(MIN_H, -200).
-define(MAX_H, 800).
-define(STEP_H, 10).
-define(DIG_KG, 20.0).
%% Sea level. A corner is wet iff its height is strictly below this.
%% Equal height is dry. Current sine terrain sits roughly 68–172 cm.
-define(WATER_H, 90).

width() -> ?WIDTH.
height() -> ?HEIGHT.
chunk_size() -> ?CHUNK.
water_height_cm() -> ?WATER_H.
underwater(HeightCm) when is_integer(HeightCm) ->
    HeightCm < ?WATER_H.
interest_radius() -> ?INTEREST.
local_range() -> ?LOCAL_RANGE.
%% Integer cell edge matching local AOI so a 3×3 neighbourhood covers
%% every player who could be in Euclidean range (and a few who are not).
aoi_cell_size() -> trunc(?LOCAL_RANGE).

generate() ->
    maps:from_list([
        {{X, Y}, generate_corner(X, Y)}
     || X <- lists:seq(0, ?WIDTH),
        Y <- lists:seq(0, ?HEIGHT)
    ]).

%% Surface height from the gentle sine roll; rock sits 10–40 cm below
%% except on hash outcrops, which are already on the rock layer.
generate_corner(X, Y) ->
    Surface = height_cm(X, Y),
    case material(X, Y) of
        rock ->
            {Surface, rock, Surface};
        Mat ->
            Soil = 10 + erlang:phash2({X, Y, yonder_soil}, 31),
            RockH = max(?MIN_H, Surface - Soil),
            {Surface, Mat, RockH}
    end.

generated_rock_cm(X, Y) ->
    {_, _, RockH} = generate_corner(X, Y),
    RockH.

height_cm(X, Y) ->
    A = math:sin(X * 0.35) * math:cos(Y * 0.28) * 40.0,
    B = math:sin((X + Y) * 0.18) * 12.0,
    round(120.0 + A + B).

material(X, Y) ->
    R = erlang:phash2({X, Y, yonder}, 100),
    if
        R < 8 -> sand;
        R < 14 -> peat;
        R < 20 -> rock;
        R < 32 -> dirt;
        true -> grass
    end.

%% 3-tuple is canonical: {HeightCm, Material, RockHeightCm}.
%% 2-tuples are accepted in tests: rock is already on the layer; soil can
%% be dug to MIN_H.
corner_height({H, _, _}) -> H;
corner_height({H, _}) -> H.

corner_material({_, M, _}) -> M;
corner_material({_, M}) -> M.

corner_rock({_, _, R}) -> R;
corner_rock({H, rock}) -> H;
corner_rock({_H, _}) -> ?MIN_H.

face_material(Corners, Tx, Ty) ->
    SW = corner_material(maps:get({Tx, Ty}, Corners)),
    SE = corner_material(maps:get({Tx + 1, Ty}, Corners)),
    NW = corner_material(maps:get({Tx, Ty + 1}, Corners)),
    NE = corner_material(maps:get({Tx + 1, Ty + 1}, Corners)),
    majority(NW, SW, SE, NE).

majority(A, B, C, D) ->
    Counts = count_mats([A, B, C, D], #{}),
    {BestMat, BestN} = maps:fold(
        fun(M, N, {AccM, AccN}) ->
            if N > AccN -> {M, N};
               true -> {AccM, AccN}
            end
        end,
        {A, 0},
        Counts
    ),
    Ties = [M || {M, N} <- maps:to_list(Counts), N =:= BestN],
    case Ties of
        [_] -> BestMat;
        _ -> A
    end.

count_mats([], Acc) ->
    Acc;
count_mats([M | Rest], Acc) ->
    count_mats(Rest, maps:update_with(M, fun(N) -> N + 1 end, 1, Acc)).

nearest_corner(X, Y) ->
    {Cx, Cy} = {round(X), round(Y)},
    W = ?WIDTH,
    H = ?HEIGHT,
    {max(0, min(W, Cx)), max(0, min(H, Cy))}.

tile_of(X, Y) ->
    Tx = trunc(math:floor(X)),
    Ty = trunc(math:floor(Y)),
    {max(0, min(?WIDTH - 1, Tx)), max(0, min(?HEIGHT - 1, Ty))}.

tile_in_map(Tx, Ty) when Tx >= 0, Ty >= 0, Tx < ?WIDTH, Ty < ?HEIGHT ->
    true;
tile_in_map(_, _) ->
    false.

tile_reach(Px, Py, Tx, Ty) ->
    {Sx, Sy} = tile_of(Px, Py),
    max(abs(Tx - Sx), abs(Ty - Sy)) =< 1.

height_at(Corners, X, Y) ->
    {Tx, Ty} = tile_of(X, Y),
    Ox = max(0.0, min(1.0, X - Tx)),
    Oy = max(0.0, min(1.0, Y - Ty)),
    H00 = corner_height(maps:get({Tx, Ty}, Corners)),
    H10 = corner_height(maps:get({Tx + 1, Ty}, Corners)),
    H01 = corner_height(maps:get({Tx, Ty + 1}, Corners)),
    H11 = corner_height(maps:get({Tx + 1, Ty + 1}, Corners)),
    H0 = H00 * (1.0 - Ox) + H10 * Ox,
    H1 = H01 * (1.0 - Ox) + H11 * Ox,
    ((H0 * (1.0 - Oy) + H1 * Oy) / 100.0).

edge_midpoint({h, X, Y}) ->
    {X + 0.5, float(Y)};
edge_midpoint({v, X, Y}) ->
    {float(X), Y + 0.5}.

nearest_edge(X, Y, Yaw) ->
    LookX = X + math:sin(Yaw) * 0.6,
    LookY = Y + math:cos(Yaw) * 0.6,
    {Tx, Ty} = tile_of(LookX, LookY),
    Candidates = [
        {h, Tx, Ty},
        {h, Tx, Ty + 1},
        {v, Tx, Ty},
        {v, Tx + 1, Ty}
    ],
    {Edge, _} = lists:foldl(
        fun(E, {Best, BestD}) ->
            {Mx, My} = edge_midpoint(E),
            D = dist2({LookX, LookY}, {Mx, My}),
            if D < BestD -> {E, D};
               true -> {Best, BestD}
            end
        end,
        {hd(Candidates), 1.0e9},
        Candidates
    ),
    Edge.

dist2({X1, Y1}, {X2, Y2}) ->
    Dx = X1 - X2,
    Dy = Y1 - Y2,
    Dx * Dx + Dy * Dy.

in_range(PosA, PosB, Range) ->
    dist2(PosA, PosB) =< Range * Range.

clamp_pos(X, Y, _Corners) ->
    MaxX = float(?WIDTH) - 0.05,
    MaxY = float(?HEIGHT) - 0.05,
    {max(0.05, min(MaxX, X)), max(0.05, min(MaxY, Y))}.

%% Slice: sticks and rocks can be foraged from grass.
forageable(grass) -> true;
forageable(_) -> false.

diggable(rock) -> false;
diggable(_) -> true.

fillable(dirt) -> true;
fillable(sand) -> true;
fillable(peat) -> true;
fillable(_) -> false.

dig_kg() -> ?DIG_KG.
height_step_cm() -> ?STEP_H.
min_height_cm() -> ?MIN_H.
max_height_cm() -> ?MAX_H.

dig_item_type(grass) -> dirt;
dig_item_type(dirt) -> dirt;
dig_item_type(sand) -> sand;
dig_item_type(peat) -> peat;
dig_item_type(rock) -> rock.

tile_corners(Tx, Ty) ->
    [{Tx, Ty}, {Tx + 1, Ty}, {Tx, Ty + 1}, {Tx + 1, Ty + 1}].

%% Closest of a tile's four corners to (Px, Py).
tile_nearest_corner(Px, Py, Tx, Ty) ->
    closest_xy(Px, Py, tile_corners(Tx, Ty)).

%% The nearest corner of the tile, if it still has soil above rock.
%% Dig never skips to a different corner.
open_dig_corner(Corners, Px, Py, Tx, Ty) ->
    C = tile_nearest_corner(Px, Py, Tx, Ty),
    Corner = maps:get(C, Corners),
    case corner_height(Corner) > corner_rock(Corner) of
        true -> {ok, C};
        false -> none
    end.

closest_xy(Px, Py, [First | Rest]) ->
    {Best, _} = lists:foldl(
        fun({Cx, Cy} = C, {BestC, BestD}) ->
            D = dist2({Px, Py}, {float(Cx), float(Cy)}),
            if D < BestD -> {C, D};
               true -> {BestC, BestD}
            end
        end,
        begin
            {Fx, Fy} = First,
            {First, dist2({Px, Py}, {float(Fx), float(Fy)})}
        end,
        Rest
    ),
    Best.

%% How many 20 kg dumps fit in this corner before the height cap.
fill_units(Weight, HeightCm) when is_number(Weight), is_integer(HeightCm) ->
    Wanted = trunc(Weight / ?DIG_KG + 1.0e-9),
    Room = max(0, (?MAX_H - HeightCm) div ?STEP_H),
    min(Wanted, Room);
fill_units(_, _) ->
    0.

apply_dig(Corners, Cx, Cy) ->
    Corner = maps:get({Cx, Cy}, Corners),
    H = corner_height(Corner),
    Mat = corner_material(Corner),
    RockH = corner_rock(Corner),
    NewH = max(RockH, H - ?STEP_H),
    NewMat = case NewH =:= RockH of
        true -> rock;
        false ->
            case Mat of grass -> dirt; _ -> Mat end
    end,
    ItemType = dig_item_type(Mat),
    {NewH, NewMat, ItemType, Corners#{ {Cx, Cy} := {NewH, NewMat, RockH} }}.

%% Raise a corner N height steps and set its material to the dumped type.
%% Rock height is unchanged, so later digs hit the same floor.
apply_fill(Corners, Cx, Cy, Mat, N) when is_integer(N), N > 0 ->
    Corner = maps:get({Cx, Cy}, Corners),
    H = corner_height(Corner),
    RockH = corner_rock(Corner),
    NewH = H + ?STEP_H * N,
    {NewH, Mat, Corners#{ {Cx, Cy} := {NewH, Mat, RockH} }}.

edge_valid({h, X, Y}) when X >= 0, Y >= 0, X < ?WIDTH, Y =< ?HEIGHT -> true;
edge_valid({v, X, Y}) when X >= 0, Y >= 0, X =< ?WIDTH, Y < ?HEIGHT -> true;
edge_valid(_) -> false.

can_place(Walls, Edge) ->
    edge_valid(Edge) andalso not maps:is_key(Edge, Walls).

%% Flood-fill from a face. Enclosed if the fill never reaches the map border
%% and is blocked by walls on edges.
is_enclosed(Walls, Tx, Ty) when Tx >= 0, Ty >= 0, Tx < ?WIDTH, Ty < ?HEIGHT ->
    case flood_enclosed([{Tx, Ty}], Walls, #{}) of
        {ok, Seen} -> maps:size(Seen) >= 1;
        border -> false
    end;
is_enclosed(_, _, _) ->
    false.

flood_enclosed([], _Walls, Seen) ->
    {ok, Seen};
flood_enclosed([{X, Y} | Rest], Walls, Seen) ->
    Out = X < 0 orelse Y < 0 orelse X >= ?WIDTH orelse Y >= ?HEIGHT,
    case Out of
        true ->
            border;
        false ->
            case maps:is_key({X, Y}, Seen) of
                true ->
                    flood_enclosed(Rest, Walls, Seen);
                false ->
                    flood_enclosed(
                        open_neighbors(X, Y, Walls) ++ Rest,
                        Walls,
                        Seen#{ {X, Y} => true }
                    )
            end
    end.

open_neighbors(X, Y, Walls) ->
    North = case maps:is_key({h, X, Y}, Walls) of
                true -> [];
                false -> [{X, Y - 1}]
            end,
    South = case maps:is_key({h, X, Y + 1}, Walls) of
                true -> [];
                false -> [{X, Y + 1}]
            end,
    West = case maps:is_key({v, X, Y}, Walls) of
               true -> [];
               false -> [{X - 1, Y}]
           end,
    East = case maps:is_key({v, X + 1, Y}, Walls) of
               true -> [];
               false -> [{X + 1, Y}]
           end,
    East ++ West ++ South ++ North.

chunk_of(X, Y) when is_number(X), is_number(Y) ->
    {Tx, Ty} = tile_of(X, Y),
    {Tx div ?CHUNK, Ty div ?CHUNK}.

chunk_rect(Cx, Cy) ->
    Ox = Cx * ?CHUNK,
    Oy = Cy * ?CHUNK,
    Tw = max(0, min(?CHUNK, ?WIDTH - Ox)),
    Th = max(0, min(?CHUNK, ?HEIGHT - Oy)),
    {Ox, Oy, Tw, Th}.

max_chunk() ->
    (?WIDTH - 1) div ?CHUNK.

interest_chunks(X, Y) ->
    {Cx, Cy} = chunk_of(X, Y),
    MaxC = max_chunk(),
    R = ?INTEREST,
    [{Ix, Iy}
     || Iy <- lists:seq(max(0, Cy - R), min(MaxC, Cy + R)),
        Ix <- lists:seq(max(0, Cx - R), min(MaxC, Cx + R))].

wall_in_chunk(Edge, {Cx, Cy}) ->
    {Ox, Oy, Tw, Th} = chunk_rect(Cx, Cy),
    case Edge of
        {h, X, Y} ->
            X >= Ox andalso X < Ox + Tw andalso Y >= Oy andalso Y =< Oy + Th;
        {v, X, Y} ->
            X >= Ox andalso X =< Ox + Tw andalso Y >= Oy andalso Y < Oy + Th;
        _ ->
            false
    end.

chunks_for_corner(X, Y) ->
    [{Cx, Cy} || Cx <- axis_chunks(X, ?WIDTH), Cy <- axis_chunks(Y, ?HEIGHT)].

axis_chunks(0, _Limit) ->
    [0];
axis_chunks(Coord, Limit) when Coord =:= Limit ->
    [(Limit - 1) div ?CHUNK];
axis_chunks(Coord, _Limit) when Coord rem ?CHUNK =:= 0 ->
    [Coord div ?CHUNK - 1, Coord div ?CHUNK];
axis_chunks(Coord, _Limit) ->
    [Coord div ?CHUNK].

chunks_for_wall(Edge) ->
    [C || C <- unique_chunks_near_wall(Edge), wall_in_chunk(Edge, C)].

unique_chunks_near_wall({h, X, Y}) ->
    lists:usort([chunk_of(X + 0.1, max(0.1, Y - 0.1)), chunk_of(X + 0.1, min(?HEIGHT - 0.1, Y + 0.1))]);
unique_chunks_near_wall({v, X, Y}) ->
    lists:usort([chunk_of(max(0.1, X - 0.1), Y + 0.1), chunk_of(min(?WIDTH - 0.1, X + 0.1), Y + 0.1)]).

chunks_for_item(Tx, Ty) ->
    [chunk_of(Tx + 0.5, Ty + 0.5)].

aoi_cell(X, Y) when is_number(X), is_number(Y) ->
    S = aoi_cell_size(),
    {max(0, trunc(X) div S), max(0, trunc(Y) div S)}.

aoi_max_cell() ->
    S = aoi_cell_size(),
    {(?WIDTH - 1) div S, (?HEIGHT - 1) div S}.

aoi_cells_near(X, Y) ->
    {Cx, Cy} = aoi_cell(X, Y),
    {Mx, My} = aoi_max_cell(),
    [{Ix, Iy}
     || Iy <- lists:seq(max(0, Cy - 1), min(My, Cy + 1)),
        Ix <- lists:seq(max(0, Cx - 1), min(Mx, Cx + 1))].
