-module(yonder_fluids_tests).
-include_lib("eunit/include/eunit.hrl").
ink(Id,N,Q)->(yonder_item:new(Id,ink_bottle,50.0))#{ink_ul=>N,ink_ql=>Q}.
alloc()->100.
finite_ink_test()->
    Pen=yonder_item:new(2,fountain_pen,50.0),
    {Bottle,Full,2000}=yonder_fluids:pour(ink(1,100000,70.0),Pen,ink,fun alloc/0,1),
    ?assertEqual(98000,yonder_fluids:volume(Bottle)),?assertEqual(2000,yonder_fluids:volume(Full)),
    One=yonder_documents:spend(Full,1999),?assertEqual(1,yonder_fluids:volume(One)),
    {Empty,Again,1}=yonder_fluids:pour(One,Bottle,ink,fun alloc/0,1),
    ?assertEqual(0,yonder_fluids:volume(Empty)),?assertEqual(98001,yonder_fluids:volume(Again)),
    ?assert(abs(yonder_item:weight(Again)+yonder_item:weight(Empty)-0.333001)<0.000001),
    ?assertThrow(_,yonder_fluids:pour(Bottle,Full,ink,fun alloc/0,1)).
same_fluid_quality_test()->
    Pen=(yonder_item:new(2,fountain_pen,50.0))#{ink_ul=>1000,ink_ql=>10.0},
    {_,Full,1000}=yonder_fluids:pour(ink(1,1000,90.0),Pen,ink,fun alloc/0,1),
    ?assertEqual(50.0,yonder_documents:ink_quality(Full)).
water_pen_and_mixing_test()->
    Water=yonder_item:new(10,water,80.0,0.01),Can=(yonder_item:new(1,watering_can,50.0))#{contents=>[Water]},
    Pen=yonder_item:new(2,fountain_pen,50.0),
    {Left,Wet,2000}=yonder_fluids:pour(Can,Pen,water,fun alloc/0,1),
    ?assertEqual(8000,yonder_fluids:volume(Left)),?assertEqual(water,yonder_fluids:type(Wet)),
    ?assertThrow(_,yonder_documents:spend(Wet,1)),
    ?assertThrow(_,yonder_fluids:pour(ink(3,10000,50.0),Wet,ink,fun alloc/0,1)),
    ?assertThrow(_,yonder_fluids:pour(Wet,ink(3,1,50.0),water,fun alloc/0,1)),
    ?assertThrow(_,yonder_documents:refill(ink(3,10000,50.0),Wet)),
    ?assertNot(yonder_water:can_fill(ink(3,1,50.0))),
    ?assertNot(yonder_water:can_store(ink(3,1,50.0),Water)),
    ?assertNot(yonder_water:can_store(Pen,yonder_item:new(4,paper,10.0))),
    ?assertNot(yonder_water:can_store(yonder_item:new(5,chest,10.0),Water)),
    ?assertNot(yonder_water:can_store(Pen,yonder_item:new(6,ink,10.0))),
    {Dry,_,2000}=yonder_fluids:pour(Wet,Left,water,fun alloc/0,1),
    {_,Ready,_}=yonder_fluids:pour(ink(3,10000,50.0),Dry,ink,fun alloc/0,1),
    ?assertEqual(1999,yonder_fluids:volume(yonder_documents:spend(Ready,1))).
loose_fluid_and_solid_test()->
    Ink=yonder_item:new(10,ink,50.0,0.001),Pen=yonder_item:new(2,fountain_pen,50.0),
    {none,Full,1000}=yonder_fluids:pour(Ink,Pen,ink,fun alloc/0,1),
    ?assertEqual(1000,yonder_fluids:volume(Full)),
    ?assertThrow(_,yonder_fluids:pour(Ink,yonder_item:new(3,chest,50.0),ink,fun alloc/0,1)),
    Barrel=(yonder_item:new(3,barrel,50.0))#{contents=>[yonder_item:new(4,paper,50.0)]},
    ?assertThrow(_,yonder_fluids:pour(Ink,Barrel,ink,fun alloc/0,1)),
    ?assert(yonder_item:is_container(Pen)),?assert(yonder_item:is_container(ink_bottle)).
