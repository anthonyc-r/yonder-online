-module(yonder_ecology_weather).
-export([new/1,advance/3,valid/1,decode/1,exposure/3,moisture/4,
         sample/1,advance_grid/3,region/5,baseline_grid/2,merge_grid/2]).

%% One fixed 48-byte summary per coarse weather region, not per terrain tile.
%% UTC minutes keep ecological time independent of the accelerated calendar.
%% Counters compact observed rainfall and baseline-only gaps without retaining
%% samples. Recent wet/dry response is a bounded fixed-point exponential filter.
%% Storage/admission and sampling belong to the caller; this module performs no
%% I/O and never changes physical terrain or water levels.
-define(SCALE,65536).
-define(MAX_TIME,16#ffffffff).
-define(WET_HALF_LIFE,360).
-define(DRY_HALF_LIFE,4320).

new(Now) when is_integer(Now),Now>0,Now=< ?MAX_TIME ->
    <<1,0,0:16,Now:32/little,0:320>>.

valid(Bin)->case decode(Bin) of {ok,_}->true;_->false end.
decode(<<1,Rain,0:16,At:32/little,Observed:64/little,RainUnits:64/little,
         Dry:64/little,Baseline:64/little,Wet:32/little,Dryness:32/little>>)
  when At>0,Observed+Baseline=<At,Dry=<Observed,RainUnits=<Observed*255,
       Wet=<255*?SCALE,Dryness=<255*?SCALE ->
    {ok,#{at=>At,rain=>Rain,observed=>Observed,rain_units=>RainUnits,
          dry=>Dry,baseline=>Baseline,wet=>Wet,dryness=>Dryness}};
decode(_)->{error,invalid_weather_summary}.

