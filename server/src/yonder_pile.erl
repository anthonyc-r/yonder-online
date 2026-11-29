-module(yonder_pile).
-export([eligible/1,key/1,members/2,clear/1,is_id/1,open/3,source/3,actions/3,
         can_examine/3,examine/3,store/5,take/4,in_range/3]).

%% A pile is a view of loose ground roots. It never owns items, so their
%% identities, loaded contents, decay and individual permissions stay intact.
%% The high bit distinguishes this owner-local UI handle from stored entities.
-define(ID_FLAG, (1 bsl 63)).

clear(P)->maps:remove(open_pile,P).
is_id(Id)->is_integer(Id) andalso Id>=?ID_FLAG andalso Id<(1 bsl 64).

eligible(#{id:=Id,type:=T,tile_x:=X,tile_y:=Y}=I)->
    is_integer(Id) andalso Id>0 andalso not is_id(Id) andalso
    is_integer(X) andalso is_integer(Y) andalso
    maps:get(ship_id,I,0)=:=0 andalso maps:get(cart_puller,I,0)=:=0 andalso
    T=/=water andalso yonder_item:damage(I)<100 andalso
    (maps:get(pile_key,I,none)=:=key(I) orelse automatically_eligible(I));
eligible(_)->false.

automatically_eligible(#{type:=T}=I)->
    bulk_type(T) andalso
    maps:get(ship_id,I,0)=:=0 andalso not maps:get(fixed,I,false) andalso not maps:get(lit,I,false) andalso
    not lists:any(fun(K)->maps:is_key(K,I) end,
        [vessel,animal,mining,crop,garden,edge,sections,construction,tiles,slot,ship_local,trap_edge]) andalso
    not lists:member(T,[water,felled_tree,mine_section,building_plan]) andalso
    case maps:get(trap,I,#{}) of #{state:=armed}->false;_->true end andalso
    not yonder_surface:occupied(I) andalso yonder_item:damage(I)<100 andalso
    not (lists:member(T,[campfire,furnace,brick_oven,stone_hearth]) andalso
        maps:get(temperature,I,20.0)>20.0).

%% Automatic grouping opts in resources and unfinished components. Furniture,
%% decorations, tools and containers remain visible unless explicitly deposited
%% through an open pile, even when surrounded by resources on the same tile.
bulk_type(T)->lists:member(T,[
    stick,shaft,handle,scrap,log,plank,rock,dirt,sand,peat,aggregate,flint,
    limestone,crushed_limestone,lime,clay,mortar,brick,cobblestones,paving_slab,slate,slate_slab,
    metal,iron_ore,copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,charcoal,small_nail,large_nail,
    fibre,palm_fibre,kapok_fibre,vines,rope,reeds,heather,heather_bundle,moss,leaf_mould,
    wax,wick,thread,garment_cloth,animal_pelt,fur,scraped_hide,tanning_bark,wet_leather,leather_sheet,
    woad,weld,madder,blue_dye,yellow_dye,red_dye,paper_pulp,
    wheat_seed,barley_seed,flax_seed,hemp_seed,carrot_seed,onion_seed,potato_seed,flower_seed,
    wheat,barley,flax,hemp,carrot,onion,potato,garden_seed,garden_pollen,garden_cutting,
    hedge_cutting,reed_rhizome,heather_cutting,compost,garden_waste,
    blackberry,cloudberries,dates,tropical_fruit,mushroom,pine_nuts,culinary_herbs,salt,
    raw_meat,dough,shellfish,worms,trout,perch,eel,pike,carp,mackerel,bass,cod,
    copper_coin,silver_coin,gold_coin,rough_gem,cut_gem,
    shovel_head,hatchet_head,pickaxe_head,mallet_head,crafting_knife_blade,metal_hammer_head,metal_hatchet_head,
    metal_chisel_head,metal_sickle_blade,metal_shears_blade,metal_shovel_head,metal_pickaxe_head,
    metal_rake_head,metal_axe_head,metal_saw_blade,metal_longsword_blade,metal_spearhead,metal_hook,
    mail_rings,armour_plate,mirror_plate,pen_nib,pen_body,
    keel,stem_piece,hull_rib,mast,rudder,sailcloth,sail,
    trap_peg,wooden_barb,wooden_spikes,trap_support,metal_spikes,trap_spring,trap_jaws,metal_barb]).

%% Centimetres keep the key stable across float32 world presentation. The
%% stored item still keeps its original height, including sloping mine floors.
key(#{tile_x:=X,tile_y:=Y}=I)->
    {X,Y,maps:get(mine_cell,I,0),round(maps:get(floor_z,I,0.0)*100)};
key(_)->none.

actions(W,P,{pile,_}=T)->case inspect(W,P,T) of
    {ok,_,_}->[{1,<<"Examine">>},{6,<<"Open">>}];_->[] end;
actions(_,_,_)->[].
can_examine(W,P,T)->case inspect(W,P,T) of {ok,_,_}->true;_->false end.
examine(W,P,T)->case inspect(W,P,T) of
    {ok,_,Count}->iolist_to_binary(io_lib:format(
        "A pile of ~B items. Open it to take items or add more.",[Count]));
    {error,E}->E end.

inspect(W,P,{pile,Anchor})->try
    I=maps:get(Anchor,maps:get(items,W,#{}),none),
    ensure(eligible(I),<<"That pile is no longer there">>),
    K=key(I),Count=case maps:find(pile_index,W) of
        {ok,Index}->yonder_pile_index:count(Index,K);
        error->length(members(W,K)) end,
    ensure(Count>3,<<"That tile no longer has a pile">>),
    reachable(W,P,I),
    {ok,K,Count}
    catch throw:{pile,E}->{error,E} end;
inspect(_,_,_)->{error,<<"Choose a pile of items">>}.

open(W,P,{pile,Anchor}=Target)->case inspect(W,P,Target) of
    {ok,K,_}->Bound=(clear(yonder_surface_container:clear(P)))#{
        open_container=>(?ID_FLAG bor Anchor),open_pile=>K},
        {ok,Bound,members(W,K)};
    Error->Error end;
open(_,_,_)->{error,<<"Choose a pile of items">>}.

%% An open view survives removal of its original anchor and remains usable
%% below the visual threshold, until its last item is removed or it is closed.
source(W,#{open_container:=Cid,open_pile:=K}=P,Cid)->try
    ensure(is_id(Cid),<<"Open that pile first">>),
    Contents=members(W,K),
    ensure(Contents=/=[],<<"That pile is empty">>),
    reachable(W,P,hd(Contents)),
    {ok,Contents}
    catch throw:{pile,_}->none end;
source(_,_,_)->none.

store(W,P,Cid,Id,Now)->try
    Root=current_root(W,P,Cid),
    I=case yonder_player:item_by_id(P,Id) of
        {ok,Found}->Found;none->fail(<<"No such inventory item">>) end,
    ensure(not maps:is_key(Id,maps:get(items,W,#{})),<<"Item identity conflict">>),
    ensure(maps:get(type,I)=/=water,<<"Water must stay in a container">>),
    X=maps:get(tile_x,Root),Y=maps:get(tile_y,Root),
    case yonder_transfer:drop(P,Id,{X,Y,0.5,0.5},Now) of
        {ok,Plan}->
            [{put,Dropped}]=maps:get(ground,Plan),
            %% Explicit deposits opt in only at this pile's location. Ordinary
            %% drops keep their resource-only rules, including after take/drop.
            Placed=Dropped#{floor_z=>maps:get(floor_z,Root,0.0),pile_key=>key(Root)},
            {ok,Plan#{ground=>[{put,Placed}],events=>[{spawn,Placed}]}};
        Error->Error
    end
    catch throw:{pile,E}->{error,E} end.

take(W,P,Cid,Id)->try
    Root=current_root(W,P,Cid),
    I=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(eligible(I) andalso key(I)=:=key(Root),<<"That item is no longer in the pile">>),
    yonder_transfer:take_ground(W,P,I)
    catch throw:{pile,E}->{error,E} end.

in_range(W,P,Cid)->try current_root(W,P,Cid),true catch throw:{pile,_}->false end.
current_root(W,#{open_container:=Cid,open_pile:=K}=P,Cid)->
    ensure(is_id(Cid),<<"Open that pile first">>),
    Root=case maps:find(pile_index,W) of
        {ok,Index}->yonder_pile_index:first(Index,K);
        error->case members(W,K) of []->none;[I|_]->I end end,
    ensure(Root=/=none,<<"That pile is empty or out of reach">>),
    reachable(W,P,Root),Root;
current_root(_,_,_)->fail(<<"That pile is empty or out of reach">>).
members(#{pile_index:=Index},K)->yonder_pile_index:members(Index,K);
members(W,{X,Y,_,_}=K)->
    Items=maps:get(items,W,#{}),
    Nearby=case maps:find(items_by_chunk,W) of
        {ok,Index}->[I||Id<-maps:keys(maps:get({X div 32,Y div 32},Index,#{})),
            {ok,I}<-[maps:find(Id,Items)]];
        error->maps:values(Items)
    end,
    lists:sort(fun(A,B)->maps:get(id,A)<maps:get(id,B) end,
        [I||I<-Nearby,eligible(I),key(I)=:=K]);
members(_,_) -> [].
reachable(W,P,I)->
    ensure(not maps:get(pending_death,P,false) andalso not maps:get(awaiting_respawn,P,false)
        andalso not yonder_condition:is_dead(maps:get(condition,P,yonder_condition:new())),
        <<"You cannot use that pile now">>),
    ensure(maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=maps:get(mine_cell,I,0)
        andalso yonder_context:item_in_reach(W,P,I),<<"That pile is out of reach">>).
ensure(true,_)->ok;
ensure(false,E)->fail(E).
fail(E)->throw({pile,E}).
