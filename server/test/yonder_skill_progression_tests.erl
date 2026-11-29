-module(yonder_skill_progression_tests).
-include_lib("eunit/include/eunit.hrl").

half_gain_and_increasing_effort_test()->
    ?assert(abs(yonder_craft:tick_skill(1.0)-1.07925)<1.0e-10),
    ?assert(abs(yonder_craft:tick_skill(50.0)-50.0425)<1.0e-10),
    ?assert(abs(yonder_craft:tick_skill(90.0)-90.0125)<1.0e-10),
    ?assertEqual(100.0,yonder_craft:tick_skill(100.0)),
    ?assertEqual(100.0,yonder_craft:tick_skill(99.9999)),
    {Early,_}=advance(1.0,10.0,0),
    {Middle,_}=advance(50.0,59.0,0),
    {Late,_}=advance(90.0,99.0,0),
    ?assert(Early<Middle),?assert(Middle<Late),
    {To35,_}=advance(1.0,35.0,0),?assertEqual(518,To35).

separate_curves_use_same_multiplier_test()->
    P=yonder_player:new(<<"slow-learner">>),
    Mind=maps:get(mind,maps:get(skills,P)),
    Gained=maps:get(mind,maps:get(skills,yonder_mind:gain(P)))-Mind,
    ?assert(abs(Gained-0.5*0.015*math:exp(-Mind/15))<1.0e-10),
    ?assert(abs(yonder_craft:gain_skill(35.0,2*math:exp(-35/70))-35.0-math:exp(-0.5))<1.0e-10).

construction_bonus_tapers_without_changing_other_skills_test()->
    Gain=fun(S)->yonder_craft:tick_skill(construction,S)-S end,
    ?assert(Gain(1.0)>Gain(10.0)),?assert(Gain(10.0)>Gain(25.0)),
    ?assert(Gain(25.0)>Gain(40.0)),
    lists:foreach(fun(S)->
        ?assertEqual(yonder_craft:tick_skill(S),yonder_craft:tick_skill(construction,S))
    end,[40.0,50.0,90.0,99.9999,100.0]),
    lists:foreach(fun(Name)->
        ?assertEqual(yonder_craft:tick_skill(1.0),yonder_craft:tick_skill(Name,1.0))
    end,[carpentry,masonry,repair]),
    ?assertEqual(100.0,yonder_craft:tick_skill(construction,100.0)).

configurable_gain_preserves_cap_and_rejects_invalid_scale_test()->
    Old=application:get_env(yonder,skill_gain_multiplier),
    try
        application:set_env(yonder,skill_gain_multiplier,1.0),
        ?assert(abs(yonder_craft:tick_skill(1.0)-1.1585)<1.0e-10),
        application:set_env(yonder,skill_gain_multiplier,0.25),
        ?assert(abs(yonder_craft:tick_skill(1.0)-1.039625)<1.0e-10),
        ?assertEqual(100.0,yonder_craft:gain_skill(99.0,10.0)),
        [begin application:set_env(yonder,skill_gain_multiplier,V),
            ?assertError({invalid_skill_gain_multiplier,V},yonder_craft:tick_skill(1.0))
        end||V<-[0,-1,bad,101]]
    after case Old of undefined->application:unset_env(yonder,skill_gain_multiplier);
        {ok,V}->application:set_env(yonder,skill_gain_multiplier,V) end end.

advance(S,Target,N) when S>=Target->{N,S};
advance(S,Target,N)->advance(yonder_craft:tick_skill(S),Target,N+1).
