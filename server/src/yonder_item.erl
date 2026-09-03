-module(yonder_item).

-export([
    new/3,
    damage/1,
    normalize/1,
    apply_damage/2,
    settle/1,
    settle_list/1
]).

-define(DMG_MAX, 100).

new(Id, Type, Quality) ->
    #{id => Id, type => Type, quality => Quality, damage => 0}.

damage(Item) ->
    clamp(maps:get(damage, Item, 0)).

normalize(Item) when is_map(Item) ->
    Item#{damage => damage(Item)};
normalize(Item) ->
    Item.

%% {ok, Item} | {scrap, Scrap} | gone
apply_damage(Item, Amount) ->
    Item1 = normalize(Item),
    Add = if is_number(Amount), Amount > 0 -> Amount; true -> 0 end,
    D1 = clamp(damage(Item1) + Add),
    Item2 = Item1#{damage := D1},
    case D1 >= ?DMG_MAX of
        false ->
            {ok, Item2};
        true ->
            case maps:get(type, Item2, undefined) of
                scrap -> gone;
                _ -> {scrap, to_scrap(Item2)}
            end
    end.

settle(Item) ->
    apply_damage(Item, 0).

settle_list(Items) when is_list(Items) ->
    lists:filtermap(
        fun(I) ->
            case settle(I) of
                {ok, I1} -> {true, I1};
                {scrap, Scrap} -> {true, Scrap};
                gone -> false
            end
        end,
        Items
    );
settle_list(_) ->
    [].

to_scrap(Item) ->
    Item#{type := scrap, damage := 0}.

clamp(D) when is_integer(D) ->
    max(0, min(?DMG_MAX, D));
clamp(D) when is_float(D) ->
    max(0, min(?DMG_MAX, round(D)));
clamp(_) ->
    0.
