-module(yonder_furniture).
-export([types/0,is_type/1,yaw/1,turn/2,actions/3,plan/5,render/2,repairable/1,repair_spec/1]).

%% Furnishings, containers and display props share one orientation on the ground
%% and on furniture. Use the existing item families so new homestead, hearth and
%% tabletop objects inherit it. Structures, traps, vehicles and mirrors retain
%% their own placement rules; in particular primitive walls are not furniture.
types()->[T||T<-[yonder:item_type_from_id(N)||N<-lists:seq(0,22)]++
    [maps:get(type,I)||I<-yonder_catalogue:items()],is_type(T)].
is_type(T)->lists:member(T,[table,chair,bench,stool,bed,shelf,cupboard,chest,barrel,
    pelt_rug,reed_mat,ornate_chair,goblet,rough_table,rough_bench,rough_stool,
    brush_bed,rough_shelf,twig_basket,lean_to,
    campfire,furnace,brick_oven,small_anvil,large_anvil,loom,tanning_vat,drying_rack,
    bookcase,printing_press,animal_feeder,
    flower_pot,wooden_planter,stone_urn,raised_planter,basket_planter,birdbath,
    birdhouse,insect_hotel,sundial,garden_trellis,garden_arch,garden_bench,
    potting_bench,compost_bin,bouquet,banner,clay_rattle,
    reed_basket,woven_satchel,leather_satchel,tool_roll,waterskin,wooden_bucket,
    watering_can,crucible,ink_bottle,book]) orelse
    lists:member(T,yonder_homestead:types()) orelse
    lists:member(T,yonder_hearths:types()) orelse yonder_surface:displayable_type(T).

%% Old tabletop saves stored quarter-turns. Read them until the first new turn,
%% then use the same radians field as ground furniture without double rotation.
yaw(#{yaw:=A}) when is_number(A)->A;
yaw(#{surface_turn:=N}) when is_integer(N),N>=0,N<4->N*math:pi()/2;
yaw(_)->0.0.
turn(I,Step)->Tau=2*math:pi(),Angle=yaw(I)+Step*math:pi()/4,
    maps:remove(surface_turn,I#{yaw=>Angle-math:floor(Angle/Tau)*Tau}).

%% Repair follows the material and tools used to make each furnishing. This
%% whitelist also bounds ground access; other repairs keep their own rules.
repairable(I)->repair_spec(I)=/=none.
repair_spec(#{type:=T})->repair_spec(T);
repair_spec(T) when T=:=rough_table;T=:=rough_bench;T=:=rough_stool;T=:=brush_bed;T=:=lean_to->
    {[crude_knife,crafting_knife],carpentry};
repair_spec(T) when T=:=reed_mat;T=:=sleeping_mat->
    {[crude_knife,crafting_knife],weaving};
repair_spec(hide_bedroll)->{[crude_knife,crafting_knife],leatherworking};
repair_spec(T) when T=:=table;T=:=chair;T=:=bench;T=:=stool;T=:=bed;
                   T=:=trestle_table;T=:=town_bench;T=:=storage_crate;T=:=carved_chest;
                   T=:=garden_bench;T=:=potting_bench->
    {[mallet,metal_hammer],carpentry};
repair_spec(handcart)->{[mallet,metal_hammer],carpentry};
repair_spec(stone_plinth)->{[metal_chisel],masonry};
repair_spec(_)->none.

actions(W,P,T)->try
    _=target(W,P,T),[{1942,<<"Rotate left">>},{1943,<<"Rotate right">>}]
    catch throw:{expansion,_}->[] end.

target(W,P,{item,Id})->
    I=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(is_map(I),<<"That furniture is no longer there">>),
    ensure(is_type(maps:get(type,I)) andalso
        maps:is_key(tile_x,I) andalso maps:is_key(tile_y,I) andalso
        maps:get(ship_id,I,0)=:=0 andalso not maps:get(fixed,I,false),
        <<"Choose furniture placed on the ground">>),
    ensure(yonder_context:item_in_reach(W,P,I),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(I),erlang:system_time(millisecond)),
        <<"Open the container first">>),
    ensure(yonder_item:damage(I)<100,<<"That furniture is too damaged to rotate">>),
    ensure(yonder_rest:occupants(Id)=:=[],<<"That furniture is occupied">>),I;
target(_,_,_)->fail(<<"Choose furniture placed on the ground">>).

plan(W,P,A,T,Now) when A=:=1942;A=:=1943->try
    Old=target(W,P,T),
    I=case yonder_item:advance(Old,Now) of
        {ok,Live}->Live;_->fail(<<"That furniture has decayed">>) end,
    %% Completion resolves the current target again, including occupancy,
    %% permissions, elapsed fuel and decay. Storage checks the original row.
    Id=maps:get(id,I),_=target(W#{items=>(maps:get(items,W))#{Id=>I}},P,T),
    N=turn(I,case A of 1942->-1;1943->1 end),
    Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
    Spilled=[maps:merge(yonder_item:strip_world(C),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Old))
        ||C<-yonder_lock:released(Old,N,Now,yonder_decay:claims(Old))],
    Text = <<"You rotate the furniture.">>,
    {ok,(yonder_economy:plan(P,P,[{log,Text}]))#{expansion=>true,now=>Now,
        expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
        ground=>[{put,N}]++[{put,C}||C<-Spilled],events=>[{spawn,N}]++[{spawn,C}||C<-Spilled],text=>Text}}
    catch throw:{expansion,E}->{error,E} end.

%% Descriptor Z runs opposite client world Z. Transform offsets as well as
%% headings so gem settings and supported props stay attached to their host.
render(I,Parts)->A=yaw(I),case A/=0 andalso is_type(maps:get(type,I,none)) of
    false->Parts;
    true->C=math:cos(A),S=math:sin(A),
        [{T,C*X+S*Z,Y,C*Z-S*X,SX,SY,SZ,Yaw+A,R,G,B}
            ||{T,X,Y,Z,SX,SY,SZ,Yaw,R,G,B}<-Parts]
    end.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
