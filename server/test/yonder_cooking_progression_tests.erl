-module(yonder_cooking_progression_tests).
-include_lib("eunit/include/eunit.hrl").
-export([report/0]).

%% This is a deterministic thermal-stage measurement, not a playtest or a
%% simulation of gathering/crafting the camp. The ordinary settle path includes
%% heat ramp, fuel burn, persisted retries, food damage and outdoor decay.
-define(START,1000).
foods()->[{trout,cooked_fish},{raw_meat,cooked_meat},
    {mushroom,cooked_mushroom},{shellfish,cooked_shellfish},{dough,bread}].
item(Id,T,Q)->(yonder_item:new(Id,T,Q,0.3))#{last_decay_ms=>?START,
    loaded_at=>?START,batch_skill=>1.0,batch_seed=>Id}.
fire(C,T,Fuel)->(yonder_item:new(10000,campfire,1.0))#{last_decay_ms=>?START,
    lit=>true,heat_tick=>?START,temperature=>T,fuel_ms=>Fuel,contents=>[C]}.
contents(F,At)->yonder_item:contents(yonder_expansion:evolve(F,At)).
roll(Seed,Attempt)->erlang:phash2({Seed,Attempt},1000000)/10000.

food_floor_respects_each_deterministic_roll_test()->
    lists:foreach(fun({Raw,Cooked})->lists:foreach(fun(Seed)->
        C=item(Seed,Raw,1.0),F=fire(C,200.0,600000),[Out]=contents(F,?START+60000),
        case roll(Seed,0)<75.0 of
            true->?assertEqual(Cooked,maps:get(type,Out)),
                ?assertEqual(0.3,yonder_item:weight(Out)),
                ?assertEqual(1.0,maps:get(quality,Out)),
                ?assertNot(maps:is_key(batch_attempt,Out));
            false->?assertEqual(Raw,maps:get(type,Out)),
                ?assertEqual(1,maps:get(batch_attempt,Out)),
                ?assertEqual(1,yonder_item:damage(Out)),
                ?assertEqual(?START+120000,maps:get(batch_next,Out))
        end
    end,lists:seq(1,256)) end,[{raw_fish,cooked_fish}|foods()]).

named_fish_and_expert_chance_test()->
    Chance=yonder_craft:success_chance(100.0,20,100.0),
    Seed=hd([N||N<-lists:seq(1,10000),roll(N,0)>=75.0,roll(N,0)<Chance]),
    lists:foreach(fun(Raw)->
        C=(item(Seed,Raw,100.0))#{batch_skill=>100.0},
        [Out]=contents(fire(C,200.0,600000),?START+60000),
        ?assertEqual(cooked_fish,maps:get(type,Out)),
        ?assertEqual(85.0,maps:get(quality,Out))
    end,[trout,perch,eel,pike,carp,mackerel,bass,cod]).

