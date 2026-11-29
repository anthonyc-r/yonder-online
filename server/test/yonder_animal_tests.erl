-module(yonder_animal_tests).
-include_lib("eunit/include/eunit.hrl").

timestamp()->1000000000000.
animal(N,S)->yonder_animal:new(yonder_identity:entity(animal,N),S,{10.5,10.5},timestamp(),N).
neutral(I)->A=maps:get(animal,I),I#{animal=>A#{genes=>maps:map(fun(_,_) -> {0,0} end,maps:get(genes,A))}}.
owned(I,Sex)->A=maps:get(animal,I),I#{animal=>A#{owner=>yonder_identity:entity(player,1),sex=>Sex}}.
world(Is)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    items_by_chunk=>#{{0,0}=>maps:from_keys([maps:get(id,I)||I<-Is],true)},
    walls=>#{},expansion_walls=>#{},trees=>#{},tree_at=>#{},width=>40,height=>40,
    corners=>maps:from_list([{{X,Y},{10,grass,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
player(Is)->(yonder_player:new(<<"keeper">>,{10.5,10.5}))#{id=>yonder_identity:entity(player,1),
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
alloc(animal)->yonder_identity:entity(animal,100);alloc(item)->yonder_identity:entity(item,100).

feeding_menu_requires_active_suitable_food_test()->
    lists:foreach(fun({Species,FoodType,WrongType})->
        I=animal(1,Species),W=world([I]),T={item,maps:get(id,I)},
        Food=yonder_item:new(2,FoodType,40.0),Wrong=yonder_item:new(3,WrongType,40.0),
        ?assert(lists:keymember(740,1,yonder_animal_actions:actions(W,player([Food,Wrong]),T))),
        ?assertNot(lists:keymember(740,1,yonder_animal_actions:actions(W,player([Wrong,Food]),T))),
        ?assertNot(lists:keymember(740,1,yonder_animal_actions:actions(W,player([]),T)))
    end,[{rabbit,carrot,raw_meat},{wolf,raw_meat,carrot}]).

founders_and_hidden_genes_test()->
    lists:foreach(fun(S)->I=animal(1,S),A=maps:get(animal,I),
        ?assert(yonder_animal:alive(I)),?assert(yonder_animal:adult(I,timestamp())),
        ?assertEqual(7,map_size(maps:get(genes,A))),
        ?assertEqual(I,animal(1,S)),?assertEqual({ok,I},yonder_item:settle(I,timestamp()+99999))
    end,yonder_animal:species()),
    I=neutral(animal(1,rabbit)),A=maps:get(animal,I),G=maps:get(genes,A),
    Carrier=I#{animal=>A#{genes=>G#{health=>{1,0},speed=>{-1,0},food=>{1,-1}}}},
    ?assertEqual([],yonder_animal:traits(Carrier)),
    Expressed=I#{animal=>A#{genes=>G#{health=>{1,1},speed=>{-1,-1}}}},
    ?assertEqual(1.2,yonder_animal:modifier(Expressed,health)),
    ?assertEqual(0.8,yonder_animal:modifier(Expressed,speed)).

inheritance_test()->
    application:set_env(yonder,animals,#{mutation=>0.0}),
    try
        G=maps:get(genes,maps:get(animal,animal(1,rabbit))),
        A=maps:map(fun(_,_) -> {1,0} end,G),B=maps:map(fun(_,_) -> {-1,0} end,G),
        Children=[yonder_animal:inherit(A,B,N)||N<-lists:seq(1,100)],
        ?assert(lists:all(fun(C)->lists:all(fun({X,Y})->lists:member(X,[0,1]) andalso lists:member(Y,[-1,0]) end,maps:values(C)) end,Children)),
        ?assertEqual(hd(Children),yonder_animal:inherit(A,B,1))
    after application:unset_env(yonder,animals) end.

mutation_changes_allele_test()->
    application:set_env(yonder,animals,#{mutation=>1.0}),
    try
        G=maps:get(genes,maps:get(animal,neutral(animal(1,rabbit)))),
        ?assert(lists:all(fun({A,B})->A=/=0 andalso B=/=0 end,maps:values(yonder_animal:inherit(G,G,42))))
    after application:unset_env(yonder,animals) end.

starvation_and_offline_equivalence_test()->
    I=neutral(animal(1,rabbit)),A=maps:get(animal,I),Fed=maps:get(fed_until,A),
    {Hungry,[]}=yonder_animal:advance(I,Fed),
    ?assert(yonder_animal:alive(Hungry)),
    {Half,[]}=yonder_animal:advance(Hungry,Fed+12*3600000),
    {Whole,[]}=yonder_animal:advance(I,Fed+12*3600000),
    ?assertEqual(Half,Whole),
    {Dead,[]}=yonder_animal:advance(Half,Fed+24*3600000),?assertNot(yonder_animal:alive(Dead)),
    {Earlier,[]}=yonder_animal:advance(Half,timestamp()),?assertEqual(Half,Earlier).

pasture_and_natural_death_test()->
    I=neutral(animal(1,horse)),G=yonder_animal_actions:environment(world([I]),I,timestamp()),
    ?assert(maps:get(grazing,maps:get(animal,G))),
    {Alive,[]}=yonder_animal:advance(G,timestamp()+100*24*3600000),?assert(yonder_animal:alive(Alive)),
    {Dead,[]}=yonder_animal:advance(G,timestamp()+366*24*3600000),?assertNot(yonder_animal:alive(Dead)).

meadow_and_heather_nutrition_test()->
    I=neutral(animal(1,horse)),
    Meadow=yonder_grazing:pasture(I,yonder_grazing:percent(wildflower_meadow),timestamp()),
    Heather=yonder_grazing:pasture(I,yonder_grazing:percent(heather_moor),timestamp()),
    ?assertEqual(1.0,yonder_grazing:supply(Meadow)),?assertEqual(0.5,yonder_grazing:supply(Heather)),
    Fed=maps:get(fed_until,maps:get(animal,I)),
    {Plain,[]}=yonder_animal:advance(I,Fed+12*3600000),
    {Browsed,[]}=yonder_animal:advance(Heather,Fed+12*3600000),
    H=maps:get(health,maps:get(animal,I)),
    ?assert(abs((H-maps:get(health,maps:get(animal,Plain)))/2-(H-maps:get(health,maps:get(animal,Browsed))))<0.00001),
    ?assertEqual(0,yonder_grazing:percent(10 bor 128)),
    ?assertEqual(0.0,yonder_grazing:supply(yonder_grazing:pasture(neutral(animal(2,wolf)),100,timestamp()))).

birth_and_maternal_death_test()->
    M=owned(neutral(animal(1,rabbit)),male),F=owned(neutral(animal(2,rabbit)),female),
    {ok,_,Preg}=yonder_animal:breed(M,F,alloc(animal),timestamp(),42),
    #{pregnancy:=#{due:=Due,child:=Child}}=maps:get(animal,Preg),
    ?assertEqual(alloc(animal),maps:get(id,Child)),?assertNot(yonder_animal:adult(Child,Due)),
    {After,[Child]}=yonder_animal:advance(Preg,Due),
    ?assertMatch({_,[]},yonder_animal:advance(After,Due)),
    ?assertEqual({maps:get(id,M),maps:get(id,F)},maps:get(parents,maps:get(animal,Child))),
    Killed=yonder_animal:damage(Preg,1000.0,timestamp()+1000),
    ?assertMatch({_,[]},yonder_animal:advance(Killed,Due)),
    ?assertMatch({error,_},yonder_animal:breed(M,owned(animal(3,dog),female),alloc(animal),timestamp(),42)),
    ?assertMatch({error,_},yonder_animal:breed(M,M,alloc(animal),timestamp(),42)).

commands_ownership_and_taming_test()->
    I=neutral(animal(1,rabbit)),Food=yonder_item:new(yonder_identity:entity(item,2),carrot,50.0,5.0),P=player([Food]),
    Feed=fun(A,At)->{ok,Plan}=yonder_animal_actions:plan(world([A]),P,740,maps:get(id,A),0,<<>>,At,fun alloc/1),
        [{put,N}]=maps:get(ground,Plan),N end,
    One=Feed(I,timestamp()),
    ?assertMatch({error,_},yonder_animal_actions:plan(world([One]),P,740,maps:get(id,I),0,<<>>,timestamp()+1,fun alloc/1)),
    Two=Feed(One,timestamp()+120000),Tame=Feed(Two,timestamp()+240000),
    ?assertEqual(maps:get(entity_id,P),maps:get(owner,maps:get(animal,Tame))),
    ?assertMatch({ok,_},yonder_animal_actions:plan(world([Tame]),P,1,maps:get(id,I),0,<<"Clover">>,timestamp()+240001,fun alloc/1)),
    Other=P#{entity_id=>yonder_identity:entity(player,99)},
    ?assertMatch({error,_},yonder_animal_actions:plan(world([Tame]),Other,741,maps:get(id,I),0,<<>>,timestamp()+240001,fun alloc/1)).

bounded_scheduler_test()->
    T=yonder_animal_sim:new(),
    try
        [yonder_animal_sim:put(T,animal(N,rabbit))||N<-lists:seq(1,100)],
        {First,C}=yonder_animal_sim:slice(T,'$end_of_table',16),
        {Second,_}=yonder_animal_sim:slice(T,C,16),
        ?assertEqual(16,length(First)),?assertEqual([],First--(First--Second)),
        ?assertEqual(100,ets:info(T,size))
    after ets:delete(T) end.

animal_wire_command_test()->
    C={animal_command,1,yonder_identity:entity(animal,1),0,<<"Clover">>},
    ?assert(yonder_proto:durable_command(C)),
    Bin=yonder_proto:encode_client({command,<<0:128>>,10,C}),
    ?assertMatch({ok,[{command,_,10,C}],<<>>},yonder_proto:decode_frames(Bin)),
    ?assertEqual({item,17},yonder_context:decode_target({11,0,0,0,17})),
    ?assertEqual({mine,17,2},yonder_context:decode_target({10,0,0,2,17})).

idle_pasture_and_birth_location_test()->
    Now=timestamp(),F=owned(neutral(animal(2,rabbit)),female),M=owned(neutral(animal(1,rabbit)),male),
    Grazing=yonder_animal_actions:environment(world([F]),F,Now),
    ?assertEqual(Grazing,yonder_animal_actions:environment(world([F]),Grazing,Now+1000)),
    {ok,_,Preg}=yonder_animal:breed(M,Grazing,alloc(animal),Now,43),
    Moved=yonder_animal:locate(Preg,{12.5,12.5}),
    #{pregnancy:=#{due:=Due}}=maps:get(animal,Moved),
    {_,[Child]}=yonder_animal:advance(Moved,Due),
    ?assertEqual({12.5,12.5},yonder_animal:position(Child)),
    ?assert(maps:get(grazing,maps:get(animal,Child))).

animal_pose_coalescing_test()->
    {ok,Pid}=yonder_outbox:start_link(),unlink(Pid),
    try
        Box=yonder_outbox:register(),I=animal(1,rabbit),Id=maps:get(id,I),
        yonder_outbox:push(self(),{item_spawned,I}),
        Next=yonder_animal:locate(I,{11.0,11.0}),yonder_outbox:push(self(),{item_spawned,Next}),
        ?assertEqual([yonder_proto:encode({item_spawned,Next})],yonder_outbox:drain(Box,16)),
        yonder_outbox:push(self(),{item_spawned,Next}),yonder_outbox:push(self(),{item_removed,Id}),
        ?assertEqual([yonder_proto:encode({item_removed,Id})],yonder_outbox:drain(Box,16))
    after gen_server:stop(Pid),receive flush_outbox->ok after 0->ok end end.

bounded_obstacle_route_test()->
    I=animal(1,dog),W=world([I]),From={10.5,10.5},To={12.5,10.5},
    ?assertEqual(To,yonder_animal_sim:route(W,From,To,32)),
    WallW=W#{walls=>#{{v,11,10}=>wooden_wall}},
    Next=yonder_animal_sim:route(WallW,From,To,32),
    ?assertNotEqual({11.0,10.5},Next),
    ?assert(yonder_map:in_range(From,Next,0.8)),
    ?assert(yonder_map:in_range(yonder_collision:move(maps:get(walls,WallW),From,Next),Next,0.001)).

all_species_retaliate_without_fleeing_test()->
    Now=timestamp(),P=(player([]))#{x=>10.0},
    lists:foreach(fun(Species)->
        I=yonder_pursuit:runtime(owned(neutral(animal(1,Species)),male),0),
        Provoked=yonder_pursuit:provoke(I,maps:get(id,P),{maps:get(x,P),maps:get(y,P)},Now),
        {move,Provoked,Windup}=yonder_animal_sim:step(world([Provoked]),Provoked,[P],Now),
        ?assertEqual(yonder_animal:position(I),yonder_animal:position(Windup)),
        Pursuit=maps:get(pursuit,maps:get(animal,Windup)),
        ?assertEqual(windup,maps:get(phase,Pursuit)),
        Due=maps:get(due,Pursuit),
        {attack,Windup,_,player,P,Hit}=yonder_animal_sim:step(world([Windup]),Windup,[P],Due),
        ?assert(Hit>0)
    end,yonder_animal:species()).

predator_attack_revalidates_current_player_test()->
    I=animal(1,wolf),W=world([I]),P=(player([]))#{x=>11.0},
    ?assert(yonder_animal_sim:can_attack_player(W,I,P)),
    ?assertNot(yonder_animal_sim:can_attack_player(W,I,P#{x=>12.0})),
    ?assertNot(yonder_animal_sim:can_attack_player(W,I,P#{mine_cell=>1})),
    ?assertNot(yonder_animal_sim:can_attack_player(W,I,P#{locomotion=>#{mode=>diving,z=>-20.0}})),
    ?assertNot(yonder_animal_sim:can_attack_player(W,I,P#{z=>-20.0})),
    ?assertNot(yonder_animal_sim:can_attack_player(W#{walls=>#{{v,11,10}=>wooden_wall}},I,P)).

restored_ai_clock_does_not_replay_offline_movement_test()->
    Now=timestamp(),I=neutral(animal(1,wolf)),A=maps:get(animal,I),
    Restored=I#{animal=>A#{ai_at=>Now-86400000}},P=(player([]))#{x=>20.5},
    {move,Restored,Next}=yonder_animal_sim:step(world([Restored]),Restored,[P#{x=>14.5}],Now),
    {X,Y}=yonder_animal:position(Next),
    ?assertEqual(10.5,X),?assertEqual(10.5,Y),
    ?assertEqual(threaten,maps:get(phase,maps:get(pursuit,maps:get(animal,Next)))).

animal_examine_range_does_not_extend_actions_test()->
    I=animal(1,bear),W=world([I]),P=(player([]))#{x=>25.5},Id=maps:get(id,I),
    ?assert(yonder_context:can_examine(W,P,{item,Id})),
    ?assertNot(yonder_context:can_examine(W,P#{x=>39.5},{item,Id})),
    ?assertNot(yonder_context:can_examine(W,P#{mine_cell=>1},{item,Id})),
    ?assertMatch({error,_},yonder_animal_actions:plan(W,P,743,Id,0,<<>>,timestamp(),fun alloc/1)).

animals_ignore_tree_collisions_test()->
    Now=timestamp(),Base=neutral(animal(1,deer)),A=maps:get(animal,Base),
    I=Base#{animal=>A#{threat=>{{10.0,10.5},Now+1000}}},W=world([I]),P=(player([]))#{x=>10.0},
    Tree=#{id=>17,tile_x=>10,tile_y=>10,ox=>0.8,oy=>0.5,scale=>255},
    Forest=W#{trees=>#{17=>Tree},tree_at=>#{{10,10}=>17}},
    %% Wildlife movement ignores trunks, exactly as in an empty field.
    {move,I,Fled}=yonder_animal_sim:step(W,I,[P],Now),
    ?assertEqual({move,I,Fled},yonder_animal_sim:step(Forest,I,[P],Now)),
    ?assertEqual({11.0,10.5},yonder_animal_sim:route(Forest,{10.5,10.5},{11.0,10.5},32)),
    Wolf=neutral(animal(2,wolf)),Victim=P#{x=>10.8},
    ?assert(yonder_animal_sim:can_attack_player(Forest,Wolf,Victim)),
    {move,Wolf,Warning}=yonder_animal_sim:step(Forest#{items=>#{},items_by_chunk=>#{}},Wolf,[Victim],Now),
    ?assertEqual(threaten,maps:get(phase,maps:get(pursuit,maps:get(animal,Warning)))) ,
    %% Player movement keeps its existing trunk collision rule.
    ?assertEqual({10.5,10.5},yonder_collision:trees(maps:get(tree_at,Forest),maps:get(trees,Forest),{10.5,10.5},{10.8,10.5})).

player_proximity_does_not_scare_wildlife_test()->
    Now=timestamp(),P=player([]),
    lists:foreach(fun(Species)->
        I=neutral(animal(1,Species)),W=world([I]),
        {move,I,Wandered}=yonder_animal_sim:step(W,I,[P#{x=>20.0}],Now),
        %% Approaching from any side, including exact overlap, leaves wandering unchanged.
        [begin
            ?assertEqual({move,I,Wandered},yonder_animal_sim:step(W,I,[P#{x=>X,y=>Y}],Now))
        end||{X,Y}<-[{10.0,10.5},{11.0,10.5},{10.5,10.0},{10.5,11.0},{10.5,10.5}]]
    end,[rabbit,deer,horse,dog]).

husbandry_inspection_thresholds_test()->
    M=owned(neutral(animal(1,rabbit)),male),F=owned(neutral(animal(2,rabbit)),female),
    {ok,_,Preg}=yonder_animal:breed(M,F,alloc(animal),timestamp(),42),
    A=maps:get(animal,Preg),G=maps:get(genes,A),
    I=Preg#{animal=>A#{genes=>G#{health=>{1,1},speed=>{1,0}},parents=>{123,456},name=><<"Clover">>}},
    lists:foreach(fun({Level,Label})->
        Before=yonder_animal:inspect(I,timestamp(),Level-0.01),
        After=yonder_animal:inspect(I,timestamp(),Level),
        ?assertEqual(nomatch,binary:match(Before,Label)),
        ?assertNotEqual(nomatch,binary:match(After,Label))
    end,[{10,<<"Health:">>},{20,<<"Breeding:">>},{20,<<"Pregnancy:">>},
        {30,<<"Age:">>},{30,<<"Food endurance:">>},{30,<<"Birth in:">>},{40,<<"Parents:">>},{50,<<"Traits:">>}]),
    Expert=yonder_animal:inspect(I,timestamp(),100.0),
    ?assertNotEqual(nomatch,binary:match(Expert,<<"health +20%">>)),
    ?assertEqual(nomatch,binary:match(Expert,<<"speed">>)),
    Novice=yonder_animal:inspect(I,timestamp(),1.0),
    ?assertNotEqual(nomatch,binary:match(Novice,<<"Clover rabbit">>)),
    ?assertNotEqual(nomatch,binary:match(Novice,<<"Sex: female">>)),
    ?assertEqual(nomatch,binary:match(Novice,<<"123 / 456">>)).

husbandry_info_filters_for_viewer_test()->
    M=owned(neutral(animal(1,rabbit)),male),F=owned(neutral(animal(2,rabbit)),female),
    {ok,_,Preg}=yonder_animal:breed(M,F,alloc(animal),timestamp(),42),
    P=player([]),Id=maps:get(id,M),W=world([M,Preg]),
    {animal_info,Id,true,Text,Mates}=yonder_animal_actions:info(W,P,Id,timestamp()),
    ?assertEqual(nomatch,binary:match(Text,<<"Breeding:">>)),
    %% Beginners can attempt breeding, but mate inclusion cannot reveal pregnancy/readiness.
    ?assertEqual([maps:get(id,F)],[N||{N,_}<-Mates]),
    Expert=P#{skills=>(maps:get(skills,P))#{animal_husbandry=>50.0}},
    ?assertMatch({animal_info,Id,true,_,[]},yonder_animal_actions:info(W,Expert,Id,timestamp())),
    Visitor=Expert#{entity_id=>yonder_identity:entity(player,99)},
    {animal_info,Id,false,ExpertText,[]}=yonder_animal_actions:info(W,Visitor,Id,timestamp()),
    ?assertNotEqual(nomatch,binary:match(ExpertText,<<"Traits:">>)),
    Legacy=P#{skills=>maps:remove(animal_husbandry,maps:get(skills,P))},
    ?assertEqual({animal_info,Id,true,Text,Mates},yonder_animal_actions:info(W,Legacy,Id,timestamp())).

husbandry_feeding_taming_and_cap_test()->
    Food=yonder_item:new(yonder_identity:entity(item,2),carrot,50.0,5.0),
    P=player([Food]),I=neutral(animal(1,rabbit)),
    Feed=fun(Animal,Keeper,Now)->
        {ok,Plan}=yonder_animal_actions:plan(world([Animal]),Keeper,740,maps:get(id,Animal),0,<<>>,Now,fun alloc/1),
        [{put,Next}]=maps:get(ground,Plan),After=maps:get(player,Plan),
        ?assertEqual(Keeper,maps:get(before,Plan)),
        ?assert(lists:member({skills,After},maps:get(messages,Plan))),
        ?assert(yonder_item:weight(hd(maps:get(inventory,After)))<yonder_item:weight(hd(maps:get(inventory,Keeper)))),
        {Next,After}
    end,
    {One,P1}=Feed(I,P,timestamp()),{Two,P2}=Feed(One,P1,timestamp()+120000),
    {Tame,P3}=Feed(Two,P2,timestamp()+240000),
    Skill=fun(Keeper)->maps:get(animal_husbandry,maps:get(skills,Keeper)) end,
    ?assertEqual(yonder_craft:tick_skill(1.0),Skill(P1)),
    ?assertEqual(yonder_craft:tick_skill(Skill(P1)),Skill(P2)),
    ?assertEqual(yonder_craft:tick_skill(yonder_craft:tick_skill(Skill(P2))),Skill(P3)),
    ?assertEqual(maps:get(entity_id,P),maps:get(owner,maps:get(animal,Tame))),
    {_,P4}=Feed(Tame,P3,timestamp()+360000),
    ?assertEqual(yonder_craft:tick_skill(Skill(P3)),Skill(P4)),
    Capped=P#{skills=>(maps:get(skills,P))#{animal_husbandry=>99.999}},
    {_,P5}=Feed(I,Capped,timestamp()),?assertEqual(100.0,Skill(P5)),
    ?assertMatch({error,_},yonder_animal_actions:plan(world([Tame]),P3,740,maps:get(id,Tame),0,<<>>,timestamp()+240001,fun alloc/1)),
    Legacy=P#{skills=>maps:remove(animal_husbandry,maps:get(skills,P))},
    {_,P6}=Feed(I,Legacy,timestamp()),?assertEqual(Skill(P1),Skill(P6)),
    ?assert(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(Legacy),P)),
    ?assertNot(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(Legacy),P1)),
    Stored=binary_to_term(yonder_transfer_pg:player_payload(P3),[safe]),
    ?assertEqual(Skill(P3),maps:get(animal_husbandry,maps:get(skills,Stored))).

husbandry_breeding_and_non_care_actions_test()->
    P=player([]),M=owned(neutral(animal(1,rabbit)),male),F=owned(neutral(animal(2,rabbit)),female),
    W=world([M,F]),Id=maps:get(id,M),
    {ok,Bred}=yonder_animal_actions:plan(W,P,2,Id,maps:get(id,F),<<>>,timestamp(),fun alloc/1),
    After=maps:get(player,Bred),
    ?assertEqual(yonder_craft:tick_skill(1.0),maps:get(animal_husbandry,maps:get(skills,After))),
    ?assertEqual(2,length(maps:get(ground,Bred))),
    BredAnimals=[I||{put,I}<-maps:get(ground,Bred)],
    ?assertMatch({error,_},yonder_animal_actions:plan(world(BredAnimals),After,2,Id,maps:get(id,F),<<>>,timestamp(),fun alloc/1)),
    lists:foreach(fun(Act)->
        {ok,Plan}=yonder_animal_actions:plan(W,P,Act,Id,0,<<"Clover">>,timestamp(),fun alloc/1),
        ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan)))
    end,[1,741,742]),
    Knife=yonder_item:new(yonder_identity:entity(item,3),crafting_knife,50.0,1.0),Hunter=player([Knife]),
    ?assertEqual({error,<<"Use combat engagement">>},yonder_animal_actions:plan(W,Hunter,743,Id,0,<<>>,timestamp(),fun alloc/1)).


pet_resumes_follow_after_combat_test()->
    Now=timestamp(),Base=yonder_pursuit:runtime(owned(neutral(animal(1,dog)),male),0),
    A=maps:get(animal,Base),I=Base#{animal=>A#{command=>follow,pursuit=>#{phase=>idle}}},
    P=(player([]))#{x=>12.5},
    {move,I,Next}=yonder_animal_sim:step(world([I]),I,[P],Now),
    {X,_}=yonder_animal:position(Next),?assert(X>10.5).


spawn_shares_allow_early_predators_without_exceeding_species_targets_test()->
    Allowed=[rabbit,deer,horse,dog,wolf,bear],
    Selected=[yonder_animal:spawn_species(5.0,[],Allowed,N)||N<-lists:seq(1,1000)],
    [?assert(lists:member(S,Selected))||S<-Allowed],
    Predators=length([S||S<-Selected,S=:=wolf orelse S=:=bear]),
    ?assert(Predators>100),?assert(Predators<200),
    Counts=[{yonder_animal:species_id(S),100}||S<-Allowed,S=/=wolf],
    [?assertEqual(wolf,yonder_animal:spawn_species(10.0,Counts,Allowed,N))||N<-lists:seq(1,20)],
    ?assertEqual(none,yonder_animal:spawn_species(0,[],Allowed,1)),
    %% Exclusive habitat is not capped at the species' global 25% share.
    [?assertEqual(S,yonder_animal:spawn_species(10.0,[{yonder_animal:species_id(S),8}],[S],1))
        ||S<-[reindeer,camel,tapir]].
