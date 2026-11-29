-module(yonder_combat_tests).
-include_lib("eunit/include/eunit.hrl").
deadline_test()->
    Q0=yonder_combat_queue:new(),Q1=yonder_combat_queue:put(Q0,1,100,1),
    Q2=yonder_combat_queue:put(Q1,1,200,2),Q3=yonder_combat_queue:put(Q2,2,200,1),
    ?assertEqual(2,yonder_combat_queue:size(Q3)),
    {[],Q3}=yonder_combat_queue:due(Q3,199,10),
    {[{200,1,2}],Q4}=yonder_combat_queue:due(Q3,200,1),
    {[{200,2,1}],Q5}=yonder_combat_queue:due(Q4,300,1),
    ?assertEqual(0,yonder_combat_queue:size(Q5)).
timing_test()->
    ?assertEqual(2500,yonder_combat:windup(ordinary)+yonder_combat:recovery(ordinary)),
    ?assertEqual(8,yonder_combat:cost(ordinary)).

wire_test()->
    State={combat_state,0,1,7,9,2,2,1,600,10,11},
    ?assertEqual({ok,[State],<<>>},yonder_proto:decode_frames(yonder_proto:encode(State))),
    Hit={combat_outcome,1,9,2,12.0,true},
    ?assertEqual({ok,[Hit],<<>>},yonder_proto:decode_frames(yonder_proto:encode(Hit))),
    Intent={combat,3,42,0},
    ?assertEqual({ok,[Intent],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Intent))),
    ?assertNot(yonder_proto:durable_command(Intent)),
    ?assert(yonder_proto:durable_command({combat,7,43,10})).
