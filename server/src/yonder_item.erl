-module(yonder_item).

-export([
    new/3,
    new/4,
    new/5,
    damage/1,
    material/1,
    display_name/1,
    body_weight/1,
    weight/1,
    default_weight/1,
    min_weight/0, min_weight/1,
    default_material/1,
    roll_weight/1,
    kg_to_u16/1,
    kg_to_u32/1,
    u16_to_kg/1,
    u32_to_kg/1,
    normalize/1,
    canonical_surface/1,
    apply_damage/2,
    add_damage/2,
    settle/1,
    settle/2,
    settle_at/3,
    settle_list/1,
    settle_list/2,
    combinable/1,
    can_combine/2,
    combine/2,
    is_container/1,
    is_perishable/1,
    contents/1,
    take_content/2,
    content_by_id/2,
    make_corpse/4,
    make_skeleton/2,
    strip_world/1,
    decay_ms/1,
    last_decay_ms/1,
    label/1,
    advance/3,
    advance/2
]).

-define(DMG_MAX, 100).
-define(CORPSE_DECAY_MS, 172800000).
-define(CORPSE_BODY_KG, 80.0).
-define(SKELETON_KG, 15.0).

new(Id, Type, Quality) ->
    new(Id, Type, Quality, default_weight(Type)).

new(Id, Type, Quality, Weight) ->
    new(Id, Type, Quality, Weight, default_material(Type)).

new(Id, lock, Quality, Weight, Material) ->
    (new(Id, key, Quality, Weight, Material))#{type=>lock,lock_id=>Id};
new(Id, Type, Quality, Weight, Material) ->
    #{
        id => Id,
        type => Type,
        material => Material,
        quality => Quality,
        damage => 0,
        weight => clamp_weight(Weight),
        last_decay_ms => erlang:system_time(millisecond)
    }.

damage(Item) ->
    clamp_dmg(maps:get(damage, Item, 0)).

material(Item) when is_map(Item) ->
    Type = maps:get(type, Item, undefined),
    case maps:get(material, Item, undefined) of
        undefined -> default_material(Type);
        none when Type =:= log; Type =:= felled_tree -> pine;
        Mat -> Mat
    end;
material(_) ->
    none.

label(Item) when is_map(Item) ->
    case maps:get(label, Item, <<>>) of
        L when is_binary(L) -> L;
        L when is_list(L) -> unicode:characters_to_binary(L);
        _ -> <<>>
    end;
label(_) ->
    <<>>.

