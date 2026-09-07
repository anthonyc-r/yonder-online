-module(yonder_store).

-export([
    init/0,
    get_account/1,
    put_account/3,
    register_account/3,
    load_player/1,
    save_player/1,
    commit_transfer/1,
    commit_economy/1,
    commit_ground_decay/2,
    load_world/0,
    save_corner/2,
    save_wall/3,
    save_ground_item/1,
    delete_ground_item/1,
    load_buried/0,
    save_buried/1,
    delete_buried/1,
    next_item_id/0,
    peek_item_id/0,
    load_tree_overlays/0,
    save_tree/1,
    delete_tree/2,
    ensure_next_tree_id/1,
    next_tree_id/0,
    load_forage_until/0,
    save_forage_exhaust/2,
    delete_forage_exhaust/1
]).

-record(account, {username, salt, hash}).
-record(player_data, {username, skills, inventory, selected, x, y, yaw, condition}).
-record(world_meta, {key, value}).
-record(corner, {xy, height_cm, material, rock_height_cm}).
-record(wall, {edge, item_type, quality}).
-record(ground_item, {id, type, item_material, quality, damage, weight, tile_x, tile_y, ox, oy,
                      contents, last_decay_ms, label}).
-record(forage_exhaust, {xy, until_ms}).
-record(world_tree, {id, type, stage, tile_x, tile_y, ox, oy, yaw, scale, planted_ms, gone,
                     quality, damage}).
-record(buried_item, {id, tile_x, tile_y, item}).

init() ->
    Dir = filename:absname("data/mnesia"),
    ok = filelib:ensure_dir(filename:join(Dir, "dummy")),
    ok = ensure_mnesia(Dir),
    create_tables(),
    ok = mnesia:wait_for_tables(
        [account, player_data, world_meta, corner, wall, ground_item, forage_exhaust, world_tree,
         buried_item],
        20000
    ),
    upgrade_schema(),
    ensure_counters(),
    ok.

%% Mnesia is an included application so we can set dir and create the
%% disc schema before it starts. Stopping a dep that rebar3 already
%% booted is what printed the SASL "exited: stopped" report.
ensure_mnesia(Dir) ->
    case application:load(mnesia) of
        ok -> ok;
        {error, {already_loaded, mnesia}} -> ok
    end,
    application:set_env(mnesia, dir, Dir),
    case mnesia:system_info(is_running) of
        yes ->
            case mnesia_ready(Dir) of
                true ->
                    ok;
                false ->
                    _ = application:stop(mnesia),
                    start_mnesia()
            end;
        _ ->
            start_mnesia()
    end.

mnesia_ready(Dir) ->
    same_dir(mnesia:system_info(directory), Dir) andalso mnesia:system_info(use_dir).

same_dir(A, B) ->
    filename:absname(A) =:= filename:absname(B).

start_mnesia() ->
    case mnesia:create_schema([node()]) of
        ok -> ok;
        {error, {_, {already_exists, _}}} -> ok
    end,
    ok = application:ensure_started(mnesia).

create_tables() ->
    create(account, record_info(fields, account), set),
    create(player_data, record_info(fields, player_data), set),
    create(world_meta, record_info(fields, world_meta), set),
    create(corner, record_info(fields, corner), set),
    create(wall, record_info(fields, wall), set),
    create(ground_item, record_info(fields, ground_item), set),
    create(forage_exhaust, record_info(fields, forage_exhaust), set),
    create(world_tree, record_info(fields, world_tree), set),
    create(buried_item, record_info(fields, buried_item), set).

create(Name, Attrs, Type) ->
    case mnesia:create_table(Name, [
        {attributes, Attrs},
        {disc_copies, [node()]},
        {type, Type}
    ]) of
        {atomic, ok} -> ok;
        {aborted, {already_exists, Name}} -> ok
    end.

upgrade_schema() ->
    upgrade_ground_item(),
    upgrade_corner(),
    upgrade_player_data(),
    upgrade_world_tree(),
    ok.

