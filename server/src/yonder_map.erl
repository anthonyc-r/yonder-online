-module(yonder_map).

-export([
    tile_metres/0,
    body_offset/0,
    generate/2,
    load/1,
    save/2,
    map_path/0,
    generated_rock/2,
    corner_height/1,
    corner_material/1,
    corner_rock/1,
    face_material/3,
    nearest_corner/4,
    height_at/5,
    edge_midpoint/1,
    nearest_edge/5,
    dist2/2,
    in_range/3,
    clamp_pos/4,
    clamp_spawn/3,
    is_enclosed/5,
    is_enclosed/6,
    tile_of/4,
    forageable/1,
    tile_in_map/4,
    tile_reach/6,
    diggable/1,
    fillable/1,
    dig_item_type/1,
    dig_kg/0,
    height_step/0,
    min_height/0,
    max_height/0,
    apply_dig/3,
    tile_corners/2,
    apply_fill/5,
    tile_nearest_corner/4,
    open_dig_corner/5,
    fill_units/2,
    edge_valid/3,
    can_place/4,
    chunk_size/0,
    water_height/0,
    height_to_m/1,
    underwater/1,
    in_water/5,
    swimming/5,
    swim_depth/0,
    surface_z/5,
    tile_is_wet/3,
    interest_radius/0,
    chunk_of/2,
    chunk_rect/4,
    chunk_corners/5,
    distant_stride/0,
    distant_sample_coords/2,
    distant_grid/3,
    tree_occupancy/3,
    adjust_tree_occupancy/6,
    index_trees_by_tile/1,
    can_plant_tree/5,
    interest_chunks/4,
    wall_in_chunk/4,
    chunks_for_corner/4,
    chunks_for_wall/3,
    chunks_for_item/2,
    local_range/0,
    aoi_cell_size/0,
    aoi_cell/2,
    aoi_cells_near/4,
    aoi_cells_near/5
]).

-define(CHUNK, 32).
-define(DISTANT, 16).
-define(INTEREST, 4).
-define(LOCAL_RANGE, 25.0).
-define(MIN_H, -10000).
-define(MAX_H, 100000).
-define(STEP_H, 1).
-define(DIG_KG, 20.0).
%% Mean sea level in 10 cm steps (0 = 0.0 m). Wet iff height is strictly below this.
-define(WATER_H, 0).
-define(SEC_TERRAIN, 1).
-define(SEC_TREES, 2).
-define(TREE_REC, 16).
-define(TREE_STAGE_MATURE, 3).
%% Metres per stored height step.
-define(M_PER_STEP, 0.1).

tile_metres() -> 4.0.
chunk_size() -> ?CHUNK.
distant_stride() -> ?DISTANT.
water_height() -> ?WATER_H.
height_to_m(H) when is_number(H) ->
    H * ?M_PER_STEP.
underwater(HeightCm) when is_integer(HeightCm) ->
    HeightCm < ?WATER_H;
underwater(_) ->
    false.

body_offset() -> 0.05.

%% Abdominal height in metres. Ten steps reach swimming depth.
swim_depth() -> 1.0.

%% True when interpolated terrain at XY is strictly below mean sea level.
in_water(Corners, X, Y, W, H) ->
    water_depth(Corners, X, Y, W, H) > 0.0.

%% True when water reaches about the abdomen — deep enough to swim, not wade.
swimming(Corners, X, Y, W, H) ->
    maps:get(ice,yonder_environment_cache:cell(X,Y))<20 andalso water_depth(Corners, X, Y, W, H) >= swim_depth().

water_depth(Corners, X, Y, W, H) ->
    max(0.0, height_to_m(?WATER_H) - height_at(Corners, X, Y, W, H)).

%% Stand on dirt (including a shallow wade), or float once water is abdomen-deep.
surface_z(Corners, X, Y, W, H) ->
    Ground = height_at(Corners, X, Y, W, H),
    Sea = height_to_m(?WATER_H),
    Z0 = case Sea - Ground >= swim_depth() orelse (Ground<Sea andalso maps:get(ice,yonder_environment_cache:cell(X,Y))>=20) of
        true -> Sea;
        false -> Ground
    end,
    Z0 + body_offset().

%% Wet iff the lowest of the four corners is strictly below sea level.
tile_is_wet(Corners, Tx, Ty) ->
    Hs = [corner_height(yonder_terrain:get(XY, Corners, {?WATER_H, grass, ?WATER_H}))
          || XY <- tile_corners(Tx, Ty)],
    Hs =/= [] andalso lists:min(Hs) < ?WATER_H.
