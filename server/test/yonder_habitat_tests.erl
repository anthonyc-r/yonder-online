-module(yonder_habitat_tests).
-include_lib("eunit/include/eunit.hrl").

completion_uses_bounded_authoritative_cell_test()->
    W=#{corners=>maps:from_list([{{X,Y},{40,grass,20}}||X<-[10,11],Y<-[10,11]]),
        field_action=>#{chunk=>{0,0},index=>330,cell=>#{cover=>8}}},
    ?assertEqual(wildflower_meadow,yonder_habitat:surface(W,10,10)),
    ?assertEqual(grass,yonder_habitat:surface(maps:remove(field_action,W),10,10)).

exposed_rock_preserves_underlying_habitat_test()->
    Cell=yonder_ecology:cell(yonder_ecology:new(7,100),0),
    W=#{corners=>maps:from_list([{{X,Y},{40,rock,40}}||X<-[10,11],Y<-[10,11]]),
        field_action=>#{chunk=>{0,0},index=>330,cell=>Cell}},
    ?assertEqual(rock,yonder_habitat:surface(W,10,10)),
    Next=yonder_habitat:harvest(Cell,4,100),
    ?assertEqual(Cell#{harvest_due=>1540,maintained=>100},Next),
    ?assertThrow(habitat_exhausted,yonder_habitat:harvest(Next,4,1539)),
    ?assertMatch(#{cover:=7,harvest_due:=2980},yonder_habitat:harvest(Next,4,1540)).

resources_are_durable_items_test()->
 lists:foreach(fun(S)->
  ?assert(yonder_map:forageable(S)),
  lists:foreach(fun(N)->T=yonder_habitat:forage(S,N),
   ?assertNotEqual(empty,T),?assert(is_map(yonder_item:new(1,T,20.0)))
  end,lists:seq(1,100))
 end,[forest_floor,reed_beds,wildflower_meadow,heather_moor,gravel,mudflat,
       salt_crust,spring_ground,scree,fertile_silt,mossy_ground]).

dye_plants_follow_coherent_regions_test()->
    Types=lists:usort([yonder_habitat:regional_forage(woad,X*128,Y*128)||X<-lists:seq(0,7),Y<-lists:seq(0,7)]),
    ?assertEqual(lists:sort([woad,weld,madder]),Types),
    ?assertEqual(yonder_habitat:regional_forage(woad,128,0),yonder_habitat:regional_forage(madder,255,127)),
    ?assertEqual(flower,yonder_habitat:regional_forage(flower,128,128)).

recovery_and_fertility_test()->
 lists:foreach(fun({Cover,Days})->
  Cell=yonder_ecology:cell(yonder_ecology:new(Cover,100),0),
  After=yonder_habitat:harvest(Cell,Cover,100),
  ?assertEqual(100+Days*1440,maps:get(harvest_due,After)),
  ?assertEqual(-2,maps:get(fertility,After)),
  ?assertThrow(habitat_exhausted,yonder_habitat:harvest(After,Cover,100+Days*1440-1)),
  ?assertThrow(habitat_changed,yonder_habitat:harvest(After,18,100+Days*1440)),
  ?assertEqual(-4,maps:get(fertility,yonder_habitat:harvest(After,Cover,100+Days*1440)))
 end,[{6,1},{7,7},{8,1},{9,7},{11,1},{14,1}]).

new_soils_follow_physical_digging_test()->
 lists:foreach(fun(T)->
  {9,_,Product,C}=yonder_map:apply_dig(#{{0,0}=>{10,T,0}},0,0),
  ?assertEqual({9,T,0},maps:get({0,0},C)),
  Expected=case T of gravel->aggregate;scree->aggregate;_->dirt end,
  ?assertEqual(Expected,Product),?assert(is_map(yonder_item:new(1,Product,20.0)))
 end,[forest_floor,reed_beds,wildflower_meadow,heather_moor,gravel,mudflat,
       salt_crust,spring_ground,scree,fertile_silt,mossy_ground]).

basket_capacity_test()->
 B=yonder_item:new(1,reed_basket,20.0),A=yonder_item:new(2,reeds,20.0,14.0),
 ?assert(yonder_item:is_container(B)),
 Loaded=B#{contents=>[A]},
 ?assert(yonder_water:can_store(Loaded,yonder_item:new(3,reeds,20.0,1.0))),
 ?assertNot(yonder_water:can_store(Loaded,yonder_item:new(3,reeds,20.0,1.001))),
 ?assertNot(yonder_water:can_store(B,yonder_item:new(3,water,20.0,1.0))),
 ?assertNot(yonder_water:can_fill(B)).

food_safety_test()->
 lists:foreach(fun(T)->?assert(yonder_condition:is_food(T)),?assert(yonder_item:is_perishable(T)) end,
  [mushroom,cooked_mushroom,cooked_shellfish,pine_nuts]),
 ?assertNot(yonder_condition:is_food(shellfish)).

raw_mushroom_offers_eat_and_relieves_hunger_test()->
    Mushroom=yonder_item:new(1,mushroom,50.0),
    P=(yonder_player:new(<<"forager">>))#{inventory=>[Mushroom]},
    ?assert(lists:keymember(10,1,yonder_context:actions(#{},P,{inv,1}))),
    Hungry=(yonder_condition:new())#{hunger=>60.0,thirst=>30.0},
    {ok,Plan,Ms}=yonder_condition:consume_plan(Hungry,mushroom,yonder_item:weight(Mushroom),50.0),
    {Fed,Remaining}=yonder_condition:sip(Hungry,Plan,Ms/1000.0),
    ?assert(maps:get(hunger,Fed)<maps:get(hunger,Hungry)),
    ?assert(maps:get(thirst,Fed)<maps:get(thirst,Hungry)),
    ?assert(maps:get(mass_left,Remaining)<yonder_item:weight(Mushroom)).

fibre_is_available_without_dominating_temperate_forage_test()->
    lists:foreach(fun(Surface)->
        Finds=[yonder_habitat:forage(Surface,N)||N<-lists:seq(1,100)],
        Fibre=length([T||T<-Finds,T=:=fibre]),
        ?assert(Fibre>=10 andalso Fibre=<20),
        ?assert(lists:member(garden_seed,Finds) orelse lists:member(mushroom,Finds))
    end,[forest_floor,wildflower_meadow]),
    rand:seed(exsplus,{201,102,303}),
    Grass=[yonder_expansion:forage(grass,1.0)||_<-lists:seq(1,10000)],
    Fibre=length([T||T<-Grass,T=:=fibre]),
    ?assert(Fibre>=1200 andalso Fibre=<1800).

salting_preserves_deterioration_and_identity_test()->
 Now=4102444800000,
 lists:foreach(fun(T)->
  Fresh=(yonder_item:new(71,T,50.0,0.5))#{last_decay_ms=>Now,tile_x=>10,tile_y=>10},
  {ok,Old}=yonder_item:settle(Fresh,Now+21600000),
  {ok,Salted}=yonder_preservation:salt(Fresh,Now+21600000),
  ?assertEqual(Old,maps:remove(salted,Salted)),
  ?assertEqual(7*yonder_item:decay_ms(T),yonder_item:decay_ms(Salted)),
  {ok,NormalLater}=yonder_item:settle(Old,Now+21600000+3600000),
  {ok,SaltedLater}=yonder_item:settle(Salted,Now+21600000+7*3600000),
  ?assertEqual(maps:get(decay_state,NormalLater),maps:get(decay_state,SaltedLater)),
  ?assertMatch({error,_},yonder_preservation:salt(SaltedLater,Now+21600000+7*3600000)),
  ?assertEqual(71,maps:get(id,SaltedLater)),?assertEqual(0.5,yonder_item:weight(SaltedLater))
 end,[cooked_meat,cooked_fish,cooked_shellfish]),
 ?assertMatch({error,_},yonder_preservation:salt(yonder_item:new(1,mushroom,50.0),Now)).

salting_context_consumes_ten_percent_test()->
 Now=4102444800000,S=(yonder_item:new(1,salt,50.0,0.1))#{last_decay_ms=>Now},
 F=(yonder_item:new(2,cooked_fish,50.0,0.5))#{last_decay_ms=>Now},
 P=(yonder_player:new(<<"cook">>,{10.5,10.5}))#{inventory=>[S,F],selected=>0},
 ?assert(lists:keymember(1415,1,yonder_preservation:actions(#{},P,{inv,2}))),
 {ok,Plan}=yonder_preservation:plan(#{},P,1415,{inv,2},Now,fun()->error(no_new_identity) end,success),
 ?assert(lists:keymember(1415,1,yonder_preservation:actions(#{},P#{selected=>1},{inv,1}))),
 {ok,Reverse}=yonder_preservation:plan(#{},P#{selected=>1},1415,{inv,1},Now,fun()->error(no_new_identity) end,success),
 ?assertEqual(maps:get(inventory,maps:get(player,Plan)),maps:get(inventory,maps:get(player,Reverse))),
 Next=maps:get(player,Plan),{ok,Remaining}=yonder_player:item_by_id(Next,1),
 ?assertEqual(0.05,yonder_item:weight(Remaining)),
 {ok,Food}=yonder_player:item_by_id(Next,2),?assert(maps:get(salted,Food)),
 ?assertMatch({error,_},yonder_preservation:plan(#{},Next,1415,{inv,2},Now,fun()->0 end,success)).

cut_groundcover_visibly_recovers_test()->
 Now=100000,B=binary:copy(<<1,4,128,128,0,7,0,128>>,1024),
 S0=yonder_ecology:new(7,Now),Cell=yonder_habitat:harvest(yonder_ecology:cell(S0,0),7,Now),
 S=yonder_ecology:edit(S0,0,Cell),Work=#{mask=>yonder_ecology:candidates([0]),cursor=>0,next_due=>none},
 R=yonder_ecology:advance(B,S,Work,yonder_ecology:candidates(),binary:copy(<<7>>,128),Now+7*1440-1),
 ?assertEqual(1,maps:get(density,yonder_ecology:cell(maps:get(state,R),0))),
 ?assertEqual(Now+7*1440,maps:get(due,R)),
 Recovered=yonder_ecology:advance(B,S,Work,yonder_ecology:candidates(),binary:copy(<<7>>,128),Now+7*1440),
 ?assertEqual(2,maps:get(density,yonder_ecology:cell(maps:get(state,Recovered),0))),
 ?assertEqual(none,maps:get(due,Recovered)).

legacy_world_does_not_gain_ecological_actions_test()->
 {ok,_}=yonder_ecology_cache:init([]),
 try
  ?assertNot(yonder_habitat:managed(10,10)),
  ?assertEqual(#{},yonder_habitat:attach(#{},10,10,grass,100000)),
  W=#{corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-[10,11],Y<-[10,11]]),width=>32,height=>32,items=>#{},walls=>#{}},
  P=(yonder_player:new(<<"digger">>,{10.5,10.5}))#{inventory=>[yonder_item:new(1,shovel,50.0)],selected=>0},
  ?assertEqual(ok,yonder_context:check_dig(W,P,10,10))
 after ets:delete(yonder_ecology_cache) end.

herb_stew_preserves_food_freshness_test()->
 Now=4102444800000,Food=(yonder_item:new(1,cooked_meat,50.0,0.4))#{last_decay_ms=>Now,damage=>30,decay_state=>{30,30.2}},
 Herbs=(yonder_item:new(2,culinary_herbs,50.0,0.1))#{last_decay_ms=>Now},
 Can=(yonder_item:new(3,barrel,50.0))#{last_decay_ms=>Now,contents=>[(yonder_item:new(4,water,50.0,0.1))#{last_decay_ms=>Now}]},
 P=(yonder_player:new(<<"cook">>,{10.5,10.5}))#{inventory=>[Herbs,Food,Can],selected=>0},
 {ok,B}=yonder_preservation:plan(#{},P,1416,{inv,1},Now,fun()->9 end,success),
 ?assert(lists:keymember(1416,1,yonder_preservation:actions(#{},P#{selected=>1},{inv,2}))),
 {ok,Reverse}=yonder_preservation:plan(#{},P#{selected=>1},1416,{inv,2},Now,fun()->9 end,success),
 ?assertEqual(maps:get(inventory,maps:get(player,B)),maps:get(inventory,maps:get(player,Reverse))),
 N=maps:get(player,B),{ok,Stew}=yonder_player:item_by_id(N,1),
 ?assertEqual(Food#{type=>stew,weight=>0.5},Stew),
 {ok,Left}=yonder_player:item_by_id(N,3),?assert(abs(yonder_water:volume(Left)-0.02)<0.000001),
 ?assertMatch({error,_},yonder_preservation:plan(#{},P#{inventory=>[Herbs,Food]},1416,{inv,1},Now,fun()->9 end,success)).

flint_uses_ordinary_stone_recipes_test()->
 P=(yonder_player:new(<<"knapper">>,{10.5,10.5}))#{inventory=>[yonder_item:new(1,flint,50.0),yonder_item:new(2,flint,50.0)],selected=>0},
 ?assertMatch({ok,_,_},yonder_craft:knap_knife(P,2)),
 Hammerstone=yonder_item:new(3,rock,50.0),
 ?assertEqual(ok,yonder_craft:can_craft(P#{inventory=>[Hammerstone,yonder_item:new(2,flint,50.0,1.0)]},22,2)).

planted_groundcover_requires_suitable_ground_and_a_month_test()->
 Now=100000,
 lists:foreach(fun(Cover)->
  B= <<1,4,128,128,0,Cover,0,128>>,
  Cell=yonder_ecology:cell(yonder_ecology:new(0,Now),0),
  Planted=yonder_habitat_planting:establish(Cell,Cover,B,Now),
  [?assertThrow(habitat_protected,yonder_habitat_planting:establish(Cell#{use=>Use},Cover,B,Now))||Use<-[1,2,3]],
  ?assertEqual(Now+43200,maps:get(harvest_due,Planted)),
  ?assertThrow(habitat_established,yonder_habitat_planting:establish(Planted,Cover,B,Now+1)),
  ?assertThrow(habitat_unsuitable,yonder_habitat_planting:establish(Cell,Cover,<<1,4,128,128,0,0,0,128>>,Now)),
  S=yonder_ecology:edit(yonder_ecology:new(Cover,Now),0,Planted),
  Work=#{mask=>yonder_ecology:candidates([0]),cursor=>0,next_due=>none},
  R=yonder_ecology:advance(binary:copy(B,1024),S,Work,yonder_ecology:candidates(),binary:copy(<<Cover>>,128),Now+43200),
  ?assertEqual(2,maps:get(density,yonder_ecology:cell(maps:get(state,R),0))),
  ?assertEqual(none,maps:get(due,R))
 end,[7,9]).

planting_uses_the_activated_material_test()->
 {ok,_}=yonder_ecology_cache:init([]),
 try
  ets:insert(yonder_ecology_cache,{{0,0},{1,binary:copy(<<0>>,1024)}}),
  Now=erlang:system_time(millisecond),I=yonder_item:new(1,reed_rhizome,40.0,0.4),
  P=(yonder_player:new(<<"planter">>,{10.5,10.5}))#{inventory=>[I],selected=>0},
  W=#{corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-[10,11],Y<-[10,11]]),width=>32,height=>32,items=>#{},walls=>#{}},
  ?assert(lists:keymember(1435,1,yonder_expansion:actions(W,P,{tile,10,10}))),
  {ok,Plan}=yonder_expansion:plan(W,P,1435,{tile,10,10},Now,fun()->error(no_stem_entities) end,success),
  {ok,Left}=yonder_player:item_by_id(maps:get(player,Plan),1),?assertEqual(0.2,yonder_item:weight(Left)),
  ?assertMatch([{0,0,{plant,330,7},[],_,_}],maps:get(ecology,Plan)),
  ?assertEqual([],maps:get(terrain,Plan))
 after ets:delete(yonder_ecology_cache) end.
