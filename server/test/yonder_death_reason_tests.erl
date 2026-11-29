-module(yonder_death_reason_tests).
-include_lib("eunit/include/eunit.hrl").

player()->yonder_player:new(<<"traveller">>,{10.0,10.0}).
wounds(Damage)->{_,C}=yonder_condition:apply_damage(yonder_condition:new(),torso,Damage,#{type=>wound}),C.
cause(P)->maps:get(cause,yonder_death_reason:classify(P)).
has(Text,Need)->?assertNotEqual(nomatch,binary:match(Text,Need)).

only_fatal_damage_gets_an_attribution_test()->
    P=player(),Hurt=P#{condition=>wounds(10)},
    ?assertNot(maps:is_key(death_cause,yonder_death_reason:record(Hurt,animal_attack,<<"bear">>))),
    Dead=P#{condition=>wounds(100)},
    Animal=yonder_death_reason:record(Dead,animal_attack,<<"bear">>),
    ?assertEqual(#{cause=>animal_attack,source=><<"bear">>},yonder_death_reason:classify(Animal)),
    ?assertEqual(Animal,yonder_death_reason:record(Animal,trap,<<"spike pit">>)),
    Living=Animal#{condition=>wounds(10)},
    ?assertEqual(unknown,cause(Living)),
    Clean=yonder_death_reason:record(Living,animal_attack,<<"wolf">>),
    ?assertNot(maps:is_key(death_cause,Clean)),
    NewDeath=yonder_death_reason:record(Clean#{condition=>wounds(100)},player_attack,<<"Mira">>),
    ?assertEqual(#{cause=>player_attack,source=><<"Mira">>},yonder_death_reason:classify(NewDeath)).

explicit_sources_override_condition_fallback_without_invented_causes_test()->
    Dead=(player())#{condition=>(wounds(100))#{lethal_cause=>drowning}},
    lists:foreach(fun({Cause,Source,Expected})->
        P=yonder_death_reason:record(Dead,Cause,Source),
        ?assertEqual(Cause,cause(P)),
        #{explanation:=Explanation,tip:=Tip}=yonder_death_reason:info(P,1000),
        has(Explanation,Expected),?assert(byte_size(Tip)>0)
    end,[{animal_attack,<<"bear">>,<<"bear">>},{player_attack,<<"Mira">>,<<"Mira">>},
        {trap,<<"wooden spike pit">>,<<"wooden spike pit">>},
        {fall,<<>>,<<"fall">>},{climbing_exhaustion,<<>>,<<"ran out of stamina">>}]),
    Unknown=yonder_death_reason:record(Dead,poison,<<>>),
    ?assertEqual(unknown,cause(Unknown)),
    #{explanation:=Generic}=yonder_death_reason:info(Unknown,0),
    ?assertEqual(nomatch,binary:match(Generic,<<"poison">>)),
    Sanitized=yonder_death_reason:record(Dead,player_attack,<<"Mira\n\r",0,"the Brave">>),
    ?assertEqual(<<"Mirathe Brave">>,maps:get(source,yonder_death_reason:classify(Sanitized))).

drowning_requires_a_fatal_water_damage_transition_test()->
    P=player(),Start=(wounds(95))#{stamina=>0.0},
    Drowned=yonder_condition:advance(Start,1.0,50.0,#{swimming=>true,diving=>true,moving=>true}),
    ?assert(yonder_condition:is_dead(Drowned)),?assertEqual(drowning,cause(P#{condition=>Drowned})),
    #{explanation:=Text}=yonder_death_reason:info(P#{condition=>Drowned},0),has(Text,<<"drowned">>),
    Alive=yonder_condition:advance((wounds(1))#{stamina=>0.0},0.1,50.0,#{swimming=>true,diving=>true}),
    ?assertNot(maps:is_key(lethal_cause,Alive)),
    Cold=Alive#{temperature=>0.0,body_parts=>(maps:get(body_parts,Alive))#{head=>[#{type=>wound,damage=>60.0}]}},
    ?assertEqual(cold,cause(P#{condition=>Cold})),
    Respawned=yonder_condition:respawn(Drowned),
    ?assertNot(maps:is_key(lethal_cause,Respawned)),?assertNot(yonder_condition:is_dead(Respawned)).

temperature_explains_reduced_wound_capacity_test()->
    P=player(),C=wounds(60),?assertNot(yonder_condition:is_dead(C)),
    lists:foreach(fun({Temperature,Cause,Word})->
        Exposed=P#{condition=>C#{temperature=>Temperature}},
        ?assert(yonder_condition:is_dead(maps:get(condition,Exposed))),
        ?assertEqual(Cause,cause(Exposed)),
        #{explanation:=Text}=yonder_death_reason:info(Exposed,0),
        has(Text,Word),has(Text,<<"existing wounds">>)
    end,[{0.0,cold,<<"cold">>},{100.0,heat,<<"heat">>}]),
    ?assertEqual(unknown,cause(P#{condition=>wounds(100)})),
    ?assertEqual(unknown,cause(P#{condition=>(yonder_condition:new())#{hunger=>100.0,thirst=>100.0,malnutrition=>100.0}})).

fall_landing_retains_exhaustion_origin_and_clears_it_on_survival_test()->
    P=player(),C=maps:get(condition,P),
    Cliff=fun(_,_) -> #{z=>20.05,gx=>2.0,gy=>0.0,swimming=>false} end,
    Free=fun(_,Next)->Next end,
    Climber=P#{condition=>C#{stamina=>0.0},locomotion=>#{mode=>climbing,z=>20.05,peak=>20.05,vx=>0.0,vy=>0.0,vz=>0.0}},
    Falling=yonder_locomotion:step(Climber,0.0,0,0,0.0,Cliff,Free),
    ?assertEqual(climbing_exhaustion,maps:get(fall_origin,maps:get(locomotion,Falling))),
    ?assertEqual(unknown,cause(Falling)),
    Saved=yonder_locomotion:validate(maps:get(locomotion,Falling)),
    Floor=fun(_,_) -> #{z=>0.05,gx=>0.0,gy=>0.0,swimming=>false} end,
    Land=fun(L)->yonder_locomotion:step(P#{locomotion=>L#{mode=>falling,z=>0.06,vz=> -10.0}},0.0,0,0,0.01,Floor,Free) end,
    Dead=Land(Saved),?assertEqual(climbing_exhaustion,cause(Dead)),
    ?assertNot(maps:is_key(fall_origin,maps:get(locomotion,Dead))),
    ?assertEqual(fall,cause(Land(maps:remove(fall_origin,Saved)))),
    Safe=Land(Saved#{peak=>2.0}),?assertNot(yonder_condition:is_dead(maps:get(condition,Safe))),
    ?assertNot(maps:is_key(death_cause,Safe)),?assertNot(maps:is_key(fall_origin,maps:get(locomotion,Safe))).

death_snapshot_freezes_beginner_time_and_survives_checkpoint_test()->
    P=(player())#{condition=>wounds(100),playtime_ms=>86398000,playtime_started_ms=>1000},
    Info0=yonder_death_reason:info(P,2000),?assertEqual(1000,maps:get(remaining_ms,Info0)),
    ?assertEqual(0,maps:get(remaining_ms,yonder_death_reason:info(P,3000))),
    Info=Info0,
    Waiting=P#{awaiting_respawn=>true,death_info=>Info},
    ?assertEqual(Info,yonder_death_reason:info(Waiting,100000)),
    Entity=#{owner_epoch=>2,revision=>3,payload=>yonder_transfer_pg:player_snapshot_payload(player())},
    CP=#{generation=>1,owner_epoch=>2,entity_revision=>3,payload=>yonder_checkpoints:payload(Waiting)},
    {ok,Restored}=yonder_checkpoints:restore(1,Entity,CP),
    ?assert(maps:get(awaiting_respawn,Restored)),?assertEqual(Info,maps:get(death_info,Restored)),
    ?assertEqual(Info,yonder_death_reason:info(Restored,90000000)),
    ?assertMatch({player_died,1,true,_,_,<<>>},yonder_death_reason:message(Restored)),
    ?assertMatch({player_died,0,false,_,_,<<>>},yonder_death_reason:message(Restored#{death_info=>Info#{remaining_ms=>0}})),
    Bad=Waiting#{death_info=>Info#{remaining_ms=> -1}},
    ?assertEqual({error,invalid_checkpoint},yonder_checkpoints:restore(1,Entity,CP#{payload=>yonder_checkpoints:payload(Bad)})).
