-module(yonder_hearths_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(Id,T)->yonder_item:new(Id,T,80.0).
i(Id,T,Kg)->(i(Id,T))#{weight=>float(Kg)}.
p(Is)->(yonder_player:new(<<"hearthcrafter">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
plan(P,A,Roll)->Now=now_ms(),yonder_craft_test_support:complete(w([]),
    yonder_expansion:plan(w([]),P,A,{inv,2},Now,fun()->999 end,Roll),Now,Roll).
made(Plan)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),999),I.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
fixture(A)->
    R=yonder_catalogue:recipe(A),Tool=maps:get(tool,R),Forge=maps:get(forge,R,false),
    Primary=i(2,maps:get(material,R),case Forge of true->5.0;false->maps:get(consume_kg,R) end),
    Input=case Forge of true->yonder_metal:stamp(i(1,Tool,maps:get(consume_kg,R)),1000.0,now_ms());false->i(1,Tool) end,
    Extras=[i(N,T,Kg)||{{T,Kg},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(3,2+length(maps:get(extra,R,[]))))],
    Tools=[i(N,T)||{T,N}<-lists:zip(maps:get(tools,R,[]),lists:seq(30,29+length(maps:get(tools,R,[]))))],
    P=p(case Tool of hand->[Primary]++Extras++Tools;_->[Input,Primary]++Extras++Tools end),
    P#{selected=>case Tool of hand->none;_->0 end,skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))}.

append_only_recipes_and_failure_mass_test()->
    Types=yonder_hearths:types(),?assertEqual(17,length(Types)),
    ?assertEqual(lists:seq(483,499),[yonder_catalogue:type_id(T)||T<-Types]),
    ?assertEqual(Types,[maps:get(product,yonder_catalogue:recipe(A))||A<-lists:seq(1900,1916)]),
    As=[A||#{action:=A}<-yonder_catalogue:recipes()],?assertEqual(length(As),length(lists:usort(As))),
    lists:foreach(fun(A)->P=fixture(A),R=yonder_catalogue:recipe(A),
        ?assert(lists:keymember(A,1,yonder_expansion:actions(w([]),P,{inv,2}))),
        ?assertEqual(1,yonder_expansion:group(A)),?assert(yonder_context:duration_ms(A,P)>=15000),
        {ok,Plan}=plan(P,A,success),Out=made(Plan),
        ?assertEqual(maps:get(product,R),maps:get(type,Out)),
        ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001),
        ?assert(abs(yonder_item:weight(Out)-yonder_item:default_weight(maps:get(type,Out)))<0.000001),
        {ok,Failed}=plan(P,A,fail),After=maps:get(player,Failed),
        ?assertEqual(none,yonder_player:item_by_id(After,999)),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertMatch({ok,_},plan(After,A,success))
    end,lists:seq(1900,1916)).

lantern_metal_mass_quality_and_hot_requirement_test()->
    lists:foreach(fun(M)->P0=fixture(1909),D=maps:get(density,yonder_metal:properties(M)),
        P=P0#{inventory=>[case maps:get(id,I) of
            1->I#{material=>M,weight=>0.6*D,quality=>100.0};
            2->I;_->I#{quality=>10.0} end||I<-maps:get(inventory,P0)]},
        {ok,Plan}=plan(P,1909,validate),Out=made(Plan),
        ?assertEqual(M,yonder_item:material(Out)),
        ?assert(abs(yonder_item:weight(Out)-(0.6*D+0.11))<0.000001),
        ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001),
        EffectiveMetal=100*maps:get(effectiveness,yonder_metal:properties(M)),
        Expected=min(100.0,(0.6*D*EffectiveMetal+0.11*10)/(0.6*D+0.11)),
        ?assert(abs(maps:get(quality,Out)-Expected)<0.000001),
        ?assertEqual(20.0,maps:get(temperature,Out)),
        Cold=P#{inventory=>[case maps:get(id,I) of 1->yonder_metal:stamp(I,20.0,now_ms());_->I end||I<-maps:get(inventory,P)]},
        ?assertMatch({error,<<"The metal is too cold to work">>},plan(Cold,1909,success))
    end,yonder_metal:metals()).