interest_radius() -> ?INTEREST.
local_range() -> ?LOCAL_RANGE.
%% Spatial bucket size is independent of the unchanged visibility radius.
%% Smaller buckets reduce irrelevant replica reads in crowded settlements.
aoi_cell_size() -> 12.

map_path() ->
    Rel = application:get_env(yonder, map_file, filename:join(["priv", "maps", "default.ymap"])),
    resolve_map_path(Rel).

resolve_map_path(Path) when is_binary(Path) ->
    resolve_map_path(binary_to_list(Path));
resolve_map_path(Path) when is_list(Path) ->
    case filename:pathtype(Path) of
        absolute ->
            Path;
        _ ->
            case filelib:is_regular(Path) of
                true ->
                    Path;
                false ->
                    case code:priv_dir(yonder) of
                        {error, _} ->
                            Path;
                        Priv ->
                            Cand = filename:join([Priv, "maps", filename:basename(Path)]),
                            case filelib:is_regular(Cand) of
                                true -> Cand;
                                false -> Path
                            end
                    end
            end
    end.

generate(W, H) when is_integer(W), is_integer(H), W >= 1, H >= 1, W =< 65535, H =< 65535 ->
    maps:from_list([
        {{X, Y}, generate_corner(X, Y)}
     || Y <- lists:seq(0, H),
        X <- lists:seq(0, W)
    ]).

%% Surface from a gentle roll in 10 cm steps (~20 m plains). Rock sits
%% 20–60 steps (2–6 m) below except on hash outcrops.
generate_corner(X, Y) ->
    Surface = gen_height(X, Y),
    case gen_material(X, Y) of
        rock ->
            {Surface, rock, Surface};
        Mat ->
            Soil = 5 * (4 + erlang:phash2({X, Y, yonder_soil}, 9)),
            RockH = max(?MIN_H, Surface - Soil),
            {Surface, Mat, RockH}
    end.

generated_rock(X, Y) ->
    {_, _, RockH} = generate_corner(X, Y),
    RockH.

gen_height(X, Y) ->
    A = math:sin(X * 0.35) * math:cos(Y * 0.28) * 8.0,
    B = math:sin((X + Y) * 0.18) * 3.0,
    5 * round(40.0 + A + B).

gen_material(X, Y) ->
    R = erlang:phash2({X, Y, yonder}, 100),
    if
        R < 8 -> sand;
        R < 9 -> peat;
        R < 20 -> rock;
        R < 32 -> dirt;
        true -> grass
    end.

