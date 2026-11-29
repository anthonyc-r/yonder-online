-module(yonder_context).

-export([
    decode_target/1,
    actions/3,
    examine/3,
    can_examine/3,
    forage_tile/3,
    primary_tile/1,
    drink_tile/3,
    dig_tile/3,
    check_dig/4,
    check_chop_tree/3,
    check_chop_felled/3,
    item_in_reach/3,
    place_edge/3,
    duration_ms/1,
    duration_ms/2,
    action_label/1,
    exhaust_ms/0,
    exhausted/3
]).

-define(ACT_EXAMINE, 1).
-define(ACT_DROP, 2).
-define(ACT_COMBINE, 3).
-define(ACT_FORAGE, 4).
-define(ACT_TAKE, 5).
-define(ACT_OPEN, 6).
-define(ACT_PLACE, 7).
-define(ACT_KNAP, 8).
-define(ACT_DIG, 9).
-define(ACT_EAT, 10).
-define(ACT_DRINK, 11).
-define(ACT_BURY, 12).
-define(ACT_CHOP, 13).
-define(ACT_DROP_PILE, 31).
-define(PLACE_RANGE, 2.0).
-define(DIG_BASE_MS, 5000).
-define(DIG_MIN_MS, 1000).
-define(CHOP_BASE_MS, 5000).
-define(CHOP_MIN_MS, 1000).