upgrade_ground_item() ->
    case mnesia:table_info(ground_item, attributes) of
        [id, type, quality, tile_x, tile_y, ox, oy] ->
            Fun = fun({ground_item, Id, T, Q, Tx, Ty, Ox, Oy}) ->
                {ground_item, Id, T, yonder_item:default_material(T), Q, 0,
                 yonder_item:default_weight(T), Tx, Ty, Ox, Oy}
            end,
            {atomic, ok} = mnesia:transform_table(
                ground_item,
                Fun,
                [id, type, item_material, quality, damage, weight, tile_x, tile_y, ox, oy]
            ),
            ok;
        [id, type, quality, damage, tile_x, tile_y, ox, oy] ->
            Fun = fun({ground_item, Id, T, Q, D, Tx, Ty, Ox, Oy}) ->
                {ground_item, Id, T, yonder_item:default_material(T), Q, D,
                 yonder_item:default_weight(T), Tx, Ty, Ox, Oy}
            end,
            {atomic, ok} = mnesia:transform_table(
                ground_item,
                Fun,
                [id, type, item_material, quality, damage, weight, tile_x, tile_y, ox, oy]
            ),
            ok;
        [id, type, quality, damage, weight, tile_x, tile_y, ox, oy] ->
            Fun = fun({ground_item, Id, T, Q, D, W, Tx, Ty, Ox, Oy}) ->
                {ground_item, Id, T, yonder_item:default_material(T), Q, D, W, Tx, Ty, Ox, Oy,
                 [], 0, <<>>}
            end,
            {atomic, ok} = mnesia:transform_table(
                ground_item,
                Fun,
                [id, type, item_material, quality, damage, weight, tile_x, tile_y, ox, oy,
                 contents, last_decay_ms, label]
            ),
            ok;
        [id, type, item_material, quality, damage, weight, tile_x, tile_y, ox, oy] ->
            Fun = fun({ground_item, Id, T, Mat, Q, D, W, Tx, Ty, Ox, Oy}) ->
                {ground_item, Id, T, Mat, Q, D, W, Tx, Ty, Ox, Oy, [], 0, <<>>}
            end,
            {atomic, ok} = mnesia:transform_table(
                ground_item,
                Fun,
                [id, type, item_material, quality, damage, weight, tile_x, tile_y, ox, oy,
                 contents, last_decay_ms, label]
            ),
            ok;
        _ ->
            ok
    end.

upgrade_corner() ->
    case mnesia:table_info(corner, attributes) of
        [xy, height_cm, material] ->
            Fun = fun({corner, XY, H, M}) ->
                {H1, M1, RockH} = migrate_corner(XY, H, M),
                {corner, XY, H1, M1, RockH}
            end,
            {atomic, ok} = mnesia:transform_table(
                corner,
                Fun,
                [xy, height_cm, material, rock_height_cm]
            ),
            ok;
        _ ->
            ok
    end.

upgrade_player_data() ->
    case mnesia:table_info(player_data, attributes) of
        [username, skills, inventory, selected, x, y, yaw] ->
            Fun = fun({player_data, User, Skills, Inv, Sel, X, Y, Yaw}) ->
                {player_data, User, Skills, Inv, Sel, X, Y, Yaw, undefined}
            end,
            {atomic, ok} = mnesia:transform_table(
                player_data,
                Fun,
                [username, skills, inventory, selected, x, y, yaw, condition]
            ),
            ok;
        _ ->
            ok
    end.

upgrade_world_tree() ->
    case mnesia:table_info(world_tree, attributes) of
        [id, type, stage, tile_x, tile_y, ox, oy, yaw, scale, planted_ms, gone] ->
            Fun = fun({world_tree, Id, Type, Stage, Tx, Ty, Ox, Oy, Yaw, Scale, Planted, Gone}) ->
                {world_tree, Id, Type, Stage, Tx, Ty, Ox, Oy, Yaw, Scale, Planted, Gone, 0.0, 0}
            end,
            {atomic, ok} = mnesia:transform_table(
                world_tree,
                Fun,
                [id, type, stage, tile_x, tile_y, ox, oy, yaw, scale, planted_ms, gone,
                 quality, damage]
            ),
            ok;
        _ ->
            ok
    end.

