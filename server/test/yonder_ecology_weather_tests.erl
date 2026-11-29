-module(yonder_ecology_weather_tests).
-include_lib("eunit/include/eunit.hrl").

compact_exposure_and_retry_test()->
    A=yonder_ecology_weather:new(100000),?assertEqual(48,byte_size(A)),
    {ok,B}=yonder_ecology_weather:advance(A,100001,200),
    {ok,C}=yonder_ecology_weather:advance(B,100002,200),
    ?assertEqual({ok,C},yonder_ecology_weather:advance(C,100002,0)),
    ?assertEqual({error,time_reversed},yonder_ecology_weather:advance(C,99999,0)),
    ?assertEqual({ok,#{minutes=>2,observed_minutes=>2,baseline_minutes=>0,
        rain_units=>300,dry_observed_minutes=>0}},yonder_ecology_weather:exposure(A,C,80)),
    ?assertEqual({error,weather_history_reset},yonder_ecology_weather:exposure(C,A,80)).

offline_year_is_baseline_not_rain_replay_test()->
    A=yonder_ecology_weather:new(100000),
    {ok,Wet}=yonder_ecology_weather:advance(A,100001,255),
    Later=100001+365*1440,
    ?assertEqual({ok,90},yonder_ecology_weather:moisture(Wet,Later,90,20)),
    {ok,Restarted}=yonder_ecology_weather:advance(Wet,Later,0),
    ?assertEqual(48,byte_size(Restarted)),
    {ok,#{minutes:=525600,observed_minutes:=0,baseline_minutes:=525600,
          rain_units:=42048000,dry_observed_minutes:=0}}=yonder_ecology_weather:exposure(Wet,Restarted,80),
    ?assertEqual({ok,90},yonder_ecology_weather:moisture(Restarted,Later,90,20)).

rain_drainage_and_clear_weather_test()->
    Start=100000,A=yonder_ecology_weather:new(Start),
    Rain=lists:foldl(fun(N,S)->{ok,R}=yonder_ecology_weather:advance(S,Start+N,255),R end,A,lists:seq(1,360)),
    {ok,Damp}=yonder_ecology_weather:moisture(Rain,Start+360,100,0),
    {ok,Drained}=yonder_ecology_weather:moisture(Rain,Start+360,100,255),
    ?assert(Damp>170),?assertEqual(100,Drained),
    Clear=lists:foldl(fun(N,S)->{ok,R}=yonder_ecology_weather:advance(S,Start+N,0),R end,A,lists:seq(1,4320)),
    {ok,Dry}=yonder_ecology_weather:moisture(Clear,Start+4320,100,0),
    ?assert(Dry>=74 andalso Dry=<75),
    ?assertEqual({ok,100},yonder_ecology_weather:moisture(Clear,Start+4323,100,0)).

invalid_summary_and_counter_reset_test()->
    A=yonder_ecology_weather:new(100000),
    ?assert(yonder_ecology_weather:valid(A)),
    ?assertNot(yonder_ecology_weather:valid(<<A/binary,0>>)),
    <<_:8,Rest/binary>>=A,?assertNot(yonder_ecology_weather:valid(<<2,Rest/binary>>)),
    ?assertNot(yonder_ecology_weather:valid(<<1,0,0:16,1:32/little,2:64/little,0:256>>)),
    {ok,B}=yonder_ecology_weather:advance(A,100001,0),
    C=yonder_ecology_weather:new(100002),
    ?assertEqual({error,weather_history_reset},yonder_ecology_weather:exposure(B,C,80)).