fluid_protocol_test()->
    Rows=yonder_fluids:view(ink(1,1,50.0)),
    {ok,[{container,1,<<"Ink bottle">>,[Row]}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({container,1,<<"Ink bottle">>,Rows})),
    ?assertEqual(1,maps:get(fluid_ul,Row)),?assertEqual(0.000001,maps:get(weight,Row)),
    ?assertEqual(ink,maps:get(type,Row)),
    Command={pour_fluid,1,2,ink},?assert(yonder_proto:durable_command(Command)),
    Wire=yonder_proto:encode_client(Command),
    ?assertMatch({ok,[{command,_,_,Command}],<<>>},yonder_proto:decode_frames(Wire)).

water(Id,Ul,Q)->yonder_item:new(Id,water,Q,Ul/1000000).
vessel(Id,T,Rows)->(yonder_item:new(Id,T,50.0))#{contents=>Rows}.
water_value(I)->lists:sum([yonder_fluids:volume(W)*yonder_fluids:quality(W)
    ||#{type:=water}=W<-yonder_item:contents(I)]).

partial_pour_uses_only_the_first_water_rows_quality_test()->
    First=(water(10,300000,20.0))#{damage=>25},Second=water(11,400000,80.0),
    From=vessel(1,clay_pitcher,[First,Second]),To=vessel(2,wooden_cup,[]),
    {Left,Full,250000}=yonder_fluids:pour(From,To,water,fun alloc/0,1234),
    ?assertEqual(15.0,yonder_fluids:quality(Full)),
    ?assertEqual([First#{weight=>0.05},Second],yonder_item:contents(Left)),
    ?assertEqual(700000,yonder_fluids:volume(Left)+yonder_fluids:volume(Full)),
    ?assertEqual(water_value(From),water_value(Left)+water_value(Full)).

pour_crosses_rows_and_blends_existing_destination_water_test()->
    First=water(10,100000,20.0),Second=water(11,400000,80.0),
    From=vessel(1,clay_pitcher,[First,Second]),To=vessel(2,wooden_cup,[]),
    {Left,Full,250000}=yonder_fluids:pour(From,To,water,fun alloc/0,1234),
    ?assertEqual(56.0,yonder_fluids:quality(Full)),
    ?assertEqual([Second#{weight=>0.25}],yonder_item:contents(Left)),
    Existing=water(12,50000,50.0),More=water(13,50000,70.0),
    {Remaining,Blended,150000}=yonder_fluids:pour(From,
        vessel(3,wooden_cup,[Existing,More]),water,fun()->error(unexpected_allocation) end,1234),
    ?assertEqual(48.0,yonder_fluids:quality(Blended)),
    [Dest]=yonder_item:contents(Blended),?assertEqual(12,maps:get(id,Dest)),
    ?assertEqual([Second#{weight=>0.35}],yonder_item:contents(Remaining)),
    ?assertEqual(water_value(From)+50000*50+50000*70,water_value(Remaining)+water_value(Blended)).

one_microlitre_pour_retains_other_rows_and_empty_vessel_test()->
    First=water(10,1,20.0),Second=water(11,1,90.0),
    From=vessel(1,wooden_cup,[First,Second]),To=vessel(2,fountain_pen,[water(12,1999,60.0)]),
    {Left,Full,1}=yonder_fluids:pour(From,To,water,fun()->error(unexpected_allocation) end,1234),
    ?assertEqual([Second],yonder_item:contents(Left)),
    ?assert(abs(yonder_fluids:quality(Full)-(1999*60+20)/2000)<0.000000001),
    {Empty,Last,1}=yonder_fluids:pour(Left,vessel(3,wooden_cup,[]),water,fun alloc/0,1234),
    ?assertEqual(1,maps:get(id,Empty)),?assertEqual([],yonder_item:contents(Empty)),
    ?assertEqual(none,yonder_fluids:type(Empty)),?assertEqual(90.0,yonder_fluids:quality(Last)),
    ?assertEqual(2001,yonder_fluids:volume(Full)+yonder_fluids:volume(Last)),
    ?assertEqual(water_value(From)+1999*60,water_value(Full)+water_value(Last)).

repeated_partial_pours_conserve_volume_and_quality_weighted_mass_test()->
    Rows=[(water(10,1001,80.0))#{damage=>25},water(11,7899,25.0),water(12,11100,92.0)],
    From=vessel(1,clay_pitcher,Rows),
    {Empty,Servings}=lists:foldl(fun(N,{Source,Acc})->
        {Left,Full,2000}=yonder_fluids:pour(Source,vessel(20+N,fountain_pen,[]),water,
            fun()->100+N end,1234),{Left,[Full|Acc]}
    end,{From,[]},lists:seq(1,10)),
    ?assertEqual([],yonder_item:contents(Empty)),
    ?assertEqual(20000,lists:sum([yonder_fluids:volume(C)||C<-Servings])),
    ?assert(abs(water_value(From)-lists:sum([water_value(C)||C<-Servings]))<0.00000001),
    ?assertEqual(10,length(lists:usort([maps:get(id,W)||C<-Servings,W<-yonder_item:contents(C)]))).

legacy_uses_follow_existing_rows_and_keep_their_quality_test()->
    First=water(10,100000,20.0),Can=(vessel(1,watering_can,[First]))#{water_uses=>4},
    Alloc=fun()->1000+erlang:unique_integer([positive]) end,
    ?assertEqual(84.0,yonder_fluids:quality(Can)),
    {Left,Full,250000}=yonder_fluids:pour(Can,vessel(2,wooden_cup,[]),water,Alloc,1234),
    ?assertNot(maps:is_key(water_uses,Left)),
    ?assertEqual(68.0,yonder_fluids:quality(Full)),
    [Legacy]=yonder_item:contents(Left),?assertEqual(250000,yonder_fluids:volume(Legacy)),
    ?assertEqual(100.0,yonder_fluids:quality(Legacy)),
    [NewWater]=yonder_item:contents(Full),?assertNotEqual(maps:get(id,Legacy),maps:get(id,NewWater)),
    ?assertEqual(500000,yonder_fluids:volume(Left)+yonder_fluids:volume(Full)),
    PureLegacy=(vessel(3,watering_can,[]))#{water_uses=>1},
    {Empty,Served,100000}=yonder_fluids:pour(PureLegacy,vessel(4,wooden_cup,[]),water,fun alloc/0,1234),
    ?assertEqual(none,yonder_fluids:type(Empty)),?assertEqual(100.0,yonder_fluids:quality(Served)),
    {none,Refilled,200000}=yonder_fluids:pour(water(20,200000,50.0),Can,water,fun alloc/0,1234),
    ?assert(abs(yonder_fluids:quality(Refilled)-(100000*20+400000*100+200000*50)/700000)<0.000000001).

loose_water_partial_pour_keeps_effective_quality_test()->
    Loose=(water(10,500000,80.0))#{damage=>25},
    {Left,Full,250000}=yonder_fluids:pour(Loose,vessel(2,wooden_cup,[]),water,fun alloc/0,1234),
    ?assertEqual(Loose#{weight=>0.25},Left),?assertEqual(60.0,yonder_fluids:quality(Full)).

failed_water_preparation_preserves_volume_and_container_test()->
    Now=4102444800000,
    First=(water(10,100000,80.0))#{last_decay_ms=>Now},
    Second=(water(11,400000,80.0))#{last_decay_ms=>Now},
    Unused=(water(12,100000,80.0))#{last_decay_ms=>Now},
    Can=vessel(1,watering_can,[First,Second,Unused]),
    {ok,Damaged}=yonder_water:damage_attempted(Can,0.25,fun alloc/0,Now),
    ?assertEqual(yonder_water:volume(Can),yonder_water:volume(Damaged)),
    ?assertEqual(maps:remove(contents,Can),maps:remove(contents,Damaged)),
    [D1,D2,Unused]=yonder_item:contents(Damaged),
    ?assertEqual(1,yonder_item:damage(D1)),?assertEqual(1,yonder_item:damage(D2)),
    ?assertEqual([0.1,0.4],[yonder_item:weight(D1),yonder_item:weight(D2)]),
    Legacy=(vessel(1,watering_can,[]))#{water_uses=>2},
    {ok,Converted}=yonder_water:damage_attempted(Legacy,0.08,fun alloc/0,Now),
    ?assertNot(maps:is_key(water_uses,Converted)),?assertEqual(0.2,yonder_water:volume(Converted)),
    [LegacyWater]=yonder_item:contents(Converted),?assertEqual(1,yonder_item:damage(LegacyWater)),
    {ok,Destroyed}=yonder_water:damage_attempted(Can#{contents=>[First#{damage=>99},Second]},0.1,fun alloc/0,Now),
    ?assertEqual([Second],yonder_item:contents(Destroyed)),
    ?assertMatch({error,_},yonder_water:damage_attempted(Can,1.0,fun alloc/0,Now)).
