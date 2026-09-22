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