%% Old dirt holes stay; rock height is min(saved height, generated rock).
%% A corner already at or below rock becomes exposed rock.
migrate_corner(_XY, H, rock) ->
    {H, rock, H};
migrate_corner({X, Y}, H, M) ->
    RockH = min(H, yonder_map:generated_rock(X, Y)),
    case H =< RockH of
        true -> {RockH, rock, RockH};
        false -> {H, M, RockH}
    end.

ensure_counters() ->
    mnesia:dirty_update_counter(world_meta, next_item_id, 0),
    mnesia:dirty_update_counter(world_meta, next_tree_id, 0),
    ok.

get_account(Username) ->
    case mnesia:dirty_read(account, Username) of
        [#account{salt = Salt, hash = Hash}] -> {ok, Salt, Hash};
        [] -> none
    end.

%% First registration wins, including concurrent login sessions. The caller
%% must verify the returned credentials instead of assuming its proposal won.
register_account(Username, Salt, Hash) ->
    case mnesia:sync_transaction(fun() ->
        case mnesia:read(account,Username,write) of
            [] ->
                mnesia:write(#account{username=Username,salt=Salt,hash=Hash}),
                {ok,Salt,Hash};
            [#account{salt=ExistingSalt,hash=ExistingHash}] ->
                {ok,ExistingSalt,ExistingHash}
        end
    end) of
        {atomic,Account} -> Account;
        {aborted,Reason} -> {error,Reason}
    end.

put_account(Username, Salt, Hash) ->
    ok = mnesia:dirty_write(#account{username = Username, salt = Salt, hash = Hash}).

load_player(Username) ->
    case mnesia:dirty_read(player_data, Username) of
        [#player_data{
            skills = Skills,
            inventory = Inv,
            selected = Sel,
            x = X,
            y = Y,
            yaw = Yaw,
            condition = Cond
        }] ->
            {ok, #{
                skills => Skills,
                inventory => Inv,
                selected => Sel,
                x => X,
                y => Y,
                yaw => Yaw,
                condition => case Cond of
                    undefined -> #{};
                    _ -> Cond
                end
            }};
        [] ->
            none
    end.

save_player(Player) -> mnesia:dirty_write(player_record(Player)).

player_record(#{username := User, skills := Skills, inventory := Inv, selected := Sel,
              x := X, y := Y, yaw := Yaw} = Player) ->
    Cond = yonder_condition:to_store(maps:get(condition, Player, #{})),
    #player_data{
        username = User,
        skills = Skills,
        inventory = Inv,
        selected = Sel,
        x = X,
        y = Y,
        yaw = Yaw,
        condition = Cond
    }.

%% Temporary adapter for the still-live Mnesia world. The extracted plan also
%% has a PostgreSQL adapter; no gameplay rule or notification runs in this TX.
commit_transfer(Plan) -> commit_economy(Plan).

commit_economy(#{before:=Before,player:=After,expected_ground:=Expected,ground:=Changes}=Plan) ->
    User = maps:get(username,Before),
    case mnesia:sync_transaction(fun() ->
        case mnesia:read(player_data,User,write) of
            [#player_data{inventory=Inv,selected=Sel,skills=Skills}] ->
                case {Inv,Sel,Skills} =:= {maps:get(inventory,Before),maps:get(selected,Before),maps:get(skills,Before)} of
                    true -> ok; false -> mnesia:abort(revision_conflict)
                end;
            [] -> mnesia:abort(player_missing)
        end,
        lists:foreach(fun({Id,Value}) ->
            Want = case Value of absent -> []; _ -> [ground_record(Value)] end,
            case mnesia:read(ground_item,Id,write) =:= Want of
                true -> ok; false -> mnesia:abort(revision_conflict)
            end
        end,lists:sort(Expected)),
        Terrain = lists:sort(maps:get(terrain,Plan,[])),
        lists:foreach(fun({XY,Old,_}) ->
            Want = corner_record(XY,Old),
            %% Unedited corners exist only in the immutable imported map.
            %% Once an overlay exists it must match the planned old value.
            case mnesia:read(corner,XY,write) of
                [] -> ok;
                [Want] -> ok;
                _ -> mnesia:abort(revision_conflict)
            end
        end,Terrain),
        Buried = lists:sort([{maps:get(id,I),I} || I<-maps:get(buried,Plan,[])]),
        lists:foreach(fun({Id,Item}) ->
            case mnesia:read(buried_item,Id,write) =:= [buried_record(Item)] of
                true -> ok; false -> mnesia:abort(revision_conflict)
            end
        end,Buried),
        Bury = lists:sort([{maps:get(id,I),I} || I<-maps:get(bury,Plan,[])]),
        lists:foreach(fun({Id,_}) ->
            case mnesia:read(buried_item,Id,write) of
                [] -> ok; _ -> mnesia:abort(revision_conflict)
            end
        end,Bury),
        Walls = lists:sort(maps:get(walls,Plan,[])),
        lists:foreach(fun({Edge,_,_}) ->
            case mnesia:read(wall,Edge,write) of
                [] -> ok; _ -> mnesia:abort(edge_occupied)
            end
        end,Walls),
        Trees = lists:sort([{maps:get(id,Old),Old,New} || {Old,New}<-maps:get(trees,Plan,[])]),
        lists:foreach(fun({Id,Old,_}) ->
            Want = tree_record(Old),
            %% Unedited worldgen trees have no overlay until their first chop.
            case mnesia:read(world_tree,Id,write) of
                [] -> ok;
                [Want] -> ok;
                _ -> mnesia:abort(revision_conflict)
            end
        end,Trees),
        Cooldowns = lists:sort(maps:get(cooldowns,Plan,[])),
        lists:foreach(fun({XY,Old,_}) ->
            Want = case Old of none -> []; _ -> [#forage_exhaust{xy=XY,until_ms=Old}] end,
            case mnesia:read(forage_exhaust,XY,write) =:= Want of
                true -> ok; false -> mnesia:abort(revision_conflict)
            end
        end,Cooldowns),
        lists:foreach(fun({XY,_,New}) -> mnesia:write(corner_record(XY,New)) end,Terrain),
        lists:foreach(fun({Id,_}) -> mnesia:delete({buried_item,Id}) end,Buried),
        lists:foreach(fun({_,Item}) -> mnesia:write(buried_record(Item)) end,Bury),
        lists:foreach(fun({Edge,Type,Q}) -> mnesia:write(#wall{edge=Edge,item_type=Type,quality=Q}) end,Walls),
        lists:foreach(fun
            ({Id,_,gone}) -> mnesia:write(tree_tombstone(Id));
            ({_,_,New}) -> mnesia:write(tree_record(New))
        end,Trees),
        lists:foreach(fun({XY,_,New}) -> mnesia:write(#forage_exhaust{xy=XY,until_ms=New}) end,Cooldowns),
        lists:foreach(fun
            ({put,Item}) -> mnesia:write(ground_record(Item));
            ({delete,Id}) -> mnesia:delete({ground_item,Id})
        end,Changes),
        mnesia:write(player_record(After))
    end,[],3) of
        {atomic,ok} -> ok;
        {aborted,Reason} -> {error,Reason}
    end.

%% Lazy decay has no player actor, but must still compare the stored source
%% and commit before the owner removes the object or refreshes its viewers.
commit_ground_decay(Old,Next) ->
    Id = maps:get(id,Old),
    case mnesia:sync_transaction(fun() ->
        case mnesia:read(ground_item,Id,write) =:= [ground_record(Old)] of
            true -> ok; false -> mnesia:abort(revision_conflict)
        end,
        case Next of gone -> mnesia:delete({ground_item,Id}); _ -> mnesia:write(ground_record(Next)) end
    end,[],3) of
        {atomic,ok} -> ok;
        {aborted,Reason} -> {error,Reason}
    end.

load_world() ->
    Corners = case mnesia:dirty_first(corner) of
        '$end_of_table' ->
            none;
        _ ->
            lists:foldl(
                fun(#corner{xy = XY, height_cm = H, material = M, rock_height_cm = R}, Acc) ->
                    Acc#{XY => {H, M, R}}
                end,
                #{},
                dirty_all(corner)
            )
    end,
    Walls = lists:foldl(
        fun(#wall{edge = E, item_type = T, quality = Q}, Acc) ->
            Acc#{E => {T, Q}}
        end,
        #{},
        dirty_all(wall)
    ),
    Items = lists:foldl(
        fun(#ground_item{id = Id, type = T, item_material = Mat, quality = Q, damage = D, weight = W,
                         tile_x = Tx, tile_y = Ty, ox = Ox, oy = Oy, contents = Contents,
                         last_decay_ms = Last, label = Label}, Acc) ->
            Acc#{Id => yonder_item:normalize(#{
                id => Id, type => T, material => Mat, quality => Q, damage => D, weight => W,
                tile_x => Tx, tile_y => Ty, ox => Ox, oy => Oy,
                contents => case Contents of L when is_list(L) -> L; _ -> [] end,
                last_decay_ms => case Last of N when is_integer(N) -> N; _ -> 0 end,
                label => case Label of B when is_binary(B) -> B; _ -> <<>> end
            })}
        end,
        #{},
        dirty_all(ground_item)
    ),
    {Corners, Walls, Items}.

save_corner({X, Y}, Corner) ->
    ok = mnesia:dirty_write(corner_record({X,Y},Corner)).

corner_record(XY, Corner) ->
    H = yonder_map:corner_height(Corner),
    M = yonder_map:corner_material(Corner),
    R = yonder_map:corner_rock(Corner),
    #corner{xy = XY, height_cm = H, material = M, rock_height_cm = R}.

save_wall(Edge, Type, Quality) ->
    ok = mnesia:dirty_write(#wall{edge = Edge, item_type = Type, quality = Quality}).

save_ground_item(Item) -> mnesia:dirty_write(ground_record(Item)).

ground_record(#{id := Id, type := T, quality := Q, tile_x := Tx, tile_y := Ty, ox := Ox, oy := Oy} = Item) ->
    #ground_item{
        id = Id, type = T, item_material = yonder_item:material(Item),
        quality = Q, damage = yonder_item:damage(Item),
        weight = yonder_item:body_weight(Item),
        tile_x = Tx, tile_y = Ty, ox = Ox, oy = Oy,
        contents = yonder_item:contents(Item),
        last_decay_ms = yonder_item:last_decay_ms(Item),
        label = yonder_item:label(Item)
    }.

delete_ground_item(Id) ->
    mnesia:dirty_delete(ground_item, Id).

load_buried() ->
    Now = erlang:system_time(millisecond),
    lists:foldl(
        fun(#buried_item{id = Id, tile_x = Tx, tile_y = Ty, item = Item}, Acc) ->
            case yonder_item:settle(Item, Now) of
                gone ->
                    mnesia:dirty_delete(buried_item, Id),
                    Acc;
                {scrap, _} ->
                    mnesia:dirty_delete(buried_item, Id),
                    Acc;
                {ok, Item1} ->
                    %% Keep the loaded baseline equal to the stored record so
                    %% later revision checks include settled decay correctly.
                    save_buried(Item1),
                    Key = {Tx, Ty},
                    Acc#{Key => maps:get(Key, Acc, []) ++ [Item1]}
            end
        end,
        #{},
        dirty_all(buried_item)
    ).

save_buried(Item) -> ok = mnesia:dirty_write(buried_record(Item)).

buried_record(#{id := Id, tile_x := Tx, tile_y := Ty} = Item) ->
    #buried_item{
        id = Id, tile_x = Tx, tile_y = Ty, item = Item
    }.

delete_buried(Id) ->
    mnesia:dirty_delete(buried_item, Id).

next_item_id() ->
    mnesia:dirty_update_counter(world_meta, next_item_id, 1).

peek_item_id() ->
    case mnesia:dirty_read(world_meta, next_item_id) of
        [#world_meta{value = N}] -> N;
        [] -> 1
    end.

load_tree_overlays() ->
    lists:foldl(
        fun(#world_tree{id = Id, gone = true}, Acc) ->
                Acc#{Id => gone};
           (#world_tree{
                id = Id, type = Type, stage = Stage, tile_x = Tx, tile_y = Ty,
                ox = Ox, oy = Oy, yaw = Yaw, scale = Scale, planted_ms = Planted,
                quality = Q, damage = Dmg
            }, Acc) ->
                Acc#{Id => yonder_wood:ensure_stats(#{
                    id => Id,
                    type => Type,
                    stage => Stage,
                    tile_x => Tx,
                    tile_y => Ty,
                    ox => Ox,
                    oy => Oy,
                    yaw => Yaw,
                    scale => Scale,
                    planted_ms => Planted,
                    quality => Q,
                    damage => Dmg
                })}
        end,
        #{},
        dirty_all(world_tree)
    ).

save_tree(Tree) -> mnesia:dirty_write(tree_record(Tree)).

tree_record(#{id := Id, type := Type, stage := Stage, tile_x := Tx, tile_y := Ty,
            ox := Ox, oy := Oy, yaw := Yaw, scale := Scale} = T) ->
    T1 = yonder_wood:ensure_stats(T),
    #world_tree{
        id = Id,
        type = Type,
        stage = Stage,
        tile_x = Tx,
        tile_y = Ty,
        ox = Ox,
        oy = Oy,
        yaw = Yaw,
        scale = Scale,
        planted_ms = maps:get(planted_ms, T1, 0),
        gone = false,
        quality = yonder_wood:quality(T1),
        damage = yonder_wood:damage(T1)
    }.

%% Tombstone a worldgen tree so recrafted files do not bring it back.
delete_tree(Id, tombstone) ->
    mnesia:dirty_write(tree_tombstone(Id));
delete_tree(Id, _) ->
    mnesia:dirty_delete(world_tree, Id).

tree_tombstone(Id) ->
    #world_tree{
        id = Id, type = 0, stage = 0, tile_x = 0, tile_y = 0,
        ox = 0.0, oy = 0.0, yaw = 0, scale = 0, planted_ms = 0, gone = true,
        quality = 0.0, damage = 0
    }.

ensure_next_tree_id(Max) when is_integer(Max), Max >= 0 ->
    Cur = case mnesia:dirty_read(world_meta, next_tree_id) of
        [#world_meta{value = N}] when is_integer(N) -> N;
        _ -> 0
    end,
    case Cur >= Max of
        true -> ok;
        false -> ok = mnesia:dirty_write(#world_meta{key = next_tree_id, value = Max})
    end.

next_tree_id() ->
    mnesia:dirty_update_counter(world_meta, next_tree_id, 1).

load_forage_until() ->
    Now = erlang:system_time(millisecond),
    lists:foldl(
        fun(#forage_exhaust{xy = XY, until_ms = Until}, Acc) ->
            case is_integer(Until) andalso Until > Now of
                true ->
                    Acc#{XY => Until};
                false ->
                    mnesia:dirty_delete(forage_exhaust, XY),
                    Acc
            end
        end,
        #{},
        dirty_all(forage_exhaust)
    ).

save_forage_exhaust(XY, Until) ->
    ok = mnesia:dirty_write(#forage_exhaust{xy = XY, until_ms = Until}).

dirty_all(Tab) ->
    mnesia:dirty_select(Tab, [{'_', [], ['$_']}]).

delete_forage_exhaust(XY) -> mnesia:dirty_delete(forage_exhaust, XY), ok.