advance(Bin,Now,Rain) when is_integer(Now),Now>0,Now=< ?MAX_TIME,
                          is_integer(Rain),Rain>=0,Rain=<255 ->
    case decode(Bin) of
        {ok,#{at:=At}} when Now<At->{error,time_reversed};
        {ok,#{at:=Now}}->{ok,Bin}; %% Retrying a minute cannot double exposure.
        {ok,#{at:=At}=S}->
            Dt=Now-At,
            Next=case Dt=<2 of
                true->
                    %% Trapezoidal integration between neighbouring samples.
                    %% A long pause is never extrapolated as continuous rain.
                    Previous=maps:get(rain,S),Mean=(Previous+Rain)/2,
                    S#{observed=>maps:get(observed,S)+Dt,
                       rain_units=>maps:get(rain_units,S)+round(Mean*Dt),
                       dry=>maps:get(dry,S)+case Previous=:=0 andalso Rain=:=0 of true->Dt;false->0 end,
                       wet=>filter(maps:get(wet,S),Mean,Dt,?WET_HALF_LIFE),
                       dryness=>filter(maps:get(dryness,S),case Rain of 0->255;_->0 end,Dt,?DRY_HALF_LIFE)};
                false->
                    S#{baseline=>maps:get(baseline,S)+Dt,wet=>0,dryness=>0}
            end,
            {ok,encode(Next#{at=>Now,rain=>Rain})};
        Error->Error
    end.

%% Compute an interval from two compact observations. Baseline rainfall is
%% supplied by the generated climate of the consumer's tile/region. Missing
%% history therefore stays a mathematical baseline contribution, not a replay.
exposure(Before,After,BaselineRain) when is_integer(BaselineRain),BaselineRain>=0,BaselineRain=<255 ->
    case {decode(Before),decode(After)} of
        {{ok,A},{ok,B}}->
            At=maps:get(at,B)-maps:get(at,A),
            Observed=maps:get(observed,B)-maps:get(observed,A),
            Gaps=maps:get(baseline,B)-maps:get(baseline,A),
            Rain=maps:get(rain_units,B)-maps:get(rain_units,A),
            Dry=maps:get(dry,B)-maps:get(dry,A),
            case At>=0 andalso Observed>=0 andalso Gaps>=0 andalso Observed+Gaps=:=At
                 andalso Rain>=0 andalso Rain=<Observed*255 andalso Dry>=0 andalso Dry=<Observed of
                true->{ok,#{minutes=>At,observed_minutes=>Observed,baseline_minutes=>Gaps,
                    rain_units=>Rain+Gaps*BaselineRain,dry_observed_minutes=>Dry}};
                false->{error,weather_history_reset}
            end;
        _->{error,invalid_weather_summary}
    end.

%% Baseline is climatic soil moisture; drainage attenuates rain retention.
%% Recent clear weather can subtract at most 20% of the full moisture scale.
%% A stale summary represents downtime and returns the generated baseline.
%% This is moisture only: crop yield/harvest rules remain separate consumers.
moisture(Bin,Now,Baseline,Drainage) when is_integer(Now),is_integer(Baseline),Baseline>=0,Baseline=<255,
                                      is_integer(Drainage),Drainage>=0,Drainage=<255 ->
    case decode(Bin) of
        {ok,#{at:=At,wet:=Wet,dryness:=Dry}} when Now>=At,Now-At=<2 ->
            Gain=(255-Baseline)*(Wet/(?SCALE*255))*(1-Drainage/255),
            Loss=51*(Dry/(?SCALE*255)),
            {ok,max(0,min(255,round(Baseline+Gain-Loss)))};
        {ok,#{at:=At}} when Now>=At->{ok,Baseline};
        {ok,_}->{error,time_reversed};
        Error->Error
    end.

filter(Current,Target,Minutes,HalfLife)->
    round(Target*?SCALE+(Current-Target*?SCALE)*math:pow(0.5,Minutes/HalfLife)).
encode(#{at:=At,rain:=Rain,observed:=Observed,rain_units:=RainUnits,dry:=Dry,
         baseline:=Baseline,wet:=Wet,dryness:=Dryness})->
    <<1,Rain,0:16,At:32/little,Observed:64/little,RainUnits:64/little,
      Dry:64/little,Baseline:64/little,Wet:32/little,Dryness:32/little>>.

%% A fixed 8x8 regional grid costs 3,080 bytes even on a very large world.
%% Sampling at coarse cell centres is intentionally approximate. Immediate
%% player-facing rain checks can still use the existing local climate sample.
sample(#{width:=W,height:=H}=Climate) when W>0,H>0 ->
    << <<(round(255*maps:get(rain,yonder_climate:sample(Climate,(X+0.5)*W/8,(Y+0.5)*H/8))))>>
       || Y<-lists:seq(0,7),X<-lists:seq(0,7) >>.

advance_grid(none,Now,Rain) when is_integer(Now),Now>0,Now=< ?MAX_TIME,byte_size(Rain)=:=64 ->
    {ok,S}=decode(new(Now)),
    Cells= << <<(encode(S#{rain=>R}))/binary>> || <<R>> <= Rain >>,
    {ok,<<1,8,0:16,Now:32/little,Cells/binary>>};
advance_grid(<<1,8,0:16,At:32/little,Cells:3072/binary>>=Grid,Now,Rain)
  when is_integer(Now),Now>0,Now=< ?MAX_TIME,byte_size(Rain)=:=64 ->
    case lists:all(fun(C)->case decode(C) of {ok,#{at:=At}}->true;_->false end end,
                   [C||<<C:48/binary>> <= Cells]) of
        false->{error,invalid_weather_grid};
        true when Now<At->{error,time_reversed};
        true when Now=:=At->{ok,Grid};
        true->
            Next=iolist_to_binary([begin
                {ok,C}=advance(binary:part(Cells,I*48,48),Now,binary:at(Rain,I)),C
            end||I<-lists:seq(0,63)]),
            {ok,<<1,8,0:16,Now:32/little,Next/binary>>}
    end;
advance_grid(_,_,_)->{error,invalid_weather_grid}.

region(<<1,8,0:16,At:32/little,Cells:3072/binary>>,W,H,X,Y)
  when W>0,H>0,X>=0,Y>=0,X<W,Y<H ->
    Index=min(7,trunc(Y*8/H))*8+min(7,trunc(X*8/W)),
    Cell=binary:part(Cells,Index*48,48),
    case decode(Cell) of
        {ok,#{at:=At}}->{ok,binary:copy(Cell)}; %% Do not retain the parent grid.
        _->{error,invalid_weather_grid}
    end;
region(_,_,_,_,_)->{error,invalid_weather_grid}.

%% A sampler compacts its entire uptime into one grid even when storage is
%% throttled. Storage keeps the origin separately, so replacing a later total
%% is idempotent and never double-counts an ambiguously committed earlier job.
%% Only the gap before this sampler started is baseline-only time.
baseline_grid(none,Origin)->advance_grid(none,Origin,<<0:512>>);
baseline_grid(Grid,Origin)->
    case grid_cells(Grid) of
        {ok,At,Cells} when Origin>=At,Origin=< ?MAX_TIME ->
            Dt=Origin-At,
            Next=[S#{at=>Origin,baseline=>maps:get(baseline,S)+Dt,
                wet=>case Dt>2 of true->0;false->filter(maps:get(wet,S),0,Dt,?WET_HALF_LIFE) end,
                dryness=>case Dt>2 of true->0;false->filter(maps:get(dryness,S),0,Dt,?DRY_HALF_LIFE) end}
                || S<-Cells],
            {ok,encode_grid(Origin,Next)};
        {ok,_,_}->{error,time_reversed};
        Error->Error
    end.

merge_grid(Base,Observed)->
    case {grid_cells(Base),grid_cells(Observed)} of
        {{ok,Origin,Bs},{ok,At,Os}} when At>=Origin ->
            Dt=At-Origin,
            case lists:all(fun(S)->maps:get(observed,S)+maps:get(baseline,S)=:=Dt end,Os) of
                false->{error,invalid_weather_origin};
                true->
                    Merged=[begin
                        Totals=lists:foldl(fun(K,A)->A#{K=>maps:get(K,B)+maps:get(K,O)} end,
                            O,[observed,rain_units,dry,baseline]),
                        %% A real sampling gap has already reset the response
                        %% filter. Otherwise its linear carry can be combined
                        %% with the compact observed contribution exactly.
                        Carry=maps:get(baseline,O)=:=0,
                        Totals#{wet=>combine_filter(B,O,wet,Dt,?WET_HALF_LIFE,Carry),
                            dryness=>combine_filter(B,O,dryness,Dt,?DRY_HALF_LIFE,Carry)}
                    end || {B,O}<-lists:zip(Bs,Os)],
                    {ok,encode_grid(At,Merged)}
            end;
        {{ok,_,_},{ok,_,_}}->{error,time_reversed};
        _->{error,invalid_weather_grid}
    end.

combine_filter(B,O,K,Dt,HalfLife,Carry)->
    min(255*?SCALE,maps:get(K,O)+case Carry of
        true->filter(maps:get(K,B),0,Dt,HalfLife);false->0 end).
encode_grid(At,Cells)->
    Encoded=iolist_to_binary([encode(S)||S<-Cells]),
    <<1,8,0:16,At:32/little,Encoded/binary>>.
grid_cells(<<1,8,0:16,At:32/little,Cells:3072/binary>>)->
    Decoded=[decode(C)||<<C:48/binary>> <= Cells],
    case lists:all(fun({ok,#{at:=T}})->T=:=At;(_)->false end,Decoded) of
        true->{ok,At,[S||{ok,S}<-Decoded]};false->{error,invalid_weather_grid}
    end;
grid_cells(_)->{error,invalid_weather_grid}.
