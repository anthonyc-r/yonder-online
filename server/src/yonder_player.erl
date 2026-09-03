-module(yonder_player).

-export([
    new/1,
    load_or_new/1,
    save/1,
    add_item/2,
    take_selected/1,
    take_index/2,
    apply_damage/3,
    select/2,
    selected_item/1,
    clamp_selected/1,
    z/2,
    public/1
]).

new(Username) ->
    #{
        username => Username,
        skills => #{foraging => 1.0, carpentry => 1.0, digging => 1.0},
        inventory => [],
        selected => none,
        x => 16.0,
        y => 16.0,
        yaw => 0.0,
        last_move_us => erlang:monotonic_time(microsecond),
        last_forage_us => 0,
        last_dig_us => 0
    }.

load_or_new(Username) ->
    case yonder_store:load_player(Username) of
        none ->
            P = new(Username),
            save(P),
            P;
        {ok, Data} ->
            P = new(Username),
            P#{
                skills := maps:get(skills, Data),
                inventory := yonder_item:settle_list(maps:get(inventory, Data)),
                selected := maps:get(selected, Data),
                x := maps:get(x, Data),
                y := maps:get(y, Data),
                yaw := maps:get(yaw, Data)
            }
    end.

save(Player) ->
    yonder_store:save_player(Player).

add_item(Player, Item) ->
    Inv = maps:get(inventory, Player) ++ [yonder_item:normalize(Item)],
    clamp_selected(Player#{inventory := Inv}).

%% Damages the item at 0-based index. At 100 damage a non-scrap item becomes
%% scraps; scraps at 100 are removed. Returns {ok, LogOrEmpty, Player}.
apply_damage(#{inventory := Inv} = Player, Idx, Amount)
  when is_integer(Idx), Idx >= 0, Idx < length(Inv) ->
    {Keep, [Item | Tail]} = lists:split(Idx, Inv),
    case yonder_item:apply_damage(Item, Amount) of
        {ok, Item1} ->
            {ok, <<>>, Player#{inventory := Keep ++ [Item1 | Tail]}};
        {scrap, Scrap} ->
            Name = yonder:item_name(maps:get(type, Item)),
            Text = iolist_to_binary(
                io_lib:format("Your ~s disintegrates into scraps.", [Name])
            ),
            {ok, Text, Player#{inventory := Keep ++ [Scrap | Tail]}};
        gone ->
            P1 = clamp_selected(Player#{inventory := Keep ++ Tail}),
            {ok, <<"Your scraps crumble to nothing.">>, P1}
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
    Player1 = clamp_selected(Player#{inventory := Keep ++ Tail}),
    {ok, Taken, Player1};
take_index(_, _) ->
    {error, <<"Nothing selected">>}.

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

z(Player, Corners) ->
    yonder_map:height_at(Corners, maps:get(x, Player), maps:get(y, Player)) + 0.05.

public(#{id := Id, username := Name, x := X, y := Y, yaw := Yaw}) ->
    #{id => Id, name => Name, x => X, y => Y, yaw => Yaw}.
