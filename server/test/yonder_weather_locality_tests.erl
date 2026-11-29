-module(yonder_weather_locality_tests).
-include_lib("eunit/include/eunit.hrl").

%% A 4096-tile world is 16.384 km wide. The old 2662-tile radius blanketed
%% almost this entire grid whenever several regional regimes chose rain.
natural_rain_leaves_dry_ground_test()->
    Now=1780000000000,
    WetCounts=[begin
        C=yonder_climate:at(yonder_climate:new(4096,4096,Seed),Now+Hour*3600000),
        Systems=maps:get(systems,C),
        ?assertEqual(8,length(Systems)),
        [?assert(maps:get(radius,S)=<4096/4*0.7)||S<-Systems],
        Wet=length([wet||Y<-lists:seq(64,4095,128),X<-lists:seq(64,4095,128),
            maps:get(rain,yonder_climate:sample(Systems,X,Y))>0.01]),
        ?assert(Wet<768),
        Wet
    end||Seed<-[0,1,42,987654],Hour<-[0,6,24,72,143]],
    ?assert(lists:max(WetCounts)>30).

%% Movement is reconstructed from time/seed, including after server restart;
%% it must not depend on the number of climate ticks or on player movement.
drifting_fronts_are_deterministic_test()->
    Now=1780000000000,C=yonder_climate:new(4096,4096,42),
    At=yonder_climate:at(C,Now),Later=yonder_climate:at(C,Now+1800000),
    Restart=yonder_climate:at(yonder_climate:new(4096,4096,42),Now+1800000),
    ?assertEqual(maps:get(systems,Later),maps:get(systems,Restart)),
    Positions=fun(State)->[{maps:get(x,S),maps:get(y,S)}||S<-maps:get(systems,State)] end,
    ?assertNotEqual(Positions(At),Positions(Later)),
    [?assert(abs(maps:get(x,A)-maps:get(x,B))<2.0 andalso
             abs(maps:get(y,A)-maps:get(y,B))<2.0)
     ||{A,B}<-lists:zip(maps:get(systems,At),maps:get(systems,yonder_climate:at(C,Now+5000)))].

front_bounds_on_rectangular_and_large_worlds_test()->
    [begin
        C=yonder_climate:at(yonder_climate:new(W,H,Seed),1780000000000),
        {Columns,Rows}=case W>=H of true->{4,2};false->{2,4} end,
        MaxRadius=max(1.0,min(W/Columns,H/Rows)*0.7),
        [begin
            ?assert(maps:get(x,S)>=0 andalso maps:get(x,S)<W),
            ?assert(maps:get(y,S)>=0 andalso maps:get(y,S)<H),
            ?assert(maps:get(radius,S)>=1.0 andalso maps:get(radius,S)=<MaxRadius)
        end||S<-maps:get(systems,C)]
    end||{W,H}<-[{32,32},{64,1024},{1024,64},{4096,4096},{65535,65535}],Seed<-[0,42]].

explicit_weather_overrides_remain_global_or_local_test()->
    C=yonder_climate:new(4096,4096,42),
    Rain=yonder_climate:set_weather(C,rain,255),
    [?assert(maps:get(rain,yonder_climate:sample(maps:get(systems,Rain),X,Y))>0.99)
     ||{X,Y}<-[{0,0},{2048,2048},{4095,4095}]],
    Local=yonder_climate:put_front(C,rain,100,100,16,255),
    ?assertEqual(1.0,maps:get(rain,yonder_climate:sample(maps:get(systems,Local),100,100))),
    ?assertEqual(0.0,maps:get(rain,yonder_climate:sample(maps:get(systems,Local),200,200))),
    ?assertEqual(maps:get(systems,Local),maps:get(systems,yonder_climate:at(Local,1780000000000))).
