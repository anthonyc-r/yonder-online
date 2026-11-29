-module(yonder_climate_survival_tests).
-include_lib("eunit/include/eunit.hrl").

latitude_and_seasons_test()->
    [?assertEqual(8.0,yonder_climate:baseline(L))||L<-[0.0,0.049,0.951,1.0]],
    [?assertEqual(92.0,yonder_climate:baseline(L))||L<-[0.476,0.5,0.524]],
    North=yonder_climate:temperature(0.25,0,60,9,0),
    South=yonder_climate:temperature(0.75,0,60,9,0),
    ?assert(North>South+30),
    ?assert(abs(South-yonder_climate:temperature(0.25,0,156,9,0))<0.001),
    ?assert(yonder_climate:temperature(0.25,1000,60,9,0)<North-14).
precipitation_and_storm_test()->
    C=(yonder_climate:set_weather(yonder_climate:new(64,64),rain,255))#{temperature_override=>10.0},
    W=yonder_climate:sample(C,32,32),?assertEqual(1.0,maps:get(snow,W)),?assertEqual(0.0,maps:get(rain,W)),
    ?assertEqual(1.0,maps:get(rain,yonder_climate:sample(C#{temperature_override=>50.0},32,32))),
    ?assertEqual(1.0,yonder_climate:storm_speed(0.7)),?assert(abs(yonder_climate:storm_speed(1.0)-0.7)<0.001).
thermal_health_test()->
    C=yonder_condition:new(),Cold=C#{temperature=>0.0},Hot=C#{temperature=>100.0},
    ?assertEqual(100.0,yonder_condition:effective_max_health(C)),
    ?assertEqual(50.0,yonder_condition:effective_max_health(Cold)),
    ?assert(abs(yonder_condition:stamina_regen_rate(Cold)/yonder_condition:stamina_regen_rate(C)-0.2)<0.001),
    ?assertEqual(yonder_condition:effective_max_health(Cold),yonder_condition:effective_max_health(Hot)),
    ?assertNot(yonder_condition:is_dead(Cold)),
    {ok,Wounded}=yonder_condition:apply_damage(C,torso,60,#{}),
    ?assert(yonder_condition:is_dead(Wounded#{temperature=>0.0})),
    ?assertEqual(60.0,yonder_condition:total_damage(Wounded#{temperature=>0.0})).
immersion_and_insulation_test()->
    C=yonder_condition:new(),
    Bare=yonder_condition:advance(C,120,10.0,#{}),
    Dressed=yonder_condition:advance(C,120,10.0,#{insulation=>16.0}),
    ?assert(maps:get(temperature,Dressed)>maps:get(temperature,Bare)+8),
    Immersed=yonder_condition:advance(C,30,10.0,#{swimming=>true,water_temperature=>5.0}),
    ?assert(maps:get(temperature,Immersed)<25),
    ?assertEqual(100.0,maps:get(wetness,Immersed)).
ice_growth_break_thaw_test()->
    Now=1780000000000,C=(yonder_climate:set_weather(yonder_climate:new(32,32),snow,255))#{temperature_override=>5.0},
    Env=#{x=>0,y=>0,heights=>binary:copy(<<-20:32/little-signed>>,1024),salt=><<0:8192>>},
    B=yonder_environment:advance(yonder_environment:empty(),Now,Now+86400000,C,Env),
    #{snow:=Snow,ice:=Ice}=yonder_environment:cell(B,0),?assert(Snow>0),?assert(Ice>=120),
    Broken=yonder_environment:break(B,0),?assertEqual(0.0,maps:get(ice,yonder_environment:cell(Broken,0))),
    ?assertEqual(Ice,maps:get(ice,yonder_environment:cell(Broken,1))),
    Thawed=yonder_environment:advance(B,Now+86400000,Now+4*86400000,C#{temperature_override=>70.0},Env),
    ?assertEqual(0.0,maps:get(ice,yonder_environment:cell(Thawed,0))),
    ?assertNot(yonder_environment:holds(30,80,0.5)),?assert(yonder_environment:holds(80,80,0.5)),
    ?assertNot(yonder_environment:thick(119.9)),?assert(yonder_environment:thick(120)).
species_identity_and_clothing_test()->
    ?assertEqual(6,yonder_animal:species_id(guard)),?assertEqual(7,yonder_animal:species_id(reindeer)),
    ?assertEqual(9,yonder_animal:species_id(tapir)),
    #{tool:=crafting_knife,material:=fibre}=yonder_catalogue:recipe(1500),
    #{slot:=torso,family:=fur_clothing}=yonder_equipment:spec(fur_clothing_torso),
    ?assertEqual(371,yonder:item_type_id(plant_clothing_head)),
    ?assertEqual(tundra,yonder:material_from_id(19)).

shared_reference_test()->
    Path=filename:join([filename:dirname(?FILE),"..","..","shared","climate-fixtures.csv"]),
    {ok,B}=file:read_file(Path),
    [begin [L,E,D,H,C,Expected]=[number(V)||V<-string:split(Line,",",all)],
        ?assert(abs(yonder_climate:temperature(L,E,D,H,C)-Expected)<0.0001)
    end||Line<-string:split(binary_to_list(B),"\n",all),Line=/=[],hd(Line)=/=$#].
number(S)->case string:to_float(S) of {F,[]}->F;_->list_to_integer(S)*1.0 end.

settlement_partition_test()->
    Start=1780000000000,End=Start+7200000,
    C=(yonder_climate:set_weather(yonder_climate:new(32,32),snow,255))#{temperature_override=>7.3},
    Env=#{x=>0,y=>0,heights=>binary:copy(<<-20:32/little-signed>>,1024),salt=><<0:8192>>},
    One=yonder_environment:advance(yonder_environment:empty(),Start,End,C,Env),
    Parts=lists:foldl(fun(T,B)->yonder_environment:advance(B,T-60000,T,C,Env) end,
        yonder_environment:empty(),lists:seq(Start+60000,End,60000)),
    ?assertEqual(One,Parts).

bounded_history_checkpoint_test()->
    Start=1780000000000,End=Start+90*86400000,
    C=yonder_climate:new(32,32,17),
    Env=#{x=>0,y=>0,heights=>binary:copy(<<-20:32/little-signed>>,1024),salt=><<0:8192>>},
    Surface=yonder_environment:empty(),Wet=binary:copy(<<32768:16/little>>,1024),
    Expected=yonder_environment:advance(Surface,Wet,Start,End,C,Env),
    Finish=fun Step(B,W,At,Count)->
        {Next,Water,Through}=yonder_environment:advance_step(B,W,At,End,C,Env),
        ?assert(Through>At),?assert(Through-min(Through,max(At,End-48*86400000))=<3*86400000),
        case Through=:=End of true->{Next,Water,Count+1};false->Step(Next,Water,Through,Count+1) end
    end,
    {Actual,Water,Steps}=Finish(Surface,Wet,Start,0),
    ?assertEqual(16,Steps),?assertEqual(Expected,{Actual,Water}),
    ?assertEqual({Actual,Water,End},yonder_environment:advance_step(Actual,Water,End,End,C,Env)).

shelter_and_fire_test()->
    Now=erlang:system_time(millisecond),P=yonder_player:new(<<"cold">>,{2.5,2.5}),
    C=(yonder_climate:set_weather(yonder_climate:new(32,32),rain,255))#{temperature_override=>50.0},
    Roof=#{roofs=>#{{2,2}=>#{progress=>10,required=>10,damage=>0}}},
    Fire=#{type=>campfire,tile_x=>2,tile_y=>2,lit=>true,fuel_ms=>600000,heat_tick=>Now},
    A=yonder_thermal:context(P,C,[Roof,Fire],#{},0),
    ?assertEqual(0.0,maps:get(rain,A)),?assert(maps:get(warmth,A)>29),
    B=yonder_thermal:context(P,C,[Fire,Fire],#{},0),?assertEqual(maps:get(warmth,A),maps:get(warmth,B)),
    ?assertEqual(1.0,maps:get(rain,B)),
    Expired=yonder_thermal:context(P,C,[Fire#{heat_tick=>Now-700000}],#{},0),?assertEqual(0.0,maps:get(warmth,Expired)),
    Wall=yonder_thermal:context(P#{x=>3.5},C,[Fire],#{{v,3,2}=>{wooden_wall,100.0}},0),
    ?assertEqual(0.0,maps:get(warmth,Wall)).

liquid_water_test()->
    Start=1780000000000,C=(yonder_climate:set_weather(yonder_climate:new(32,32),rain,255))#{temperature_override=>5.0},
    Env=#{x=>0,y=>0,heights=>binary:copy(<<20:32/little-signed>>,1024),salt=><<0:8192>>},
    Wet=binary:copy(<<32768:16/little>>,1024),
    {Snow,Winter}=yonder_environment:advance(yonder_environment:empty(),Wet,Start,Start+86400000,C,Env),
    ?assert(yonder_environment:moisture(Winter,0,128,0)=<128),
    {_,Spring}=yonder_environment:advance(Snow,Winter,Start+86400000,Start+2*86400000,
        (yonder_climate:set_weather(C,clear))#{temperature_override=>45.0},Env),
    ?assert(yonder_environment:moisture(Spring,0,128,0)>128),
    {_,Summer}=yonder_environment:advance(yonder_environment:empty(),Wet,Start,Start+4*86400000,
        (yonder_climate:set_weather(C,clear))#{temperature_override=>80.0},Env),
    ?assert(yonder_environment:moisture(Summer,0,128,0)<128).

configured_thermal_response_test()->
    C=yonder_condition:new(),
    Air=yonder_condition:advance(C,120,10.0,#{}),
    ?assert(abs(maps:get(temperature,Air)-(10+40*math:exp(-1)))<0.01),
    Water=yonder_condition:advance(C,30,10.0,#{swimming=>true,water_temperature=>5.0}),
    ?assert(abs(maps:get(temperature,Water)-(5+45*math:exp(-1)))<0.01).

resident_load_and_stationary_thaw_test()->
    %% Replace only the cache receiver: breaks must be requested, not published
    %% speculatively. The storage integration test covers their eventual commit.
    Parent=self(),Receiver=spawn(fun Receive()->receive
        {'$gen_call',From,{break,X,Y,_At}}->Parent!{environment_break,X,Y},gen_server:reply(From,ok),Receive();
        stop->ok end end),
    true=register(yonder_environment_cache,Receiver),
    Tab=ets:new(yonder_environment_cache,[named_table,set,public]),
    try
        At=1780000000000,Ice=binary:copy(<<0:16/little,500:16/little>>,1024),
        ets:insert(Tab,{{0,0},1,Ice}),
        yonder_environment_cache:load(31.5,10.5,80),
        receive {environment_break,_,_}->?assert(false) after 0->ok end,
        yonder_environment_cache:load(31.5,10.5,160),
        receive {environment_break,31,10}->ok after 100->?assert(false) end,
        ?assertEqual(50.0,maps:get(ice,yonder_environment_cache:cell(31.5,10.5))),
        C=(yonder_climate:set_weather(yonder_climate:new(64,32),clear))#{temperature_override=>60.0},
        Env=#{x=>0,y=>0,heights=>binary:copy(<<-20:32/little-signed>>,1024),salt=><<0:8192>>},
        Thawed=yonder_environment:advance(Ice,At,At+1200000,C,Env),
        ets:insert(Tab,{{0,0},2,Thawed}),
        yonder_environment_cache:load(31.5,10.5,80),
        receive {environment_break,31,10}->ok after 100->?assert(false) end,
        ets:insert(Tab,{{1,0},1,Ice}),
        ?assertEqual(50.0,maps:get(ice,yonder_environment_cache:cell(32.5,10.5))),
        ?assert(maps:get(ice,yonder_environment_cache:cell(31.5,10.5))<40)
    after ets:delete(Tab),unregister(yonder_environment_cache),Receiver!stop end.

deck_fire_warmth_follows_ship_test()->
    Now=erlang:system_time(millisecond),C=yonder_climate:new(64,64),
    Base=yonder_vessel:new(9,caravel,{100.0,100.0},math:pi()/2,Now),
    Fire=#{id=>10,type=>campfire,ship_id=>9,ship_local=>#{x=>1.0,y=>2.0,z=>1.85},
        lit=>true,fuel_ms=>600000,heat_tick=>Now},
    Ship=Base#{contents=>[Fire]}, {X,Y}=yonder_vessel:local_to_world(Ship,1.0,2.0),
    P=(yonder_player:new(<<"deck warmth">>,{X/4,Y/4}))#{ship_id=>9},
    Warm=yonder_thermal:context(P,C,[Ship],#{},0,Now),
    ?assert(maps:get(warmth,Warm)>29),
    ?assertEqual(0.0,maps:get(warmth,yonder_thermal:context(P#{x=>X/4+3},C,[Ship],#{},0,Now))),
    ?assertEqual(0.0,maps:get(warmth,yonder_thermal:context(P,C,[Ship],#{},0,Now+700000))),
    Hold=#{id=>11,type=>ship_hold,contents=>[Fire]},
    ?assertEqual(0.0,maps:get(warmth,yonder_thermal:context(P,C,[Base#{contents=>[Hold]}],#{},0,Now))),
    V=maps:get(vessel,Ship),Moved=Ship#{vessel=>V#{x=>140.0,yaw=>0.0}},
    {NX,NY}=yonder_vessel:local_to_world(Moved,1.0,2.0),
    ?assert(maps:get(warmth,yonder_thermal:context(P#{x=>NX/4,y=>NY/4},C,[Moved],#{},0,Now))>29),
    ?assertEqual(0.0,maps:get(warmth,yonder_thermal:context(P,C,[Moved],#{},0,Now))).
