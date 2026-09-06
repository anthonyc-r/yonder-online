-module(yonder_player).

-export([
    new/1,
    new/2,
    load_or_new/2,
    save/1,
    add_item/2,
    take_selected/1,
    take_index/2,
    take_id/2,
    replace_id/3,
    item_by_id/2,
    item_index/2,
    apply_damage/3,
    apply_damage_id/3,
    settle_inventory/1,
    settle_inventory/2,
    select/2,
    selected_item/1,
    clamp_selected/1,
    z/4,
    public/1
]).

new(Username) ->
    new(Username, {0.0, 0.0}).

new(Username, {X, Y}) ->
    #{
        username => Username,
        skills => #{foraging => 1.0, carpentry => 1.0, digging => 1.0, woodcutting => 1.0},
        inventory => [],
        selected => none,
        x => X,
        y => Y,
        yaw => 0.0,
        last_move_us => erlang:monotonic_time(microsecond),
        moving => false,
        last_forage_us => 0,
        last_dig_us => 0,
        condition => yonder_condition:new()
    }.

load_or_new(Username, Spawn) ->
    case yonder_store:load_player(Username) of
        none ->
            P = new(Username, Spawn),
            save(P),
            P;
        {ok, Data} ->
            P = new(Username, Spawn),
            Skills0 = maps:get(skills, Data),
            Skills = Skills0#{
                foraging => maps:get(foraging, Skills0, 1.0),
                carpentry => maps:get(carpentry, Skills0, 1.0),
                digging => maps:get(digging, Skills0, 1.0),
                woodcutting => maps:get(woodcutting, Skills0, 1.0)
            },
            P#{
                skills := Skills,
                inventory := yonder_item:settle_list(maps:get(inventory, Data)),
                selected := maps:get(selected, Data),
                x := maps:get(x, Data),
                y := maps:get(y, Data),
                yaw := maps:get(yaw, Data),
                condition := yonder_condition:from_store(maps:get(condition, Data, #{}))
            }
    end.

save(Player) ->
    yonder_store:save_player(Player).

add_item(Player, Item) ->
    Inv = maps:get(inventory, Player) ++ [yonder_item:normalize(Item)],
    clamp_selected(Player#{inventory := Inv}).

%% Damages the item at 0-based index. Droppable items are perishable and
%% vanish at 100. Returns {ok, LogOrEmpty, Player}.
apply_damage(#{inventory := Inv} = Player, Idx, Amount)
  when is_integer(Idx), Idx >= 0, Idx < length(Inv) ->
    {Keep, [Item | Tail]} = lists:split(Idx, Inv),
    case yonder_item:apply_damage(Item, Amount) of
        {ok, Item1} ->
            {ok, <<>>, Player#{inventory := Keep ++ [Item1 | Tail]}};
        {scrap, Scrap} ->
            Text = iolist_to_binary(
                io_lib:format("Your ~s disintegrates into scraps.", [yonder_item:display_name(Item)])
            ),
            {ok, Text, Player#{inventory := Keep ++ [Scrap | Tail]}};
        gone ->
            P1 = adjust_selected_after_remove(Player#{inventory := Keep ++ Tail}, Idx),
            {ok, gone_text(Item), P1}
    end;
apply_damage(Player, _, _) ->
    {ok, <<>>, Player}.

take_selected(Player) ->
    case maps:get(selected, Player) of
        none -> {error, <<"Nothing selected">>};
        Idx -> take_index(Player, Idx)
    end.

take_index(#{inventory := Inv} = Player, Idx) when Idx >= 0, Idx < length(Inv) ->
    {Keep, [Taken | Tail]} = lists:split(Idx, Inv),
    Player1 = adjust_selected_after_remove(Player#{inventory := Keep ++ Tail}, Idx),
    {ok, Taken, Player1};
take_index(_, _) ->
    {error, <<"Nothing selected">>}.

take_id(Player, Id) ->
    case item_index(Player, Id) of
        {ok, Idx} -> take_index(Player, Idx);
        none -> {error, <<"No such item">>}
    end.

%% Replace the item with this id in place, keeping inventory order and selection.
replace_id(Player, Id, NewItem) ->
    case item_index(Player, Id) of
        {ok, Idx} ->
            Inv = maps:get(inventory, Player),
            {Keep, [Old | Tail]} = lists:split(Idx, Inv),
            Item = yonder_item:normalize(NewItem#{id => maps:get(id, Old)}),
            {ok, Player#{inventory := Keep ++ [Item | Tail]}};
        none ->
            {error, <<"No such item">>}
    end.

item_by_id(#{inventory := Inv}, Id) ->
    case lists:filter(fun(#{id := I}) -> I =:= Id; (_) -> false end, Inv) of
        [Item | _] -> {ok, Item};
        [] -> none
    end;
item_by_id(_, _) ->
    none.

item_index(#{inventory := Inv}, Id) ->
    item_index(Inv, Id, 0);
item_index(_, _) ->
    none.

item_index([#{id := Id} | _], Id, Idx) ->
    {ok, Idx};
item_index([_ | Rest], Id, Idx) ->
    item_index(Rest, Id, Idx + 1);
item_index([], _, _) ->
    none.

apply_damage_id(Player, Id, Amount) ->
    case item_index(Player, Id) of
        {ok, Idx} -> apply_damage(Player, Idx, Amount);
        none -> {ok, <<>>, Player}
    end.

%% Advance clock decay on carried items. Returns {Player, GoneLogTexts}.
settle_inventory(Player) ->
    settle_inventory(Player, erlang:system_time(millisecond)).

settle_inventory(#{inventory := Inv} = Player, Now) ->
    New = yonder_item:settle_list(Inv, Now),
    Logs = [
        gone_text(I)
        || I <- Inv,
           not lists:any(fun(J) -> maps:get(id, J, undefined) =:= maps:get(id, I, undefined) end, New)
    ],
    {clamp_selected(Player#{inventory := New}), Logs};
settle_inventory(Player, _) ->
    {Player, []}.

adjust_selected_after_remove(#{selected := none} = Player, _Idx) ->
    Player;
adjust_selected_after_remove(#{selected := Sel} = Player, Idx)
  when is_integer(Sel), Sel > Idx ->
    clamp_selected(Player#{selected := Sel - 1});
adjust_selected_after_remove(Player, _Idx) ->
    clamp_selected(Player).

select(Player, 255) ->
    Player#{selected := none};
select(#{inventory := Inv} = Player, Slot) when Slot >= 0, Slot < length(Inv) ->
    Player#{selected := Slot};
select(Player, _) ->
    Player.

selected_item(#{inventory := Inv, selected := Idx}) when is_integer(Idx), Idx >= 0, Idx < length(Inv) ->
    {ok, lists:nth(Idx + 1, Inv)};
selected_item(_) ->
    none.

clamp_selected(#{inventory := []} = Player) ->
    Player#{selected := none};
clamp_selected(#{selected := none} = Player) ->
    Player;
clamp_selected(#{inventory := Inv, selected := Sel} = Player) when is_integer(Sel) ->
    Player#{selected := max(0, min(length(Inv) - 1, Sel))};
clamp_selected(Player) ->
    Player.

z(Player, Corners, W, H) ->
    yonder_map:surface_z(Corners, maps:get(x, Player), maps:get(y, Player), W, H).

public(#{id := Id, username := Name, x := X, y := Y, yaw := Yaw}) ->
    #{id => Id, name => Name, x => X, y => Y, yaw => Yaw}.

gone_text(#{type := corpse}) -> <<"The corpse rots away.">>;
gone_text(#{type := skeleton}) -> <<"The skeleton crumbles to dust.">>;
gone_text(#{type := scrap}) -> <<"Your scraps crumble to nothing.">>;
gone_text(Item) ->
    iolist_to_binary(io_lib:format("Your ~s falls apart.", [yonder_item:display_name(Item)])).
