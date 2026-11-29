-module(yonder_vitals_tests).
-include_lib("eunit/include/eunit.hrl").

scaled(Scale,F)->yonder_condition:with_config(#{condition_vitals_depletion_scale=>Scale},F).
near(A,B)->?assert(abs(A-B)<0.000001).

legacy_configuration_still_uses_slower_defaults_test()->
    %% Existing servers may explicitly set all the old rates. They need no
    %% config migration because the new multiplier defaults independently.
    Config=#{condition_hunger_idle_s=>7200.0,condition_hunger_stamina_s=>1800.0,
        condition_thirst_idle_s=>7200.0,condition_stamina_swim=>4.0,
        condition_nutrition_requirement=>100.0/1440.0},
    yonder_condition:with_config(Config,fun()->
        ?assertEqual(0.2,yonder_condition:cfg(vitals_depletion_scale)),
        C=(yonder_condition:new())#{malnutrition=>50.0},
        After=yonder_condition:advance(C,1.0,50.0,#{swimming=>true,moving=>true}),
        near(100.0/36000.0,maps:get(hunger,After)),
        near(99.2,maps:get(stamina,After))
    end).

passive_depletion_is_one_fifth_test()->
    ?assertEqual(0.2,yonder_condition:cfg(vitals_depletion_scale)),
    lists:foreach(fun({Stamina,Reserve})->
        C=(yonder_condition:new())#{stamina=>Stamina,nutrition_reserve=>Reserve,malnutrition=>50.0},
        Step=fun()->yonder_condition:advance(C,10.0,50.0,#{moving=>true}) end,
        Previous=scaled(1.0,Step),Slower=scaled(0.2,Step),
        [near(maps:get(K,Slower)-maps:get(K,C),0.2*(maps:get(K,Previous)-maps:get(K,C)))
            ||K<-[hunger,thirst,nutrition_reserve]],
        case Reserve of
            0.0->near(maps:get(malnutrition,Slower)-50.0,0.2*(maps:get(malnutrition,Previous)-50.0));
            _->near(maps:get(malnutrition,Slower),maps:get(malnutrition,Previous))
        end,
        near(maps:get(temperature,Slower),maps:get(temperature,Previous))
    end,[{100.0,0.0},{50.0,0.0},{100.0,80.0},{50.0,80.0}]).

sustained_effort_is_one_fifth_test()->
    C=yonder_condition:new(),
    Swim=fun()->yonder_condition:advance(C,10.0,50.0,#{swimming=>true,moving=>true}) end,
    near(100.0-maps:get(stamina,scaled(0.2,Swim)),0.2*(100.0-maps:get(stamina,scaled(1.0,Swim)))),
    lists:foreach(fun(A)->
        Rate=fun()->yonder_condition:stamina_drain_rate(A) end,
        near(scaled(0.2,Rate),0.2*scaled(1.0,Rate)),
        Cost=fun()->yonder_condition:stamina_cost(A) end,
        near(scaled(0.2,Cost),scaled(1.0,Cost))
    end,[4,9,13,20,600,717,743,1617]),
    lists:foreach(fun(Skill)->
        Drain=fun()->yonder_locomotion:drain(Skill) end,
        near(scaled(0.2,Drain),0.2*scaled(1.0,Drain))
    end,[1,50,100]).

mining_exhausts_after_80_seconds_independently_of_survival_scale_test()->
    lists:foreach(fun(Scale)->scaled(Scale,fun()->
        lists:foreach(fun(A)->
            C=yonder_condition:new(),
            Working=yonder_condition:set_blocked(C,true,yonder_condition:stamina_drain_rate(A)),
            Swing=yonder_condition:advance(Working,15.0,50.0),
            near(81.25,maps:get(stamina,Swing)),
            Almost=yonder_condition:advance(Swing,64.0,50.0),
            near(1.25,maps:get(stamina,Almost)),
            Empty=yonder_condition:advance(Almost,1.0,50.0),
            near(0.0,maps:get(stamina,Empty)),
            near(0.0,maps:get(stamina,yonder_condition:advance(Empty,5.0,50.0))),
            Rest=yonder_condition:advance(yonder_condition:set_blocked(Swing,false),0.25,50.0),
            ?assert(maps:get(stamina,Rest)>maps:get(stamina,Swing)),
            near(12.0,yonder_condition:stamina_cost(A))
        end,lists:seq(700,703))
    end) end,[0.0,0.2,1.0]).

recovery_and_explicit_damage_keep_their_tuning_test()->
    C=(yonder_condition:new())#{stamina=>30.0,hunger=>10.0,thirst=>10.0,malnutrition=>10.0},
    Regen=fun()->yonder_condition:stamina_regen_rate(C) end,
    near(scaled(1.0,Regen),scaled(0.2,Regen)),
    Damage=fun()->yonder_condition:apply_damage(C,torso,10.0,#{type=>wound}) end,
    ?assertEqual(scaled(1.0,Damage),scaled(0.2,Damage)),
    [near(scaled(1.0,fun()->yonder_condition:cfg(K) end),scaled(0.2,fun()->yonder_condition:cfg(K) end))
        ||K<-[base_damage_recovery_rate,malnutrition_recovery_rate,drown_damage]],
    near(18.0,maps:get(stamina,yonder_condition:consume_stamina(C,12.0))).
