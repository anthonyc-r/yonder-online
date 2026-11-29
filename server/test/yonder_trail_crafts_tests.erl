-module(yonder_trail_crafts_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(Id,T)->yonder_item:new(Id,T,80.0).
i(Id,T,Kg)->(i(Id,T))#{weight=>float(Kg)}.
p(Is)->(yonder_player:new(<<"trailcrafter">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
w()->#{width=>40,height=>40,walls=>#{},items=>#{},
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
plan(P,A,Roll)->yonder_expansion:plan(w(),P,A,{inv,2},now_ms(),fun()->999 end,Roll).
made(Plan)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),999),I.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
fixture(A)->
    R=yonder_catalogue:recipe(A),Tool=maps:get(tool,R),
    Primary=i(2,maps:get(material,R),case maps:get(forge,R,false) of true->5.0;false->maps:get(consume_kg,R) end),
    Input=case maps:get(forge,R,false) of
        true->yonder_metal:stamp(i(1,Tool,maps:get(consume_kg,R)),1000.0,now_ms());
        false->case maps:find(tool_kg,R) of {ok,Kg}->i(1,Tool,Kg);error->i(1,Tool) end end,
    Extras=[i(N,T,Kg)||{{T,Kg},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(3,2+length(maps:get(extra,R,[]))))],
    Tools=[i(N,T)||{T,N}<-lists:zip(maps:get(tools,R,[]),lists:seq(30,29+length(maps:get(tools,R,[]))))],
    P=p([Input,Primary]++Extras++Tools),
    P#{skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))}.

append_only_and_all_recipes_test()->
    Types=yonder_trail_crafts:types(),?assertEqual(18,length(Types)),
    ?assertEqual(lists:seq(465,482),[yonder_catalogue:type_id(T)||T<-Types]),
    lists:foreach(fun(A)->P=fixture(A),R=yonder_catalogue:recipe(A),
        ?assert(lists:keymember(A,1,yonder_expansion:actions(w(),P,{inv,2}))),
        {ok,Plan}=yonder_craft_test_support:complete(w(),plan(P,A,success),now_ms(),success),Out=made(Plan),
        ?assertEqual(maps:get(product,R),maps:get(type,Out)),
        ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001),
        ?assert(abs(yonder_item:weight(Out)-yonder_item:default_weight(maps:get(type,Out)))<0.000001),
        {ok,Failed}=plan(P,A,fail),After=maps:get(player,Failed),
        ?assertEqual(none,yonder_player:item_by_id(After,999)),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertMatch({ok,_},plan(After,A,success))
    end,lists:seq(1800,1817)).

food_nutrition_does_not_exceed_ingredients_test()->
    lists:foreach(fun(A)->R=yonder_catalogue:recipe(A),
        Parts=[{maps:get(material,R),maps:get(consume_kg,R)}|maps:get(extra,R,[])],
        Out=yonder_condition:food(maps:get(product,R)),
        lists:foreach(fun(K)->Available=lists:sum([case yonder_condition:food(T) of
            none->0;D->maps:get(K,D)*Kg/yonder_item:default_weight(T) end||{T,Kg}<-Parts]),
            ?assert(maps:get(K,Out)=<Available+0.000001)
        end,[hunger_reduction,hydration,nutrition]),
        ?assertEqual(86400000,yonder_item:decay_ms(maps:get(product,R)))
    end,lists:seq(1800,1805)).

