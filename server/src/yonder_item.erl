-module(yonder_item).

-export([
    new/3,
    new/4,
    new/5,
    damage/1,
    material/1,
    intended_type/1,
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
    wear_amount/2,
    apply_wear/2,
    add_damage/2,
    settle/1,
    settle/2,
    settle_at/3,
    spill_contents/2,
    pause_decay/2,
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

%% Presentation and physical aging may follow the intended product. Gameplay
%% capabilities must continue checking the actual, inert unfinished item type.
intended_type(#{type:=unfinished_craft,craft_project:=#{product:=Product}})
        when is_atom(Product),Product=/=unfinished_craft -> Product;
intended_type(Item) when is_map(Item) -> maps:get(type,Item,none);
intended_type(Type) -> Type.

label(Item) when is_map(Item) ->
    case maps:get(label, Item, <<>>) of
        L when is_binary(L) -> L;
        L when is_list(L) -> unicode:characters_to_binary(L);
        _ -> <<>>
    end;
label(_) ->
    <<>>.

display_name(#{type:=unfinished_craft}=Item) ->
    Product=intended_type(Item),
    case Product of
        unfinished_craft-><<"unfinished craft">>;
        _-><<"unfinished ",(display_name(maps:remove(craft_project,Item#{type=>Product})))/binary>>
    end;
display_name(#{dye:=C}=Item) when C>=1,C=<3 ->
    Colour=element(C,{<<"blue">>,<<"yellow">>,<<"red">>}),
    <<Colour/binary," ",(display_name(maps:remove(dye,Item)))/binary>>;
display_name(#{identity:=_}=Item) ->
    Base=display_name(maps:remove(identity,Item)),
    case yonder_item_identity:name(Item) of <<>>->Base;N-> <<Base/binary," [",N/binary,"]">> end;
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

%% A depleted well retains its reservoir identity for deterministic refill.
body_weight(#{type:=water,weight:=W}) when W==0 -> 0.0;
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
%% Small food and carving recipes retain their unconsumed material portions.
min_weight(stick) -> 0.001;
min_weight(blackberry) -> 0.001;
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

%% Foraged metal ores range from 1 to 20 kg, favouring small finds.
%% E[U^3.75] = 1/4.75, so the mean is 1 + 19/4.75 = 5 kg.
roll_weight(Type) when Type=:=iron_ore;Type=:=copper_ore;Type=:=tin_ore;
                       Type=:=silver_ore;Type=:=gold_ore;Type=:=lead_ore ->
    1.0+19.0*math:pow(rand:uniform(),3.75);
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

is_container(#{type:=unfinished_craft}) -> false;
is_container(#{type:=well}=I) -> yonder_well:complete(I);
is_container(well) -> true;
is_container(#{vessel:=_}) -> true;
is_container(#{type:=watchtower,civic:=#{guard_treasury:=true}}) -> true;
is_container(#{type := Type}) -> is_container(Type);
is_container(T) when T=:=reed_table_basket;T=:=clay_salt_cellar;T=:=ceramic_mug;T=:=metal_tankard -> true;
is_container(T) when T=:=seed_pouch;T=:=reed_creel;T=:=tackle_box;T=:=pottery_amphora;T=:=stone_hearth -> true;
is_container(handcart) -> true;
is_container(crucible) -> true;
is_container(twig_basket) -> true;
is_container(reed_basket) -> true;
is_container(T) when T=:=woven_satchel;T=:=leather_satchel;T=:=tool_roll;
                     T=:=waterskin;T=:=wooden_bucket -> true;
is_container(T) when T=:=foraging_tray;T=:=storage_crate;T=:=grain_sack;
                     T=:=log_rack;T=:=carved_chest;T=:=wooden_bowl;T=:=wooden_cup;
                     T=:=clay_jar;T=:=clay_pitcher;T=:=stone_basin -> true;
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

is_perishable(#{type:=unfinished_craft}=Item) -> decay_ms(Item)>0;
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
    maps:without([tile_x, tile_y, ox, oy, mine_cell, floor_z, pile_key], Item);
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

decay_ms(#{type:=unfinished_craft}=Item) -> decay_ms(intended_type(Item));
decay_ms(#{trap:=_,type:=T})->case yonder_trap:primitive(T) orelse T=:=trap_pit_site of true->yonder_primitive:decay_ms();false->2592000000 end;
decay_ms(#{vessel:=_}) -> 7776000000;
decay_ms(#{fixed:=true,construction:=_}) -> 0;
decay_ms(#{fixed:=true,type:=T}) -> case yonder_primitive:is_type(T) of true->yonder_primitive:decay_ms();false->0 end;
decay_ms(#{garden:=_}) -> 0;
decay_ms(#{plant_material:=_}) -> 0;
decay_ms(#{crop:=_}) -> 0;
decay_ms(#{type:=Type,salted:=true}) when Type=:=cooked_meat;Type=:=cooked_fish;Type=:=cooked_shellfish -> 7*decay_ms(Type);
decay_ms(#{type := Type}) -> decay_ms(Type);
decay_ms(T) when T=:=silver_coin;T=:=copper_coin;T=:=gold_coin -> 0;
decay_ms(T) when T=:=black_pearl;T=:=white_pearl;T=:=ancient_coin;T=:=sunken_amber;T=:=sea_glass -> 0;
decay_ms(settlement_writ) -> 0;
decay_ms(T) when T=:=berry_bread;T=:=mushroom_bread -> 86400000;
decay_ms(T) when T=:=berry_nut_ration;T=:=date_nut_ration;T=:=mushroom_salad;
                T=:=vegetable_salad;T=:=herbed_fish;T=:=travel_ration -> 86400000;
decay_ms(T) when T=:=blackberry;T=:=cloudberries;T=:=dates;T=:=tropical_fruit -> 86400000;
decay_ms(bread) -> 86400000;
decay_ms(T) when T=:=trout;T=:=perch;T=:=eel;T=:=pike;T=:=carp;T=:=mackerel;T=:=bass;T=:=cod;T=:=cooked_fish;T=:=worms -> 86400000;
decay_ms(T) when T=:=kelp;T=:=sea_lettuce;T=:=red_algae;T=:=pearl_oyster;T=:=blue_mussel;T=:=razor_clam;T=:=scallop;T=:=abalone;T=:=sea_urchin -> 86400000;
decay_ms(T) when T=:=shellfish;T=:=cooked_shellfish;T=:=mushroom;T=:=cooked_mushroom;T=:=pine_nuts;T=:=culinary_herbs -> 86400000;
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
decay_ms(lean_to) -> 7*86400000;
%% Nailed timber construction at 10 QL lasts 14.4 days outdoors (36 * 0.4),
%% leaving room for integer damage rounding before the two-week minimum.
decay_ms(T) when T=:=wooden_fence;T=:=timber_wall;T=:=wooden_window;
                 T=:=wooden_doorway;T=:=wooden_door;T=:=wooden_gate;T=:=wooden_roof -> 36*86400000;
decay_ms(T) -> case yonder_primitive:is_type(T) of true->yonder_primitive:decay_ms();false->case map_size(yonder_catalogue:item(T)) of 0 -> 0; _ -> 1209600000 end end.

%% {ok, Item} | {scrap, Scrap} | gone
advance(Item, Now) when is_map(Item), is_integer(Now) ->
    %% Root items without a world position are carried. World-container
    %% descendants receive their parent's decay context through advance/3.
    Context=case maps:is_key(tile_x,Item) orelse maps:get(ship_id,Item,0)>0 of
        true->yonder_decay:claims(Item);
        false->carried
    end,
    advance(Item, Now, Context);
advance(Item, _) ->
    {ok, normalize(Item)}.

advance(Item, Now, Claims) ->
    fate(advance_state(Item,Now,Claims)).

resume_decay(Item)->case maps:find(decay_resume_ms,Item) of
        {ok,At}->pause_descendants(Item,At);
        error->Item
    end.

advance_state(Item,Now,Claims)->
    Resumed=resume_decay(Item),
    Evolved=yonder_expansion:evolve(yonder_decay:structures(yonder_lock:age(Resumed,Now,Claims),Now),Now),
    Item1=normalize(advance_contents(Evolved,Now,Claims)),
    Stamped=stamp(Item1,Now),
    yonder_documents:age_ink(yonder_decay:age(Stamped,Now,decay_ms(Stamped),Claims),Now,Claims).

%% A destroyed host's fate discards its settled tree. Release the surviving
%% descendants at that same instant, including their inherited resume clocks,
%% instead of reviving the old contents and aging them on the next interaction.
spill_contents(Item,Now)->
    Claims=yonder_decay:claims(Item),
    contents(advance_state(Item,Now,Claims))++
        yonder_lock:released(resume_decay(Item),gone,Now,Claims).

advance_contents(#{vessel:=_}=Item, Now, Claims) ->
    case contents(Item) of
        []->Item;
        List->Index=(Now div 1000) rem length(List),
            %% Cooking and cooling fires must all advance on the root's heat
            %% deadline. Ordinary cargo retains its one-child aging budget.
            Next=lists:flatmap(fun({C,N})->
                Hot=maps:is_key(ship_local,C) andalso
                    (maps:get(lit,C,false) orelse maps:get(temperature,C,20.0)>20.0),
                case N=:=Index orelse Hot of true->settle_content(C,Now,Claims);false->[C] end
            end,lists:zip(List,lists:seq(0,length(List)-1))),
            Item#{contents=>Next}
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

%% Finish time spent in inventory before placing an item in the world. The
%% root carries a floor for descendant clocks, so dropping a full container
%% does not require rewriting every independently stored child in the move.
pause_decay(I,Now)->
    Root=case yonder_lock:children(I) of
        []->I;
        _->I#{decay_resume_ms=>max(maps:get(decay_resume_ms,I,0),Now)}
    end,
    pause_clock(Root,Now).

pause_clock(I,Now)->
    N=I#{last_decay_ms=>max(last_decay_ms(I),Now)},
    case maps:is_key(ink_ul,N) of
        true->N#{ink_last_decay_ms=>max(maps:get(ink_last_decay_ms,N,0),Now)};
        false->N
    end.
pause_descendants(I,Now)->
    Ink=yonder_lock:map_attachments(fun(C)->pause_descendants(C,Now) end,pause_clock(I,Now)),
    case maps:find(contents,Ink) of
        {ok,Cs}->Ink#{contents=>[pause_descendants(C,Now)||C<-Cs]};
        error->Ink
    end.

stamp(Item, Now) ->
    case last_decay_ms(Item) of
        0 -> Item#{last_decay_ms => Now};
        _ -> Item
    end.

%% Ordinary use is deliberately gentle, including for improvised low-quality
%% tools. Workload and material still matter; quality improves life by up to 2x.
%% Fractional damage is retained by add_damage/2, so wear cannot round to zero.
wear_amount(Item, Workload) when is_number(Workload),Workload>0 ->
    Q=max(1.0,min(100.0,maps:get(quality,Item,1.0))),
    Material=maps:get(wear,yonder_metal:properties(material(Item)),1.0),
    Workload*0.1*Material*(1.0-0.5*(Q-1.0)/99.0);
wear_amount(_,_) -> 0.0.
apply_wear(Item, Workload) -> apply_damage(Item,wear_amount(Item,Workload)).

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
                    case is_perishable(case Type of unfinished_craft->Item;_->Type end) of
                        true -> gone;
                        false -> {scrap, to_scrap(Item)}
                    end
            end
    end.

to_scrap(Item) ->
    maps:without([identity, craft_project, gem, gem_settings, contents, fitted_lock, lock_id, label,
                  surface_items, surface_item_ids, surface_light_until,vase_flowers,vase_flowers_id], Item#{type := scrap, material := none, damage := 0}).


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
combinable(T) when T=:=reeds;T=:=heather;T=:=moss;T=:=leaf_mould;T=:=salt -> true;
combinable(T) when T=:=reed_rhizome;T=:=heather_cutting -> true;
combinable(T) when T=:=woad;T=:=weld;T=:=madder;T=:=blue_dye;T=:=yellow_dye;T=:=red_dye;T=:=garment_cloth -> true;
combinable(aggregate) -> true;
combinable(flint) -> true;
combinable(slate) -> true;
combinable(slate_slab) -> true;
combinable(T) when T=:=silver_coin;T=:=copper_coin;T=:=gold_coin;T=:=paper_pulp -> true;
combinable(dirt) -> true;
combinable(sand) -> true;
combinable(peat) -> true;
combinable(log) -> false;
combinable(#{type:=unfinished_craft}) -> false;
combinable(#{identity:=_}) -> false;
combinable(#{type := Type}) -> combinable(Type);
combinable(T) -> lists:member(T,[garden_seed,garden_pollen,garden_cutting,hedge_cutting,cut_flower,compost,garden_waste,metal,iron_ore,copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,plank,limestone,crushed_limestone,lime,clay,mortar,brick,cobblestones,paving_slab,fibre,rope,wax,wick,small_nail,large_nail,charcoal,wheat_seed,barley_seed,flax_seed,hemp_seed,carrot_seed,onion_seed,potato_seed,flower_seed,wheat,barley,flax,hemp,carrot,onion,potato,flower]).

can_combine(A, B) when is_map(A), is_map(B) ->
    maps:get(id, A, undefined) =/= maps:get(id, B, undefined) andalso
        maps:get(type, A) =:= maps:get(type, B) andalso
        combinable(A) andalso combinable(B) andalso maps:get(dye,A,0)=:=maps:get(dye,B,0) andalso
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
