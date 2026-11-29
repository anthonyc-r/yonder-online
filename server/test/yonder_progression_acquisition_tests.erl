-module(yonder_progression_acquisition_tests).
-include_lib("eunit/include/eunit.hrl").

fresh()->
    put(journey_test_id,1),
    Is=yonder_starter:inventory(fun()->Id=get(journey_test_id),put(journey_test_id,Id+1),Id end),
    (yonder_player:new(<<"journey-acquisition">>))#{id=>1,journey_now=>2000000000000,
        inventory=>[I#{last_decay_ms=>2000000000000}||I<-Is]}.
mass(P,T)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=T]).
seed()->rand:seed(exsss,{1,2,3}).

seeded_raw_acquisition_is_reproducible_and_accounts_for_discarded_finds_test()->
    P=fresh(),seed(),{A,Id,M}=yonder_progression_acquisition:acquire(P,stick,0.6,1000),
    seed(),?assertEqual({A,Id,M},yonder_progression_acquisition:acquire(P,stick,0.6,1000)),
    ?assert(mass(A,stick)>=0.6),?assert(mass(A,blackberry)==0),
    ?assert(maps:get(blackberry,maps:get(discarded,M),0.0)>0),
    ?assertEqual(maps:get(attempts,M),maps:get(forage_tiles,M)),
    ?assert(maps:get(foraging,maps:get(skills,A))>1.0),
    ?assert(maps:get(ms,M)>5000*maps:get(attempts,M)),
    ?assertEqual(maps:get(ms,M)+maps:get(rest_ms,M),maps:get(journey_now,A)-maps:get(journey_now,P)),
    ?assertEqual(#{},maps:get(tool_wear,M)),
    ?assert(lists:all(fun(I)->maps:get(last_decay_ms,I)>=2000000000000 end,maps:get(inventory,A))),
    %% Already acquired raw materials incur no second acquisition or skill gain.
    {Same,Id,M0}=yonder_progression_acquisition:acquire(A,stick,0.6,Id),
    ?assertEqual(A,Same),?assertEqual(0,maps:get(attempts,M0)).

one_felled_tree_supplies_subsequent_logs_and_applies_carry_and_wear_test()->
    P=fresh(),seed(),
    {One,N,M}=yonder_progression_acquisition:acquire(P,log,20.0,1000),
    ?assertEqual(20.0,mass(One,log)),?assertEqual(60.0,maps:get(journey_trunk_remaining,One)),
    ?assert(maps:get(wood_swings,M)>1),?assertEqual(1,maps:get(pickup_actions,M)),
    ?assert(maps:get(min_speed,M)<1.0),?assert(maps:get(min_speed,M)>0.0),
    {ok,Axe}=yonder_player:item_by_id(One,1),
    ?assert(yonder_item:damage(Axe)>0),?assert(maps:get(1,maps:get(tool_wear,M))>1.0),
    {Two,_,M2}=yonder_progression_acquisition:acquire(One,log,40.0,N),
    ?assertEqual(1,maps:get(wood_swings,M2)),?assertEqual(1,maps:get(pickup_actions,M2)),
    ?assertEqual(40.0,mass(Two,log)),?assertEqual(40.0,maps:get(journey_trunk_remaining,Two)),
    ?assert(maps:get(min_speed,M2)<maps:get(min_speed,M)).

fatigue_rest_and_zero_drain_catalogue_recipes_are_not_flat_estimates_test()->
    P=fresh(),{Foraged,F}=yonder_progression_pacing:advance(P,4,default),
    ?assertEqual(5000,maps:get(ms,F)),?assert(abs(maps:get(stamina,F)-98.4)<0.000001),
    C=maps:get(condition,Foraged),Tired=Foraged#{condition=>C#{stamina=>19.0}},
    {Rested,R}=yonder_progression_pacing:advance(Tired,4,default),
    ?assert(maps:get(rest_ms,R)>=9000),?assert(maps:get(stamina,R)>90.0),
    ?assert(maps:get(hunger,R)>maps:get(hunger,F)),
    ?assertEqual(maps:get(ms,R)+maps:get(rest_ms,R),maps:get(journey_now,Rested)-maps:get(journey_now,Tired)),
    %% Existing catalogue crafting has no stamina drain. The model must expose
    %% that rule, not assume that all crafting shares the base knife's cost.
    Half=P#{condition=>(maps:get(condition,P))#{stamina=>50.0}},
    {_,Craft}=yonder_progression_pacing:advance(Half,260,default),
    ?assertEqual(20000,maps:get(ms,Craft)),?assertEqual(50.0,maps:get(stamina,Craft)),
    {Recovered,W}=yonder_progression_pacing:wait(Half,10000),
    ?assertEqual(100.0,maps:get(stamina,W)),
    ?assertEqual(10000,maps:get(journey_now,Recovered)-maps:get(journey_now,Half)).

unsupported_inputs_cannot_be_fabricated_test()->
    ?assertError({unsupported_raw_acquisition,metal_saw},
        yonder_progression_acquisition:acquire(fresh(),metal_saw,1.1,1000)).

useful_foraged_coproducts_are_retained_under_explicit_caps_test()->
    P=(fresh())#{journey_keep_raw=>#{blackberry=>0.05}},seed(),
    {Got,_,M}=yonder_progression_acquisition:acquire(P,stick,0.6,1000),
    ?assert(mass(Got,blackberry)>=0.05),?assert(mass(Got,blackberry)<0.12),
    Found=maps:get(blackberry,maps:get(raw_acquired,M)),
    Dropped=maps:get(blackberry,maps:get(discarded,M),0.0),
    ?assert(abs(Found-mass(Got,blackberry)-Dropped)<0.000001).

fresh_character_opens_generated_mine_and_reuses_it_without_free_ore_test()->
    P=fresh(),seed(),
    {First,N,M}=yonder_progression_mining:acquire(P,20.0,1000),
    ?assertEqual(20.0,mass(First,iron_ore)),
    ?assertEqual(20,maps:get(entrance_swings,M)),?assertEqual(21,maps:get(mining_swings,M)),
    ?assertEqual(2,maps:get(prospects,M)),?assert(maps:get(rest_ms,M)>0),
    ?assertEqual(800.0,maps:get(rock,maps:get(discarded,M))),
    ?assert(maps:get(peak_carry_kg,M)<30.0),?assert(maps:get(min_speed,M)>0.75),
    ?assertEqual(maps:get(ms,M)+maps:get(rest_ms,M),maps:get(journey_now,First)-maps:get(journey_now,P)),
    ?assertEqual(maps:with([x,y,mine_cell,floor_z],P),maps:with([x,y,mine_cell,floor_z],First)),
    [Ore]=[I||I<-maps:get(inventory,First),maps:get(type,I)=:=iron_ore],
    ?assert(maps:get(last_decay_ms,Ore)>=2000000000000),
    {ok,_,Unloaded}=yonder_player:take_id(First,maps:get(id,Ore)),
    {Second,_,M2}=yonder_progression_mining:acquire(Unloaded,20.0,N),
    ?assertEqual(20.0,mass(Second,iron_ore)),?assertEqual(0,maps:get(entrance_swings,M2)),
    ?assertEqual(1,maps:get(mining_swings,M2)),?assertEqual(0,maps:get(prospects,M2)),
    ?assert(maps:get(ms,M2)<maps:get(ms,M)),
    ?assert(maps:get(mining,maps:get(skills,Second))>maps:get(mining,maps:get(skills,First))).
