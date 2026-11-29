-module(yonder_progression_journeys_tests).
-include_lib("eunit/include/eunit.hrl").

four_fresh_character_journeys_finish_test_()->{timeout,120,fun()->
    lists:foreach(fun(Seed)->
        Runs=yonder_progression_journeys:run(Seed),
        ?assertEqual(yonder_progression_journeys:journeys(),[maps:get(journey,R)||R<-Runs]),
        lists:foreach(fun(R)->
            ?assert(maps:get(modeled_elapsed_ms,R)>0),
            ?assertEqual(maps:get(modeled_elapsed_ms,R),maps:get(virtual_elapsed_ms,R)),
            ?assert(maps:get(attempts,maps:get(gathering,R))>0),
            ?assert(maps:get(min_speed,R)>0),
            ?assert(maps:get(peak_carry_kg,R)<lists:last(maps:get(carrying_limits,R))),
            Skills=maps:get(end_skills,R),
            ?assert(maps:get(mind,Skills)>10.0),
            ?assert(maps:get(carpentry,Skills)>1.0),
            %% A stationary fixture cannot invent Strength from omitted travel.
            ?assertEqual(10.0,maps:get(strength,Skills)),
            ?assert(maps:get(hunger,maps:get(end_condition,R))>0.0)
        end,Runs),
        [Basket,Fish,Home,Crate]=Runs,
        ?assertMatch(#{stored_type:=rock},maps:get(achievement,Basket)),
        ?assertMatch(#{type:=cooked_fish},maps:get(achievement,Fish)),
        ?assert(maps:get(fishing,maps:get(end_skills,Fish))>1.0),
        ?assertMatch(#{wall_sections:=4,roof_sections:=1},maps:get(achievement,Home)),
        ?assert(maps:get(construction,maps:get(end_skills,Home))>=5.0),
        ?assertMatch(#{type:=storage_crate,made_iron_saw:=true,kg:=8.4},maps:get(achievement,Crate)),
        ?assertEqual(20,maps:get(entrance_swings,maps:get(gathering,Crate))),
        ?assert(maps:get(iron_ore,maps:get(raw_acquired,maps:get(gathering,Crate)))>=140.0),
        ?assertEqual(140.0,maps:get(iron_ore,maps:get(heat_converted_kg,Crate))),
        ?assertEqual(1,maps:get(heat_successes,Fish)),
        ?assertEqual(7,maps:get(heat_successes,Crate))
    end,[1,7,17])
end}.

seeded_replay_is_reproducible_test_()->{timeout,60,fun()->
    ?assertEqual(yonder_progression_journeys:run(17),yonder_progression_journeys:run(17))
end}.

ordinary_rolls_still_fail_and_material_work_remains_test_()->{timeout,60,fun()->
    Runs=lists:append([yonder_progression_journeys:run(N)||N<-lists:seq(1,8)]),
    ?assert(lists:sum([maps:get(failures,R)||R<-Runs])>0),
    lists:foreach(fun(R)->
        ?assert(maps:get(action_ms,R)>0),
        ?assert(lists:sum(maps:values(maps:get(crafting_tool_wear,R)))>0.0),
        ?assert(maps:get(peak_carry_kg,R)>maps:get(initial_inventory_kg,R))
    end,Runs)
end}.

representative_pacing_stays_within_broad_budget_test_()->{timeout,120,fun()->
    Summary=maps:get(summary,yonder_progression_journeys:report(lists:seq(1,24))),
    %% Broad activity budgets include finite fatigue/recovery and heat waits,
    %% but deliberately exclude unmeasured world search and travel. These are
    %% regression bounds, not a promise of human completion time.
    lists:foreach(fun({Journey,MinMinutes,MaxMinutes})->
        [R]=[I||I<-Summary,maps:get(journey,I)=:=Journey],
        Median=maps:get(median,maps:get(elapsed_ms,R)),
        ?assert(Median>MinMinutes*60000),?assert(Median<MaxMinutes*60000)
    end,[{basket,0.5,5},{fishing_meal,3,10},{wattle_home,15,40},{iron_saw_crate,20,45}])
end}.
