-module(yonder_improvement_material).
-export([spec/1,describe/1]).

%% The requirement belongs to the finished object's main material. Assembly
%% handles, anvils and binding thread are not substitutes for that material.
%% Keep recipe-derived requirements here so new catalogue crafts participate
%% without a separate list of items which are allowed to be improved.
spec(Item) ->
    Type=yonder_item:intended_type(Item),
    Material=yonder_item:material(Item),
    case requirement(Type,Material) of
        none->none;
        {Resource,Skill}->
            Matching=matching_material(Resource,Material),
            #{type=>Resource,material=>Matching,kg=>portion(Resource,Item,Matching),
              skill=>Skill,hot=>Resource=:=metal}
    end.

describe(Item) ->
    case spec(Item) of
        none-><<>>;
        Spec->describe_spec(Spec)
    end.

describe_spec(#{type:=Type,material:=Material}) ->
    Name=case Material of
        any->yonder:item_name(Type);
        _->MaterialName=case yonder:item_material_name(Material) of
            <<>>->yonder:item_name(Material);
            KnownName->KnownName
        end,
        <<MaterialName/binary," ",(yonder:item_name(Type))/binary>>
    end,
    <<"\nCan be improved with ",Name/binary,".">>.

%% These resources can be gathered directly as well as extracted by recipes.
%% Extraction does not turn a basic resource into an improvable crafted item.
requirement(T,_) when T=:=fibre;T=:=shellfish -> none;
requirement(Type,Material) ->
    case lists:keyfind(Type,1,yonder_expansion:structure_specs()) of
        {_,{Resource,_,_,_,_}}->{Resource,construction};
        false->case special(Type,Material) of
            none->recipe_requirement(Type,Material);
            Requirement->Requirement
        end
    end.

%% Crafts outside the catalogue, original stone tools, and transformations
%% whose recipe is heating, writing, planting or construction.
special(wooden_wall,_)->{stick,carpentry};
special(crude_knife,_)->{rock,foraging};
special(T,_) when T=:=shovel;T=:=shovel_head;T=:=hatchet;T=:=hatchet_head;
                  T=:=pickaxe;T=:=pickaxe_head -> {rock,carpentry};
special(T,M) when (T=:=crafting_knife orelse T=:=crafting_knife_blade),
                  (M=:=stone orelse M=:=flint) -> {flint,carpentry};
special(T,_) when T=:=watchtower;T=:=mint;T=:=settlement_marker;T=:=well -> {brick,construction};
special(market_stall,_)->{plank,construction};
special(T,_) when T=:=rowboat;T=:=small_sailing_boat;T=:=caravel;T=:=carrack;T=:=galleon;
                  T=:=rowboat_frame;T=:=small_sailing_boat_frame;T=:=caravel_frame;
                  T=:=carrack_frame;T=:=galleon_frame;T=:=ship_hold -> {plank,construction};
special(cobblestone_paving,_)->{cobblestones,paving};
special(slab_paving,_)->{paving_slab,paving};
special(slate_paving,_)->{slate_slab,paving};
special(gravel_path,_)->{aggregate,paving};
special(T,_) when T=:=packed_dirt;T=:=flattened_dirt;T=:=building_plan;T=:=boundary_frame -> {dirt,construction};
special(tilled_field,_)->{dirt,farming};
special(clay_rattle,_)->{clay,pottery};
special(T,_) when T=:=compass;T=:=trap_metal_pit;
                  T=:=copper_coin;T=:=silver_coin;T=:=gold_coin -> {metal,blacksmithing};
special(pressed_flower_frame,_)->{plank,carpentry};
%% Preserve the requirements of crafted outputs made by bespoke actions,
%% without extending their old self-material fallback to basic resources.
special(T,_) when T=:=bouquet;T=:=wreath;T=:=wet_leather;T=:=leather_sheet;
                  T=:=blue_dye -> {T,foraging};
special(paper_pulp,_)->{fibre,clothmaking};
special(book,_)->{leather_sheet,leatherworking};
special(T,_) when T=:=settlement_writ;T=:=court_docket;T=:=trade_contract;T=:=reference_copy -> {paper,writing};
special(ink,_)->{charcoal,writing};
special(lime,_)->{crushed_limestone,masonry};
special(charcoal,_)->{log,carpentry};
special(bread,_)->{dough,foraging};
special(cooked_meat,_)->{raw_meat,foraging};
%% Cooking erases fish species. raw_fish is only a heating category, never an
%% obtainable item; use prepared fish rather than naming an arbitrary species.
special(cooked_fish,_)->{cooked_fish,foraging};
special(cooked_mushroom,_)->{mushroom,foraging};
special(cooked_shellfish,_)->{shellfish,foraging};
special(stew,_)->{raw_meat,foraging};
special(cut_gem,_)->{rough_gem,goldsmithing};
special(T,_) when T=:=box_hedge;T=:=privet_hedge;T=:=rose_hedge;
                  T=:=sphere_topiary;T=:=spiral_topiary;T=:=hare_topiary;T=:=peacock_topiary -> {hedge_cutting,gardening};
special(trap_wooden_pit,_)->{wooden_spikes,carpentry};
special(rappel_line,_)->{rope,rope_making};
special(mine_section,_)->{rock,mining};
special(flower_bed,_)->{dirt,gardening};
special(_,_) -> none.

recipe_requirement(Type,Material) ->
    Recipes=[R||#{product:=T}=R<-yonder_catalogue:recipes()++yonder_craft:recipes(),T=:=Type],
    case Recipes of
        []->crop_requirement(Type);
        [R|_]->case lists:member(Material,yonder_metal:metals()) of
            true->{metal,metal_skill(Recipes)};
            false->from_recipe(R,Material)
        end
    end.

metal_skill(Recipes) ->
    %% A sword's last assembly is carpentry, but its working surface is forged.
    %% Jewellery retains its own skill rather than becoming blacksmithing.
    case lists:any(fun(R)->maps:get(skill,R)=:=goldsmithing end,Recipes) of
        true->goldsmithing;
        false->blacksmithing
    end.

from_recipe(#{forge:=true}=R,_) -> {metal,maps:get(skill,R)};
from_recipe(#{combined:=true,tool:=metal}=R,_) -> {metal,maps:get(skill,R)};
from_recipe(#{staged:=#{primary:=Primary},skill:=Skill},_) -> {Primary,Skill};
from_recipe(#{tool_kg:=_,tool:=Tool,material:=Part}=R,Material)
        when Part=:=handle;Part=:=shaft;Part=:=pen_body ->
    %% Follow only assembled heads; never recursively turn a table's planks
    %% into logs, or rope's fibre into the plants it was extracted from.
    case lists:member(Tool,[mallet_head,wooden_rake_head,heather_broom_head,pen_nib]) of
        true->{Resource,_}=requirement(Tool,Material),{Resource,maps:get(skill,R)};
        false->{Part,maps:get(skill,R)}
    end;
from_recipe(#{material:=Resource,skill:=Skill},_) -> {Resource,Skill}.

%% Only planted crops have a farming requirement. Harvested resources, other
%% basic materials and unknown types must not acquire self-improvement recipes.
crop_requirement(Type) ->
    Crops=[{wheat_crop,wheat_seed},{barley_crop,barley_seed},{flax_crop,flax_seed},
        {hemp_crop,hemp_seed},{carrot_crop,carrot_seed},{onion_crop,onion_seed},
        {potato_crop,potato_seed},{flower_crop,flower_seed}],
    case lists:keyfind(Type,1,Crops) of
        {_,Seed}->{Seed,farming};
        false->none
    end.

matching_material(metal,Material) ->
    case lists:member(Material,yonder_metal:metals()) of true->Material;false->iron end;
matching_material(Type,Material) when Type=:=plank;Type=:=log ->
    case Material of none->any;stone->any;_->Material end;
matching_material(_,_) -> any.

portion(Type,Item,Material) ->
    Unit=case Type of
        stick->0.2;plank->0.5;log->0.5;rock->0.2;clay->0.2;brick->1.0;
        cobblestones->1.0;paving_slab->1.0;slate_slab->1.0;
        metal->0.1*maps:get(density,yonder_metal:properties(Material));
        _->min(0.1,yonder_item:default_weight(Type))
    end,
    %% Small jewellery and documents need small portions; no attempt should
    %% require more than a quarter of a normal object's body or a resource unit.
    MaxPortion=max(0.000001,yonder_item:body_weight(Item)*0.25),
    max(0.000001,round(min(Unit,MaxPortion)*1000000)/1000000).