lights_have_finite_recipe_wax_and_no_free_relighting_test()->
    lists:foreach(fun(A)->{ok,Crafted}=plan(fixture(A),A,success),
        Lamp=(made(Crafted))#{id=>2},Now=now_ms(),Cap=yonder_hearths:fuel_capacity(maps:get(type,Lamp)),
        ?assertEqual(Cap,maps:get(fuel_ms,Lamp)),?assertNot(maps:get(lit,Lamp)),
        P=p([i(1,fire_drill),Lamp]),{ok,Plan}=plan(P,403,success),
        {ok,Lit}=yonder_player:item_by_id(maps:get(player,Plan),2),
        ?assertEqual(Cap,yonder_mining:light_ms(p([Lit]),maps:get(heat_tick,Lit))),
        Burned=yonder_expansion:evolve(Lit,Now+Cap+100),
        ?assertEqual(0,maps:get(fuel_ms,Burned)),?assertNot(maps:get(lit,Burned)),
        ?assertEqual(20.0,maps:get(temperature,Burned)),
        ?assertMatch({error,<<"Add fuel first">>},plan(p([i(1,fire_drill),Burned]),403,success)),
        ?assertMatch({error,<<"Add fuel first">>},plan(p([i(1,fire_drill),i(2,maps:get(type,Lamp))]),403,success)),
        ?assertEqual(0,yonder_mining:light_ms(p([Burned]),Now+Cap+100))
    end,[1900,1901,1909]).

wax_refills_are_bounded_and_other_fuels_are_rejected_test()->
    lists:foreach(fun(T)->Now=now_ms(),Lamp=i(2,T),Cap=yonder_hearths:fuel_capacity(T),
        P=p([i(1,wax,0.2),Lamp]),?assert(lists:keymember(402,1,yonder_expansion:actions(w([]),P,{inv,2}))),
        {ok,Plan}=plan(P,402,success),After=maps:get(player,Plan),{ok,Filled}=yonder_player:item_by_id(After,2),
        ?assertEqual(Cap,maps:get(fuel_ms,Filled)),
        ?assert(abs(mass(P)-mass(After)-Cap/36000000)<0.000001),
        ?assertMatch({error,<<"The light has enough wax">>},plan(After,402,success)),
        [?assertMatch({error,_},plan(p([i(1,Fuel),Lamp]),402,success))||Fuel<-[log,stick,peat,charcoal]],
        Ground=at(Lamp),{ok,GPlan}=yonder_expansion:plan(w([Ground]),p([i(1,wax)]),402,{item,2},Now,fun()->999 end,success),
        [{put,GFull}]=maps:get(ground,GPlan),?assertEqual(Cap,maps:get(fuel_ms,GFull)),
        ?assertNot(yonder_item:is_container(Lamp)),
        ?assertMatch({error,_},yonder_container:store(w([Ground]),p([i(3,raw_meat)]),2,3,Now))
    end,[rushlight,clay_lamp,metal_lantern]).

refilling_a_burning_light_keeps_elapsed_fuel_test()->
    Now=now_ms(),Old=(i(2,clay_lamp))#{lit=>true,fuel_ms=>3600000,heat_tick=>Now-900000,temperature=>20.0},
    P=p([i(1,wax,0.1),Old]),
    {ok,Plan}=yonder_expansion:plan(w([]),P,402,{inv,2},Now,fun()->999 end,success),
    After=maps:get(player,Plan),{ok,Filled}=yonder_player:item_by_id(After,2),
    ?assertEqual(3600000,maps:get(fuel_ms,Filled)),?assertEqual(Now,maps:get(heat_tick,Filled)),
    ?assert(abs(mass(P)-mass(After)-0.025)<0.000001),
    End=yonder_expansion:evolve(Filled,Now+3600000),?assertEqual(0,maps:get(fuel_ms,End)),?assertNot(maps:get(lit,End)).

