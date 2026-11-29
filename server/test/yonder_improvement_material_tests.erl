-module(yonder_improvement_material_tests).
-include_lib("eunit/include/eunit.hrl").

item(T)->yonder_item:new(1,T,20.0).
spec(T)->yonder_improvement_material:spec(item(T)).

wattle_and_planked_structures_use_their_construction_material_test()->
    lists:foreach(fun(T)->
        ?assertMatch(#{type:=stick,material:=any,kg:=0.2,skill:=construction,hot:=false},spec(T))
    end,[brush_fence,wattle_gate,wattle_wall,wattle_window,wattle_doorway,brush_roof]),
    ?assertMatch(#{type:=plank,material:=pine,kg:=0.5,skill:=construction},spec(wooden_fence)),
    ?assertMatch(#{type:=brick,skill:=construction},spec(stone_wall)),
    ?assertMatch(#{type:=reeds,skill:=construction},spec(reed_thatch_roof)),
    ?assertMatch(#{type:=slate_slab,skill:=construction},spec(slate_roof)).

recipe_primary_material_keeps_planks_clay_and_cloth_test()->
    ?assertMatch(#{type:=plank,kg:=0.5,skill:=carpentry},spec(table)),
    ?assertMatch(#{type:=plank,skill:=carpentry},spec(wooden_bucket)),
    ?assertMatch(#{type:=log,skill:=carpentry},spec(rough_table)),
    ?assertMatch(#{type:=clay,skill:=pottery},spec(ceramic_mug)),
    ?assertMatch(#{type:=garment_cloth,skill:=clothmaking},spec(clothing_torso)),
    ?assertMatch(#{type:=leather_sheet,skill:=leatherworking},spec(leather_satchel)),
    ?assertMatch(#{type:=fibre,skill:=rope_making},spec(rope)),
    ?assertMatch(#{type:=reeds,skill:=weaving},spec(woven_satchel)).

metal_tools_require_hot_matching_alloy_not_their_handles_or_anvils_test()->
    lists:foreach(fun(M)->
        lists:foreach(fun(T)->
            I=(item(T))#{material=>M},
            ?assertMatch(#{type:=metal,material:=M,skill:=blacksmithing,hot:=true},
                yonder_improvement_material:spec(I))
        end,[metal_axe,metal_axe_head,crafting_knife,small_nail,plate_torso,chainmail_torso])
    end,yonder_metal:metals()),
    ?assertMatch(#{type:=metal,material:=gold,skill:=goldsmithing,hot:=true},spec(jewelry_ring)),
    ?assertMatch(#{type:=metal,material:=iron,skill:=construction,hot:=true},spec(metal_gate)).

stone_knives_and_wooden_tool_heads_use_the_working_material_test()->
    ?assertMatch(#{type:=flint,skill:=carpentry,hot:=false},
        yonder_improvement_material:spec((item(crafting_knife))#{material=>stone})),
    ?assertMatch(#{type:=rock,skill:=foraging,hot:=false},spec(crude_knife)),
    ?assertMatch(#{type:=rock,skill:=carpentry},spec(pickaxe)),
    ?assertMatch(#{type:=log,skill:=carpentry},spec(mallet)),
    ?assertMatch(#{type:=log,skill:=carpentry},spec(wooden_rake)),
    ?assertMatch(#{type:=heather,skill:=carpentry},spec(heather_broom)).

wood_species_matching_does_not_require_nonexistent_pine_sticks_test()->
    ?assertMatch(#{type:=plank,material:=willow},
        yonder_improvement_material:spec((item(storage_crate))#{material=>willow})),
    ?assertMatch(#{type:=log,material:=kapok},
        yonder_improvement_material:spec((item(wooden_bowl))#{material=>kapok})),
    ?assertMatch(#{type:=stick,material:=any},spec(brush_fence)).

special_construction_documents_and_transformed_items_test()->
    ?assertMatch(#{type:=brick,skill:=construction},spec(watchtower)),
    ?assertMatch(#{type:=plank,skill:=construction},spec(market_stall)),
    ?assertMatch(#{type:=plank,skill:=construction},spec(rowboat)),
    ?assertMatch(#{type:=cobblestones,skill:=paving},spec(cobblestone_paving)),
    ?assertMatch(#{type:=paper,skill:=writing},spec(court_docket)),
    ?assertMatch(#{type:=paper,skill:=writing},spec(trade_contract)),
    ?assertMatch(#{type:=paper,skill:=writing},spec(reference_copy)),
    ?assertMatch(#{type:=leather_sheet,skill:=leatherworking},spec(book)),
    ?assertMatch(#{type:=clay,skill:=pottery},spec(clay_rattle)),
    ?assertMatch(#{type:=rough_gem,skill:=goldsmithing},spec(cut_gem)),
    ?assertMatch(#{type:=dough,skill:=foraging},spec(bread)),
    ?assertMatch(#{type:=wheat_seed,skill:=farming},spec(wheat_crop)).

raw_resources_and_unknown_item_types_cannot_be_improved_test()->
    lists:foreach(fun(T)->
        ?assertEqual(none,spec(T)),
        ?assertEqual(<<>>,yonder_improvement_material:describe(item(T)))
    end,[stick,leaf_mould,log,felled_tree,rock,flint,limestone,slate,aggregate,clay,
        dirt,sand,peat,iron_ore,copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,
        metal,water,blackberry,rough_gem,fibre,palm_fibre,kapok_fibre,vines,reeds,
        heather,moss,shellfish,raw_meat,animal_pelt,wheat_seed,wheat,garden_seed,
        garden_cutting,hedge_cutting,scrap,corpse,skeleton,future_resource]),
    lists:foreach(fun(M)->
        ?assertEqual(none,yonder_improvement_material:spec((item(metal))#{material=>M})),
        ?assertEqual(none,yonder_improvement_material:spec(#{type=>future_resource,material=>M,weight=>1.0}))
    end,[pine,willow|yonder_metal:metals()]).

improvable_catalogue_items_have_positive_portions_and_real_resources_test()->
    Known=[stick,rock,dirt,sand,peat,wooden_wall,scrap,crude_knife,shaft,handle,
        shovel_head,shovel,blackberry,bread,cooked_meat,stew,water,corpse,skeleton,
        hatchet_head,hatchet,log,felled_tree]++[maps:get(type,I)||I<-yonder_catalogue:items()],
    lists:foreach(fun(T)->
        #{type:=Resource,kg:=Kg,skill:=Skill,hot:=Hot}=spec(T),
        ?assert(lists:member(Resource,Known)),
        ?assert(is_integer(yonder:item_type_id(Resource))),
        ?assert(lists:member(Skill,yonder_catalogue:skills())),
        ?assert(is_float(Kg) andalso Kg>0.0),
        ?assert(is_boolean(Hot)),
        ?assertNot(lists:member(Resource,[hand,small_anvil,large_anvil]))
    end,[T||T<-Known,spec(T)=/=none]).

crafted_items_retain_requirements_test()->
    %% Extraction recipes produce basic resources; other catalogue crafts
    %% continue to participate without a separate allowlist of finished items.
    Products=lists:usort([T||#{product:=T}<-yonder_catalogue:recipes()++yonder_craft:recipes(),
        T=/=fibre,T=/=shellfish]),
    [?assertMatch(#{type:=_},spec(T))||T<-Products].

crafts_outside_the_catalogue_keep_existing_requirements_test()->
    lists:foreach(fun(T)->
        ?assertMatch(#{type:=metal,skill:=blacksmithing,hot:=true},spec(T))
    end,[compass,trap_metal_pit,copper_coin,silver_coin,gold_coin]),
    ?assertMatch(#{type:=plank,skill:=carpentry},spec(pressed_flower_frame)),
    lists:foreach(fun(T)->?assertMatch(#{type:=T,skill:=foraging},spec(T)) end,
        [bouquet,wreath,wet_leather,leather_sheet,blue_dye]).

small_items_use_small_portions_and_examine_names_only_material_test()->
    ?assert(maps:get(kg,spec(jewelry_ring))<0.005),
    ?assert(maps:get(kg,spec(paper))<0.005),
    Text=yonder_improvement_material:describe((item(metal_axe))#{material=>bronze}),
    ?assertEqual(<<"\nCan be improved with bronze metal.">>,Text).

requirements_name_obtainable_fish_and_constrained_wood_species_test()->
    ?assertMatch(#{type:=cooked_fish},spec(cooked_fish)),
    ?assertMatch(#{type:=rock,skill:=mining},spec(mine_section)),
    ?assertMatch(#{type:=dirt,skill:=gardening},spec(flower_bed)),
    lists:foreach(fun({M,Name})->
        Text=yonder_improvement_material:describe((item(storage_crate))#{material=>M}),
        ?assertNotEqual(nomatch,binary:match(Text,Name))
    end,[{willow,<<"willow plank">>},{date_palm,<<"date palm plank">>},{kapok,<<"kapok plank">>}]),
    ?assertEqual(<<"\nCan be improved with fibre.">>,yonder_improvement_material:describe(item(rope))).