fresh_player_container_loading_test()->
    Id=hd([N||N<-lists:seq(1,1000),roll(N bxor ?START,0)<75.0]),
    Raw=maps:without([loaded_at,batch_skill,batch_seed],item(Id,trout,1.0)),
    P=(yonder_player:new(<<"novice cook">>,{10.5,10.5}))#{inventory=>[Raw]},
    F=(fire(Raw,20.0,600000))#{contents=>[],tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    W=#{width=>32,height=>32,items=>#{10000=>F}},
    {ok,Plan}=yonder_container:store(W,P,10000,Id,?START),
    [{put,Loaded}]=maps:get(ground,Plan),[Batch]=yonder_item:contents(Loaded),
    ?assertEqual(1.0,maps:get(batch_skill,Batch)),
    ?assertEqual(Id bxor ?START,maps:get(batch_seed,Batch)),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))),
    {ok,Ready}=yonder_item:settle_at(Loaded,?START+ceil(180/(1180/600000)),#{}),
    [Cooked]=yonder_item:contents(Ready),?assertEqual(cooked_fish,maps:get(type,Cooked)),
    ?assertEqual(Id,maps:get(id,Cooked)),?assertEqual(0.3,yonder_item:weight(Cooked)).

heat_loading_and_fuel_requirements_test()->
    Seed=hd([N||N<-lists:seq(1,1000),roll(N,0)<75.0]),
    C=item(Seed,raw_fish,1.0),First=ceil(180/(1180/600000)),
    Cold=fire(C,20.0,600000),
    ?assertEqual(raw_fish,maps:get(type,hd(contents(Cold,?START+First-1)))),
    Ready=yonder_expansion:evolve(Cold,?START+First),
    ?assertEqual(cooked_fish,maps:get(type,hd(yonder_item:contents(Ready)))),
    ?assertEqual(600000-First,maps:get(fuel_ms,Ready)),
    Hot=fire(C,200.0,600000),
    ?assertEqual(raw_fish,maps:get(type,hd(contents(Hot,?START+59999)))),
    ?assertEqual(raw_fish,maps:get(type,hd(contents(fire(C,20.0,60000),?START+600000)))),
    ?assertEqual(raw_fish,maps:get(type,hd(contents(fire(C,200.0,59999),?START+600000)))),
    ?assertEqual(cooked_fish,maps:get(type,hd(contents(Hot,?START+60000)))).

saved_batch_cursor_and_missing_legacy_fields_test()->
    Seed=hd([N||N<-lists:seq(1,1000),roll(N,17)>=75.0,roll(N,18)<75.0]),
    Saved=(item(Seed,raw_fish,1.0))#{batch_attempt=>17,batch_next=>?START+180000,damage=>17},
    F=fire(binary_to_term(term_to_binary(Saved)),200.0,600000),
    [Early]=contents(F,?START+179999),?assertEqual(17,maps:get(batch_attempt,Early)),
    [Failed]=contents(F,?START+180000),?assertEqual(18,maps:get(batch_attempt,Failed)),
    ?assertEqual(?START+240000,maps:get(batch_next,Failed)),
    [Done]=contents(F,?START+240000),?assertEqual(cooked_fish,maps:get(type,Done)),
    ?assertEqual(18,yonder_item:damage(Done)),?assertEqual(Seed,maps:get(id,Done)),
    ?assertEqual(#{},maps:with([batch_next,batch_seed,batch_attempt,batch_skill],Done)),
    Legacy=maps:without([batch_skill,batch_seed],item(1,raw_fish,1.0)),
    [Old]=contents(fire(Legacy,200.0,600000),?START+60000),
    Expected=case roll(1,0)<75.0 of true->cooked_fish;false->raw_fish end,
    ?assertEqual(Expected,maps:get(type,Old)).

thermal_replay_and_retry_test()->
    lists:foreach(fun({Raw,_})->lists:foreach(fun(Seed)->
        F=fire(item(Seed,Raw,1.0),20.0,600000),
        Once=yonder_expansion:evolve(F,?START+900000),
        Steps=lists:foldl(fun(At,I)->yonder_expansion:evolve(binary_to_term(term_to_binary(I)),At) end,
            F,lists:seq(?START+1000,?START+900000,1000)),
        [A]=yonder_item:contents(Once),[B]=yonder_item:contents(Steps),
        ?assertEqual(maps:with([id,type,material,weight,quality,damage,batch_attempt],A),
            maps:with([id,type,material,weight,quality,damage,batch_attempt],B)),
        ?assertEqual(Once,yonder_expansion:evolve(Once,?START+900000))
    end,lists:seq(1,16)) end,foods()).

nonfood_heat_rules_unchanged_test()->
    Chance=yonder_craft:success_chance(1.0,20,1.0),
    Seed=hd([N||N<-lists:seq(1,1000),roll(N,0)>=Chance,roll(N,0)<75.0]),
    lists:foreach(fun({Raw,T})->
        [Out]=contents(fire(item(Seed,Raw,1.0),T,600000),?START+60000),
        ?assertEqual(Raw,maps:get(type,Out)),?assertEqual(1,maps:get(batch_attempt,Out))
    end,[{crushed_limestone,900.0},{log,500.0}]),
    [Metal]=contents(fire(item(Seed,iron_ore,1.0),1200.0,600000),?START+60000),
    ?assertEqual(metal,maps:get(type,Metal)),?assertEqual(0.015,yonder_item:weight(Metal)),
    [Art]=contents(fire(item(Seed,unfired_clay_rattle,1.0),700.0,600000),?START+60000),
    ?assertEqual(clay_rattle,maps:get(type,Art)).

novice_cold_fire_report_test()->
    lists:foreach(fun(R)->
        ?assertEqual(256,maps:get(completed,R)),
        ?assertEqual(256,maps:get(completed_within_one_kg_fuel,R)),
        ?assert(maps:get(mean_elapsed_ms,R)<120000),
        ?assert(maps:get(mean_failed_trials,R)>0.0)
    end,maps:get(results,report())).

report()->
    #{measurement=><<"Automated deterministic thermal-stage measurement; not human playtesting">>,
      samples_per_food=>256,seeds=><<"1..256, same persisted seed/id pairs before and after">>,
      source=>campfire,initial_temperature=>20.0,raw_quality=>1.0,batch_skill=>1.0,
      input_mass_kg=>0.3,fuel_ms_per_kg=>600000,skill_gain=>0.0,tool_wear=>0.0,
      summary_scope=><<"Time, damage, fuel and output averages/percentiles are for completed batches; total_failed_trials also includes destroyed batches.">>,
      scope=><<"Full outdoor item settlement at each actual cooking trial; up to 100 trials with sufficient fuel. Acquisition, making/lighting/refuelling the fire, travel and UI time excluded. Fuel is burn-to-completion; unused fuel stays in the fire.">>,
      results=>[summarize(Raw,Cooked)||{Raw,Cooked}<-foods()]}.
summarize(Raw,Cooked)->
    Samples=[sample(Raw,Cooked,Seed)||Seed<-lists:seq(1,256)],
    Done=[S||S<-Samples,maps:get(completed,S)],
    Times=lists:sort([maps:get(elapsed_ms,S)||S<-Done]),
    #{raw=>Raw,product=>Cooked,completed=>length(Done),
      destroyed_before_completion=>length(Samples)-length(Done),
      total_failed_trials=>lists:sum([maps:get(failed_trials,S)||S<-Samples]),
      completed_within_one_kg_fuel=>length([S||S<-Done,maps:get(elapsed_ms,S)=<600000]),
      mean_elapsed_ms=>mean([maps:get(elapsed_ms,S)||S<-Done]),
      median_elapsed_ms=>percentile(Times,0.50),p95_elapsed_ms=>percentile(Times,0.95),
      max_elapsed_ms=>lists:max(Times),
      mean_failed_trials=>mean([maps:get(failed_trials,S)||S<-Done]),
      mean_final_damage=>mean([maps:get(damage,S)||S<-Done]),
      mean_fuel_burn_kg=>mean([maps:get(elapsed_ms,S)/600000||S<-Done]),
      mean_output_mass_kg=>mean([maps:get(output_kg,S)||S<-Done]),
      sample_results_hash=>erlang:phash2(Samples)}.
sample(Raw,Cooked,Seed)->
    F=fire(item(Seed,Raw,1.0),20.0,7200000),
    measure(F,Cooked,Seed,?START+ceil(180/(1180/600000)),0).
measure(F,Cooked,Seed,At,Failures)->
    {ok,Next}=yonder_item:settle_at(F,At,#{}),
    case yonder_item:contents(Next) of
        [#{type:=Cooked}=Out]->#{seed=>Seed,completed=>true,elapsed_ms=>At-?START,
            failed_trials=>Failures,damage=>yonder_item:damage(Out),output_kg=>yonder_item:weight(Out)};
        [Out] when Failures<99->measure(Next,Cooked,Seed,maps:get(batch_next,Out,At+60000),Failures+1);
        _->#{seed=>Seed,completed=>false,elapsed_ms=>At-?START,failed_trials=>Failures+1}
    end.
mean(Ns)->lists:sum(Ns)/length(Ns).
percentile(Sorted,P)->lists:nth(max(1,ceil(length(Sorted)*P)),Sorted).