light_evolution_matches_offline_burning_without_cooking_or_warmth_test()->
    Now=now_ms(),Climate=yonder_climate:new(40,40),
    lists:foreach(fun(T)->Cap=yonder_hearths:fuel_capacity(T),
        L=(at(i(2,T)))#{lit=>true,fuel_ms=>Cap,heat_tick=>Now,temperature=>20.0},
        One=yonder_expansion:evolve(L,Now+600000),
        Steps=lists:foldl(fun(At,Acc)->yonder_expansion:evolve(Acc,At) end,L,lists:seq(Now+30000,Now+600000,30000)),
        ?assertEqual(maps:get(fuel_ms,One),maps:get(fuel_ms,Steps)),
        ?assertEqual(20.0,maps:get(temperature,One)),
        ?assertEqual(0.0,maps:get(warmth,yonder_thermal:context(p([]),Climate,[L],#{},0,Now))),
        %% Even malformed old state cannot turn a lamp into a cooking fire.
        Food=(i(3,raw_meat))#{loaded_at=>Now,batch_seed=>1,batch_skill=>100.0},
        Safe=yonder_expansion:evolve(L#{contents=>[Food]},Now+600000),
        [Uncooked]=yonder_item:contents(Safe),?assertEqual(raw_meat,maps:get(type,Uncooked))
    end,[rushlight,clay_lamp,metal_lantern]).

hearth_reuses_heat_container_and_spatial_warmth_test()->
    Now=now_ms(),H=at(i(2,stone_hearth)),
    {ok,Added}=yonder_expansion:plan(w([H]),p([i(1,log,1)]),402,{item,2},Now,fun()->999 end,success),
    [{put,Fuelled}]=maps:get(ground,Added),?assertEqual(600000,maps:get(fuel_ms,Fuelled)),
    {ok,LPlan}=yonder_expansion:plan(w([Fuelled]),p([i(1,fire_drill)]),403,{item,2},Now,fun()->999 end,success),
    [{put,Lit}]=maps:get(ground,LPlan),
    {ok,Stored}=yonder_container:store(w([Lit]),p([i(3,raw_meat)]),2,3,Now),
    [{put,Loaded}]=maps:get(ground,Stored),[Food]=yonder_item:contents(Loaded),
    ?assertEqual(Now,maps:get(loaded_at,Food)),
    Cooked=yonder_expansion:evolve(Loaded,Now+600000),
    ?assert(maps:get(temperature,Cooked)>1000),
    %% Identical source state gets exactly the campfire's heat/reaction result.
    Camp=yonder_expansion:evolve(Loaded#{type=>campfire},Now+600000),
    ?assertEqual(yonder_item:contents(Camp),yonder_item:contents(Cooked)),
    Climate=yonder_climate:new(40,40),Warm=fun(Is,At)->maps:get(warmth,yonder_thermal:context(p([]),Climate,Is,#{},0,At)) end,
    ?assertEqual(30.0,Warm([Lit],Now)),?assertEqual(30.0,Warm([Lit,Lit],Now)),
    ?assertEqual(0.0,Warm([Lit],Now+600001)),
    ?assertEqual(0.0,Warm([Lit#{mine_cell=>1}],Now)),
    Full=Lit#{contents=>[i(N,rock,0.1)||N<-lists:seq(100,159)]},
    ?assertMatch({error,<<"Containers hold at most 60 items">>},yonder_container:store(w([Full]),p([i(3,rock)]),2,3,Now)).

dry_storage_filters_and_limits_test()->
    lists:foreach(fun({T,Kind,Bad,Cap})->C=at(i(2,T)),Cargo=i(3,Kind,Cap),
        {ok,Plan}=yonder_container:store(w([C]),p([Cargo]),2,3,now_ms()),
        [{put,Full}]=maps:get(ground,Plan),?assertEqual([maps:without([last_decay_ms],Cargo)],[maps:without([last_decay_ms,decay_resume_ms],Stored)||Stored<-yonder_item:contents(Full)]),
        ?assertMatch({error,_},yonder_container:store(w([Full]),p([i(4,Kind,0.01)]),2,4,now_ms())),
        [?assertMatch({error,_},yonder_container:store(w([C]),p([i(4,B)]),2,4,now_ms()))||B<-[Bad,water,ink,waterskin]]
    end,[{seed_pouch,garden_seed,wheat,2.0},{reed_creel,trout,raw_meat,20.0},{tackle_box,metal_hook,rock,5.0}]),
    ?assert(yonder_water:can_store(i(2,reed_creel),i(3,cooked_fish))),
    Box=(i(2,tackle_box))#{contents=>[i(3,worms)]},?assertEqual(none,yonder_fishing:bait(p([Box]))).

amphora_uses_finite_fluids_test()->
    Now=now_ms(),C=i(2,pottery_amphora),?assert(yonder_item:is_container(C)),
    ?assertEqual(25.0,yonder_water:capacity(C)),?assertEqual(25000000,yonder_fluids:capacity(C)),
    {ok,Full}=yonder_water:fill(C,fun()->3 end,Now),?assertEqual(25.0,yonder_water:volume(Full)),
    ?assertNot(yonder_water:can_fill(Full)),?assertNot(yonder_water:can_store(C,i(3,rock))),
    {Left,Cup,250000}=yonder_fluids:pour(Full,i(4,wooden_cup),water,fun()->5 end,Now),
    ?assertEqual(25000000,yonder_fluids:volume(Left)+yonder_fluids:volume(Cup)),
    ?assertThrow(<<"Different fluids cannot be mixed">>,yonder_fluids:pour(Full,(i(4,wooden_cup))#{ink_ul=>1},water,fun()->5 end,Now)).

planter_uses_existing_one_plant_lifecycle_test()->
    Now=now_ms(),C=at(i(2,terracotta_planter)),
    ?assert(yonder_gardening:planter(terracotta_planter)),?assertEqual(0,yonder_gardening:next_due(C,Now)),
    {ok,Soil}=yonder_expansion:plan(w([C]),p([i(1,dirt,1)]),902,{item,2},Now,fun()->999 end,success),
    [{put,Ready}]=maps:get(ground,Soil),?assert(maps:get(soil,Ready)),
    {ok,Plant}=yonder_expansion:plan(w([Ready]),p([i(1,flower_seed)]),912,{item,2},Now,fun()->999 end,success),
    [{put,Planted}]=maps:get(ground,Plant),?assert(maps:is_key(garden,Planted)),
    ?assert(yonder_gardening:next_due(Planted,Now)>Now),
    [{terracotta_planter,_,_,_,_,_,_,_,_,_,_},{_,_,0.45,_,_,_,_,_,_,_,_}]=yonder_expansion:render(Planted,Now),
    ?assertMatch({error,<<"Already planted">>},yonder_expansion:plan(w([Planted]),p([i(1,flower_seed)]),912,{item,2},Now,fun()->999 end,success)).

textiles_inherit_and_accept_normal_dyes_test()->
    lists:foreach(fun(A)->P0=fixture(A),P=P0#{inventory=>[case maps:get(id,I) of 2->I#{dye=>1};_->I end||I<-maps:get(inventory,P0)]},
        {ok,Craft}=plan(P,A,success),Cloth=made(Craft),?assertEqual(1,maps:get(dye,Cloth)),
        D=p([i(1,red_dye,1),Cloth]),
        {ok,Dyed}=yonder_expansion:plan(w([]),D,1431,{inv,999},now_ms(),fun()->1000 end,success),
        ?assertEqual(3,maps:get(dye,made(Dyed)))
    end,[1911,1912]).

die_roll_is_shared_timed_and_authoritative_test()->
    Die=i(2,carved_die),P=p([Die]),Now=now_ms(),
    ?assertEqual(1000,yonder_expansion:duration(1920)),?assertEqual(0,yonder_expansion:group(1920)),
    ?assertEqual(<<"Roll die">>,yonder_expansion:label(1920)),
    lists:foreach(fun(_)->{ok,R}=plan(P,1920,roll),
        After=maps:get(player,R),{ok,Out}=yonder_player:item_by_id(After,2),
        ?assertEqual(maps:remove(inventory,P),maps:remove(inventory,After)),
        ?assertEqual(yonder_item:weight(Die),yonder_item:weight(Out)),
        ?assertEqual([],maps:get(ground,R)),?assertEqual([],maps:get(events,R)),
        Logs=[Text||{log,Text}<-maps:get(messages,R)],
        [Text]=Logs,N=maps:get(value,maps:get(die_roll,Out)),?assert(N>=1 andalso N=<6),
        ?assertEqual(iolist_to_binary(io_lib:format("hearthcrafter rolls the die: ~B.",[N])),Text),
        ?assertEqual(Text,maps:get(text,maps:get(die_roll_event,R)))
    end,lists:seq(1,20)),
    {ok,Valid}=plan(P,1920,validate),?assertEqual(<<"Ready to roll the die.">>,maps:get(text,Valid)),
    ?assertMatch({error,_},plan(p([]),1920,roll)),
    ?assertMatch({error,_},plan(p([i(2,rock)]),1920,roll)),
    ?assertMatch({error,_},plan(p([Die#{damage=>100}]),1920,roll)),
    Ground=at(Die),{ok,Rolled}=yonder_expansion:plan(w([Ground]),p([]),1920,{item,2},Now,fun()->999 end,roll),
    ?assertEqual([{2,Ground}],maps:get(read_ground,Rolled)),
    ?assertMatch({error,_},yonder_expansion:plan(w([Ground#{tile_x=>30}]),p([]),1920,{item,2},Now,fun()->999 end,roll)),
    ?assertMatch({error,_},yonder_expansion:plan(w([Ground#{mine_cell=>1}]),p([]),1920,{item,2},Now,fun()->999 end,roll)),
    ?assertMatch({error,_},yonder_expansion:plan(w([]),p([(i(4,tackle_box))#{contents=>[Die]}]),1920,{inv,2},Now,fun()->999 end,roll)).

collectibles_are_named_repairable_and_static_test()->
    lists:foreach(fun({A,Tool})->{ok,Craft}=plan(fixture(A),A,success),I=made(Craft),
        ?assert(maps:is_key(identity,I)),P=p([i(1,Tool),I#{damage=>10}]),
        {ok,Named}=yonder_identity_actions:plan(w([]),P,1400,999,<<"Courtyard treasure">>,now_ms(),success),
        ?assertEqual(<<"Courtyard treasure">>,yonder_item_identity:name(made(Named))),
        {ok,Repaired}=yonder_identity_actions:plan(w([]),maps:get(player,Named),1402,999,<<>>,now_ms(),success),
        ?assertEqual(9,yonder_item:damage(made(Repaired)))
    end,[{1913,crafting_knife},{1914,metal_chisel},{1915,metal_chisel},{1916,crude_knife}]),
    lists:foreach(fun(T)->I=at(i(2,T)),
        ?assertEqual(1,length(yonder_expansion:render(I,now_ms()))),
        ?assertEqual(0,yonder_gardening:next_due(I,now_ms())),
        ?assertNot(yonder_trap:needs_job(I)),?assertNot(yonder_primitive:needs_decay_job(I)),
        ?assert(lists:keymember(400,1,yonder_expansion:actions(w([I]),p([]),{item,2})))
    end,yonder_hearths:types()).