bounded_grid_and_spatial_sampling_test()->
    Climate=#{width=>512,height=>256,temperature_override=>50.0,systems=>[
        #{kind=>rain,x=>32.0,y=>16.0,radius=>20.0,intensity=>255,vx=>0.0,vy=>0.0}]},
    Rain=yonder_ecology_weather:sample(Climate),
    ?assertEqual(64,byte_size(Rain)),?assertEqual(255,binary:at(Rain,0)),
    ?assertEqual(0,binary:at(Rain,63)),
    {ok,A}=yonder_ecology_weather:advance_grid(none,100000,Rain),
    {ok,B}=yonder_ecology_weather:advance_grid(A,100001,Rain),
    ?assertEqual(3080,byte_size(B)),
    {ok,Wet}=yonder_ecology_weather:region(B,512,256,0,0),
    {ok,Dry}=yonder_ecology_weather:region(B,512,256,511,255),
    ?assertEqual(48,binary:referenced_byte_size(Wet)),
    {ok,#{rain:=255,rain_units:=255}}=yonder_ecology_weather:decode(Wet),
    {ok,#{rain:=0,dry:=1}}=yonder_ecology_weather:decode(Dry),
    ?assertEqual({ok,B},yonder_ecology_weather:advance_grid(B,100001,<<0:512>>)),
    ?assertEqual({error,time_reversed},yonder_ecology_weather:advance_grid(B,99999,Rain)),
    ?assertMatch({error,_},yonder_ecology_weather:region(B,512,256,512,0)),
    <<Head:8/binary,_:8,Tail/binary>>=B,
    ?assertMatch({error,_},yonder_ecology_weather:advance_grid(<<Head/binary,2,Tail/binary>>,100002,Rain)).

compacted_deferred_observations_and_restart_test()->
    Origin=100000,Rain= << <<255>> || _<-lists:seq(1,64) >>,
    {ok,Old}=yonder_ecology_weather:advance_grid(none,Origin-10,<<0:512>>),
    {ok,Base}=yonder_ecology_weather:baseline_grid(Old,Origin),
    {ok,Initial}=yonder_ecology_weather:advance_grid(none,Origin,Rain),
    Observed=lists:foldl(fun(N,S)->
        {ok,Next}=yonder_ecology_weather:advance_grid(S,Origin+N,
            case N=<60 of true->Rain;false-> <<0:512>> end),Next
    end,Initial,lists:seq(1,120)),
    ?assertEqual(3080,byte_size(Observed)),
    {ok,Merged}=yonder_ecology_weather:merge_grid(Base,Observed),
    ?assertEqual({ok,Merged},yonder_ecology_weather:merge_grid(Base,Observed)),
    {ok,Cell}=yonder_ecology_weather:region(Merged,512,256,0,0),
    {ok,#{observed:=120,rain_units:=15428,dry:=59,baseline:=10}}=yonder_ecology_weather:decode(Cell),
    %% Passing the persisted result as a fresh origin would double exposure;
    %% reject that mistake rather than silently adding an already committed run.
    ?assertEqual({error,invalid_weather_origin},yonder_ecology_weather:merge_grid(Merged,Observed)),
    {ok,Offline}=yonder_ecology_weather:advance_grid(Observed,Origin+1560,<<0:512>>),
    {ok,WithGap}=yonder_ecology_weather:merge_grid(Base,Offline),
    {ok,GapCell}=yonder_ecology_weather:region(WithGap,512,256,0,0),
    {ok,#{observed:=120,baseline:=1450,wet:=0,dryness:=0}}=yonder_ecology_weather:decode(GapCell),
    %% A restarted sampler keeps durable exposure and accounts only for the
    %% actual offline gap; its future totals have a new, explicit origin.
    {ok,RestartBase}=yonder_ecology_weather:baseline_grid(WithGap,Origin+2000),
    {ok,RestartInitial}=yonder_ecology_weather:advance_grid(none,Origin+2000,Rain),
    {ok,RestartObserved}=yonder_ecology_weather:advance_grid(RestartInitial,Origin+2001,Rain),
    {ok,Restarted}=yonder_ecology_weather:merge_grid(RestartBase,RestartObserved),
    {ok,RestartCell}=yonder_ecology_weather:region(Restarted,512,256,0,0),
    {ok,#{observed:=121,baseline:=1890,rain_units:=15683}}=yonder_ecology_weather:decode(RestartCell).
