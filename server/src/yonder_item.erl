-module(yonder_item).

-export([
    new/3,
    new/4,
    new/5,
    damage/1,
    material/1,
    display_name/1,
    weight/1,
    default_weight/1,
    min_weight/0,
    default_material/1,
    roll_weight/1,
    kg_to_u16/1,
    u16_to_kg/1,
    normalize/1,
    apply_damage/2,
    settle/1,
    settle_list/1,
    combinable/1,
    can_combine/2,
    combine/2
]).

-define(DMG_MAX, 100).

new(Id, Type, Quality) ->
    new(Id, Type, Quality, default_weight(Type)).

new(Id, Type, Quality, Weight) ->
    new(Id, Type, Quality, Weight, default_material(Type)).

new(Id, Type, Quality, Weight, Material) ->
    #{
        id => Id,
        type => Type,
        material => Material,
        quality => Quality,
        damage => 0,
        weight => clamp_weight(Weight)
    }.

damage(Item) ->
    clamp_dmg(maps:get(damage, Item, 0)).

material(Item) when is_map(Item) ->
    case maps:get(material, Item, undefined) of
        undefined -> default_material(maps:get(type, Item, undefined));
        Mat -> Mat
    end;
material(_) ->
    none.

display_name(Item) ->
    TypeName = yonder:item_name(maps:get(type, Item, undefined)),
    case material(Item) of
        none ->
            TypeName;
        Mat ->
            MatName = yonder:item_material_name(Mat),
            <<MatName/binary, " ", TypeName/binary>>
    end.

weight(Item) when is_map(Item) ->
    case maps:get(weight, Item, undefined) of
        undefined -> default_weight(maps:get(type, Item, scrap));
        W -> clamp_weight(W)
    end;
weight(_) ->
    0.1.

default_weight(stick) -> 0.3;
default_weight(rock) -> 0.2;
default_weight(dirt) -> 20.0;
default_weight(sand) -> 20.0;
default_weight(peat) -> 20.0;
default_weight(wooden_wall) -> 1.5;
default_weight(scrap) -> 0.1;
default_weight(crude_knife) -> 0.15;
default_weight(shaft) -> 0.2;
default_weight(handle) -> 0.1;
default_weight(shovel_head) -> 1.0;
default_weight(shovel) -> 1.2;
default_weight(blackberry) -> 0.05;
default_weight(bread) -> 0.2;
default_weight(cooked_meat) -> 0.3;
default_weight(stew) -> 0.5;
default_weight(water) -> 0.3;
default_weight(_) -> 0.2.

min_weight() -> 0.05.

default_material(rock) -> stone;
default_material(crude_knife) -> stone;
default_material(shovel_head) -> stone;
default_material(shovel) -> stone;
default_material(_) -> none.

%% ±20% around the type default, at least 50 g.
roll_weight(Type) ->
    Base = default_weight(Type),
    Factor = 0.80 + rand:uniform() * 0.40,
    clamp_weight(Base * Factor).

kg_to_u16(Kg) when is_number(Kg) ->
    max(0, min(65535, round(Kg * 1000)));
kg_to_u16(_) ->
    0.

u16_to_kg(G) when is_integer(G), G >= 0 ->
    G / 1000.0;
u16_to_kg(_) ->
    0.0.

normalize(Item) when is_map(Item) ->
    Item#{damage => damage(Item), weight => weight(Item), material => material(Item)};
normalize(Item) ->
    Item.

%% {ok, Item} | {scrap, Scrap} | gone
apply_damage(Item, Amount) ->
    Item1 = normalize(Item),
    Add = if is_number(Amount), Amount > 0 -> Amount; true -> 0 end,
    D1 = clamp_dmg(damage(Item1) + Add),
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
    Item#{type := scrap, material := none, damage := 0}.

clamp_dmg(D) when is_integer(D) ->
    max(0, min(?DMG_MAX, D));
clamp_dmg(D) when is_float(D) ->
    max(0, min(?DMG_MAX, round(D)));
clamp_dmg(_) ->
    0.

clamp_weight(W) when is_number(W), W > 0 ->
    round(W * 1000) / 1000;
clamp_weight(_) ->
    min_weight().

%% Rocks and bulk soil can be merged into one item.
combinable(rock) -> true;
combinable(dirt) -> true;
combinable(sand) -> true;
combinable(peat) -> true;
combinable(#{type := Type}) -> combinable(Type);
combinable(_) -> false.

can_combine(A, B) when is_map(A), is_map(B) ->
    maps:get(id, A, undefined) =/= maps:get(id, B, undefined) andalso
        maps:get(type, A) =:= maps:get(type, B) andalso
        combinable(A) andalso
        material(A) =:= material(B);
can_combine(_, _) ->
    false.

%% Keep absorbs Add: same type/material, summed weight, mass-weighted QL and damage.
combine(Keep, Add) ->
    case can_combine(Keep, Add) of
        false ->
            {error, <<"Those cannot be combined">>};
        true ->
            Wa = weight(Keep),
            Wb = weight(Add),
            W = Wa + Wb,
            Q = (maps:get(quality, Keep) * Wa + maps:get(quality, Add) * Wb) / W,
            Dmg = round((damage(Keep) * Wa + damage(Add) * Wb) / W),
            {ok, Keep#{
                weight => clamp_weight(W),
                quality => max(1.0, min(100.0, Q)),
                damage => clamp_dmg(Dmg)
            }}
    end.
