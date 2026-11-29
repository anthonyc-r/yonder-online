-module(yonder_trail_crafts).
-export([types/0,food/1,storage_capacity/1,water_capacity/1,can_store/2,
         preserve_freshness/8,repair_spec/1,describe/1]).

types()->[berry_nut_ration,date_nut_ration,mushroom_salad,vegetable_salad,
    herbed_fish,travel_ration,woven_satchel,leather_satchel,tool_roll,waterskin,
    wooden_bucket,quarterstaff,metal_spearhead,metal_spear,metal_buckler,
    carved_hare,carved_deer,model_rowboat].

%% Values are per catalogue portion. Existing timed eating scales by mass.
%% Meals never provide more nourishment than their edible ingredients.
food(berry_nut_ration)->nutrition(30.0,6.0,9.0);
food(date_nut_ration)->nutrition(30.0,8.0,10.0);
food(mushroom_salad)->nutrition(30.0,8.0,10.0);
food(vegetable_salad)->nutrition(18.0,6.0,7.0);
food(herbed_fish)->nutrition(30.0,0.0,10.0);
food(travel_ration)->nutrition(60.0,0.0,17.5);
food(_)->none.
nutrition(H,W,N)->#{hunger_reduction=>H,hydration=>W,nutrition=>N}.

storage_capacity(woven_satchel)->18.0;
storage_capacity(leather_satchel)->25.0;
storage_capacity(tool_roll)->12.0;
storage_capacity(_)->0.0.
water_capacity(waterskin)->2.5;
water_capacity(wooden_bucket)->10.0;
water_capacity(_)->0.0.

can_store(#{type:=T}=Container,I)->
    Kind=maps:get(type,I),
    Allowed=case T of tool_roll->tool(Kind);_->not lists:member(Kind,[water,ink]) end,
    Allowed andalso not yonder_item:is_container(I) andalso
        lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(Container)])+
        yonder_item:weight(I)=<storage_capacity(T)+0.000001.
tool(T)->lists:member(T,[crude_knife,crafting_knife,shovel,hatchet,pickaxe,mallet,
    rope_spindle,fire_drill,metal_hammer,metal_hatchet,metal_chisel,metal_sickle,
    metal_shears,metal_shovel,metal_pickaxe,wooden_rake,metal_rake,metal_axe,metal_saw,
    sewing_needle,lapidary_tool,jewelers_pliers,lockpicks,compass,fishing_rod]).

repair_spec(woven_satchel)->{[sewing_needle],clothmaking};
repair_spec(T) when T=:=leather_satchel;T=:=waterskin;T=:=tool_roll->{[sewing_needle],leatherworking};
repair_spec(wooden_bucket)->{[mallet,metal_hammer],carpentry};
repair_spec(T) when T=:=quarterstaff;T=:=carved_hare;T=:=carved_deer;T=:=model_rowboat->
    {[crude_knife,crafting_knife],carpentry};
repair_spec(T) when T=:=metal_spear;T=:=metal_buckler->{[metal_hammer],blacksmithing};
repair_spec(_)->none.

%% A meal retains the oldest consumed ingredient's exact deterioration and the
%% weakest ingredient's quality ceiling. Quality scales decay lifetime, so a
%% high-quality addition must not extend an old ingredient's remaining life.
%% Include additional stacks, never unused tools or surplus food in inventory.
%% This is called only for successful preserve_freshness recipes.
preserve_freshness(Out,P,I,Ikg,O,Okg,Extras,Now)->
    First=[X||{X,Kg}<-[{I,Ikg},{O,Okg}],Kg>0],
    Remaining=consume(consume(P,I,Ikg),O,Okg),
    {Used,_}=lists:foldl(fun({T,Kg},{Acc,Current})->
        {Chosen,Need}=lists:foldl(fun(X,{Found,Left})->
            Take=case maps:get(type,X)=:=T andalso not yonder_item:is_container(X) of
                true->min(Left,yonder_item:weight(X));false->0.0 end,
            {case Take>0 of true->[X|Found];false->Found end,Left-Take}
        end,{[],Kg},maps:get(inventory,Current)),
        ensure(Need<0.000001,yonder_craft:material_error(T,Kg,Kg-Need)),
        {Chosen++Acc,yonder_expansion:consume_type(Current,T,Kg)}
    end,{First,Remaining},Extras),
    Settled=[settled(X,Now)||X<-Used],
    Exact=lists:max([freshness(X)||X<-Settled]),Visible=min(100,round(Exact)),
    Quality=min(maps:get(quality,Out),lists:min([maps:get(quality,X)||X<-Settled])),
    Out#{quality=>Quality,damage=>Visible,decay_state=>{Visible,Exact},last_decay_ms=>Now}.
consume(P,_,Kg) when Kg=<0->P;
consume(P,I,Kg)->yonder_expansion:consume(P,maps:get(id,I),Kg).
settled(I,Now)->
    case yonder_item:settle(I,Now) of
        {ok,#{type:=T}=Current}->
            ensure(T=:=maps:get(type,I),<<"An ingredient has spoiled">>),
            Current;
        _->throw({expansion,<<"An ingredient has spoiled">>})
    end.
freshness(I)->D=yonder_item:damage(I),
    case maps:get(decay_state,I,none) of {D,V}->V;_->float(D) end.
ensure(true,_)->ok;
ensure(false,E)->throw({expansion,E}).

describe(#{type:=T}=I)->
    case storage_capacity(T) of
        Cap when Cap>0->Contents=lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(I)]),
            Kind=case T of tool_roll->" Tools only.";_->" Dry items only." end,
            io_lib:format(" Storage: ~.1f / ~.1f kg.~s",[float(Contents),Cap,Kind]);
        _->case food(T) of none->[];_->" Prepared food; ordinary freshness still applies." end
    end;
describe(_)->[].