save(Path, #{width := W, height := H, spawn := {Sx, Sy, Yaw}, corners := Corners} = Map)
  when is_integer(W), is_integer(H), W >= 1, H >= 1 ->
    Terrain = encode_terrain(W, H, Corners),
    Trees = maps:get(trees, Map, #{}),
    TreeBin = encode_trees(Trees),
    TreeCount = case byte_size(TreeBin) of
        4 -> 1;
        _ -> 2
    end,
    Habitat=maps:get(fishing_habitat,Map,<<>>),
    HabitatSec=case Habitat of <<>>-><<>>;_->true=byte_size(Habitat)=:=W*H,true=lists:all(fun(V)->V=<3 end,binary_to_list(Habitat)),<<3:32/little,(byte_size(Habitat)):32/little,Habitat/binary>> end,
    {Version,EcologySec}=case maps:get(ecology,Map,none) of
        none->{3,<<>>};Ecology->{ok,Encoded}=yonder_map_ecology:encode(Ecology,W,H),
            {4,<<4:32/little,(byte_size(Encoded)):32/little,Encoded/binary>>} end,
    SecN=TreeCount+case Habitat of <<>>->0;_->1 end+case Version of 4->1;_->0 end,
    TreeSec = case TreeCount of
        1 -> <<>>;
        2 -> <<?SEC_TREES:32/little, (byte_size(TreeBin)):32/little, TreeBin/binary>>
    end,
    Bin = <<
        "YMAP",
        Version:16/little,
        W:16/little,
        H:16/little,
        Sx:32/little-float,
        Sy:32/little-float,
        Yaw:32/little-float,
        SecN:32/little,
        ?SEC_TERRAIN:32/little,
        (byte_size(Terrain)):32/little,
        Terrain/binary,
        TreeSec/binary,HabitatSec/binary,EcologySec/binary
    >>,
    file:write_file(Path, Bin).

load(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            case parse_ymap(Bin) of
                {ok, Map} ->
                    case habitat_sections(binary:part(Bin,26,byte_size(Bin)-26),maps:get(width,Map)*maps:get(height,Map),none) of
                        {ok,none}->load_metadata(Bin,Map);
                        {ok,Habitat}->load_metadata(Bin,Map#{fishing_habitat=>Habitat});
                        error->{error,bad_habitat}
                    end;
                {error, Reason} ->
                    {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

load_metadata(<<"YMAP",Version:16/little,_:20/binary,Sections/binary>>=Bin,#{width:=W,height:=H}=Map)->
    case yonder_map_ecology:sections(Sections,W,H,Version) of
        {ok,none}->{ok,Map#{checksum=>crypto:hash(sha256,Bin)}};
        {ok,E}->{ok,Map#{checksum=>crypto:hash(sha256,Bin),ecology=>E}};
        Error->Error
    end.

parse_ymap(<<"YMAP", Version:16/little, W:16/little, H:16/little,
             Sx:32/little-float, Sy:32/little-float, Yaw:32/little-float,
             SecN:32/little, Rest/binary>>) ->
    case Version of
        Ver when (Ver >= 1 andalso Ver =< 4), W >= 1, H >= 1, W =< 65535, H =< 65535 ->
            Convert = Ver,
            case parse_sections(Rest, SecN, W, H, Convert, undefined, #{}) of
                {ok, Corners, Trees} ->
                    case validate_terrain(W, H, Corners) of
                        ok ->
                            case validate_trees(W, H, Trees) of
                                ok ->
                                    {ok, #{
                                        width => W,
                                        height => H,
                                        spawn => clamp_spawn({Sx, Sy, Yaw}, W, H),
                                        corners => Corners,
                                        trees => Trees
                                    }};
                                {error, Reason} ->
                                    {error, Reason}
                            end;
                        {error, Reason} ->
                            {error, Reason}
                    end;
                {error, Reason} ->
                    {error, Reason}
            end;
        Ver when Ver >= 1, Ver =< 4 ->
            {error, bad_size};
        _ ->
            {error, bad_version}
    end;
parse_ymap(_) ->
    {error, bad_magic}.

parse_sections(<<>>, 0, _W, _H, _Convert, undefined, _Trees) ->
    {error, missing_terrain};
parse_sections(<<>>, 0, _W, _H, _Convert, Corners, Trees) ->
    {ok, Corners, Trees};
parse_sections(<<Type:32/little, Size:32/little, Payload:Size/binary, Rest/binary>>, N, W, H, Convert, Acc, Trees)
  when N > 0 ->
    case Type of
        ?SEC_TERRAIN when Acc =/= undefined ->
            {error, duplicate_terrain};
        ?SEC_TERRAIN ->
            Need = (case Convert>=3 of true -> 9; false -> 5 end) * (W + 1) * (H + 1),
            case Size =:= Need of
                false ->
                    {error, terrain_size};
                true ->
                    parse_sections(Rest, N - 1, W, H, Convert, decode_terrain(Payload, W, Convert), Trees)
            end;
        ?SEC_TREES ->
            case decode_trees(Payload) of
                error ->
                    {error, bad_trees};
                More ->
                    parse_sections(Rest, N - 1, W, H, Convert, Acc, maps:merge(Trees, More))
            end;
        _ ->
            parse_sections(Rest, N - 1, W, H, Convert, Acc, Trees)
    end;
parse_sections(_, _, _, _, _, _, _) ->
    {error, bad_section}.

encode_terrain(W, H, Corners) ->
    iolist_to_binary([
        begin
            {Ht, Mat, Rock} = yonder_terrain:get({X, Y}, Corners),
            <<Ht:32/little-signed, (yonder:material_id(Mat)):8, Rock:32/little-signed>>
        end
     || Y <- lists:seq(0, H),
        X <- lists:seq(0, W)
    ]).

encode_trees(Trees) when is_map(Trees) ->
    Ids = lists:sort(maps:keys(Trees)),
    Body = <<
        <<(encode_tree_rec(maps:get(Id, Trees)))/binary>>
     || Id <- Ids
    >>,
    <<(length(Ids)):32/little, Body/binary>>.

encode_tree_rec(#{id := Id, type := Type, stage := Stage, tile_x := Tx, tile_y := Ty,
                  ox := Ox, oy := Oy, yaw := Yaw, scale := Scale}) ->
    <<Id:32/little, Type:8, Stage:8, Tx:16/little, Ty:16/little,
      (frac_to_u16(Ox)):16/little, (frac_to_u16(Oy)):16/little, Yaw:8, Scale:8>>.

frac_to_u16(F) when is_float(F) ->
    max(0, min(65535, trunc(F * 65536.0)));
frac_to_u16(I) when is_integer(I) ->
    max(0, min(65535, I)).

u16_to_frac(U) ->
    U / 65536.0.

decode_trees(<<Count:32/little, Rest/binary>>)
  when byte_size(Rest) =:= Count * ?TREE_REC ->
    decode_tree_recs(Count, Rest, #{});
decode_trees(_) ->
    error.

decode_tree_recs(0, <<>>, Acc) ->
    Acc;
decode_tree_recs(N, <<Id:32/little, Type:8, Stage:8, Tx:16/little, Ty:16/little,
                      Ox:16/little, Oy:16/little, Yaw:8, Scale:8, Rest/binary>>, Acc)
  when N > 0, Id > 0, not is_map_key(Id, Acc) ->
    Tree = #{
        id => Id,
        type => Type,
        stage => Stage,
        tile_x => Tx,
        tile_y => Ty,
        ox => u16_to_frac(Ox),
        oy => u16_to_frac(Oy),
        yaw => Yaw,
        scale => Scale,
        planted_ms => 0
    },
    decode_tree_recs(N - 1, Rest, Acc#{Id => Tree});
decode_tree_recs(_, _, _) ->
    error.

validate_trees(_W, _H, error) ->
    {error, bad_trees};
validate_trees(W, H, Trees) when is_map(Trees) ->
    try
        maps:fold(
            fun(Id, #{id := Id, type := Type, stage := Stage,
                      tile_x := Tx, tile_y := Ty, ox := Ox, oy := Oy,
                      yaw := Yaw, scale := Scale}, Seen)
                  when is_integer(Id), Id > 0,
                       is_integer(Type), Type >= 0, Type =< 255,
                       is_integer(Stage), Stage >= 0, Stage =< 255,
                       is_integer(Tx), Tx >= 0, Tx < W,
                       is_integer(Ty), Ty >= 0, Ty < H,
                       is_number(Ox), Ox >= 0, Ox < 1,
                       is_number(Oy), Oy >= 0, Oy < 1,
                       is_integer(Yaw), Yaw >= 0, Yaw =< 255,
                       is_integer(Scale), Scale >= 0, Scale =< 255 ->
                    case maps:is_key({Tx, Ty}, Seen) of
                        true -> throw(duplicate_tree_tile);
                        false -> Seen#{{Tx, Ty} => Id}
                    end;
               (_, _, _) ->
                    throw(bad_tree)
            end,
            #{},
            Trees
        ),
        ok
    catch
        throw:Reason -> {error, Reason}
    end;
validate_trees(_, _, _) ->
    {error, bad_trees}.

decode_terrain(Bin, W, Convert) ->
    try decode_terrain(yonder_ymap_stream:normalize(Bin, Convert), 0, 0, W, 3, #{})
    catch throw:_ -> error end.

decode_terrain(<<>>, 0, _Y, _W, _Convert, Acc) ->
    Acc;
decode_terrain(<<Ht0:32/little-signed, MatId:8, Rock0:32/little-signed, Rest/binary>>, X, Y, W, Convert, Acc) ->
    case mat_from_id(MatId) of
        error ->
            error;
        Mat ->
            {Ht, Rock} = case Convert of
                3 -> {Ht0, Rock0}
            end,
            Acc1 = Acc#{ {X, Y} => {Ht, Mat, Rock} },
            case X =:= W of
                true -> decode_terrain(Rest, 0, Y + 1, W, Convert, Acc1);
                false -> decode_terrain(Rest, X + 1, Y, W, Convert, Acc1)
            end
    end;
decode_terrain(_, _, _, _, _, _) ->
    error.

mat_from_id(Id) when Id>=0,Id<22 -> yonder_terrain_traits:from_id(Id);
mat_from_id(_) -> error.

validate_terrain(_W, _H, error) ->
    {error, bad_terrain};
validate_terrain(W, H, Corners) ->
    Need = (W + 1) * (H + 1),
    case maps:size(Corners) =:= Need of
        false ->
            {error, terrain_count};
        true ->
            try
                lists:foreach(
                    fun(Y) ->
                        lists:foreach(
                            fun(X) ->
                                check_corner(yonder_terrain:get({X, Y}, Corners))
                            end,
                            lists:seq(0, W)
                        )
                    end,
                    lists:seq(0, H)
                ),
                ok
            catch
                throw:Reason -> {error, Reason}
            end
    end.

check_corner({Ht, Mat, Rock})
  when is_integer(Ht), is_integer(Rock), Ht >= ?MIN_H, Ht =< ?MAX_H,
       Rock >= ?MIN_H, Rock =< ?MAX_H, Ht >= Rock ->
    case lists:member(Mat, tuple_to_list(yonder_terrain_traits:names())) of
        true -> ok;
        false -> throw(bad_material)
    end;
check_corner(_) ->
    throw(bad_corner).

%% 3-tuple is canonical: {Height, Material, RockHeight} in 10 cm steps.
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
    SW = corner_material(yonder_terrain:get({Tx, Ty}, Corners)),
    SE = corner_material(yonder_terrain:get({Tx + 1, Ty}, Corners)),
    NW = corner_material(yonder_terrain:get({Tx, Ty + 1}, Corners)),
    NE = corner_material(yonder_terrain:get({Tx + 1, Ty + 1}, Corners)),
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

nearest_corner(X, Y, W, H) ->
    {Cx, Cy} = {round(X), round(Y)},
    {max(0, min(W, Cx)), max(0, min(H, Cy))}.

tile_of(X, Y, W, H) ->
    Tx = trunc(math:floor(X)),
    Ty = trunc(math:floor(Y)),
    {max(0, min(W - 1, Tx)), max(0, min(H - 1, Ty))}.

tile_in_map(Tx, Ty, W, H) when Tx >= 0, Ty >= 0, Tx < W, Ty < H ->
    true;
tile_in_map(_, _, _, _) ->
    false.

tile_reach(Px, Py, Tx, Ty, W, H) ->
    {Sx, Sy} = tile_of(Px, Py, W, H),
    max(abs(Tx - Sx), abs(Ty - Sy)) =< 1.

height_at(Corners, X, Y, W, H) ->
    {Tx, Ty} = tile_of(X, Y, W, H),
    Ox = max(0.0, min(1.0, X - Tx)),
    Oy = max(0.0, min(1.0, Y - Ty)),
    {H00,H10,H01,H11} = yonder_terrain:heights(Tx,Ty,Corners),
    H0 = H00 * (1.0 - Ox) + H10 * Ox,
    H1 = H01 * (1.0 - Ox) + H11 * Ox,
    ((H0 * (1.0 - Oy) + H1 * Oy) * ?M_PER_STEP).

edge_midpoint({h, X, Y}) ->
    {X + 0.5, float(Y)};
edge_midpoint({v, X, Y}) ->
    {float(X), Y + 0.5}.

nearest_edge(X, Y, Yaw, W, H) ->
    LookX = X + math:sin(Yaw) * 0.6,
    LookY = Y + math:cos(Yaw) * 0.6,
    {Tx, Ty} = tile_of(LookX, LookY, W, H),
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

clamp_pos(X, Y, W, H) ->
    MaxX = float(W) - 0.05,
    MaxY = float(H) - 0.05,
    {max(0.05, min(MaxX, X)), max(0.05, min(MaxY, Y))}.

clamp_spawn({Sx, Sy, Yaw}, W, H) ->
    {X, Y} = clamp_pos(Sx, Sy, W, H),
    {X, Y, Yaw}.

%% Slice: sticks and rocks can be foraged from grass.
forageable(grass) -> true;
forageable(rock) -> true;
forageable(dirt) -> true;
forageable(peat) -> true;
forageable(T) -> yonder_habitat:forageable(T).

diggable(rock) -> false;
diggable(limestone_outcrop) -> false;
diggable(slate_outcrop) -> false;
diggable(_) -> true.

fillable(dirt) -> true;
fillable(sand) -> true;
fillable(peat) -> true;
fillable(_) -> false.

dig_kg() -> ?DIG_KG.
height_step() -> ?STEP_H.
min_height() -> ?MIN_H.
max_height() -> ?MAX_H.

dig_item_type(grass) -> dirt;
dig_item_type(dirt) -> dirt;
dig_item_type(sand) -> sand;
dig_item_type(peat) -> peat;
dig_item_type(rock) -> rock;
dig_item_type(clay) -> clay;
dig_item_type(T) when T=:=gravel;T=:=scree -> aggregate;
dig_item_type(T) when T=:=forest_floor;T=:=reed_beds;T=:=wildflower_meadow;T=:=heather_moor;
    T=:=mudflat;T=:=salt_crust;T=:=spring_ground;T=:=fertile_silt;T=:=mossy_ground -> dirt.

tile_corners(Tx, Ty) ->
    [{Tx, Ty}, {Tx + 1, Ty}, {Tx, Ty + 1}, {Tx + 1, Ty + 1}].

%% Closest of a tile's four corners to (Px, Py).
tile_nearest_corner(Px, Py, Tx, Ty) ->
    closest_xy(Px, Py, tile_corners(Tx, Ty)).

%% The nearest corner of the tile, if it still has soil above rock.
%% Dig never skips to a different corner.
open_dig_corner(Corners, Px, Py, Tx, Ty) ->
    C = tile_nearest_corner(Px, Py, Tx, Ty),
    Corner = yonder_terrain:get(C, Corners),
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
    Corner = yonder_terrain:get({Cx, Cy}, Corners),
    Ht = corner_height(Corner),
    Mat = corner_material(Corner),
    RockH = corner_rock(Corner),
    NewH = max(RockH, Ht - ?STEP_H),
    NewMat = case NewH =:= RockH of
        true -> rock;
        false ->
            case Mat of grass -> dirt; _ -> Mat end
    end,
    ItemType = dig_item_type(Mat),
    {NewH, NewMat, ItemType, yonder_terrain:put({Cx,Cy},{NewH,NewMat,RockH},Corners)}.

%% Raise a corner N height steps and set its material to the dumped type.
%% Rock height is unchanged, so later digs hit the same floor.
apply_fill(Corners, Cx, Cy, Mat, N) when is_integer(N), N > 0 ->
    Corner = yonder_terrain:get({Cx, Cy}, Corners),
    Ht = corner_height(Corner),
    RockH = corner_rock(Corner),
    NewH = min(?MAX_H, Ht + ?STEP_H * N),
    {NewH, Mat, yonder_terrain:put({Cx,Cy},{NewH,Mat,RockH},Corners)}.

edge_valid({h, X, Y}, W, H) when X >= 0, Y >= 0, X < W, Y =< H -> true;
edge_valid({v, X, Y}, W, H) when X >= 0, Y >= 0, X =< W, Y < H -> true;
edge_valid(_, _, _) -> false.

can_place(Walls, Edge, W, H) ->
    edge_valid(Edge, W, H) andalso not maps:is_key(Edge, Walls).

%% Flood-fill from a face. Enclosed if the fill never reaches the map border
%% and is blocked by walls on edges.
is_enclosed(Walls,Tx,Ty,W,H)->is_enclosed(Walls,Tx,Ty,W,H,fun(_,_)->true end).
is_enclosed(Walls, Tx, Ty, W, H, Available) when Tx >= 0, Ty >= 0, Tx < W, Ty < H ->
    case flood_enclosed([{Tx, Ty}], Walls, #{}, W, H, Available) of
        {ok, Seen} -> maps:size(Seen) >= 1;
        border -> false;
        budget_exceeded -> {error, budget_exceeded};
        not_resident -> {error, not_resident}
    end;
is_enclosed(_, _, _, _, _, _) ->
    false.

flood_enclosed([], _Walls, Seen, _W, _H, _) ->
    {ok, Seen};
flood_enclosed(_Pending, _Walls, Seen, _W, _H, _) when map_size(Seen) >= 4096 ->
    budget_exceeded;
flood_enclosed([{X, Y} | Rest], Walls, Seen, W, H, Available) ->
    Out = X < 0 orelse Y < 0 orelse X >= W orelse Y >= H,
    case Out of
        true ->
            border;
        false ->
            case maps:is_key({X, Y}, Seen) of
                true ->
                    flood_enclosed(Rest, Walls, Seen, W, H, Available);
                false ->
                    case Available(X,Y) of
                        false->not_resident;
                        true->flood_enclosed(
                        open_neighbors(X, Y, Walls) ++ Rest,
                        Walls,
                        Seen#{ {X, Y} => true },
                        W,
                        H, Available
                    ) end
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
    Tx = trunc(math:floor(X)),
    Ty = trunc(math:floor(Y)),
    {Tx div ?CHUNK, Ty div ?CHUNK}.

chunk_rect(Cx, Cy, W, H) ->
    Ox = Cx * ?CHUNK,
    Oy = Cy * ?CHUNK,
    Tw = max(0, min(?CHUNK, W - Ox)),
    Th = max(0, min(?CHUNK, H - Oy)),
    {Ox, Oy, Tw, Th}.

%% Lattice sample positions along one axis, always including 0 and Dim.
distant_sample_coords(Dim, Stride) when is_integer(Dim), Dim >= 0,
                                       is_integer(Stride), Stride > 0 ->
    MaxI = (Dim + Stride - 1) div Stride,
    [min(I * Stride, Dim) || I <- lists:seq(0, MaxI)].

%% Coarse `{Height, Material}` lattice for `distant_terrain`. Looks up only
%% the stride grid — not a full-map scan. Last column/row is clamped to the
%% map edge so non-multiples of stride still cover the rim.
distant_grid(Corners, W, H) ->
    Stride = distant_stride(),
    Xs = distant_sample_coords(W, Stride),
    Ys = distant_sample_coords(H, Stride),
    #{
        stride => Stride,
        sx => length(Xs),
        sy => length(Ys),
        corners => [
            begin
                C = yonder_terrain:get({X, Y}, Corners),
                {corner_height(C), corner_material(C)}
            end
         || Y <- Ys,
            X <- Xs
        ]
    }.

%% `{Tx, Ty} => TreeId`. At most one tree occupies a tile.
index_trees_by_tile(Trees) when is_map(Trees) ->
    maps:fold(
        fun(Id, #{tile_x := Tx, tile_y := Ty}, Acc) ->
            Acc#{{Tx, Ty} => Id}
        end,
        #{},
        Trees
    ).

%% Same gate worldgen and later planting use: in-bounds and the tile is empty.
can_plant_tree(TreeAt, Tx, Ty, W, H)
  when is_integer(Tx), is_integer(Ty), Tx >= 0, Ty >= 0, Tx < W, Ty < H ->
    not is_map_key({Tx, Ty}, TreeAt);
can_plant_tree(_TreeAt, _Tx, _Ty, _W, _H) ->
    false.

%% Occupancy of trees in each stride cell of the distant lattice. O(trees),
%% call at map load (and later on plant/remove) — not per tick.
tree_occupancy(Trees, W, H) when is_map(Trees) ->
    Stride = distant_stride(),
    Xs = distant_sample_coords(W, Stride),
    Ys = distant_sample_coords(H, Stride),
    Sx = length(Xs),
    Sy = length(Ys),
    Empty = array:new(Sx * Sy, [{default, 0}]),
    Filled = maps:fold(
        fun(_Id, #{tile_x := Tx, tile_y := Ty}, Acc) ->
            I = min(Sx - 1, Tx div Stride),
            J = min(Sy - 1, Ty div Stride),
            K = J * Sx + I,
            array:set(K, min(255, array:get(K, Acc) + 1), Acc)
        end,
        Empty,
        Trees
    ),
    [array:get(K, Filled) || K <- lists:seq(0, Sx * Sy - 1)].

%% Event-driven occupancy tweak (plant / stump destroy). Never fold all trees.
adjust_tree_occupancy(Occ, W, H, Tx, Ty, Delta)
  when is_list(Occ), is_integer(Tx), is_integer(Ty), is_integer(Delta) ->
    Stride = distant_stride(),
    Xs = distant_sample_coords(W, Stride),
    Ys = distant_sample_coords(H, Stride),
    Sx = length(Xs),
    Sy = length(Ys),
    Len = Sx * Sy,
    case length(Occ) =:= Len andalso Sx > 0 andalso Sy > 0 of
        false ->
            Occ;
        true ->
            I = min(Sx - 1, max(0, Tx div Stride)),
            J = min(Sy - 1, max(0, Ty div Stride)),
            K = J * Sx + I,
            {Head, [V | Tail]} = lists:split(K, Occ),
            Head ++ [max(0, min(255, V + Delta)) | Tail]
    end;
adjust_tree_occupancy(Occ,W,H,Tx,Ty,Delta) when is_tuple(Occ) ->
    Sx=(W+15) div 16+1,Sy=(H+15) div 16+1,
    K=min(Sy-1,max(0,Ty div 16))*Sx+min(Sx-1,max(0,Tx div 16)),
    array:set(K,max(0,min(255,array:get(K,Occ)+Delta)),Occ);
adjust_tree_occupancy(Occ, _, _, _, _, _) -> Occ.

%% Row-major `{Height, Material}` for one chunk. Call this before a
%% `chunk_data` message leaves `yonder_world` — never send the full map.
chunk_corners(Corners, Ox, Oy, Tw, Th) ->
    [
        begin
            C = yonder_terrain:get({X, Y}, Corners),
            {corner_height(C), corner_material(C)}
        end
     || Y <- lists:seq(Oy, Oy + Th),
        X <- lists:seq(Ox, Ox + Tw)
    ].

max_chunk(W, H) ->
    {(W - 1) div ?CHUNK, (H - 1) div ?CHUNK}.

interest_chunks(X, Y, W, H) ->
    {Cx, Cy} = chunk_of(X, Y),
    {MaxX, MaxY} = max_chunk(W, H),
    R = ?INTEREST,
    [{Ix, Iy}
     || Iy <- lists:seq(max(0, Cy - R), min(MaxY, Cy + R)),
        Ix <- lists:seq(max(0, Cx - R), min(MaxX, Cx + R))].

wall_in_chunk(Edge, {Cx, Cy}, W, H) ->
    {Ox, Oy, Tw, Th} = chunk_rect(Cx, Cy, W, H),
    case Edge of
        {h, X, Y} ->
            X >= Ox andalso X < Ox + Tw andalso Y >= Oy andalso Y =< Oy + Th;
        {v, X, Y} ->
            X >= Ox andalso X =< Ox + Tw andalso Y >= Oy andalso Y < Oy + Th;
        _ ->
            false
    end.

chunks_for_corner(X, Y, W, H) ->
    [{Cx, Cy} || Cx <- axis_chunks(X, W), Cy <- axis_chunks(Y, H)].

axis_chunks(0, _Limit) ->
    [0];
axis_chunks(Coord, Limit) when Coord =:= Limit ->
    [(Limit - 1) div ?CHUNK];
axis_chunks(Coord, _Limit) when Coord rem ?CHUNK =:= 0 ->
    [Coord div ?CHUNK - 1, Coord div ?CHUNK];
axis_chunks(Coord, _Limit) ->
    [Coord div ?CHUNK].

chunks_for_wall(Edge, W, H) ->
    [C || C <- unique_chunks_near_wall(Edge, W, H), wall_in_chunk(Edge, C, W, H)].

unique_chunks_near_wall({h, X, Y}, _W, H) ->
    lists:usort([
        chunk_of(X + 0.1, max(0.1, Y - 0.1)),
        chunk_of(X + 0.1, min(H - 0.1, Y + 0.1))
    ]);
unique_chunks_near_wall({v, X, Y}, W, _H) ->
    lists:usort([
        chunk_of(max(0.1, X - 0.1), Y + 0.1),
        chunk_of(min(W - 0.1, X + 0.1), Y + 0.1)
    ]).

chunks_for_item(Tx, Ty) ->
    [chunk_of(Tx + 0.5, Ty + 0.5)].

aoi_cell(X, Y) when is_number(X), is_number(Y) ->
    S = aoi_cell_size(),
    {max(0, trunc(X) div S), max(0, trunc(Y) div S)}.

aoi_max_cell(W, H) ->
    S = aoi_cell_size(),
    {(W - 1) div S, (H - 1) div S}.

aoi_cells_near(X, Y, W, H) ->
    aoi_cells_near(X,Y,W,H,?LOCAL_RANGE).
aoi_cells_near(X,Y,W,H,Radius) when Radius>=0 ->
    Size=aoi_cell_size(),R2=Radius*Radius,
    {Mx, My} = aoi_max_cell(W, H),
    [{Ix, Iy}
     || Iy <- lists:seq(max(0,floor(Y-Radius) div Size),min(My,floor(Y+Radius) div Size)),
        Ix <- lists:seq(max(0,floor(X-Radius) div Size),min(Mx,floor(X+Radius) div Size)),
        aoi_cell_intersects(X,Y,Ix*Size,Iy*Size,Size,R2)].
aoi_cell_intersects(X,Y,Left,Top,Size,R2)->
    Dx=max(Left-X,max(0,X-Left-Size)),Dy=max(Top-Y,max(0,Y-Top-Size)),
    Dx*Dx+Dy*Dy=<R2.

%% Preserve optional authoring labels through legacy load/save tooling as well.
habitat_sections(<<>>,_,Acc)->{ok,Acc};
habitat_sections(<<3:32/little,Size:32/little,B:Size/binary,Rest/binary>>,Size,none)->
    case lists:all(fun(V)->V=<3 end,binary_to_list(B)) of true->habitat_sections(Rest,Size,B);false->error end;
habitat_sections(<<3:32/little,_/binary>>,_,_)->error;
habitat_sections(<<_:32,Size:32/little,_:Size/binary,Rest/binary>>,N,Acc)->habitat_sections(Rest,N,Acc);
habitat_sections(_,_,_)->error.
