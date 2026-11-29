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
    apply_wear_id/3,
    settle_inventory/1,
    settle_inventory/2,
    select/2,
    selected_item/1,
    activated_item/1,
    clamp_selected/1,
    z/4,
    public/1
]).

new(Username) ->
    new(Username, {0.0, 0.0}).

new(Username, {X, Y}) ->
    #{
        username => Username,
        skills => (maps:from_list([{S,1.0} || S<-yonder_catalogue:skills()]))#{mind=>10.0,strength=>10.0},
        inventory => [],
        selected => none,
        selected_water => none,
        equipment => yonder_equipment:empty(),
        strength_trained_at=>erlang:system_time(millisecond),strength_decay_at=>erlang:system_time(millisecond),strength_effort=>0.0,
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
    yonder_store:load_or_new_player(Username,Spawn).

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
    case selected_item(Player) of
        none -> {error, <<"Nothing selected">>};
        {ok,Item} -> take_id(Player, maps:get(id,Item))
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

apply_wear_id(Player, Id, Workload) ->
    case item_by_id(Player,Id) of
        {ok,I}->apply_damage_id(Player,Id,yonder_item:wear_amount(I,Workload));
        none->{ok,<<>>,Player}
    end.

apply_damage_id(Player, Id, Amount) ->
    case item_index(Player, Id) of
        {ok, Idx} -> apply_damage(Player, Idx, Amount);
        none -> {ok, <<>>, Player}
    end.

%% Advance carried-item effects while passive decay is paused.
%% Returns {Player, GoneLogTexts}.
settle_inventory(Player) ->
    settle_inventory(Player, erlang:system_time(millisecond)).

settle_inventory(#{inventory := Inv} = Player, Now) ->
    %% Decay writes a timestamp even when visible damage has not changed.
    %% Keep settlement below the 64-row transaction limit (including the
    %% player), leaving room for the action that triggered settlement. Oldest
    %% roots go first so later slots cannot starve, but inventory order stays.
    Ordered = lists:keysort(1,[{yonder_item:last_decay_ms(I),I} || I<-Inv]),
    Batch = settlement_batch(Ordered,32,#{}),
    New = lists:append([case maps:is_key(maps:get(id,I),Batch) of
        true -> yonder_item:settle_list([I],Now);
        false -> [I]
    end || I<-Inv]),
    Logs = [
        gone_text(I)
        || I <- Inv,
           not lists:any(fun(J) -> maps:get(id, J, undefined) =:= maps:get(id, I, undefined) end, New)
    ],
    {clamp_selected(Player#{inventory := New}), Logs};
settle_inventory(Player, _) ->
    {Player, []}.

settlement_batch([],_,Batch) -> Batch;
settlement_batch(_,Budget,Batch) when Budget=<0 -> Batch;
settlement_batch([{_,I}|Rest],Budget,Batch) ->
    Cost = settlement_size(I),
    case Cost=<Budget orelse map_size(Batch)=:=0 of
        true -> settlement_batch(Rest,Budget-Cost,Batch#{maps:get(id,I)=>true});
        false -> settlement_batch(Rest,Budget,Batch)
    end.
settlement_size(I) ->
    1 + lists:sum([settlement_size(C) || C<-yonder_lock:children(I)]).

adjust_selected_after_remove(#{selected := none} = Player, _Idx) ->
    Player;
adjust_selected_after_remove(#{selected := Sel} = Player, Idx)
  when is_integer(Sel), Sel > Idx ->
    clamp_selected(Player#{selected := Sel - 1});
adjust_selected_after_remove(Player, _Idx) ->
    clamp_selected(Player).

select(Player, 255) ->
    Player#{selected := none,selected_water=>none};
select(#{inventory := Inv} = Player, Slot) when Slot >= 0, Slot < length(Inv) ->
    Player#{selected := Slot,selected_water=>none};
select(Player, _) ->
    Player.

selected_item(Player)->
    case yonder_action_tool:selection(Player) of
        current->activated_item(Player);
        Id when is_integer(Id)->item_by_id(Player,Id);
        _->none
    end.
activated_item(#{inventory := Inv, selected := Idx}) when is_integer(Idx), Idx >= 0, Idx < length(Inv) ->
    {ok, lists:nth(Idx + 1, Inv)};
activated_item(_) ->
    none.

clamp_selected(#{inventory := []} = Player) ->
    Player#{selected := none};
clamp_selected(#{selected := none} = Player) ->
    Player;
clamp_selected(#{inventory := Inv, selected := Sel} = Player) when is_integer(Sel) ->
    Player#{selected := max(0, min(length(Inv) - 1, Sel))};
clamp_selected(Player) ->
    Player.

z(#{ship_id:=Id,z:=Z},_,_,_) when Id=/=0 -> Z;
z(#{mine_cell:=Id,floor_z:=Z},_,_,_) when Id=/=0 -> Z+0.05;
z(#{locomotion:=#{z:=Z}},_,_,_) -> Z;
z(Player, Corners, W, H) ->
    yonder_map:surface_z(Corners, maps:get(x, Player), maps:get(y, Player), W, H).

public(#{id := Id, username := Name, x := X, y := Y, yaw := Yaw}) ->
    #{id => Id, name => Name, x => X, y => Y, yaw => Yaw}.

gone_text(#{type := corpse}) -> <<"The corpse rots away.">>;
gone_text(#{type := skeleton}) -> <<"The skeleton crumbles to dust.">>;
gone_text(#{type := scrap}) -> <<"Your scraps crumble to nothing.">>;
gone_text(Item) ->
    iolist_to_binary(io_lib:format("Your ~s falls apart.", [yonder_item:display_name(Item)])).
