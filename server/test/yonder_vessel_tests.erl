-module(yonder_vessel_tests).
-include_lib("eunit/include/eunit.hrl").

ship(T)->yonder_vessel:new(1,T,{100.0,100.0},0.0,erlang:system_time(millisecond)).
player(Items)->P=yonder_player:new(<<"shipwright">>,{25.0,25.0}),
    P#{id=>2,entity_id=>2,inventory=>Items,selected=>0}.
item(Id,T,Kg)->yonder_item:new(Id,T,90.0,Kg).

debug_boat_drop_launch_board_test_()->
    [{atom_to_list(T),fun()->debug_boat_drop_launch_board(T) end}||T<-yonder_vessel:types()].

debug_boat_drop_launch_board(T)->
    %% Match the generic item created by yonder_debug:give, including old grants.
    Given=(item(1,T,12.5))#{damage=>7},
    P=(player([Given]))#{x=>15.95,y=>32.0,yaw=>0.0},W=debug_boat_world(),
    {ok,Drop}=drop_boat(W,P,1,{15,32,0.95,0.0}),
    [{put,Hull}]=maps:get(ground,Drop),After=maps:get(player,Drop),
    ?assertEqual([],maps:get(inventory,After)),
    ?assertEqual(P,maps:get(before,Drop)),
    ?assertEqual(true,maps:get(expansion,Drop)),
    ?assertEqual([{1,absent}],maps:get(expected_ground,Drop)),
    ?assertEqual([{spawn,Hull}],maps:get(events,Drop)),
    ?assertEqual(maps:with([id,type,quality,material,weight,damage,last_decay_ms],Given),
        maps:with([id,type,quality,material,weight,damage,last_decay_ms],Hull)),
    ?assertEqual(true,maps:get(fixed,Hull)),
    ?assert(maps:get(floor_z,Hull)>=yonder_map:height_to_m(yonder_map:water_height())),
    ?assertEqual(none,yonder_vessel:next_requirement(Hull)),
    ?assertMatch({error,_},yonder_transfer:take_ground(W,After,Hull)),
    Alloc=fun()->yonder_identity:entity(item,erlang:unique_integer([positive])) end,
    Launched=Hull,
    ?assertNot(lists:keymember(806,1,yonder_vessel_actions:actions(W#{items=>#{1=>Hull}},After,{item,1}))),
    ?assert(yonder_vessel:ready(Launched)),
    Holds=maps:get(holds,maps:get(vessel,Launched)),
    ?assertEqual(length(yonder_vessel:hold_capacities(T)),length(Holds)),
    ?assertEqual(length(Holds),length(lists:usort(Holds))),
    {ok,Board}=yonder_vessel_actions:plan(W#{items=>#{1=>Launched}},After,810,{item,1},
        erlang:system_time(millisecond),Alloc,success),
    ?assertEqual(1,maps:get(ship_id,maps:get(player,Board))).

debug_boat_drop_in_water_test()->
    P=(player([item(1,rowboat,12.5)]))#{x=>17.1,y=>32.25,yaw=>0.4},
    {ok,Drop}=drop_boat(debug_boat_world(),P,1,{17,32,0.1,0.25}),
    [{put,#{vessel:=V}}]=maps:get(ground,Drop),
    M=yonder_map:tile_metres(),
    ?assertEqual(17.1*M,maps:get(x,V)),?assertEqual(32.25*M,maps:get(y,V)),
    ?assertEqual(0.4,maps:get(yaw,V)),?assertEqual(true,maps:get(launched,V)).

debug_boat_invalid_drop_test()->
    P=(player([item(1,rowboat,12.5)]))#{x=> -10.0,y=> -10.0},W=debug_boat_world(),
    ?assertMatch({error,_},drop_boat(W,P,1,{-10,-10,0.0,0.0})),
    ?assertMatch({error,_},drop_boat(W,P#{mine_cell=>42},1,{17,32,0.0,0.0})),
    ?assertMatch({error,_},drop_boat(W,P#{ship_id=>42},1,{17,32,0.0,0.0})),
    ?assertMatch({error,_},drop_boat(W,P,99,{17,32,0.0,0.0})),
    ?assertEqual(1,length(maps:get(inventory,P))).

debug_boat_transfer_projection_test()->
    Id=yonder_identity:entity(item,1),Actor=yonder_identity:entity(player,2),
    Given=item(Id,rowboat,12.5),
    P=(player([Given]))#{entity_id=>Actor,x=>15.95,y=>32.0,yaw=>0.0},
    {ok,Drop}=drop_boat(debug_boat_world(),P,Id,{15,32,0.95,0.0}),
    Row=fun(I,K,Parent,Payload)->#{id=>I,kind=>K,container_id=>Parent,payload=>Payload,
        revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>1,
        payload_version=>1,deleted=>false} end,
    Rows=#{Actor=>Row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        Id=>Row(Id,item,Actor,yonder_transfer_pg:item_payload(Given))},
    [{put,Dropped}]=maps:get(ground,Drop),
    Added=maps:from_list([{maps:get(id,H),absent}||H<-yonder_item:contents(Dropped)]),
    {ok,{mutate,_,Actor,_,_,_,Locks,Writes,_}}=yonder_expansion_pg:request(
        <<"world">>,1,<<"drop">>,crypto:hash(sha256,<<"drop">>),Drop,maps:merge(Rows,Added),#{}),
    ?assertEqual(3,length(Locks)),?assertEqual(3,length(Writes)),
    [Saved]=[R||{put,#{id:=I}=R}<-Writes,I=:=Id],
    ?assertEqual(null,maps:get(container_id,Saved)),
    [{put,Hull}]=maps:get(ground,Drop),
    ?assert(yonder_transfer_pg:item_matches(maps:get(payload,Saved),Hull)),
    #{item:=#{vessel:=#{remaining:=[],launched:=true}},contents_order:=[_]}
        =binary_to_term(maps:get(payload,Saved),[safe]).

debug_boat_world()->
    C=maps:from_list([{{X,Y},{case X=<16 of true->0;false->-100 end,dirt,-110}}
        ||X<-lists:seq(0,128),Y<-lists:seq(0,128)]),
    #{width=>128,height=>128,corners=>C,walls=>#{},items=>#{}}.

board_from_water_test_()->
    [{atom_to_list(T),fun()->board_from_water(T) end}||T<-yonder_vessel:types()].

board_from_water(T)->
    Base=ship(T),V=maps:get(vessel,Base),
    I=Base#{vessel=>V#{launched=>true,remaining=>[]}},
    W=(debug_boat_world())#{items=>#{1=>I}},
    ?assertEqual(none,yonder_vessel_actions:landing(W,I)),
    M=yonder_map:tile_metres(),S=yonder_vessel:spec(T),
    Water=yonder_map:height_to_m(yonder_map:water_height()),
    %% Beside the hull in deep water; swimming uses the walking locomotion mode.
    P=(player([]))#{x=>25.0+(maps:get(beam,S)/2+0.5)/M,z=>Water,
        locomotion=>#{mode=>walking,z=>Water,vx=>1.0,vy=>0.0,vz=>-0.5,peak=>Water}},
    Run=fun(World,Player,Action)->yonder_vessel_actions:plan(World,Player,Action,{item,1},
        erlang:system_time(millisecond),fun()->99 end,success) end,
    {ok,Board}=Run(W,P,810),Aboard=maps:get(player,Board),
    [{put,Occupied}]=maps:get(ground,Board),
    ?assertEqual(1,maps:get(ship_id,Aboard)),
    ?assertEqual(0.0,maps:get(vz,maps:get(locomotion,Aboard))),
    ?assert(maps:get(z,Aboard)>Water),
    ?assert(maps:is_key(maps:get(id,P),maps:get(passengers,maps:get(vessel,Occupied)))),
    ?assertEqual(maps:get(id,P),maps:get(helm,maps:get(vessel,Occupied))),
    {ok,Exit}=Run(W#{items=>#{1=>Occupied}},Aboard,811),
    ?assertEqual(0,maps:get(ship_id,maps:get(player,Exit))),
    ?assertEqual(falling,maps:get(mode,maps:get(locomotion,maps:get(player,Exit)))),
    ?assertMatch({error,_},Run(W#{items=>#{1=>Occupied}},Aboard,818)),
    ?assertEqual({error,<<"Too far from the ship">>},Run(W,P#{x=>50.0},810)),
    ?assertMatch({error,_},Run(W#{items=>#{1=>I#{vessel=>V#{launched=>true,speed=>1.0}}}},P,810)),
    Full=maps:from_list([{N,#{slot=>N}}||N<-lists:seq(1,maps:get(people,S))]),
    ?assertEqual({error,<<"No passenger places available">>},
        Run(W#{items=>#{1=>I#{vessel=>V#{launched=>true,passengers=>Full}}}},P,810)).

drop_boat(W,P,Id,Pose)->
    yonder_vessel_actions:drop(W,P,Id,Pose,fun()->yonder_identity:entity(item,erlang:unique_integer([positive])) end).

construction_finishes_on_land_test_()->
    [{atom_to_list(T),fun()->construction_finishes_on_land(T,A) end}
        ||{T,A}<-lists:zip(yonder_vessel:types(),lists:seq(800,804))].

construction_finishes_on_land(T,Action)->
    W=(debug_boat_world())#{corners=>maps:map(fun(_,_) -> {20,grass,0} end,maps:get(corners,debug_boat_world()))},
    P=player([item(10,keel,10.0),item(11,stem_piece,5.0)]),
    Alloc=fun()->yonder_identity:entity(item,erlang:unique_integer([positive])) end,
    Now=erlang:system_time(millisecond),
    {ok,Start}=yonder_vessel_actions:plan(W,P,Action,{inv,11},Now,Alloc,success),
    [{put,Hull}]=maps:get(ground,Start),Id=maps:get(id,Hull),V=maps:get(vessel,Hull),
    ?assert(maps:get(floor_z,Hull)>2.0),
    Last=Hull#{vessel=>V#{remaining=>[{rope,1}]}},
    Builder=P#{inventory=>[item(12,mallet,1.1),item(13,rope,0.5)],selected=>0},
    Before=W#{items=>#{Id=>Last}},
    Detail=yonder_expansion:describe(Before,Builder,{item,Id},Now),
    ?assertNotEqual(nomatch,binary:match(Detail,<<"0.5 kg rope remaining">>)),
    ?assertNot(lists:keymember(808,1,yonder_vessel_actions:actions(Before,Builder,{item,Id}))),
    {ok,Failed}=yonder_vessel_actions:plan(Before,Builder,805,{item,Id},Now,Alloc,fail),
    [{put,Unfinished}]=maps:get(ground,Failed),?assertNot(yonder_vessel:ready(Unfinished)),
    {ok,Finish}=yonder_vessel_actions:plan(Before,Builder,805,{item,Id},Now,Alloc,success),
    [{put,Done}]=maps:get(ground,Finish),?assert(yonder_vessel:ready(Done)),
    ?assertEqual(length(yonder_vessel:hold_capacities(T)),length(maps:get(holds,maps:get(vessel,Done)))),
    ?assertEqual([], [M||{vessel_construction,_}=M<-maps:get(messages,Finish)]),
    ?assertEqual({error,<<"That boat is too heavy to take">>},yonder_transfer:take_ground(W,P,Done)),
    DV=maps:get(vessel,Done),Powered=Done#{vessel=>DV#{helm=>2,anchored=>false,throttle=>1.0}},
    CW=yonder_vessel_actions:collision_world(W,none),
    Grounded=yonder_vessel:step(Powered,#{forward=>1,rowers=>2},#{x=>4.0,y=>0.0},0.1,
        fun(X,Y,D)->yonder_vessel_actions:clear(CW,X,Y,D) end),
    ?assertEqual(0.0,maps:get(speed,maps:get(vessel,Grounded))).

helm_and_anchor_menu_test()->
    {ok,Drop}=drop_boat(debug_boat_world(),player([item(1,rowboat,12.0)]),1,{25,25,0.0,0.0}),
    [{put,I}]=maps:get(ground,Drop),P=maps:get(player,Drop),
    Run=fun(Ship,Player,A)->yonder_vessel_actions:plan((debug_boat_world())#{items=>#{1=>Ship}},Player,A,{item,1},
        erlang:system_time(millisecond),fun()->99 end,success) end,
    Menu=fun(Ship,Player)->yonder_vessel_actions:actions(#{items=>#{1=>Ship}},Player,{item,1}) end,
    {ok,Board}=Run(I,P,810),[{put,Piloted}]=maps:get(ground,Board),Aboard=maps:get(player,Board),
    ?assert(lists:keymember(814,1,Menu(Piloted,Aboard))),
    ?assertNot(lists:keymember(815,1,Menu(Piloted,Aboard))),
    ?assertNot(lists:keymember(812,1,Menu(Piloted,Aboard))),
    ?assertNot(lists:keymember(818,1,Menu(Piloted,Aboard))),
    {ok,Other}=Run(Piloted,P#{id=>3,entity_id=>3},810),[{put,Shared}]=maps:get(ground,Other),
    ?assertEqual(2,maps:get(helm,maps:get(vessel,Shared))),
    ?assertNotEqual(maps:get(ship_local,Aboard),maps:get(ship_local,maps:get(player,Other))),
    {ok,Raise}=Run(Shared,Aboard,814),[{put,Unanchored}]=maps:get(ground,Raise),
    ?assert(lists:keymember(815,1,Menu(Unanchored,Aboard))),
    ?assertNot(lists:keymember(814,1,Menu(Unanchored,Aboard))),
    ?assertMatch({error,_},Run(Unanchored,Aboard,814)).

sail_trim_survives_controls_test()->
    {ok,Drop}=drop_boat(debug_boat_world(),player([item(1,small_sailing_boat,12.0)]),1,{25,25,0.0,0.0}),
    [{put,I}]=maps:get(ground,Drop),P=maps:get(player,Drop),
    Run=fun(Ship,Player,A)->
        {ok,Plan}=yonder_vessel_actions:plan((debug_boat_world())#{items=>#{1=>Ship}},Player,A,{item,1},
            erlang:system_time(millisecond),fun()->99 end,success),
        [{put,Next}]=maps:get(ground,Plan),{Next,maps:get(player,Plan)} end,
    {Boarded,Aboard}=Run(I,P,810),V=maps:get(vessel,Boarded),
    Trimmed=Boarded#{vessel=>V#{throttle=>0.7}},
    {Oars,_}=Run(Trimmed,Aboard,816),
    ?assertEqual(0.0,maps:get(throttle,maps:get(vessel,Oars))),
    OV=maps:get(vessel,Oars),Rowing=Oars#{vessel=>OV#{throttle=>0.4}},
    {Sails,_}=Run(Rowing,Aboard,817),
    ?assertEqual(0.7,maps:get(throttle,maps:get(vessel,Sails))),
    {Left,Walking}=Run(Sails,Aboard,813),
    ?assertEqual(0,maps:get(helm,maps:get(vessel,Left))),
    Stopped=yonder_vessel:step(Left,#{},#{x=>4.0,y=>0.0},0.1,fun(_,_,_)->true end),
    ?assertEqual(0.7,maps:get(throttle,maps:get(vessel,Stopped))),
    {Helmed,_}=Run(Stopped,Walking,812),
    {OarsAgain,_}=Run(Helmed,Walking,816),
    ?assertEqual(0.4,maps:get(throttle,maps:get(vessel,OarsAgain))),
    {SameMode,_}=Run(OarsAgain,Walking,816),
    ?assertEqual(0.4,maps:get(throttle,maps:get(vessel,SameMode))),
    {SailsAgain,_}=Run(SameMode,Walking,817),
    {Disembarked,_}=Run(SailsAgain,Walking,811),
    ?assertEqual(0.7,maps:get(throttle,maps:get(vessel,Disembarked))).

grounding_preserves_adjusted_trim_test()->
    I=ship(small_sailing_boat),V=maps:get(vessel,I),
    Powered=I#{vessel=>V#{remaining=>[],launched=>true,helm=>2,anchored=>false,throttle=>0.5}},
    Grounded=yonder_vessel:step(Powered,#{forward=>1},#{x=>4.0,y=>0.0},0.1,fun(_,_,_)->false end),
    ?assertEqual(0.0,maps:get(speed,maps:get(vessel,Grounded))),
    ?assertEqual(0.6,maps:get(throttle,maps:get(vessel,Grounded))).

paired_planking_test()->
    I=ship(rowboat),V=maps:get(vessel,I),N=I#{vessel=>V#{remaining=>[{planking,100}]}},
    P=player([item(10,mallet,1.1),item(11,plank,20.0),item(12,large_nail,1.0)]),
    {After,Built}=yonder_vessel_actions:contribute(P,N,success),
    {ok,Plank}=yonder_player:item_by_id(After,11),{ok,Nails}=yonder_player:item_by_id(After,12),
    ?assertEqual(18.0,yonder_item:weight(Plank)),?assertEqual(0.9,yonder_item:weight(Nails)),
    ?assertEqual({planking,99},yonder_vessel:next_requirement(Built)).
missing_nails_no_spend_test()->
    I=ship(rowboat),V=maps:get(vessel,I),N=I#{vessel=>V#{remaining=>[{planking,100}]}},
    P=player([item(10,mallet,1.1),item(11,plank,20.0),item(12,large_nail,0.05)]),
    ?assertThrow({expansion,_},yonder_vessel_actions:contribute(P,N,success)),
    {ok,Plank}=yonder_player:item_by_id(P,11),?assertEqual(20.0,yonder_item:weight(Plank)).
one_rib_test()->
    I=ship(rowboat),P=player([item(10,mallet,1.1),item(11,hull_rib,12.0)]),
    {After,N}=yonder_vessel_actions:contribute(P,I,success),
    {ok,Ribs}=yonder_player:item_by_id(After,11),?assertEqual(8.0,yonder_item:weight(Ribs)),
    ?assertEqual({hull_rib,9},yonder_vessel:next_requirement(N)).
failure_keeps_material_weight_test()->
    I=ship(rowboat),P=player([item(10,mallet,1.1),item(11,hull_rib,12.0)]),
    {After,N}=yonder_vessel_actions:contribute(P,I,fail),
    ?assertEqual(I,N),{ok,Ribs}=yonder_player:item_by_id(After,11),
    ?assertEqual(12.0,yonder_item:weight(Ribs)),?assertEqual(1,yonder_item:damage(Ribs)).
transform_roundtrip_test()->
    I=ship(galleon),V=maps:get(vessel,I),N=I#{vessel=>V#{yaw=>1.37}},
    {X,Y}=yonder_vessel:local_to_world(N,2.0,-3.0),{A,B}=yonder_vessel:world_to_local(N,X,Y),
    ?assert(abs(A-2.0)<1.0e-9),?assert(abs(B+3.0)<1.0e-9).
wind_and_tacking_test()->
    ?assertEqual(0.0,yonder_vessel:sail_factor(caravel,0.0)),
    ?assert(yonder_vessel:sail_factor(caravel,0.9)>0.0),
    ?assertEqual(0.0,yonder_vessel:sail_factor(carrack,0.9)),
    ?assertEqual(#{x=>1.0,y=>0.0},yonder_vessel:wind(#{systems=>[]},0.0,0.0)).
shoal_inside_hull_test()->
    I=ship(galleon),
    ?assertNot(yonder_vessel:sweep(I,I,fun(X,Y,_)->abs(X-100)>0.1 orelse abs(Y-100)>0.1 end)).
rotating_bow_collision_test()->
    I=ship(galleon),V=maps:get(vessel,I),N=I#{vessel=>V#{yaw=>0.1}},
    ?assertNot(yonder_vessel:sweep(I,N,fun(X,_,_)->X<105.0 end)).
hold_budget_test()->
    ?assertEqual([60,60,60,60,60,60],yonder_vessel:hold_capacities(carrack)),
    ?assertEqual([20],yonder_vessel:hold_capacities(rowboat)).
disabled_hull_survives_test()->
    I=ship(galleon),{ok,N}=yonder_item:apply_damage(I,100),
    ?assertEqual(100,yonder_item:damage(N)),?assertNot(yonder_vessel:ready(N)),
    ?assertMatch({ok,_},yonder_item:settle(N,erlang:system_time(millisecond)+10000000)).
caravel_stair_traversal_test()->
    I=ship(caravel),
    Walk=fun(Direction,Start)->lists:foldl(fun(_,{X,Y})->
        yonder_vessel:deck_move(I,X,Y,X,Y+Direction*0.1)
    end,Start,lists:seq(1,40)) end,
    {X,Y}=Walk(1,{0.4,-5.7}),
    ?assert(abs(Y+1.7)<0.00001),
    ?assertEqual({ok,1.85},yonder_vessel:deck_height(I,X,Y)),
    {RX,RY}=Walk(-1,{X,Y}),
    ?assert(abs(RY+5.7)<0.00001),
    ?assertEqual({ok,3.2},yonder_vessel:deck_height(I,RX,RY)),
    %% A diagonal input against the narrow stair edge still advances along it.
    {SX,SY}=yonder_vessel:deck_move(I,0.64,-4.1,0.74,-4.0),
    ?assert(SX=<0.65),?assert(SY> -4.1),
    %% Sweeping cannot pass through the mast even with a delayed input step.
    {_,MY}=yonder_vessel:deck_move(I,0.0,1.2,0.0,1.8),
    ?assert(MY<1.3).

deck_geometry_test()->
    I=ship(caravel),?assertEqual(outside,yonder_vessel:deck_height(I,3.0,0.0)),
    ?assertEqual({ok,1.85},yonder_vessel:deck_height(I,0.0,0.0)),
    ?assertEqual({ok,3.2},yonder_vessel:deck_height(I,0.0,-6.8)).

all_ship_material_totals_test()->
    lists:foreach(fun({T,Planks,Ribs,Masts,Sails,Rope})->
        R=yonder_vessel:requirements(T),
        ?assertEqual(Planks,proplists:get_value(planking,R)),
        ?assertEqual(Ribs,proplists:get_value(hull_rib,R)),
        ?assertEqual(Masts,proplists:get_value(mast,R,0)),
        ?assertEqual(Sails,proplists:get_value(sail,R,0)),
        ?assertEqual(Rope,proplists:get_value(rope,R)*0.5)
    end,[{rowboat,100,10,0,0,5.0},{small_sailing_boat,250,20,1,1,15.0},
         {caravel,600,40,2,3,40.0},{carrack,1000,70,3,6,100.0},{galleon,1400,100,4,8,120.0}]).

cargo_capacity_and_identity_test()->
    I=ship(rowboat),V=maps:get(vessel,I),
    H=(item(30,ship_hold,1.0))#{contents=>[],fixed=>true,hold_capacity=>20,ship_id=>1},
    N=I#{vessel=>V#{launched=>true,holds=>[30]},contents=>[H]},
    P=player([item(10,plank,2.0)]),W=#{items=>#{1=>N}},
    ?assertNot(lists:any(fun({A,_})->(A>=826 andalso A=<831) orelse A=:=833 end,yonder_vessel_actions:actions(W,P,{item,1}))),
    {ok,Plan}=yonder_container:store(W,P#{selected=>none},30,10,erlang:system_time(millisecond)),
    [{put,Loaded}]=maps:get(ground,Plan),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertEqual(2.0,yonder_vessel:cargo_weight(Loaded)),
    {ok,Take}=yonder_vessel_cargo:take(W#{items=>#{1=>Loaded}},maps:get(player,Plan),30,10),
    ?assertMatch([#{id:=10}],maps:get(inventory,maps:get(player,Take))),
    ?assertThrow({expansion,_},yonder_vessel_cargo:load(W,player([item(11,rock,251.0)]),N,H)),
    ?assertThrow({expansion,_},yonder_vessel_cargo:load(W,player([item(11,chest,1.0)]),N,H)),
    Full=H#{contents=>[item(K,rock,1.0)||K<-lists:seq(40,59)]},
    ?assertThrow({expansion,_},yonder_vessel_cargo:load(W,P,N#{contents=>[Full]},Full)).

fully_loaded_checkpoint_is_root_only_test()->
    Id=yonder_identity:entity(item,1),I0=(ship(carrack))#{id=>Id},V=maps:get(vessel,I0),
    Holds=[(item(yonder_identity:entity(item,K),ship_hold,1.0))#{contents=>
        [item(yonder_identity:entity(item,K*100+N),rock,1.0)||N<-lists:seq(1,60)]}||K<-lists:seq(2,7)],
    I=I0#{contents=>Holds,vessel=>V#{launched=>true}},
    Row=#{id=>Id,kind=>item,container_id=>null,payload=>yonder_transfer_pg:item_payload(I),
        revision=>1,owner_epoch=>1,deleted=>false,buried=>false,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0},
    Next=I#{vessel=>V#{launched=>true,x=>101.0}},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_burial_pg:ground_decay(<<"world">>,1,<<"op">>,crypto:hash(sha256,<<"ship">>),{I,Next},#{Id=>Row}),
    ?assertEqual(1,length(Locks)),?assertEqual(1,length(Writes)).

pregnant_animal_reserves_berth_test()->
    Now=erlang:system_time(millisecond),P=player([]),
    I0=ship(caravel),I=I0#{vessel=>(maps:get(vessel,I0))#{launched=>true}},
    A0=yonder_animal:new(55,horse,{24.0,25.0},Now,1),
    Baby=yonder_animal:new(56,horse,{24.0,25.0},Now+100000,2),
    A=A0#{animal=>(maps:get(animal,A0))#{owner=>2,pregnancy=>#{due=>Now+100000,child=>Baby}}},
    Corners=maps:from_list([{{X,Y},{case X=<24 of true->0;false->-100 end,dirt,-110}}||X<-lists:seq(0,50),Y<-lists:seq(0,50)]),
    W=#{width=>50,height=>50,corners=>Corners,walls=>#{},items=>#{1=>I,55=>A}},
    Plan=yonder_vessel_animals:load(W,P,A,Now),
    [{put,N},{delete,55}]=maps:get(ground,Plan),
    V=maps:get(vessel,N),Member=maps:get(55,maps:get(animals,V)),
    ?assertEqual(1,length(maps:get(reserved,Member))),
    ?assertEqual(yonder_item:weight(A)+yonder_item:weight(Baby),maps:get(animal_kg,V)),
    B=A0#{id=>57,animal=>(maps:get(animal,A0))#{owner=>2}},
    ?assertThrow({expansion,_},yonder_vessel_animals:load(W#{items=>#{1=>N,57=>B}},P,B,Now)),
    ?assertThrow({expansion,_},yonder_vessel_animals:load(W,P#{entity_id=>999},A,Now)),
    [Attached]=yonder_item:contents(N),
    Out=yonder_vessel_animals:unload(W#{items=>#{1=>N}},P,Attached,Now),
    [{put,Empty},{put,OnShore}]=maps:get(ground,Out),
    ?assertEqual(#{},maps:get(animals,maps:get(vessel,Empty))),
    ?assertNot(maps:is_key(ship_id,OnShore)),
    ?assertEqual(55,maps:get(id,OnShore)).

full_deck_still_admits_death_test()->
    Base=ship(galleon),V=maps:get(vessel,Base),Pose=#{x=>0.0,y=>0.0,z=>2.0,slot=>0,rowing=>false},
    P=(player([item(88,plank,2.0)]))#{ship_id=>1,ship_local=>Pose,yaw=>0.0},
    Loose=maps:from_list([{100+N,Pose#{slot=>N,death=>false}}||N<-lists:seq(0,59)]),
    I=Base#{vessel=>V#{launched=>true,passengers=>#{maps:get(id,P)=>Pose},loose=>Loose}},
    W=#{items=>#{1=>I}},
    ?assertMatch({error,_},yonder_vessel_deck:drop(W,P,item(88,plank,2.0))),
    D=yonder_death:plan(P,999,{25,25,0.0,0.0},{20.0,20.0},10000,10000),
    {Plan,After,Corpse}=yonder_vessel_deck:death(W,P,D),
    ?assertEqual(1,maps:get(ship_id,Corpse)),
    ?assertNot(maps:is_key(ship_id,After)),
    {_,Next}=maps:get(vessel_death,Plan),
    ?assertEqual(61,map_size(maps:get(loose,maps:get(vessel,Next)))),
    ?assertEqual(0,map_size(maps:get(passengers,maps:get(vessel,Next)))).

vessel_protocol_roundtrip_test()->
    I=ship(galleon),
    {ok,[{vessel_state,Decoded}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({vessel_state,I})),
    ?assertEqual(191,maps:get(type,Decoded)),
    ?assertEqual(8000.0,maps:get(capacity_kg,Decoded)),
    ?assertEqual(24,maps:get(people,Decoded)).

paired_repair_restores_disabled_hull_test()->
    Base=ship(rowboat),V=maps:get(vessel,Base),
    I=Base#{damage=>100,vessel=>V#{launched=>true,remaining=>[]}},
    P=player([item(10,mallet,1.1),item(11,plank,2.0),item(12,large_nail,0.1)]),
    {ok,Plan}=yonder_vessel_actions:plan(#{items=>#{1=>I}},P,807,{item,1},erlang:system_time(millisecond),fun()->99 end,success),
    [{put,Repaired}]=maps:get(ground,Plan),After=maps:get(player,Plan),
    ?assertEqual(99,yonder_item:damage(Repaired)),?assert(yonder_vessel:ready(Repaired)),
    ?assertEqual(none,yonder_player:item_by_id(After,11)),
    ?assertEqual(none,yonder_player:item_by_id(After,12)),
    {ok,Failed}=yonder_vessel_actions:plan(#{items=>#{1=>I}},P,807,{item,1},erlang:system_time(millisecond),fun()->99 end,fail),
    [{put,Unrepaired}]=maps:get(ground,Failed),?assertEqual(100,yonder_item:damage(Unrepaired)).

rowing_exhaustion_second_rower_and_cargo_test()->
    Base=ship(rowboat),V=maps:get(vessel,Base),
    I=Base#{vessel=>V#{launched=>true,remaining=>[],anchored=>false,helm=>2,throttle=>1.0}},
    Clear=fun(_,_,_)->true end,Wind=#{x=>1.0,y=>0.0},
    Run=fun(Ship,Rowers)->lists:foldl(fun(_,A)->yonder_vessel:step(A,#{rowers=>Rowers},Wind,0.1,Clear) end,Ship,lists:seq(1,100)) end,
    Exhausted=Run(I,0),Solo=Run(I,1),Pair=Run(I,2),
    Loaded=Run(I#{vessel=>(maps:get(vessel,I))#{cargo_kg=>250.0}},2),
    Speed=fun(Ship)->maps:get(speed,maps:get(vessel,Ship)) end,
    ?assertEqual(0.0,Speed(Exhausted)),?assert(Speed(Pair)>Speed(Solo)),
    ?assert(Speed(Loaded)<Speed(Pair)),?assert(Speed(Pair)=<3.0).