%% Instant unless listed. Forage, dig, bury, chop, and recipes take time.
%% Skill/tool speed first, then low stamina lengthens the timer (up to 2×).
duration_ms(Act) ->
    duration_ms(Act, #{}).

duration_ms(2161,_)->20000;
duration_ms(1980,_)->10000;
duration_ms(1986,_)->5000;
duration_ms(A,_) when A>=1960,A=<1975->0;
duration_ms(A,_) when A=:=1920;A=:=1930;A=:=1931;A=:=1942;A=:=1943;A=:=1944;A>=1947,A=<1952->1000;
duration_ms(A,P) when A>=1400,A=<1402->yonder_identity_actions:duration(A,P);
duration_ms(A,_) when A=:=1250;A=:=1251;A>=1340,A=<1347->0;
duration_ms(A,P) when A>=800,A=<840 -> case yonder_vessel_actions:duration(A,P) of 0->0;Ms->scale_ms(Ms,P) end;
duration_ms(A,P) when A=:=750;A=:=751->yonder_fishing:duration(A,P);
duration_ms(A,_) when A>=744,A=<747->0;
duration_ms(770,P)->scale_ms(8000,P);
duration_ms(771,P)->scale_ms(6000,P);
duration_ms(A,P) when A>=772,A=<777->scale_ms(4000,P);
duration_ms(740,P)->scale_ms(yonder_animal:cfg(feeding_action_ms),P);
duration_ms(743,_P)->0;
duration_ms(A,_) when A=:=741;A=:=742->0;
duration_ms(A,P) when A>=700,A=<716 -> scale_ms(yonder_mining:duration(A,P),P);
duration_ms(717,P)->scale_ms(yonder_mining:duration(700,P),P);
duration_ms(400, _Player) -> 30000;
duration_ms(402, _Player) -> 0;
%% Lighting stays quick even when the player is exhausted.
duration_ms(403, Player) -> min(5000,scale_ms(yonder_expansion:duration(403,Player),Player));
duration_ms(Act, Player) when Act >= 256 -> scale_ms(yonder_expansion:duration(Act,Player),Player);
duration_ms(?ACT_FORAGE, Player) ->
    scale_ms(5000, Player);
duration_ms(?ACT_DIG, Player) ->
    scale_ms(dig_ms(Player), Player);
duration_ms(?ACT_BURY, Player) ->
    scale_ms(dig_ms(Player), Player);
duration_ms(?ACT_CHOP, Player) ->
    scale_ms(chop_ms(Player), Player);
duration_ms(Act, Player) ->
    case yonder_craft:recipe_by_action(Act) of
        #{duration_ms := Ms} -> scale_ms(Ms, Player);
        none -> 0
    end.

scale_ms(Ms, Player) ->
    max(1, round(Ms * yonder_condition:stamina_duration_scale(Player))).

%% 5s at digging 1 / shovel QL 1. Higher skill or tool quality shortens the timer.
dig_ms(Player) ->
    Skill = maps:get(digging, maps:get(skills, Player, #{}), 1.0),
    ToolQl = case yonder_player:selected_item(Player) of
        {ok, #{type := T} = Shovel} when T=:=shovel;T=:=metal_shovel -> yonder_craft:effective_ql(Shovel);
        _ -> 1.0
    end,
    Speed = (Skill + ToolQl) / 2.0,
    Ms = round(?DIG_BASE_MS / (1.0 + (Speed - 1.0) / 50.0)),
    max(?DIG_MIN_MS, Ms).

chop_ms(Player) ->
    Skill = maps:get(woodcutting, maps:get(skills, Player, #{}), 1.0),
    ToolQl = case yonder_player:selected_item(Player) of
        {ok, #{type := T} = Hatchet} when T=:=hatchet;T=:=metal_hatchet;T=:=metal_axe -> yonder_craft:effective_ql(Hatchet);
        _ -> 1.0
    end,
    Speed = (Skill + ToolQl) / 2.0,
    Ms = round(?CHOP_BASE_MS / (1.0 + (Speed - 1.0) / 50.0)),
    max(?CHOP_MIN_MS, Ms).

%% How long a tile stays unforageable after a forage. 0 disables exhaustion.
exhaust_ms() ->
    application:get_env(yonder, forage_exhaust_ms, 1800000).

exhausted(World, Tx, Ty) ->
    Until = maps:get({Tx, Ty}, maps:get(forage_until, World, #{}), 0),
    is_integer(Until) andalso Until > erlang:system_time(millisecond).

action_label(A) when A=:=1980;A>=1984,A=<1986->yonder_rappel:label(A);
action_label(A) when A>=1400,A=<1402->yonder_identity_actions:label(A);
action_label(1121)-><<"Refill pen">>;
action_label(1122)-><<"Make ink">>;
action_label(1123)-><<"Make paper pulp">>;
action_label(1128)-><<"Bind page">>;
action_label(1129)-><<"Finish binding">>;
action_label(1147)-><<"Copy page">>;
action_label(1148)-><<"Finish binding">>;
action_label(1131)-><<"Write">>;
action_label(A) when A=:=1132;A=:=1133-><<"Form contract">>;
action_label(1135)-><<"Bind book">>;
action_label(1136)-><<"Copy contract">>;
action_label(1138)-><<"Make paper pulp">>;
action_label(1139)-><<"Make ink">>;
action_label(A) when A=:=1140;A=:=1143;A=:=1144-><<"Print document">>;
action_label(A) when A>=800,A=<840->yonder_vessel_actions:label(A);
action_label(A) when A=:=750;A=:=751->yonder_fishing:label(A);
action_label(744)-><<"Lead">>;
action_label(745)-><<"Stop leading">>;
action_label(746)-><<"Ride">>;
action_label(747)-><<"Dismount">>;
action_label(770)-><<"Groom">>;
action_label(771)-><<"Clean hooves">>;
action_label(772)-><<"Fit saddle">>;
action_label(773)-><<"Remove saddle">>;
action_label(774)-><<"Fit bridle">>;
action_label(775)-><<"Remove bridle">>;
action_label(776)-><<"Fit saddle blanket">>;
action_label(777)-><<"Remove saddle blanket">>;
action_label(740)-><<"Feed / tame">>;
action_label(741)-><<"Follow me">>;
action_label(742)-><<"Stay here">>;
action_label(743)-><<"Attack">>;
action_label(A) when A>=700,A=<716 -> yonder_mining:label(A);
action_label(717)-><<"Quarry stone">>;
action_label(?ACT_EXAMINE) -> <<"Examine">>;
action_label(?ACT_DROP) -> <<"Drop">>;
action_label(?ACT_DROP_PILE) -> <<"Drop as pile">>;
action_label(?ACT_COMBINE) -> <<"Combine">>;
action_label(?ACT_FORAGE) -> <<"Forage">>;
action_label(?ACT_TAKE) -> <<"Take">>;
action_label(?ACT_OPEN) -> <<"Open">>;
action_label(Act) when Act >= 256 -> yonder_expansion:label(Act);
action_label(?ACT_PLACE) -> <<"Place wall">>;
action_label(?ACT_KNAP) -> <<"Create crude knife">>;
action_label(?ACT_DIG) -> <<"Dig">>;
action_label(?ACT_EAT) -> <<"Eat">>;
action_label(?ACT_DRINK) -> <<"Drink">>;
action_label(?ACT_BURY) -> <<"Bury">>;
action_label(?ACT_CHOP) -> <<"Chop">>;
action_label(Act) ->
    case yonder_craft:recipe_by_action(Act) of
        #{verb := V} -> V;
        none -> <<"Action">>
    end.

act(Id) ->
    {Id, action_label(Id)}.

decode_target({14,_,_,_,Id})->{pile,Id};
decode_target({13,0,0,0,Parent,Child})->{deck_item,Parent,Child};
decode_target({12,Slot,_Y,_Edge,Parent,Child})->{surface_item,Parent,Slot,Child};
decode_target({10, _X, _Y, Face, Id}) -> {mine,Id,Face};
decode_target({1, X, Y, _Edge, _Id}) ->
    {tile, X, Y};
decode_target({2, X, Y, Edge, _Id}) ->
    {edge, edge_atom(Edge), X, Y};
decode_target({3, X, Y, Edge, _Id}) ->
    {wall, edge_atom(Edge), X, Y};
decode_target({4, _X, _Y, _Edge, Id}) ->
    {item, Id};
decode_target({5, _X, _Y, _Edge, Id}) ->
    {player, Id};
decode_target({6, _X, _Y, _Edge, Id}) ->
    {inv, Id};
decode_target({7, _X, _Y, _Edge, Id}) ->
    {tree, Id};
decode_target({8, Part, _Y, _Edge, WoundIdx}) ->
    {wound, Part, WoundIdx};
decode_target({11,_X,_Y,_Edge,Id})->{item,Id};
decode_target({9, _X, _Y, _Edge, Id}) ->
    {contained, Id};
decode_target(_) ->
    none.

%% Writs are charter records; civic_context supplies their physical actions.
writ_opts(_, _) -> [].

trader_opts(World,Player,#{type:=settlement_trader}=Item)->
    case item_in_reach(World,Player,Item) of true->[{762,<<"Buy settlement writ (1 silver coin)">>}];false->[] end;
trader_opts(_,_,_)->[].

edge_atom(0) -> h;
edge_atom(1) -> v;
edge_atom(_) -> h.

actions(W,P,{pile,_}=T)->yonder_pile:actions(W,P,T);
actions(_,_,{deck_item,_,_})->[];
actions(_,_,{surface_item,_,_,_})->[];
actions(W,P,{mine,_,_}=T) -> [{1,<<"Examine">>}]++yonder_mining:actions(W,P,T);
actions(_World, _Player, none) ->
    [];
actions(World, Player, {inv, Id} = Target) ->
    case yonder_player:item_by_id(Player, Id) of
        none ->
            [];
        {ok, Item} ->
            [act(?ACT_EXAMINE)] ++
                writ_opts(Player, Item) ++
                eat_opts(Item) ++ yonder_drinking:actions(World,Player,Target) ++
                drop_opts(Player, Target) ++
                open_opts(Item) ++
                combine_opts(Player, Target) ++
                knap_opts(Player, Target) ++
                create_opts(Player, Target)
    end;
actions(World, Player, {contained, Id}) ->
    case open_content(World, Player, Id) of
        {ok,#{type:=water}} ->
            Cid=maps:get(open_container,Player,none),
            case yonder_water:source(World,Player,Cid) of
                none->[];
                _->[act(?ACT_EXAMINE),act(?ACT_DROP)]++yonder_drinking:actions(World,Player,{contained,Id})
            end;
        {ok, Item} -> [act(?ACT_EXAMINE), act(?ACT_TAKE)] ++
            case maps:is_key(ship_id,Item) of true->open_opts(Item);false->[] end;
        none -> []
    end;
actions(World, Player, {tree, Id}) ->
    case maps:get(Id, maps:get(trees, World, #{}), undefined) of
        undefined ->
            [];
        Tree ->
            [act(?ACT_EXAMINE)] ++ chop_tree_opts(World, Player, Tree)
    end;
actions(_World, Player, {wound, PartIdx, WoundIdx}) ->
    case yonder_condition:wound_at(maps:get(condition, Player, #{}), PartIdx, WoundIdx) of
        {ok, _, _} -> [act(?ACT_EXAMINE)];
        none -> []
    end;
actions(World, Player, {item, Id}) ->
    case maps:get(Id, maps:get(items, World, #{}), undefined) of
        undefined ->
            [];
        Item ->
            [act(?ACT_EXAMINE)] ++
                trader_opts(World, Player, Item) ++ yonder_drinking:actions(World,Player,{item,Id}) ++
                take_opts(World, Player, Item) ++
                chop_felled_opts(World, Player, Item) ++
                open_opts(Item) ++
                bury_opts(World, Player, Item)
    end;
actions(World, Player, {player,Id}=Target) ->
    yonder_emote:actions(World,Player,Target) ++ [act(?ACT_EXAMINE)] ++ case yonder_trade:near(Player,maps:get(Id,maps:get(players,World,#{}),(try yonder_router:public(Id) catch error:badarg->none end))) of true->[{1125,<<"Trade">>}];false->[] end ++ case Id=/=maps:get(id,Player,0) andalso player_in_combat_view(World,Player,Id) of
        true->[act(743)];false->[] end;
actions(World, Player, Target) ->
    [act(?ACT_EXAMINE)] ++ yonder_fishing:actions(World,Player,Target) ++ yonder_mining:actions(World,Player,Target) ++
        case yonder_quarry:check(World,Player,Target) of ok->[{717,<<"Quarry stone">>}];_->[] end ++
        forage_opts(World, Player, Target) ++
        drink_opts(World, Player, Target) ++
        dig_opts(World, Player, Target) ++
        place_opts(World, Player, Target).

%% Inventory, wounds, and open-container contents are always in reach.
%% World targets use the same one-tile Chebyshev check as forage/dig/take/chop.
can_examine(W,P,{pile,_}=T)->yonder_pile:can_examine(W,P,T);
can_examine(W,P,{deck_item,_,_}=T)->case yonder_vessel_deck:resolve(W,P,T) of {ok,_,_,_}->true;_->false end;
can_examine(W,P,{surface_item,_,_,_}=T)->yonder_surface:can_examine(W,P,T);
can_examine(W,P,{mine,_,_}=T) -> yonder_mining:can_target(W,P,T);
can_examine(_World, _Player, {inv, _}) ->
    true;
can_examine(_World, _Player, {wound, _, _}) ->
    true;
can_examine(_World, _Player, {contained, _}) ->
    true;
can_examine(World,Player,{item,Id}) ->
    case maps:find(Id,maps:get(items,World,#{})) of
        {ok,#{animal:=_}=I}->yonder_mining:items_reachable(World,Player,I) andalso
            yonder_map:in_range({maps:get(x,Player),maps:get(y,Player)},yonder_animal:position(I),25.0);
        {ok,#{tiles:=Tiles}=I}->yonder_mining:items_reachable(World,Player,I) andalso lists:any(fun({X,Y})->tile_in_reach(World,Player,X,Y) end,Tiles);
        {ok,I}->item_in_reach(World,Player,I);_->false end;
can_examine(World,Player,{player,Id}) ->
    case context_player(World,Id) of
        #{x:=X,y:=Y}=Other->not maps:get(pending_death,Other,false) andalso not maps:get(leaving,Other,false) andalso
            maps:get(mine_cell,Player,0)=:=maps:get(mine_cell,Other,0) andalso
            tile_in_reach(World,Player,floor(X),floor(Y));
        _->false end;
can_examine(World, Player, Target) ->
    yonder_mining:can_target(World,Player,Target) andalso case examine_tiles(World, Target) of
        any ->
            true;
        Tiles ->
            lists:any(fun({Tx, Ty}) -> tile_in_reach(World, Player, Tx, Ty) end, Tiles)
    end.

examine_tiles(World, {item, Id}) ->
    case maps:get(Id, maps:get(items, World, #{}), undefined) of
        #{tiles:=Tiles} -> Tiles;
        #{tile_x := Tx, tile_y := Ty} -> [{Tx, Ty}];
        _ -> any
    end;
examine_tiles(World, {tree, Id}) ->
    case maps:get(Id, maps:get(trees, World, #{}), undefined) of
        #{tile_x := Tx, tile_y := Ty} -> [{Tx, Ty}];
        _ -> any
    end;
examine_tiles(World, {player, Id}) ->
    case maps:get(Id, maps:get(players, World, #{}), undefined) of
        #{x := X, y := Y} ->
            {W, H} = dims(World),
            [yonder_map:tile_of(X, Y, W, H)];
        _ ->
            any
    end;
examine_tiles(_World, {tile, Tx, Ty}) ->
    [{Tx, Ty}];
examine_tiles(_World, {edge, _, _, _} = Target) ->
    candidate_tiles(Target);
examine_tiles(_World, {wall, Kind, X, Y}) ->
    candidate_tiles({edge, Kind, X, Y});
examine_tiles(_, _) ->
    any.

tile_in_reach(World, Player, Tx, Ty) ->
    {W, H} = dims(World),
    yonder_map:tile_reach(
        maps:get(x, Player), maps:get(y, Player), Tx, Ty, W, H
    ).

forage_opts(World, Player, Target) ->
    case lists:any(fun({Tx,Ty})->can_forage(World,Player,Tx,Ty) end,candidate_tiles(Target)) of
        true->[act(?ACT_FORAGE)];false->[]
    end.

dig_opts(World, Player, Target) ->
    case lists:any(
        fun({Tx, Ty}) -> check_dig(World, Player, Tx, Ty) =:= ok end,
        candidate_dig_tiles(Target)
    ) of
        true -> [act(?ACT_DIG)];
        false -> []
    end.

place_opts(World, Player, Target) ->
    {W, H} = dims(World),
    case yonder_player:selected_item(Player) of
        {ok, #{type := wooden_wall}} ->
            case place_edge(World, Player, Target) of
                {ok, Edge} ->
                    Walls = maps:get(walls, World),
                    {Mx, My} = yonder_map:edge_midpoint(Edge),
                    InRange = yonder_map:in_range(
                        {maps:get(x, Player), maps:get(y, Player)},
                        {Mx, My},
                        ?PLACE_RANGE
                    ),
                    case yonder_map:can_place(Walls, Edge, W, H) andalso InRange of
                        true -> [act(?ACT_PLACE)];
                        false -> []
                    end;
                none ->
                    []
            end;
        _ ->
            []
    end.

drop_opts(Player, {inv, Id}) ->
    case yonder_player:item_by_id(Player,Id) of
        {ok,#{type:=handcart}}->[act(?ACT_DROP)];
        {ok,#{type:=Type}}->case yonder_map:fillable(Type) of
            true->[act(?ACT_DROP),act(?ACT_DROP_PILE)];
            false->[act(?ACT_DROP)] end;
        _->[act(?ACT_DROP)] end;
drop_opts(_, _) ->
    [].

take_opts(W,P,#{type:=handcart,id:=Id}=I)->case yonder_cart:id(P)=:=Id of
    true->[{?ACT_TAKE,<<"Stop dragging">>}];
    false->case yonder_cart:can_pull(P)=:=ok andalso maps:get(cart_puller,I,0)=:=0 andalso yonder_context:item_in_reach(W,P,I) of
        true->[{?ACT_TAKE,<<"Pull cart">>}];false->[] end end;
take_opts(_World, _Player, #{type := water}) -> [];
take_opts(_World, _Player, #{fixed := true}) -> [];
take_opts(_World, _Player, #{type := felled_tree}) ->
    [];
take_opts(World,Player,Item)->case yonder_surface:occupied(Item) of true->[];false->take_empty_opts(World,Player,Item) end.
take_empty_opts(World, Player, Item) ->
    case item_in_reach(World, Player, Item) of
        true -> case yonder_gardening:garden(Item) andalso yonder_garden_actions:foreign(Player,Item) of
            true -> [{?ACT_TAKE, <<"Take plant [theft]">>}];false -> [act(?ACT_TAKE)] end;
        false -> []
    end.

open_opts(Item) ->
    case yonder_item:is_container(Item) of
        true -> [act(?ACT_OPEN)];
        false -> []
    end.

bury_opts(_, #{mine_cell:=Cell}, _) when Cell=/=0 -> [];
bury_opts(World, Player, #{type := corpse} = Item) ->
    case yonder_player:selected_item(Player) of
        {ok, #{type := T}} when T=:=shovel;T=:=metal_shovel ->
            case item_in_reach(World, Player, Item) of
                true -> [act(?ACT_BURY)];
                false -> []
            end;
        _ ->
            []
    end;
bury_opts(_, _, _) ->
    [].

item_in_reach(World,Player,#{rappel:=_}=Item)->yonder_rappel:in_reach(World,Player,Item);
item_in_reach(_, Player, #{vessel:=_}=Item) ->
    yonder_vessel_actions:in_reach(Player,Item);
item_in_reach(World, Player, #{tile_x := Tx, tile_y := Ty}=Item) ->
    {W, H} = dims(World),
    yonder_mining:items_reachable(World,Player,Item) andalso yonder_map:tile_reach(
        maps:get(x, Player), maps:get(y, Player), Tx, Ty, W, H
    ) andalso water_item_reach(World,Player,Item);
item_in_reach(_, _, _) ->
    false.

%% Loose items and containers rest on the seabed, while a surface swimmer's
%% body floats above it. Use the actual swimmer height for every shared take,
%% open and store path; horizontal tile reach alone can span a deep water column.
%% Dry slopes and the existing linked-mine reach rules keep their normal reach.
water_item_reach(#{corners:=Corners}=World,Player,Item) ->
    Ship=maps:get(ship_id,Item,0),SameShip=Ship=/=0 andalso Ship=:=maps:get(ship_id,Player,0),
    case not SameShip andalso maps:get(mine_cell,Player,0)=:=0 andalso maps:get(mine_cell,Item,0)=:=0 of
        false->true;
        true->{W,H}=dims(World),X=maps:get(tile_x,Item)+maps:get(ox,Item,0.5),
            Y=maps:get(tile_y,Item)+maps:get(oy,Item,0.5),
            Ground=yonder_map:height_at(Corners,X,Y,W,H),
            Sea=yonder_map:height_to_m(yonder_map:water_height()),
            TargetZ=case Ship of 0->Ground+yonder_map:body_offset();_->maps:get(floor_z,Item,Ground) end,
            case yonder_locomotion:mode(Player)=:=diving orelse Sea-Ground>=yonder_map:swim_depth() of
                false->true;
                true->abs(yonder_player:z(Player,Corners,W,H)-TargetZ)=<2.5
            end
    end;
water_item_reach(_,_,_) -> true.

open_content(World, #{open_pile:=_,open_container:=Cid}=Player, Id) ->
    case yonder_pile:source(World,Player,Cid) of
        {ok,Items}->case [I||#{id:=Iid}=I<-Items,Iid=:=Id] of [I]->{ok,I};_->none end;
        none->none
    end;
open_content(World, Player, Id) ->
    case maps:get(open_container, Player, none) of
        none ->
            none;
        Cid ->
            case find_container(World, Player, Cid) of
                {ok, C} -> yonder_item:content_by_id(C, Id);
                none -> none
            end
    end.

find_container(World, Player, Id) ->
    case yonder_surface_container:parent_id(Player,Id) of
        none->case yonder_water:source(World,Player,Id) of {ok,_,I}->{ok,I};none->none end;
        _->case yonder_surface_container:source(World,Player,Id) of {ok,_,I}->{ok,I};none->none end
    end.

combine_opts(Player, {inv, TargetId}) ->
    case yonder_player:selected_item(Player) of
        {ok, Keep} ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, Add} ->
                    case yonder_item:can_combine(Keep, Add) of
                        true -> [act(?ACT_COMBINE)];
                        false -> []
                    end;
                _ ->
                    []
            end;
        _ ->
            []
    end;
combine_opts(_, _) ->
    [].

knap_opts(Player, {inv, TargetId}) ->
    case yonder_player:selected_item(Player) of
        {ok, #{id := ToolId, type := TT}} when ToolId =/= TargetId, (TT=:=rock orelse TT=:=flint) ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, #{type := MT}} when MT=:=rock;MT=:=flint -> [act(?ACT_KNAP)];
                _ -> []
            end;
        _ ->
            []
    end;
knap_opts(_, _) ->
    [].

create_opts(Player, {inv, TargetId}) ->
    yonder_craft:create_actions(Player, TargetId);
create_opts(_, _) ->
    [].

eat_opts(#{type := Type}) ->
    case yonder_condition:is_food(Type) of
        true -> [{?ACT_EAT, yonder_condition:eat_label(Type)}];
        false -> []
    end;
eat_opts(_) ->
    [].

drink_opts(World, Player, Target) ->
    case lists:any(
        fun({Tx, Ty}) -> can_drink(World, Player, Tx, Ty) end,
        candidate_tiles(Target)
    ) of
        true -> [act(?ACT_DRINK)];
        false -> []
    end.

can_forage(World, Player, Tx, Ty) ->
    {W, H} = dims(World),
    yonder_map:tile_in_map(Tx, Ty, W, H) andalso
        yonder_map:tile_reach(maps:get(x, Player), maps:get(y, Player), Tx, Ty, W, H) andalso
        (yonder_ecology_cache:footing(Tx,Ty) band 128)=:=0 andalso
        yonder_map:forageable(yonder_habitat:surface(World,Tx,Ty)) andalso
        maps:get(mine_cell,Player,0)=:=0 andalso not exhausted(World, Tx, Ty).

candidate_tiles({tile, X, Y}) ->
    [{X, Y}];
candidate_tiles({edge, h, X, Y}) ->
    [{X, Y}, {X, Y - 1}];
candidate_tiles({edge, v, X, Y}) ->
    [{X, Y}, {X - 1, Y}];
candidate_tiles(_) ->
    [].

primary_tile(Target) ->
    case candidate_tiles(Target) of
        [{Tx, Ty} | _] -> {ok, Tx, Ty};
        [] -> error
    end.

%% Dig is offered on the clicked tile, not on edges.
candidate_dig_tiles({tile, X, Y}) ->
    [{X, Y}];
candidate_dig_tiles(_) ->
    [].

forage_tile(World, Player, Target) ->
    case [XY || {Tx, Ty} = XY <- candidate_tiles(Target), can_forage(World, Player, Tx, Ty)] of
        [{Tx, Ty} | _] -> {ok, Tx, Ty};
        [] -> error
    end.

drink_tile(World, Player, Target) ->
    case [XY || {Tx, Ty} = XY <- candidate_tiles(Target), can_drink(World, Player, Tx, Ty)] of
        [{Tx, Ty} | _] -> {ok, Tx, Ty};
        [] -> error
    end.

can_drink(World, Player, Tx, Ty) ->
    {W, H} = dims(World),
    yonder_map:tile_in_map(Tx, Ty, W, H) andalso
        yonder_map:tile_reach(maps:get(x, Player), maps:get(y, Player), Tx, Ty, W, H) andalso
        (maps:get(ice,yonder_environment_cache:cell(Tx,Ty))<1 andalso yonder_map:tile_is_wet(maps:get(corners, World), Tx, Ty) orelse yonder_habitat:spring(World,Tx,Ty)).

dig_tile(World, Player, Target) ->
    case [XY || {Tx, Ty} = XY <- candidate_dig_tiles(Target),
                check_dig(World, Player, Tx, Ty) =:= ok] of
        [{Tx, Ty} | _] -> {ok, Tx, Ty};
        [] -> error
    end.

check_dig(_,#{mine_cell:=Id},_,_) when Id=/=0 -> {error,<<"Dig soil on the surface">>};
check_dig(World,Player,Tx,Ty)->
    Ready=case yonder_ecology_cache:peek({Tx div 32,Ty div 32}) of
        none->true;pending->not yonder_ecology_cache:watched({Tx div 32,Ty div 32});{_,_}->yonder_ecology_cache:environment(Tx,Ty)=/=none end,
    case Ready of false->{error,<<"Terrain metadata is loading; try again">>};true->check_dig_ready(World,Player,Tx,Ty) end.
check_dig_ready(World, Player, Tx, Ty) ->
    case yonder_player:selected_item(Player) of
        {ok, #{type := T}} when T=:=shovel;T=:=metal_shovel ->
            check_dig_tile(World, Player, Tx, Ty);
        _ ->
            {error, <<"Activate a shovel first">>}
    end.

check_dig_tile(World, Player, Tx, Ty) ->
    {W, H} = dims(World),
    case yonder_map:tile_in_map(Tx, Ty, W, H) of
        false ->
            {error, <<"Nothing to dig here">>};
        true ->
            case yonder_map:tile_reach(maps:get(x, Player), maps:get(y, Player), Tx, Ty, W, H) of
                false ->
                    {error, <<"Too far to dig">>};
                true ->
                    case yonder_map:open_dig_corner(
                        maps:get(corners, World),
                        maps:get(x, Player),
                        maps:get(y, Player),
                        Tx,
                        Ty
                    ) of
                        none ->
                            {error, <<"You cannot dig rock">>};
                        {ok, _} ->
                            ok
                    end
            end
    end.

chop_tree_opts(World, Player, Tree) ->
    case check_chop_tree(World, Player, Tree) of
        ok -> [act(?ACT_CHOP)];
        {error, _} -> []
    end.

chop_felled_opts(World, Player, Item) ->
    case check_chop_felled(World, Player, Item) of
        ok -> [act(?ACT_CHOP)];
        {error, _} -> []
    end.

check_chop_tree(World, Player, Tree) when is_map(Tree) ->
    case yonder_player:selected_item(Player) of
        {ok, #{type := T}} when T=:=hatchet;T=:=metal_hatchet;T=:=metal_axe ->
            {W, H} = dims(World),
            Tx = maps:get(tile_x, Tree, 0),
            Ty = maps:get(tile_y, Tree, 0),
            case yonder_map:tile_in_map(Tx, Ty, W, H)
                andalso yonder_map:tile_reach(
                    maps:get(x, Player), maps:get(y, Player), Tx, Ty, W, H
                )
            of
                true -> ok;
                false -> {error, <<"Too far to chop">>}
            end;
        _ ->
            {error, <<"Activate a hatchet first">>}
    end;
check_chop_tree(_, _, _) ->
    {error, <<"Nothing to chop">>}.

check_chop_felled(World, Player, #{type := felled_tree} = Item) ->
    case yonder_player:selected_item(Player) of
        {ok, #{type := T}} when T=:=hatchet;T=:=metal_hatchet;T=:=metal_axe ->
            case item_in_reach(World, Player, Item) of
                true -> ok;
                false -> {error, <<"Too far to chop">>}
            end;
        _ ->
            {error, <<"Activate a hatchet first">>}
    end;
check_chop_felled(_, _, _) ->
    {error, <<"Nothing to chop">>}.

place_edge(_World, _Player, {edge, Kind, X, Y}) ->
    {ok, {Kind, X, Y}};
place_edge(World, Player, {tile, Tx, Ty}) ->
    {W, H} = dims(World),
    Walls = maps:get(walls, World),
    Px = maps:get(x, Player),
    Py = maps:get(y, Player),
    Cands = [
        {h, Tx, Ty},
        {h, Tx, Ty + 1},
        {v, Tx, Ty},
        {v, Tx + 1, Ty}
    ],
    Open = [
        E
     || E <- Cands,
        yonder_map:can_place(Walls, E, W, H),
        begin
            {Mx, My} = yonder_map:edge_midpoint(E),
            yonder_map:in_range({Px, Py}, {Mx, My}, ?PLACE_RANGE)
        end
    ],
    case Open of
        [] -> none;
        _ -> {ok, closest_edge(Px, Py, Open)}
    end;
place_edge(_, _, _) ->
    none.

closest_edge(Px, Py, [First | Rest]) ->
    {Edge, _} = lists:foldl(
        fun(E, {Best, BestD}) ->
            {Mx, My} = yonder_map:edge_midpoint(E),
            D = yonder_map:dist2({Px, Py}, {Mx, My}),
            if D < BestD -> {E, D};
               true -> {Best, BestD}
            end
        end,
        begin
            {Mx0, My0} = yonder_map:edge_midpoint(First),
            {First, yonder_map:dist2({Px, Py}, {Mx0, My0})}
        end,
        Rest
    ),
    Edge.

examine(World,Player,Target)->
    Base=case construction_examine(World,Player,Target) of
        none->examine_plain(World,Player,Target);
        Text->Text
    end,
    Detail=yonder_improvement:describe(World,Player,Target),
    <<Base/binary,Detail/binary>>.

%% Fences carry condition in their construction section; house walls and roofs
%% are sections of a shared root. Inspect that section, not the root's defaults.
construction_examine(W,P,T) when element(1,T)=:=item;element(1,T)=:=edge;
        element(1,T)=:=wall;element(1,T)=:=tile ->
    try yonder_expansion:section(W,P,T) of
        {Root,Key,S}->
            Item=case Key of construction->maps:merge(Root,S);_->S end,
            iolist_to_binary(io_lib:format("You examine ~s, QL ~.1f, damage ~B.",
                [article_name(Item),maps:get(quality,S,1.0),yonder_item:damage(S)]))
    catch throw:{expansion,_}->none end;
construction_examine(_,_,_)->none.

examine_plain(W,P,{pile,_}=T)->yonder_pile:examine(W,P,T);
examine_plain(W,P,{deck_item,_,_}=T)->yonder_vessel_deck:examine(W,P,T);
examine_plain(W,P,{surface_item,_,_,_}=T)->yonder_surface:examine(W,P,T);
examine_plain(W,P,{mine,_,_}=T) -> yonder_mining:examine(W,P,T);
examine_plain(World, Player, {tile, Tx, Ty}=Target) ->
    {W, H} = dims(World),
    case yonder_map:tile_in_map(Tx, Ty, W, H) of
        false ->
            <<"You see nothing of interest.">>;
        true ->
            Face = yonder_map:face_material(maps:get(corners, World), Tx, Ty),
            Slope=terrain_inspection(World,Player,Target),
            Habitat=yonder_fishing:describe(World,Tx,Ty),
            Ice=maps:get(ice,yonder_environment_cache:cell(Tx,Ty)),
            IceText=case Ice>0 of true->iolist_to_binary(io_lib:format(" Ice is ~.1f cm thick; ~s.",[Ice/10,case yonder_environment:holds(Ice,80+maps:get(kg,yonder_strength:load(Player)),0.0) of true->"it looks able to support your load";false->"it may break under your load" end]));false-> <<>> end,
            Base = <<"You examine the ", (yonder:material_name(Face))/binary, " tile",Slope/binary,".",Habitat/binary,IceText/binary>>,
            case yonder_map:forageable(Face) of
                true ->
                    case exhausted(World, Tx, Ty) of
                        true -> <<Base/binary, " It looks picked over.">>;
                        false -> <<Base/binary, " It looks like you could forage here.">>
                    end;
                false -> Base
            end
    end;
examine_plain(World, Player, {edge, Kind, _X, _Y}=Target) when Kind=:=h;Kind=:=v ->
    Slope=terrain_inspection(World,Player,Target),
    <<"You examine a tile edge",Slope/binary,".">>;
examine_plain(World, _Player, {wall, Kind, X, Y}) ->
    case maps:get({Kind, X, Y}, maps:get(walls, World), undefined) of
        {Type, Q} ->
            Name = yonder:item_name(Type),
            iolist_to_binary(io_lib:format("You examine a ~s, QL ~.1f.", [Name, Q]));
        undefined ->
            <<"You examine a wooden wall.">>
    end;
examine_plain(_World, Player, {inv, Id}) ->
    case yonder_player:item_by_id(Player, Id) of
        {ok, #{quality := Q} = Item} ->
            Dmg = yonder_item:damage(Item),
            W = yonder_item:weight(Item),
            iolist_to_binary(
                io_lib:format(
                    "You examine ~s, QL ~.1f, damage ~B, ~.2f kg.~s",
                    [article_name(Item), Q, Dmg, W,[yonder_craft_project:describe(Item),yonder_item_identity:describe(Item),yonder_history:describe(Item),yonder_compass:describe(Item,Player)]]
                )
            );
        _ ->
            <<"You see nothing of interest.">>
    end;
examine_plain(World, Player, {contained, Id}) ->
    case open_content(World, Player, Id) of
        {ok, #{quality := Q} = Item} ->
            Dmg = yonder_item:damage(Item),
            W = yonder_item:weight(Item),
            iolist_to_binary(
                io_lib:format(
                    "You examine ~s, QL ~.1f, damage ~B, ~.2f kg.~s",
                    [article_name(Item), Q, Dmg, W,[yonder_craft_project:describe(Item),yonder_goldsmithing:describe(Item),yonder_item_identity:describe(Item),yonder_history:describe(Item),yonder_compass:describe(Item,Player)]]
                )
            );
        _ ->
            <<"You see nothing of interest.">>
    end;
examine_plain(World, Player, {item, Id}) ->
    case maps:get(Id, maps:get(items, World), undefined) of
        #{quality := Q} = Item ->
            Dmg = yonder_item:damage(Item),
            iolist_to_binary(
                io_lib:format(
                    "You examine ~s on the ground, QL ~.1f, damage ~B, ~.2f kg.~s",
                    [article_name(Item), Q, Dmg, yonder_item:weight(Item),[yonder_craft_project:describe(Item),yonder_civic_service:inspect(Item),yonder_item_identity:describe(Item),yonder_history:describe(Item),yonder_compass:describe(Item,Player)]]
                )
            );
        _ ->
            <<"You see nothing of interest.">>
    end;
examine_plain(World, _Player, {player, Id}) ->
    case context_player(World,Id) of
        #{username := Name} ->
            <<"You see ", Name/binary, ".">>;
        _ ->
            <<"You see a player.">>
    end;
examine_plain(World, _Player, {tree, Id}) ->
    case maps:get(Id, maps:get(trees, World, #{}), undefined) of
        Tree when is_map(Tree) ->
            Name = case yonder_wood:is_stump(Tree) of
                true -> <<"a tree stump">>;
                false ->
                    case maps:get(type, Tree, 0) of
                        0 -> <<"a pine tree">>;
                        _ -> <<"a tree">>
                    end
            end,
            <<"You examine ", Name/binary, ".">>;
        _ ->
            <<"You see nothing of interest.">>
    end;
examine_plain(_World, Player, {wound, PartIdx, WoundIdx}) ->
    case yonder_condition:wound_at(maps:get(condition, Player, #{}), PartIdx, WoundIdx) of
        {ok, Part, #{type := Type}} ->
            Name = wound_name(Type),
            Where = yonder_condition:part_display_name(Part),
            <<"You examine a ", Name/binary, " on your ", Where/binary, ".">>;
        _ ->
            <<"You see nothing of interest.">>
    end;
examine_plain(_, _, _) ->
    <<"You see nothing of interest.">>.

%% Examine uses normal interaction reach, never a Digging skill threshold.
terrain_inspection(World,Player,Target) ->
    case yonder_player:selected_item(Player) of
        {ok,#{type:=T}} when T=:=shovel;T=:=metal_shovel ->
            case yonder_mining:can_target(World,Player,Target) of
                true->terrain_inspection_detail(World,Player,Target);
                false-><<>>
            end;
        _-><<>>
    end.

terrain_inspection_detail(World,_Player,{tile,X,Y}) ->
    C=maps:get(corners,World),
    Hs=[yonder_map:corner_height(yonder_terrain:get(XY,C)) || XY<-[{X,Y},{X+1,Y},{X,Y+1},{X+1,Y+1}]],
    case lists:usort(Hs) of [_]-><<" (flat)">>;_-><<>> end;
terrain_inspection_detail(World,Player,{edge,Kind,X,Y}) ->
    {W,H}=dims(World),
    case yonder_map:edge_valid({Kind,X,Y},W,H) of
        false-><<>>;
        true->
            C=maps:get(corners,World),
            {End,Reverse}=case Kind of
                h->{{X+1,Y},maps:get(x,Player)>X+0.5};
                v->{{X,Y+1},maps:get(y,Player)>Y+0.5}
            end,
            Delta=yonder_map:corner_height(yonder_terrain:get(End,C))-yonder_map:corner_height(yonder_terrain:get({X,Y},C)),
            Slope=case Reverse of true->-Delta;false->Delta end,
            case Slope of
                0-><<" (flat)">>;
                _->Direction=case Slope>0 of true->"up";false->"down" end,
                   iolist_to_binary(io_lib:format(" (~B ~s)",[abs(Slope),Direction]))
            end
    end.

article_name(#{type := corpse} = Item) ->
    yonder_item:display_name(Item);
article_name(#{type := skeleton} = Item) ->
    yonder_item:display_name(Item);
article_name(#{type:=unfinished_craft}=Item) ->
    <<"an ", (yonder_item:display_name(Item))/binary>>;
article_name(Item) ->
    <<"a ", (yonder_item:display_name(Item))/binary>>.

wound_name(scratch) -> <<"scratch">>;
wound_name(bite) -> <<"bite">>;
wound_name(water) -> <<"water">>;
wound_name(_) -> <<"wound">>.

dims(World) ->
    {maps:get(width, World), maps:get(height, World)}.

context_player(World,Id)->
    case maps:get(Id,maps:get(players,World,#{}),none) of
        P when is_map(P)->P;
        _->case ets:whereis(yonder_player_replicas) of undefined->none;_->yonder_router:public(Id) end end.

player_in_combat_view(World,Player,Id)->
    case context_player(World,Id) of
        #{x:=X,y:=Y}=Other->not maps:get(pending_death,Other,false) andalso not maps:get(leaving,Other,false) andalso
            maps:get(mine_cell,Player,0)=:=maps:get(mine_cell,Other,0) andalso
            yonder_map:in_range({maps:get(x,Player),maps:get(y,Player)},{X,Y},25.0);
        _->false end.