food_retains_old_extra_and_excludes_unused_stacks_test()->
    Now=now_ms(),P0=fixture(1800),
    P=P0#{inventory=>[case maps:get(id,I) of
        4->I#{damage=>40,decay_state=>{40,40.2},last_decay_ms=>Now};_->I end||I<-maps:get(inventory,P0)]++
        [(i(50,blackberry,0.1))#{damage=>90,last_decay_ms=>Now}]},
    {ok,Plan}=plan(P,1800,success),Out=made(Plan),
    ?assertEqual(40,yonder_item:damage(Out)),
    {40,Exact}=maps:get(decay_state,Out),?assert(Exact>=40.2),?assert(Exact<40.21),
    {ok,Unused}=yonder_player:item_by_id(maps:get(player,Plan),50),?assertEqual(90,yonder_item:damage(Unused)).

food_keeps_freshness_in_inventory_test()->
    Now=now_ms(),P0=fixture(1804),
    P=P0#{inventory=>[case maps:get(id,I) of 3->I#{last_decay_ms=>Now-6*3600000};_->I end||I<-maps:get(inventory,P0)]},
    {ok,Plan}=plan(P,1804,success),Out=made(Plan),?assertEqual(0,yonder_item:damage(Out)),
    {ok,Once}=yonder_item:settle(Out,Now+4*3600000),
    {ok,Half}=yonder_item:settle(Out,Now+2*3600000),
    {ok,Twice}=yonder_item:settle(binary_to_term(term_to_binary(Half)),Now+4*3600000),
    ?assertEqual(yonder_item:damage(Once),yonder_item:damage(Twice)).

mixed_quality_food_cannot_extend_old_ingredient_lifetime_test()->
    Now=now_ms(),Epoch=persistent_term:get({yonder_decay,quality_epoch},absent),
    persistent_term:put({yonder_decay,quality_epoch},0),
    try
        P0=fixture(1800),
        P=P0#{inventory=>[case maps:get(id,I) of
            2->I#{quality=>1.0,damage=>40,decay_state=>{40,40.2},last_decay_ms=>Now};
            _->I#{quality=>100.0,last_decay_ms=>Now} end||I<-maps:get(inventory,P0)]},
        {ok,Old}=yonder_player:item_by_id(P,2),
        {ok,Plan}=plan(P,1800,success),Out=made(Plan),
        ?assertEqual(1.0,maps:get(quality,Out)),
        lists:foreach(fun(Minutes)->At=Now+Minutes*60000,
            Ingredient=yonder_item:settle(Old,At),Meal=yonder_item:settle(Out,At),
            case Ingredient of
                gone->?assertEqual(gone,Meal);
                {ok,A}->{ok,B}=Meal,?assert(yonder_item:damage(B)>=yonder_item:damage(A))
            end
        end,[30,60,90,120,180,240])
    after case Epoch of absent->persistent_term:erase({yonder_decay,quality_epoch});_->persistent_term:put({yonder_decay,quality_epoch},Epoch) end end.

failed_food_keeps_weight_and_adds_damage_to_fractional_age_test()->
    Now=now_ms(),P0=fixture(1804),
    P=P0#{inventory=>[case maps:get(id,I) of
        3->I#{damage=>40,decay_state=>{40,40.2},last_decay_ms=>Now};_->I end||I<-maps:get(inventory,P0)]},
    {ok,Plan}=yonder_expansion:plan(w(),P,1804,{inv,2},Now,fun()->999 end,fail),After=maps:get(player,Plan),
    ?assertEqual(none,yonder_player:item_by_id(After,999)),
    {ok,Herbs}=yonder_player:item_by_id(After,3),?assertEqual(41,yonder_item:damage(Herbs)),
    {41,Exact}=maps:get(decay_state,Herbs),?assert(abs(Exact-41.2)<0.01),
    ?assert(maps:get(last_decay_ms,Herbs)>=Now andalso maps:get(last_decay_ms,Herbs)=<now_ms()),
    ?assert(abs(mass(P)-mass(After))<0.000001).

spoiled_extra_and_raw_food_rejected_test()->
    P0=fixture(1804),
    P=P0#{inventory=>[case maps:get(id,I) of 3->I#{damage=>100,last_decay_ms=>now_ms()-3*86400000};_->I end||I<-maps:get(inventory,P0)]},
    ?assertMatch({error,_},plan(P,1804,success)),
    Raw=P0#{inventory=>[case maps:get(id,I) of 2->I#{type=>raw_meat};_->I end||I<-maps:get(inventory,P0)]},
    ?assertMatch({error,_},plan(Raw,1804,success)).

new_food_uses_existing_timed_eating_and_keeps_leftovers_test()->
    C=(yonder_condition:new())#{hunger=>5.0,thirst=>0.0},
    lists:foreach(fun(T)->I=i(1,T),P=p([I]),
        ?assert(lists:keymember(10,1,yonder_context:actions(w(),P,{inv,1}))),
        {ok,Plan,Ms}=yonder_condition:consume_plan(C,T,yonder_item:weight(I),80.0),
        ?assert(Ms>0),
        {After,Used}=yonder_condition:sip(C,Plan,100.0),
        ?assertEqual(0.0,maps:get(hunger,After)),
        ?assert(maps:get(mass_left,Used)>0),
        ?assert(maps:get(mass_left,Used)<yonder_item:weight(I)),
        ?assert(yonder_condition:consume_done(After,Used))
    end,[berry_nut_ration,date_nut_ration,mushroom_salad,vegetable_salad,herbed_fish,travel_ration]).

carrying_limits_tools_and_unchanged_weight_test()->
    lists:foreach(fun({T,Cap,CargoType})->
        C=i(1,T),Cargo=i(2,CargoType,Cap),P=p([C,Cargo]),
        ?assert(yonder_item:is_container(C)),
        {ok,Stored}=yonder_container:store(w(),P,1,2,now_ms()),
        After=maps:get(player,Stored),{ok,Full}=yonder_player:item_by_id(After,1),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertEqual(yonder_item:body_weight(C)+Cap,yonder_item:weight(Full)),
        ?assertNot(yonder_water:can_store(Full,i(3,CargoType,0.001))),
        ?assertNot(yonder_water:can_store(C,i(3,water))),
        ?assertNot(yonder_water:can_store(C,i(3,wooden_cup))),
        ?assertMatch({error,_},yonder_equipment:equip(P,torso,1)),
        ?assert(yonder_equipment:insulation(P)==0)
    end,[{woven_satchel,18.0,reeds},{leather_satchel,25.0,rock},{tool_roll,12.0,metal_hammer}]),
    ?assertNot(yonder_water:can_store(i(1,tool_roll),i(2,carved_hare))),
    ?assertNot(yonder_water:can_store(i(1,tool_roll),i(2,metal_spear))),
    FullSlots=(i(1,woven_satchel))#{contents=>[i(N,rock,0.1)||N<-lists:seq(100,159)]},
    ?assertMatch({error,<<"Containers hold at most 60 items">>},yonder_container:store(w(),p([FullSlots,i(2,rock)]),1,2,now_ms())).

waterskin_and_bucket_fill_pour_and_reject_solids_test()->
    Wet=(w())#{corners=>maps:map(fun(_,{_,T,R})->{-10,T,R} end,maps:get(corners,w()))},
    lists:foreach(fun({T,Cap})->C=i(1,T),P=p([C]),
        ?assertEqual(round(Cap*1000000),yonder_fluids:capacity(T)),
        {ok,Plan}=yonder_expansion:plan(Wet,P,901,{tile,10,10},now_ms(),fun()->2 end,success),
        {ok,Full}=yonder_player:item_by_id(maps:get(player,Plan),1),
        ?assertEqual(Cap,yonder_water:volume(Full)),
        ?assertNot(yonder_water:can_store(C,i(3,rock))),
        ?assertNot(yonder_water:can_store(Full,i(3,water,0.001))),
        {Left,Cup,250000}=yonder_fluids:pour(Full,i(4,wooden_cup),water,fun()->5 end,now_ms()),
        ?assertEqual(round(Cap*1000000),yonder_fluids:volume(Left)+yonder_fluids:volume(Cup)),
        ?assertThrow(<<"Different fluids cannot be mixed">>,yonder_fluids:pour(Full,(i(4,wooden_cup))#{ink_ul=>1},water,fun()->5 end,now_ms()))
    end,[{waterskin,2.5},{wooden_bucket,10.0}]).

metal_density_and_assembly_test()->
    lists:foreach(fun(M)->Density=maps:get(density,yonder_metal:properties(M)),
        lists:foreach(fun(A)->P0=fixture(A),
            P=P0#{inventory=>[case maps:get(id,I) of
                1->I#{material=>M,weight=>yonder_item:weight(I)*Density,temperature=>2000.0,heat_at=>now_ms()};_->I end||I<-maps:get(inventory,P0)]},
            {ok,Plan}=plan(P,A,success),Out=made(Plan),
            ?assertEqual(M,yonder_item:material(Out)),
            ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001)
        end,[1812,1813,1814])
    end,yonder_metal:metals()).

forging_requires_heat_and_spear_assembly_is_reversible_test()->
    P0=fixture(1812),P=P0#{inventory=>[maps:without([temperature,heat_at],I)||I<-maps:get(inventory,P0)]},
    ?assertMatch({error,<<"The metal is too cold to work">>},plan(P,1812,success)),
    Assemble=fixture(1813),
    {ok,Forward}=plan(Assemble,1813,validate),
    {ok,Reverse}=yonder_expansion:plan(w(),Assemble#{selected=>1},1813,{inv,1},now_ms(),fun()->999 end,validate),
    ?assertEqual(maps:with([type,weight,material,quality],made(Forward)),maps:with([type,weight,material,quality],made(Reverse))).

weapons_and_buckler_are_functional_test()->
    lists:foreach(fun({T,Reach})->I=i(1,T),
        ?assert(yonder_combat:weapon(T)),?assertEqual(Reach,yonder_combat:reach(T)),
        {ok,P}=yonder_equipment:equip(p([I]),main_hand,1),
        ?assertEqual(I,yonder_combat:attack_item(P)),?assert(yonder_combat:player_damage(P,I)>0)
    end,[{quarterstaff,2.0},{metal_spear,3.0}]),
    B=i(1,metal_buckler),{ok,P}=yonder_equipment:equip(p([B]),off_hand,1),
    ?assertEqual(B,yonder_combat:blocking_item(P)),{Hit,Spent,_}=yonder_combat:protection(P,20.0),
    ?assert(Hit<20.0),?assert(Spent>0.0),?assert(abs(Hit+Spent-20.0)<0.000001),
    Expert=P#{skills=>(maps:get(skills,P))#{defence=>100.0}},
    {Steel,_,_}=yonder_combat:protection(Expert#{inventory=>[B#{material=>steel}]},20.0),
    {Lead,_,_}=yonder_combat:protection(Expert#{inventory=>[B#{material=>lead}]},20.0),?assert(Steel<Lead),
    Empty=Expert#{condition=>(maps:get(condition,P))#{stamina=>0.0}},
    ?assertEqual({20.0,0.0,true},yonder_combat:protection(Empty,20.0)).

collectible_identity_repair_and_static_placement_test()->
    lists:foreach(fun(A)->{ok,Plan}=plan(fixture(A),A,success),I=made(Plan),
        ?assert(maps:is_key(identity,I)),
        P=p([i(1,crafting_knife),I#{damage=>10}]),
        {ok,Named}=yonder_identity_actions:plan(w(),P,1400,999,<<"A gift from home">>,now_ms(),success),
        ?assertEqual(<<"A gift from home">>,yonder_item_identity:name(made(Named))),
        {ok,Repaired}=yonder_identity_actions:plan(w(),maps:get(player,Named),1402,999,<<>>,now_ms(),success),
        ?assertEqual(9,yonder_item:damage(made(Repaired))),
        {ok,Dropped}=yonder_transfer:drop(maps:get(player,Repaired),999,{10,10,0.5,0.5}),
        [{put,Placed}]=maps:get(ground,Dropped),
        World=(w())#{items=>#{999=>Placed}},
        ?assert(lists:keymember(400,1,yonder_expansion:actions(World,p([]),{item,999}))),
        ?assertEqual(1,length(yonder_expansion:render(Placed,now_ms()))),
        ?assertNot(yonder_vessel:is_vessel(Placed)),?assertNot(maps:is_key(animal,Placed)),
        ?assertNot(yonder_trap:needs_job(Placed)),?assertNot(yonder_primitive:needs_decay_job(Placed))
    end,lists:seq(1815,1817)).
