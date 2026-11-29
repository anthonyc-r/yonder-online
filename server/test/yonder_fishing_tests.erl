-module(yonder_fishing_tests).
-include_lib("eunit/include/eunit.hrl").
world()->
    C=maps:from_list([{{X,Y},{case X=<3 of true->10;false-> -20 end,dirt,-30}} || X<-lists:seq(0,12),Y<-lists:seq(0,12)]),
    #{width=>12,height=>12,corners=>C#{habitat_pages=>#{{0,0}=>binary:copy(<<85>>,256)}},forage_until=>#{}}.
player()->(yonder_player:new(<<"fisher">>,{3.1,4.5}))#{id=>1,selected=>0,inventory=>[yonder_item:new(2,fishing_rod,50.0),yonder_item:new(3,worms,30.0,0.05)]}.
alloc()->fun()->10 end.

reeds_favour_sheltered_freshwater_species_test()->
 {ok,_}=yonder_ecology_cache:init([]),
 try
  ?assertEqual(trout,yonder_fishing:species_at(world(),4,4,0)),
  Cells=yonder_ecology:edit(yonder_ecology:new(0,1),4*32+3,#{cover=>7,density=>2}),
  ets:insert(yonder_ecology_cache,{{0,0},{1,yonder_ecology:surface(Cells)}}),
  ?assertEqual(carp,yonder_fishing:species_at(world(),4,4,0)),
  ?assertEqual(1,yonder_fishing:habitat(world(),4,4)),
  W=world(),C=maps:get(corners,W),Sea=W#{corners=>C#{habitat_pages=>#{{0,0}=>binary:copy(<<255>>,256)}}},
  ?assertEqual(mackerel,yonder_fishing:species_at(Sea,4,4,0)),
  ?assertEqual(trout,yonder_fishing:species_at(world(),8,4,0))
 after ets:delete(yonder_ecology_cache) end.
legacy_character_test()->
    P=player(),Skills=maps:get(skills,P),
    Legacy=P#{skills=>maps:remove(fishing,Skills)},
    Payload=yonder_transfer_pg:player_payload(Legacy),
    ?assert(yonder_transfer_pg:player_matches(Payload,P)),
    ?assertNot(yonder_transfer_pg:player_matches(Payload,P#{skills=>Skills#{fishing=>2.0}})),
    ?assertNot(yonder_transfer_pg:player_matches(Payload,P#{inventory=>[]})).
catch_test()->
    P=player(),?assertEqual(ok,yonder_fishing:check(world(),P,750,{tile,4,4})),
    {ok,Plan}=yonder_fishing:plan(world(),P,750,{tile,4,4},erlang:system_time(millisecond),alloc()),
    After=maps:get(player,Plan),{ok,B}=yonder_player:item_by_id(After,3),?assertEqual(0.04,yonder_item:weight(B)),
    {ok,F}=yonder_player:item_by_id(After,10),?assert(lists:member(maps:get(type,F),[trout,perch,eel,pike])),
    ?assert(maps:get(fishing,maps:get(skills,After))>1),
    ?assertEqual(maps:get(mind,maps:get(skills,P)),maps:get(mind,maps:get(skills,After))),
    ?assertEqual(P,maps:get(before,Plan)),{ok,R}=yonder_player:item_by_id(After,2),?assert(exact_damage(R)>0 andalso exact_damage(R)<1).
bait_order_test()->
    P=player(),Is=[yonder_item:new(9,raw_meat,1),yonder_item:new(8,dough,1),yonder_item:new(7,worms,1),yonder_item:new(6,worms,1)],
    ?assertMatch({ok,#{id:=6}},yonder_fishing:bait(P#{inventory=>Is})),
    ?assertMatch({ok,#{id:=8}},yonder_fishing:bait(P#{inventory=>lists:sublist(Is,2)})),
    ?assertEqual(none,yonder_fishing:bait(P#{inventory=>[yonder_item:new(4,worms,1,0.005)]})).
invalidated_cast_test()->
    P=player(),W=world(),
    lists:foreach(fun(Bad)->?assertMatch({error,_},yonder_fishing:plan(W,Bad,750,{tile,4,4},0,alloc())) end,
        [P#{selected=>none},P#{inventory=>[hd(maps:get(inventory,P))]},P#{x=>9.0},P#{mine_cell=>1},P#{x=>4.5}]),
    Dry=W#{corners=>maps:map(fun(_,V)->case V of {_,M,R}->{10,M,R};_->V end end,maps:get(corners,W))},
    ?assertMatch({error,_},yonder_fishing:check(Dry,P,750,{tile,4,4})),
    Unclassified=W#{corners=>maps:remove(habitat_pages,maps:get(corners,W))},
    ?assertMatch({error,_},yonder_fishing:check(Unclassified,P,750,{tile,4,4})).
bound_bait_test()->
    P=player(),Dough=yonder_item:new(4,dough,10),
    {ok,_,Without}=yonder_player:take_id(P,3),Changed=yonder_player:add_item(Without,Dough),
    ?assertEqual(ok,yonder_fishing:check(world(),Changed,750,{tile,4,4})),
    ?assertMatch({error,_},yonder_fishing:plan(world(),Changed,750,{tile,4,4},0,alloc(),3)),
    WithEarlier=yonder_player:add_item(P,yonder_item:new(1,worms,10)),
    {ok,Plan}=yonder_fishing:plan(world(),WithEarlier,750,{tile,4,4},0,alloc(),3),
    {ok,B}=yonder_player:item_by_id(maps:get(player,Plan),3),?assertEqual(0.04,yonder_item:weight(B)).
duration_test()->
    P=player(),?assertEqual(60000,yonder_fishing:duration(750,P#{skills=>#{fishing=>1},inventory=>[yonder_item:new(2,fishing_rod,1)]})),
    Master=P#{skills=>#{fishing=>100},inventory=>[yonder_item:new(2,fishing_rod,100)]},
    ?assertEqual(30000,yonder_fishing:duration(750,Master)),
    %% Scaling before the clamp matters: clamping first would incorrectly give 60 s.
    ?assertEqual(round(60000/2.98*2),yonder_fishing:duration(750,Master#{condition=>#{stamina=>0}})),
    ?assertEqual(60000,yonder_fishing:duration(750,P#{condition=>#{stamina=>0}})).
worms_test()->
    P=player(),W=world(),{ok,A}=yonder_fishing:plan(W,P,751,{tile,2,4},1000,alloc()),
    ?assertMatch([{{2,4},none,_}],maps:get(cooldowns,A)),
    ?assertMatch({ok,#{type:=worms}},yonder_player:item_by_id(maps:get(player,A),10)),
    ?assertMatch({error,_},yonder_fishing:check(W#{forage_until=>#{{2,4}=>erlang:system_time(millisecond)+5000}},P,751,{tile,2,4})).
species_weights_test()->
    Expected=[{1,[{trout,45},{perch,30},{eel,15},{pike,10}]},{2,[{carp,45},{perch,30},{pike,15},{eel,10}]},{3,[{mackerel,50},{bass,30},{cod,20}]}],
    lists:foreach(fun({H,Weights})->lists:foreach(fun({T,N})->?assertEqual(N,length([R || R<-lists:seq(0,99),yonder_fishing:species(H,R)=:=T])) end,Weights) end,Expected).
habitat_test()->
    ?assertEqual(<<3>>,yonder_fishing_habitat:classify(1,1,<<1>>)),
    ?assertEqual(binary:copy(<<3>>,64),yonder_fishing_habitat:classify(8,8,binary:copy(<<1>>,64))),
    Wet=list_to_binary([case X>=3 andalso X=<12 andalso Y>=3 andalso Y=<12 of true->1;false->0 end || Y<-lists:seq(0,15),X<-lists:seq(0,15)]),
    L=yonder_fishing_habitat:classify(16,16,Wet),?assertEqual(2,binary:at(L,8*16+8)),?assertEqual(0,binary:at(L,0)),
    Narrow=list_to_binary([case X=:=8 of true->1;false->0 end || _Y<-lists:seq(0,15),X<-lists:seq(0,15)]),
    R=yonder_fishing_habitat:classify(16,16,Narrow),?assertEqual(1,binary:at(R,8)),
    Packed=yonder_fishing_habitat:pack(L,16,{0,0}),?assertEqual(256,byte_size(Packed)),
    ?assertEqual(2,yonder_terrain:habitat(#{habitat_pages=>#{{0,0}=>Packed}},8,8)).
connected_habitats_test()->
    %% Two lakes joined to each other and the coast by narrow channels. The
    %% second lake crosses a chunk seam; connectivity must not turn it into sea.
    Wet=list_to_binary([case X>=48 orelse
        (Y>=8 andalso Y=<24 andalso ((X>=4 andalso X=<18) orelse (X>=26 andalso X=<40))) orelse
        (Y=:=15 andalso X>=19 andalso X=<47) of true->1;false->0 end
        || Y<-lists:seq(0,47),X<-lists:seq(0,63)]),
    L=yonder_fishing_habitat:classify(64,48,Wet),
    lists:foreach(fun({X,Y,V})->?assertEqual(V,binary:at(L,Y*64+X)) end,
        [{10,16,2},{31,16,2},{32,16,2},{22,15,1},{44,15,1},{52,15,3},{48,30,3},{0,0,0}]),
    Terrain=#{habitat_pages=>maps:from_list([{C,yonder_fishing_habitat:pack(L,64,C)} || C<-[{0,0},{1,0},{0,1},{1,1}]])},
    lists:foreach(fun({X,Y})->?assertEqual(binary:at(L,Y*64+X),yonder_terrain:habitat(Terrain,X,Y)) end,
        [{31,16},{32,16},{48,31},{48,32},{63,47}]).
cooking_test()->
    Now=erlang:system_time(millisecond),F=yonder_item:new(9,trout,100),
    Fire=(yonder_item:new(20,campfire,100))#{lit=>true,temperature=>300.0,heat_tick=>Now-120000,fuel_ms=>300000,
        contents=>[F#{loaded_at=>Now-120000,batch_skill=>100.0,batch_seed=>2}]},
    Cooked=yonder_expansion:evolve(Fire,Now),[Food]=yonder_item:contents(Cooked),
    ?assertEqual(cooked_fish,maps:get(type,Food)),?assert(yonder_condition:is_food(cooked_fish)),?assertNot(yonder_condition:is_food(trout)).

rod_crafting_test()->
    Now=erlang:system_time(millisecond),P=player(),
    Anvil=(yonder_item:new(4,small_anvil,80))#{tile_x=>3,tile_y=>4,ox=>0.1,oy=>0.5},
    lists:foreach(fun(M)->
        Metal=yonder_metal:stamp(yonder_item:new(5,metal,80,1.0,M),1200.0,Now),
        ForgeP=P#{inventory=>[Metal]},
        {ok,Forged}=yonder_expansion:plan((world())#{items=>#{4=>Anvil}},ForgeP,319,{item,4},Now,fun()->20 end,success),
        {ok,Hook}=yonder_player:item_by_id(maps:get(player,Forged),20),?assertEqual(M,yonder_item:material(Hook)),
        Ingredients=[yonder_item:new(6,crude_knife,80),yonder_item:new(7,shaft,80),yonder_item:new(8,rope,80,0.05),Hook],
        {ok,Built}=yonder_expansion:plan(world(),P#{inventory=>Ingredients},320,{inv,7},Now,fun()->21 end,success),
        Out=maps:get(player,Built),?assertEqual(none,yonder_player:item_by_id(Out,20)),
        ?assertMatch({ok,#{type:=fishing_rod,material:=pine}},yonder_player:item_by_id(Out,21)),
        case M of iron->fishing_meal(Out,Now);_->ok end
    end,[iron,tin,copper]).

starter_knife_and_foraged_materials_make_fishing_meal_test()->
    Now=erlang:system_time(millisecond),
    lists:foreach(fun(KnifeType)->
        P=(player())#{inventory=>[yonder_item:new(6,KnifeType,1.0),yonder_item:new(7,stick,1.0,0.01),
            yonder_item:new(8,shaft,1.0,0.2),yonder_item:new(9,rope,1.0,0.05)]},
        {ok,HookPlan}=yonder_expansion:plan(world(),P,2142,{inv,7},Now,fun()->20 end,success),
        WithHook=maps:get(player,HookPlan),{ok,Index}=yonder_player:item_index(WithHook,20),
        Ready=WithHook#{selected=>Index},
        {2020,Label}=lists:keyfind(2020,1,yonder_expansion:actions(world(),Ready,{inv,8})),
        ?assertNotEqual(nomatch,binary:match(Label,<<"wooden hook">>)),
        ?assertEqual(2,yonder_expansion:group(2020)),
        {ok,Built}=yonder_expansion:plan(world(),Ready,2020,{inv,8},Now,fun()->21 end,success),
        Out=maps:get(player,Built),
        [?assertEqual(none,yonder_player:item_by_id(Out,Id))||Id<-[7,8,9,20]],
        {ok,Rod}=yonder_player:item_by_id(Out,21),
        ?assertEqual(fishing_rod,maps:get(type,Rod)),
        ?assert(abs(0.26-yonder_item:weight(Rod))<0.000001),
        ?assertEqual(1.0,maps:get(quality,Rod)),
        {ok,Worn}=yonder_player:item_by_id(Out,6),?assert(exact_damage(Worn)>0),
        fishing_meal(Out,Now)
    end,[crafting_knife,crude_knife]).

wooden_hook_recipe_keeps_metal_hook_quality_progression_test()->
    Now=erlang:system_time(millisecond),P=player(),
    Expert=P#{skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))},
    lists:foreach(fun({A,Tool,Materials})->
        Ready=Expert#{inventory=>[yonder_item:new(6,Tool,100.0)|Materials]},
        {ok,Built}=yonder_expansion:plan(world(),Ready,A,{inv,7},Now,fun()->21 end,success),
        {ok,Rod}=yonder_player:item_by_id(maps:get(player,Built),21),
        case A of 2020->?assertEqual(10.0,maps:get(quality,Rod));
            320->?assert(maps:get(quality,Rod)>10.0) end
    end,[{2020,wooden_fishing_hook,[yonder_item:new(7,shaft,100.0),yonder_item:new(8,rope,100.0)]},
          {320,crafting_knife,[yonder_item:new(7,shaft,100.0),yonder_item:new(8,rope,100.0),yonder_item:new(9,metal_hook,100.0)]}]).

wooden_hook_recipe_shortages_and_failure_test()->
    Now=erlang:system_time(millisecond),Hook=yonder_item:new(6,wooden_fishing_hook,10.0),
    Shaft=yonder_item:new(7,shaft,1.0,0.2),Rope=yonder_item:new(8,rope,1.0,0.05),
    P=(player())#{inventory=>[Hook,Shaft,Rope]},
    lists:foreach(fun({Items,Name,Amount})->
        {error,Why}=yonder_expansion:check(world(),P#{inventory=>Items},2020,{inv,7}),
        ?assertNotEqual(nomatch,binary:match(Why,Name)),
        ?assertNotEqual(nomatch,binary:match(Why,Amount))
    end,[{[Hook,Shaft],<<"rope">>,<<"0.050 kg">>},
          {[Hook,Shaft,Rope#{weight=>0.049}],<<"rope">>,<<"0.050 kg">>},
          {[Hook,Shaft#{weight=>0.19},Rope],<<"shaft">>,<<"0.200 kg">>}]),
    ?assertMatch({error,_},yonder_expansion:check(world(),P#{selected=>none},2020,{inv,7})),
    {ok,Failed}=yonder_expansion:plan(world(),P,2020,{inv,7},Now,fun()->21 end,fail),
    Out=maps:get(player,Failed),?assertEqual(none,yonder_player:item_by_id(Out,21)),
    lists:foreach(fun(Id)->{ok,Before}=yonder_player:item_by_id(P,Id),{ok,After}=yonder_player:item_by_id(Out,Id),
        ?assertEqual(yonder_item:weight(Before),yonder_item:weight(After)),
        ?assert(yonder_item:damage(After)>yonder_item:damage(Before)) end,[6,7,8]).

fishing_meal(P,Now)->
    {ok,Gather}=yonder_fishing:plan(world(),P,751,{tile,2,4},Now,fun()->22 end),
    Ready=maps:get(player,Gather),
    [Slot]=[N || {#{type:=Type},N}<-lists:zip(maps:get(inventory,Ready),lists:seq(0,length(maps:get(inventory,Ready))-1)),Type=:=fishing_rod],
    {ok,Cast}=yonder_fishing:plan(world(),yonder_player:select(Ready,Slot),750,{tile,4,4},Now,fun()->23 end),
    {ok,Raw}=yonder_player:item_by_id(maps:get(player,Cast),23),
    ?assert(yonder_item:is_perishable(Raw)),
    Fire=(yonder_item:new(24,campfire,100))#{lit=>true,temperature=>300.0,heat_tick=>Now-120000,fuel_ms=>300000,
        contents=>[Raw#{loaded_at=>Now-120000,batch_skill=>100.0,batch_seed=>2}]},
    [Cooked]=yonder_item:contents(yonder_expansion:evolve(Fire,Now)),
    ?assertEqual(cooked_fish,maps:get(type,Cooked)),
    Hungry=(yonder_condition:new())#{hunger=>50.0,nutrition_reserve=>0.0},
    ?assertEqual(yonder_condition:eat(Hungry,cooked_meat),yonder_condition:eat(Hungry,maps:get(type,Cooked))).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