display_name(#{type := settlement_writ} = Item) ->
    case label(Item) of <<>> -> <<"settlement writ">>; Name -> <<"settlement writ: ", Name/binary>> end;
display_name(#{type := corpse} = Item) ->
    case label(Item) of
        <<>> -> <<"corpse">>;
        Name -> <<Name/binary, "'s corpse">>
    end;
display_name(#{type := felled_tree} = Item) ->
    case yonder:item_material_name(material(Item)) of
        <<>> -> <<"felled tree">>;
        Sp -> <<"felled ", Sp/binary, " tree">>
    end;
display_name(Item) ->
    TypeName = yonder:item_name(maps:get(type, Item, undefined)),
    case material(Item) of
        none ->
            TypeName;
        Mat ->
            MatName = yonder:item_material_name(Mat),
            case MatName of
                <<>> -> TypeName;
                _ -> <<MatName/binary, " ", TypeName/binary>>
            end
    end.

body_weight(Item) when is_map(Item) ->
    case maps:get(weight, Item, undefined) of
        undefined -> default_weight(maps:get(type, Item, scrap));
        W -> clamp_weight(W)
    end;
body_weight(_) ->
    0.1.

weight(Item) when is_map(Item) ->
    body_weight(Item) + maps:get(ink_ul,Item,0)/1000000 + lists:sum([weight(C) || C <- yonder_lock:children(Item)]);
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
default_weight(corpse) -> ?CORPSE_BODY_KG;
default_weight(skeleton) -> ?SKELETON_KG;
default_weight(hatchet_head) -> 1.0;
default_weight(hatchet) -> 1.1;
default_weight(log) -> 20.0;
default_weight(felled_tree) -> 80.0;
default_weight(T) -> maps:get(weight,yonder_catalogue:item(T),0.2).

min_weight() -> 0.05.
min_weight(#{type:=T}) -> min_weight(T);
min_weight(T) when T=:=rough_gem;T=:=cut_gem;T=:=metal;T=:=small_nail;T=:=large_nail;T=:=metal_hook -> 0.000001;
min_weight(T) -> case yonder_catalogue:item(T) of #{}=M when map_size(M)>0 -> 0.001; _ -> min_weight() end.

default_material(rock) -> stone;
default_material(crude_knife) -> stone;
default_material(shovel_head) -> stone;
default_material(shovel) -> stone;
default_material(hatchet_head) -> stone;
default_material(hatchet) -> stone;
default_material(log) -> pine;
default_material(felled_tree) -> pine;
default_material(T) -> maps:get(material,yonder_catalogue:item(T),none).

%% Crop seeds are a complete planting portion; jitter could make a find unusable.
roll_weight(Type) when Type=:=wheat_seed;Type=:=barley_seed;Type=:=flax_seed;Type=:=hemp_seed;
                       Type=:=carrot_seed;Type=:=onion_seed;Type=:=potato_seed;Type=:=flower_seed ->
    default_weight(Type);
%% Other finds vary ±20% around the type default.
roll_weight(Type) ->
    Base = default_weight(Type),
    Factor = 0.80 + rand:uniform() * 0.40,
    clamp_weight(Base * Factor).

kg_to_u16(Kg) when is_number(Kg) ->
    max(0, min(65535, round(Kg * 1000)));
kg_to_u16(_) ->
    0.

kg_to_u32(Kg) when is_number(Kg) ->
    max(0, min(4294967295, round(Kg * 1000)));
kg_to_u32(_) ->
    0.

u16_to_kg(G) when is_integer(G), G >= 0 ->
    G / 1000.0;
u16_to_kg(_) ->
    0.0.

u32_to_kg(G) when is_integer(G), G >= 0 ->
    G / 1000.0;
u32_to_kg(_) ->
    0.0.

canonical_surface(#{type:=flattened_dirt}=Item) -> Item#{type=>packed_dirt};
canonical_surface(Item) -> Item.

normalize(#{type:=flattened_dirt}=Item) -> normalize(canonical_surface(Item));
normalize(Item) when is_map(Item) ->
    Item#{
        damage => damage(Item),
        weight => body_weight(Item),
        material => material(Item),
        last_decay_ms => last_decay_ms(Item)
    };
normalize(Item) ->
    Item.

last_decay_ms(Item) when is_map(Item) ->
    case maps:get(last_decay_ms, Item, 0) of
        N when is_integer(N), N > 0 -> N;
        _ -> 0
    end;
last_decay_ms(_) ->
    0.

is_container(#{vessel:=_}) -> true;
is_container(#{type := Type}) -> is_container(Type);
is_container(crucible) -> true;
is_container(bookcase) -> true;
is_container(fountain_pen) -> true;
is_container(ink_bottle) -> true;
is_container(ship_hold) -> true;
is_container(corpse) -> true;
is_container(market_stall) -> true;
is_container(settlement_marker) -> true;
is_container(animal_feeder) -> true;
is_container(watering_can) -> true;
is_container(T) when T=:=chest; T=:=barrel; T=:=cupboard; T=:=campfire; T=:=furnace; T=:=brick_oven -> true;
is_container(_) -> false.

is_perishable(#{type := Type}) -> is_perishable(Type);
is_perishable(Type) when is_atom(Type) -> decay_ms(Type) > 0;
is_perishable(_) -> false.

contents(#{contents := C}) when is_list(C) -> C;
contents(_) -> [].

content_by_id(Item, Id) ->
    case lists:filter(fun(#{id := I}) -> I =:= Id; (_) -> false end, contents(Item)) of
        [Found | _] -> {ok, Found};
        [] -> none
    end.

take_content(Container, Id) ->
    split_content(contents(Container), Id, [], Container).

split_content([#{id := Id} = Taken | Rest], Id, Acc, Container) ->
    {ok, Taken, Container#{contents => lists:reverse(Acc) ++ Rest}};
split_content([H | Rest], Id, Acc, Container) ->
    split_content(Rest, Id, [H | Acc], Container);
split_content([], _, _, _) ->
    none.

strip_world(Item) when is_map(Item) ->
    maps:without([tile_x, tile_y, ox, oy, mine_cell, floor_z], Item);
strip_world(Item) ->
    Item.

make_corpse(Id, Label, Contents, Now) ->
    Body = new(Id, corpse, 10.0, ?CORPSE_BODY_KG),
    Body#{
        label => Label,
        contents => [strip_world(C) || C <- Contents],
        last_decay_ms => Now
    }.

make_skeleton(Id, Now) ->
    (new(Id, skeleton, 10.0, ?SKELETON_KG))#{last_decay_ms => Now}.

decay_ms(#{vessel:=_}) -> 7776000000;
decay_ms(#{fixed:=true}) -> 0;
decay_ms(#{garden:=_}) -> 0;
decay_ms(#{plant_material:=_}) -> 0;
decay_ms(#{crop:=_}) -> 0;
decay_ms(#{type := Type}) -> decay_ms(Type);
decay_ms(T) when T=:=silver_coin;T=:=copper_coin;T=:=gold_coin -> 0;
decay_ms(settlement_writ) -> 0;
decay_ms(blackberry) -> 86400000;
decay_ms(bread) -> 86400000;
decay_ms(T) when T=:=trout;T=:=perch;T=:=eel;T=:=pike;T=:=carp;T=:=mackerel;T=:=bass;T=:=cod;T=:=cooked_fish;T=:=worms -> 86400000;
decay_ms(cooked_meat) -> 86400000;
decay_ms(stew) -> 86400000;
decay_ms(water) -> 86400000;
decay_ms(corpse) -> ?CORPSE_DECAY_MS;
decay_ms(skeleton) -> ?CORPSE_DECAY_MS;
decay_ms(stick) -> 604800000;
decay_ms(shaft) -> 604800000;
decay_ms(handle) -> 604800000;
decay_ms(wooden_wall) -> 604800000;
decay_ms(peat) -> 604800000;
decay_ms(dirt) -> 1209600000;
decay_ms(sand) -> 1209600000;
decay_ms(rock) -> 1209600000;
decay_ms(scrap) -> 1209600000;
decay_ms(crude_knife) -> 1209600000;
decay_ms(shovel_head) -> 1209600000;
decay_ms(shovel) -> 1209600000;
decay_ms(hatchet_head) -> 1209600000;
decay_ms(hatchet) -> 1209600000;
decay_ms(log) -> 604800000;
decay_ms(felled_tree) -> 604800000;
decay_ms(T) -> case map_size(yonder_catalogue:item(T)) of 0 -> 0; _ -> 1209600000 end.

%% {ok, Item} | {scrap, Scrap} | gone
advance(Item, Now) when is_map(Item), is_integer(Now) ->
    advance(Item, Now, yonder_decay:claims(Item));
advance(Item, _) ->
    {ok, normalize(Item)}.

advance(Item, Now, Claims) ->
    Evolved=yonder_expansion:evolve(yonder_decay:structures(yonder_lock:age(Item,Now,Claims),Now),Now),
    Item1=normalize(advance_contents(Evolved,Now,Claims)),
    Stamped=stamp(Item1,Now),
    fate(yonder_documents:age_ink(yonder_decay:age(Stamped,Now,decay_ms(Stamped),Claims),Now,Claims)).

advance_contents(#{vessel:=_}=Item, Now, Claims) ->
    case contents(Item) of
        []->Item;
        List->Index=(Now div 1000) rem length(List),
            {Left,[Selected|Right]}=lists:split(Index,List),
            Next=settle_content(Selected,Now,Claims),
            Item#{contents=>Left++Next++Right}
    end;
advance_contents(Item, Now, Claims) ->
    case contents(Item) of
        [] -> Item;
        List -> Item#{contents => lists:flatmap(fun(I)->settle_content(I,Now,Claims) end,List)}
    end.

%% A destroyed nested host spills into its parent, just as a ground host
%% spills into the world. Attachments retain their own identity and condition.
settle_content(I,Now,Claims)->
    case settle_claims(I,Now,Claims) of
        {ok,N}->[N]++yonder_lock:released(I,N,Now,Claims);
        {scrap,N}->[N]++nested_spill(I,Now,Claims);
        gone->nested_spill(I,Now,Claims)
    end.
nested_spill(I,Now,Claims)->
    lists:flatmap(fun(C)->settle_content(C,Now,Claims) end,contents(I))++
        yonder_lock:released(I,gone,Now,Claims).

%% Contents inherit the ground container's location without persisting a buff
%% or world coordinates on the child after it is removed from the container.
settle_at(Item,Now,Position)->settle_claims(Item,Now,yonder_decay:claims(Position)).
settle_claims(#{animal:=_}=I,_,_)->{ok,I};
settle_claims(I,Now,Claims)->advance(I,Now,Claims).

stamp(Item, Now) ->
    case last_decay_ms(Item) of
        0 -> Item#{last_decay_ms => Now};
        _ -> Item
    end.

%% {ok, Item} | {scrap, Scrap} | gone
apply_damage(Item, Amount) ->
    Now = erlang:system_time(millisecond),
    case advance(Item, Now) of
        {ok, Item1} ->
            fate(add_damage(Item1, Amount));
        Other ->
            Other
    end.

%% Add ordinary condition damage to an already-settled item. Thermal evolution
%% uses this during advance/3, before the same normal fate/1 destruction check;
%% calling apply_damage/2 there would recursively settle the item again.
add_damage(Item,Amount)->
    Add=case is_number(Amount) andalso Amount>0 of true->Amount;false->0 end,
    D=damage(Item),Exact=case maps:get(decay_state,Item,none) of {D,V}->V;_->float(D) end,
    Value=max(0.0,min(100.0,Exact+Add)),Visible=clamp_dmg(Value),
    Item#{damage=>Visible,decay_state=>{Visible,Value}}.

settle(Item) ->
    settle(Item, erlang:system_time(millisecond)).

settle(#{animal:=_}=Item, _Now) -> {ok,Item};
settle(Item, Now) ->
    advance(Item, Now).

settle_list(Items) ->
    settle_list(Items, erlang:system_time(millisecond)).

settle_list(Items, Now) when is_list(Items) ->
    lists:filtermap(fun(I)->case settle(I,Now) of
        {ok,N}->{true,N};{scrap,N}->{true,N};gone->false
    end end,Items);
settle_list(_, _) ->
    [].

fate(#{vessel:=V}=Item) ->
    Ids=[maps:get(id,C)||C<-contents(Item)],
    Kept=Item#{vessel=>V#{loose=>maps:with(Ids,maps:get(loose,V,#{})),animals=>maps:with(Ids,maps:get(animals,V,#{}))}},
    {ok,yonder_vessel_animals:refresh(yonder_vessel_cargo:refresh(Kept))};
fate(Item) ->
    case damage(Item) >= ?DMG_MAX of
        false ->
            {ok, Item};
        true ->
            case maps:get(type, Item, undefined) of
                scrap -> gone;
                Type ->
                    case is_perishable(Type) of
                        true -> gone;
                        false -> {scrap, to_scrap(Item)}
                    end
            end
    end.

to_scrap(Item) ->
    maps:without([gem, gem_settings, contents, fitted_lock, lock_id, label], Item#{type := scrap, material := none, damage := 0}).


clamp_dmg(D) when is_integer(D) ->
    max(0, min(?DMG_MAX, D));
clamp_dmg(D) when is_float(D) ->
    max(0, min(?DMG_MAX, round(D)));
clamp_dmg(_) ->
    0.

clamp_weight(W) when is_number(W), W > 0 ->
    round(W * 1000000) / 1000000;
clamp_weight(_) ->
    min_weight().

%% Rocks and bulk soil can be merged into one item.
combinable(T) when T=:=hull_rib;T=:=sailcloth;T=:=sail;T=:=keel;T=:=stem_piece;T=:=oar;T=:=mast;T=:=rudder -> true;
combinable(rock) -> true;
combinable(T) when T=:=silver_coin;T=:=copper_coin;T=:=gold_coin;T=:=paper_pulp -> true;
combinable(dirt) -> true;
combinable(sand) -> true;
combinable(peat) -> true;
combinable(log) -> true;
combinable(#{type := Type}) -> combinable(Type);
combinable(T) -> lists:member(T,[garden_seed,garden_pollen,garden_cutting,hedge_cutting,cut_flower,compost,garden_waste,metal,iron_ore,copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,plank,limestone,crushed_limestone,lime,clay,mortar,brick,cobblestones,paving_slab,fibre,rope,wax,wick,small_nail,large_nail,charcoal,wheat_seed,barley_seed,flax_seed,hemp_seed,carrot_seed,onion_seed,potato_seed,flower_seed,wheat,barley,flax,hemp,carrot,onion,potato,flower]).

can_combine(A, B) when is_map(A), is_map(B) ->
    maps:get(id, A, undefined) =/= maps:get(id, B, undefined) andalso
        maps:get(type, A) =:= maps:get(type, B) andalso
        combinable(A) andalso
        material(A) =:= material(B) andalso yonder_gardening:compatible(A,B) andalso
        (not yonder_documents:coin_type(maps:get(type,A)) orelse
            (yonder_documents:coin_count(A)>0 andalso yonder_documents:coin_count(B)>0 andalso
             maps:with([fund,beneficiary,kingdom],A)=:=maps:with([fund,beneficiary,kingdom],B)));
can_combine(_, _) ->
    false.

%% Keep absorbs Add: same type/material, summed weight, mass-weighted QL and damage.
combine(#{type:=T}=Keep,Add) when T=:=silver_coin;T=:=copper_coin;T=:=gold_coin ->
    case can_combine(Keep,Add) of false->{error,<<"Use matching coin stacks">>};true->
        N=yonder_documents:coin_count(Keep)+yonder_documents:coin_count(Add),
        case N=<1000000000 of true->{ok,Keep#{coins=>N,weight=>N*0.01}};false->{error,<<"Coin stack too large">>} end end;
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
                temperature => yonder_metal:merge(Keep,Add,erlang:system_time(millisecond)),
                heat_at => erlang:system_time(millisecond),
                quality => max(1.0, min(100.0, Q)),
                damage => clamp_dmg(Dmg)
            }}
    end.