object_page_corner_width_test()->
    Page={object_page,1,0,1,#{x=>0,y=>0,walls=>[],items=>[],trees=>[]}},
    ?assertMatch({ok,[{object_page,1,0,1,_}],<<>>},yonder_proto:decode_frames(yonder_proto:encode(Page))).


skills_equipment_and_balance_test()->
    P=yonder_player:new(<<"novice">>,{0.0,0.0}),
    Expert=P#{skills=>#{weaponry=>100.0,defence=>100.0}},
    Knife=yonder_item:new(1,crafting_knife,20.0,0.25),
    Sword=(yonder_item:new(2,metal_longsword,100.0,1.0))#{material=>steel},
    Shield=yonder_item:new(3,wooden_shield,100.0,2.1),
    Armed=P#{inventory=>[Sword,Shield],equipment=>#{main_hand=>2,off_hand=>3}},
    Bear=yonder_animal:new(4,bear,{0.0,0.0},100000,1),
    Dog=yonder_animal:new(5,dog,{0.0,0.0},100000,1),
    ?assert(yonder_combat:player_damage(P,Sword)>5*yonder_combat:player_damage(P,Knife)),
    ?assert(yonder_combat:player_damage(Expert,Sword)<1.5*yonder_combat:player_damage(P,Sword)),
    ?assert(yonder_combat:player_damage(P,Sword)>yonder_combat:player_damage(P,Sword#{material=>copper})),
    ?assert(yonder_combat:player_damage(P,Sword)>yonder_combat:player_damage(P,Sword#{damage=>50})),
    ?assertEqual(0.05,yonder_combat:hit_chance(1.0,yonder_combat:animal_skill(Bear))),
    ?assert(yonder_combat:hit_chance(100.0,95.0)>0.65),
    ?assert(yonder_combat:hit_chance(1.0,yonder_combat:animal_skill(Dog))>0.4),
    ?assert(maps:get(attack,yonder_animal:spec(bear))>2*maps:get(attack,yonder_animal:spec(dog))),
    {Unprotected,0.0,false}=yonder_combat:protection(P,35.0),
    {Protected,Spent,_}=yonder_combat:protection(Armed,35.0),
    {Trained,_,_}=yonder_combat:protection(Armed#{skills=>#{defence=>100.0}},35.0),
    ?assert(Protected<Unprotected),?assert(Spent>0),?assert(Trained<Protected),
    ?assert(yonder_combat:skill(yonder_combat:gain(P,weaponry),weaponry)>1.0),
    ?assertEqual(100.0,yonder_combat:skill(yonder_combat:gain(Expert,weaponry),weaponry)).

right_hand_only_test()->
    Sword=yonder_item:new(1,metal_longsword,90.0,1.0),
    P=(yonder_player:new(<<"fighter">>,{0.0,0.0}))#{inventory=>[Sword],selected=>0},
    ?assertMatch(#{type:=hand},yonder_combat:equipped(P,main_hand)),
    Equipped=P#{equipment=>#{main_hand=>1,off_hand=>0}},
    ?assertEqual(Sword,yonder_combat:equipped(Equipped,main_hand)),
    ?assertMatch(#{type:=hand},yonder_combat:equipped(Equipped#{inventory=>[]},main_hand)),
    ?assertMatch(#{type:=hand},yonder_combat:equipped(Equipped#{inventory=>[Sword#{damage=>100}]},main_hand)).

body_part_and_feedback_test()->
    Dog=yonder_animal:new(1,dog,{0.0,0.0},100000,1),P=#{username=><<"Alice">>},
    ?assertEqual(<<"Dog bites Alice's left hand but misses.">>,yonder_combat:report(Dog,<<"bites">>,P,left_hand,0.0,false)),
    ?assertEqual(<<"Dog bites Alice's left leg for 14.0 damage. Alice dies.">>,yonder_combat:report(Dog,<<"bites">>,P,left_leg,14.0,true)),
    Parts=lists:usort([yonder_combat:body_part({1,N,2})||N<-lists:seq(1,1000)]),
    ?assertEqual(lists:sort(yonder_condition:body_parts()),Parts),
    ?assertEqual(yonder_combat:roll({1,7,3},hit),yonder_combat:roll({1,7,3},hit)).

holding_items_test()->
    Stick=yonder_item:new(10,stick,50.0,0.2),
    Ore=yonder_item:new(11,iron_ore,50.0,20.0),
    Sword=yonder_item:new(12,metal_longsword,90.0,1.0),
    Shield=yonder_item:new(13,wooden_shield,90.0,2.1),
    P=(yonder_player:new(<<"holder">>,{0.0,0.0}))#{inventory=>[Stick,Ore,Sword,Shield]},
    {ok,Right}=yonder_combat:equip(P,main_hand,10),
    ?assertEqual(Stick,yonder_combat:equipped(Right,main_hand)),
    ?assertMatch(#{type:=hand},yonder_combat:attack_item(Right)),
    ?assertEqual(yonder_combat:protection(P,20.0),yonder_combat:protection(Right,20.0)),
    {ok,Moved}=yonder_combat:equip(Right,off_hand,10),
    ?assertEqual(#{main_hand=>0,off_hand=>10},maps:with([main_hand,off_hand],yonder_combat:equipment(Moved))),
    {ok,Replaced}=yonder_combat:equip(Moved,off_hand,11),
    ?assertEqual(maps:get(inventory,P),maps:get(inventory,Replaced)),
    ?assertEqual(Ore,yonder_combat:equipped(Replaced,off_hand)),
    ?assertEqual(yonder_combat:protection(P,20.0),yonder_combat:protection(Replaced,20.0)),
    {ok,Armed}=yonder_combat:equip(Replaced,main_hand,12),
    ?assertEqual(Sword,yonder_combat:attack_item(Armed)),
    %% An ordinary left-hand item must neither block nor absorb weapon wear.
    ?assertEqual(Sword,yonder_combat:blocking_item(Armed)),
    {ok,Shielded}=yonder_combat:equip(Armed,off_hand,13),
    ?assertEqual(Shield,yonder_combat:blocking_item(Shielded)),
    {ok,Empty}=yonder_combat:equip(Replaced,off_hand,0),
    ?assertEqual(#{main_hand=>0,off_hand=>0},maps:with([main_hand,off_hand],yonder_combat:equipment(Empty))),
    ?assertMatch({error,_},yonder_combat:equip(P,head,10)),
    ?assertMatch({error,_},yonder_combat:equip(P,main_hand,999)),
    ?assertMatch({error,_},yonder_combat:equip(P#{inventory=>[Stick#{damage=>100}]},main_hand,10)),
    ?assertEqual(#{main_hand=>0,off_hand=>0},maps:with([main_hand,off_hand],yonder_combat:equipment(Right#{inventory=>[]}))),
    ?assertEqual(#{main_hand=>10,off_hand=>0},maps:with([main_hand,off_hand],yonder_combat:equipment(P#{equipment=>#{main_hand=>10,off_hand=>10}}))).


player_attack_menu_test()->
    P=(yonder_player:new(<<"attacker">>,{1.5,1.5}))#{id=>1},
    Other=P#{id=>2,x=>10.5,username=><<"defender">>},
    W=#{width=>64,height=>64,players=>#{1=>P,2=>Other}},
    ?assert(lists:keymember(743,1,yonder_context:actions(W,P,{player,2}))),
    ?assertNot(lists:keymember(743,1,yonder_context:actions(W,P,{player,1}))),
    ?assertNot(lists:keymember(743,1,yonder_context:actions(W,P,{player,3}))),
    ?assertNot(lists:keymember(743,1,yonder_context:actions(W,P#{x=>50.0},{player,2}))),
    ?assertNot(lists:keymember(743,1,yonder_context:actions(W,P#{mine_cell=>10},{player,2}))),
    ?assertNot(yonder_context:can_examine(W,P,{player,2})),
    ?assertNot(lists:keymember(743,1,yonder_context:actions(W#{players=>#{2=>Other#{pending_death=>true}}},P,{player,2}))).


pvp_melee_on_slopes_test()->
    Corners=maps:from_list([{{X,Y},{80+30*Y,grass,20}}||X<-lists:seq(0,4),Y<-lists:seq(0,4)]),
    W=#{width=>4,height=>4,corners=>Corners,walls=>#{}},
    From={1.5,1.5},To={1.625,1.5},
    %% Regression: the former PvP check rejected even half-metre separation.
    ?assertNot(yonder_animal_sim:attack_clear(W,From,To)),
    ?assert(yonder_combat:player_clear(W,From,To,1.0)),
    ?assert(yonder_combat:player_clear(W,To,From,1.0)),
    ?assert(yonder_combat:player_clear(W,From,{1.5,1.625},1.0)),
    ?assertNot(yonder_combat:player_clear(W,From,{2.0,1.5},1.0)),
    ?assertNot(yonder_combat:player_clear(W,From,{1.5,1.75},1.0)),
    ?assertNot(yonder_combat:player_clear(W#{walls=>#{{v,2,1}=>wooden_wall}},{1.875,1.5},{2.125,1.5},2.0)),
    ?assertNot(yonder_combat:player_clear(W#{expansion_walls=>#{{v,2,1}=>gate}},{1.875,1.5},{2.125,1.5},2.0)).

pvp_melee_terrain_occlusion_test()->
    Corners=maps:from_list([{{X,Y},{case X of 2->200;_->80 end,grass,20}}||X<-lists:seq(0,4),Y<-lists:seq(0,4)]),
    W=#{width=>4,height=>4,corners=>Corners,walls=>#{}},
    %% Equal-height endpoints are within spear reach, but the intervening ridge
    %% rises above their torsos. Flat ground over the same segment is clear.
    ?assertNot(yonder_combat:player_clear(W,{1.75,1.5},{2.25,1.5},3.0)),
    Flat=maps:map(fun(_,_) -> {80,grass,20} end,Corners),
    ?assert(yonder_combat:player_clear(W#{corners=>Flat},{1.75,1.5},{2.25,1.5},3.0)).

actual_diver_height_controls_both_attack_directions_test()->
    Corners=maps:from_list([{{X,Y},{-300,sand,-400}}||X<-lists:seq(0,4),Y<-lists:seq(0,4)]),
    W=#{width=>4,height=>4,corners=>Corners,walls=>#{}},
    Diver=#{x=>1.5,y=>1.5,z=>0.05,locomotion=>#{mode=>diving,z=>-20.0}},
    Surface=#{x=>1.5,y=>1.5,z=>0.05},
    ?assertNot(yonder_combat:player_clear(W,Diver,Surface,3.0)),
    ?assertNot(yonder_combat:player_clear(W,Surface,Diver,3.0)),
    %% Router replicas do not include private locomotion; their public Z is authoritative.
    Replica=#{x=>1.5,y=>1.5,z=>-20.0},
    Near=Replica#{x=>1.75,z=>-19.5},
    ?assert(yonder_combat:player_clear(W,Diver,Near,2.0)),
    ?assert(yonder_combat:player_clear(W,Replica,Near,2.0)),
    ?assertNot(yonder_combat:player_clear(W,Replica,Near#{z=>-16.0},3.0)),
    ?assertNot(yonder_combat:player_clear(W,Replica,Surface,3.0)).

underwater_reef_blocks_attack_segment_test()->
    Corners=maps:from_list([{{X,Y},{case X of 2->-180;_->-300 end,sand,-400}}
        ||X<-lists:seq(0,4),Y<-lists:seq(0,4)]),
    W=#{width=>4,height=>4,corners=>Corners,walls=>#{}},
    A=#{x=>1.75,y=>1.5,z=>-20.0},B=#{x=>2.25,y=>1.5,z=>-20.0},
    ?assertNot(yonder_combat:player_clear(W,A,B,3.0)),
    Flat=maps:map(fun(_,_) -> {-300,sand,-400} end,Corners),
    ?assert(yonder_combat:player_clear(W#{corners=>Flat},A,B,3.0)).

remote_melee_does_not_load_unrelated_terrain_test()->
    W=#{width=>64,height=>64,corners=>#{},walls=>#{}},
    ?assertNot(yonder_combat:player_clear(W,{1.0,1.0},{30.0,30.0},3.0)),
    ?assertNot(yonder_combat:player_clear(W,{-1.0,1.0},{0.0,1.0},8.0)).
