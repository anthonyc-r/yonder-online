-module(yonder_climate).

-export([
    day_length_ms/0,
    tick_ms/0,
    days_per_month/0,
    months_per_year/0,
    new/2, new/3, at/2, baseline/1, temperature/5, snow_fraction/1, storm_speed/1,
    tick/2,
    msg/1,
    calendar_day/1,
    calendar/1,
    format_date/1,
    format_datetime/1,
    moon_phase/1,
    moon_illumination/1,
    set_hour/2,
    set_date/4,
    set_moon/2,
    set_weather/2,
    set_weather/3,
    put_front/5,
    put_front/6,
    sample/3, sample/4,
    ambient_temperature/3, with_temperature_clock/1,
    kind_id/1,
    kind_from_id/1
]).

%% One game day is 6 real hours: 4 game days per real day.
-define(DAY_MS, 21600000).
-define(TICK_MS, 5000).
-define(MAX_SYSTEMS, 6).
-define(MAX_WIRE, 16).
%% 1 Thaw, 0 CE starts at 2026-01-01 00:00:00 UTC.
-define(EPOCH_MS, 1767225600000).
-define(DAYS_PER_MONTH, 24).
-define(MONTHS_PER_YEAR, 8).
-define(DAYS_PER_YEAR, 192).
day_length_ms() ->
    ?DAY_MS.

tick_ms() ->
    ?TICK_MS.

days_per_month() ->
    ?DAYS_PER_MONTH.

months_per_year() ->
    ?MONTHS_PER_YEAR.

%% A world's durable identity seeds the weather schedule. No process RNG or
%% uptime participates, so all regions and restarts observe the same fronts.
new(W,H)->new(W,H,0).
new(W,H,Seed)->at(#{width=>W,height=>H,seed=>Seed,offset_ms=>0,locked=>false},erlang:system_time(millisecond)).
at(#{locked:=true}=C,Now)->C#{now_ms=>Now};
at(C,Now)->C#{now_ms=>Now,systems=>regimes(C,Now)}.
tick(C,_)->at(C,erlang:system_time(millisecond)).

%% Symmetric latitude, with 5% polar caps and a 5% equatorial belt.
baseline(Lat0)->
    Lat=clamp(Lat0,0.0,1.0),D=abs(Lat-0.5),
    if D>=0.45->8.0;D=<0.025->92.0;
       true->92.0-84.0*(D-0.025)/0.425 end.
temperature(Lat,Elevation,Day,Hour,Cooling)->
    D=abs(clamp(Lat,0.0,1.0)-0.5),
    Seasonal=18.0*math:sin(math:pi()*clamp((D-0.025)/0.425,0.0,1.0))*
        math:cos(2.0*math:pi()*(Day-60)/192.0)*case Lat<0.5 of true->1.0;false->-1.0 end,
    T=baseline(Lat)+Seasonal+5.0*math:sin((Hour-9)*math:pi()/12)-max(0.0,Elevation)*0.015-Cooling,
    %% Elevation may cool even the equator. Polar caps remain cold all year.
    clamp(T,0.0,100.0).
snow_fraction(T)->clamp((28.0-T)/6.0,0.0,1.0).
storm_speed(Snow)->1.0-0.3*clamp((Snow-0.7)/0.3,0.0,1.0).

%% Independent regional 48--96 hour regimes. Each six-day block contains
%% two regimes whose durations sum to six days; lookup is constant time.
%% A regime supplies a local, drifting cell, not a disc spanning most of the
%% map. Coordinates/radii are in four-metre tiles. Keep the same eight slots
%% (clear slots have zero intensity) and the existing client sampling formula.
regimes(C,Now)->
    W=maps:get(width,C),H=maps:get(height,C),Seed=maps:get(seed,C,0),
    {Columns,Rows}=case W>=H of true->{4,2};false->{2,4} end,
    CellW=W/Columns,CellH=H/Rows,
    Block=Now div 518400000,Start=Block*518400000,
    [begin
        Split=(48+erlang:phash2({Seed,Region,Block,duration},49))*3600000,
        Half=case Now-Start<Split of true->0;false->1 end,
        Age=case Half of 0->Now-Start;1->Now-Start-Split end,
        Length=case Half of 0->Split;1->518400000-Split end,
        R=erlang:phash2({Seed,Region,Block,Half},65536),
        {Kind,Active}=case R rem 8 of
            N when N<2->{rain,0}; % Clear, with no new wire kind.
            2->{fog,1};3->{wind,1};_->{rain,1}
        end,
        Fade=min(1.0,min(Age,Length-Age)/3600000),
        Phase=R*2.0*math:pi()/65536,
        Drift=2.0*math:pi()*Age/((6+R rem 7)*3600000),
        #{kind=>Kind,
          intensity=>Active*round((70+(R div 8) rem 186)*max(0.0,Fade)),
          x=>(Region rem Columns+0.5+0.42*math:sin(Drift+Phase))*CellW,
          y=>(Region div Columns+0.5+0.42*math:sin(Drift*0.73+Phase*1.7))*CellH,
          radius=>max(1.0,min(CellW,CellH)*(0.45+0.25*((R div 149) rem 256)/255)),
          vx=>3.0*math:cos(R*2.0*math:pi()/65536),vy=>3.0*math:sin(R*2.0*math:pi()/65536)}
     end||Region<-lists:seq(0,7)].

msg(Clim) ->
    {climate, #{
        time_of_day_ms => time_of_day_ms(Clim),
        day_length_ms => ?DAY_MS,
        calendar_day => calendar_day(Clim),
        world_height => maps:get(height,Clim),
        temperature_override => maps:get(temperature_override,Clim,-1.0),
        systems => lists:sublist(maps:get(systems, Clim), ?MAX_WIRE)
    }}.

calendar_day(Clim) ->
    Abs = abs_ms(Clim),
    max(0, timestamp_day(Abs)).

%% {Year, Month, DayOfMonth, Phase}: years start at 0 CE, months/days at 1.
%% Phase is 0.0 new moon … 0.5 full … approaching 1.0 new again.
calendar(Clim) ->
    split_day(calendar_day(Clim)).

%% Stored timestamps remain real milliseconds. Only player-facing dates use
%% this calendar, so old records, deadlines and decay keep their exact meaning.
format_date(Ms) ->
    {Year,Month,Day,_}=split_day(timestamp_day(Ms)),
    Name=lists:nth(Month,["Thaw","Seed","Highsun","Harvest","Ember","Frost","Deep","Turning"]),
    Era=case Year<0 of true->"BCE";false->"CE" end,
    iolist_to_binary(io_lib:format("~B ~s, ~B ~s",[Day,Name,abs(Year),Era])).

format_datetime(Ms) ->
    Minutes=pos_rem(Ms-?EPOCH_MS,?DAY_MS)*1440 div ?DAY_MS,
    iolist_to_binary(io_lib:format("~s ~2..0B:~2..0B",[format_date(Ms),Minutes div 60,Minutes rem 60])).

timestamp_day(Ms) ->
    Delta=Ms-?EPOCH_MS,
    (Delta-pos_rem(Delta,?DAY_MS)) div ?DAY_MS.

moon_phase(Clim) when is_map(Clim) ->
    {_, _, _, Phase} = calendar(Clim),
    Phase;
moon_phase(DayIndex) when is_integer(DayIndex) ->
    {_, _, _, Phase} = split_day(DayIndex),
    Phase.

%% 0 at new moon, 1 at full. Same curve the client uses for night light.
moon_illumination(Phase) when is_float(Phase) ->
    (1.0 - math:cos(Phase * math:pi() * 2.0)) * 0.5;
moon_illumination(Clim) when is_map(Clim) ->
    moon_illumination(moon_phase(Clim)).

set_hour(Clim, Hour) ->
    WantTod = erlang:floor(clamp(Hour, 0.0, 24.0) / 24.0 * ?DAY_MS),
    set_abs(Clim, calendar_day(Clim), WantTod).

set_date(Clim, Year, Month, DayOfMonth) ->
    Y = max(0, to_int(Year)),
    M = max(1, min(?MONTHS_PER_YEAR, to_int(Month))),
    D = max(1, min(?DAYS_PER_MONTH, to_int(DayOfMonth))),
    Index = Y * ?DAYS_PER_YEAR + (M - 1) * ?DAYS_PER_MONTH + (D - 1),
    set_abs(Clim, Index, time_of_day_ms(Clim)).

%% new | full | first_quarter | last_quarter | waxing_crescent | …
%% or a float 0.0–1.0 (0 = new, 0.5 = full). Keeps the current month.
set_moon(Clim, Spec) ->
    Phase = moon_spec(Spec),
    InMonth = erlang:round(Phase * ?DAYS_PER_MONTH) rem ?DAYS_PER_MONTH,
    {Y, M, _, _} = calendar(Clim),
    set_date(Clim, Y, M, InMonth + 1).

set_weather(Clim, Kind) ->
    set_weather(Clim, Kind, 180).

set_weather(Clim, clear, _Intensity) ->
    Clim#{systems := [], locked := true};
set_weather(Clim, natural, _Intensity) ->
    W = maps:get(width, Clim),
    H = maps:get(height, Clim),
    Off = maps:get(offset_ms, Clim, 0),
    (new(W, H, maps:get(seed,Clim,0)))#{offset_ms := Off};
set_weather(Clim, Kind, Intensity) when Kind =:= rain; Kind =:= fog; Kind =:= wind; Kind =:= snow ->
    W = float(maps:get(width, Clim)),
    H = float(maps:get(height, Clim)),
    R = math:sqrt(W * W + H * H),
    put_front(Clim, Kind, W * 0.5, H * 0.5, R, Intensity).

%% Stationary cell for testing. Locks random fronts so the 5 s tick
%% does not replace it. Intensity 1–255.
put_front(Clim, Kind, X, Y, Radius) ->
    put_front(Clim, Kind, X, Y, Radius, 180).

put_front(Clim, Kind, X, Y, Radius, Intensity)
  when Kind =:= rain; Kind =:= fog; Kind =:= wind; Kind =:= snow ->
    R = max(8.0,float(Radius)),
    {Vx, Vy} = case Kind of
        wind -> {2.4, 0.7};
        _ -> {0.0, 0.0}
    end,
    Clim#{
        locked := true,
        systems := [#{
            kind => Kind,
            intensity => intensity_of(Intensity),
            x => float(X),
            y => float(Y),
            radius => R,
            vx => Vx,
            vy => Vy
        }]
    }.

sample(Clim,X,Y) when is_map(Clim),not is_map_key(height,Clim)->sample(maps:get(systems,Clim),X,Y);
sample(Clim, X, Y) when is_map(Clim) -> sample(Clim,X,Y,0.0);
sample(Systems, X, Y) when is_list(Systems) ->
    lists:foldl(
        fun(S, Acc) ->
            W = weight(X - maps:get(x, S), Y - maps:get(y, S), maps:get(radius, S)),
            I = maps:get(intensity, S) / 255.0 * W,
            case maps:get(kind, S) of
                snow -> Acc#{snow:=min(1.0,maps:get(snow,Acc)+I)};
                rain ->
                    Acc#{
                        rain := min(1.0, maps:get(rain, Acc) + I),
                        fog := min(1.0, maps:get(fog, Acc) + I * 0.35),
                        wind := min(1.0, maps:get(wind, Acc) + I * 0.22),
                        wx := maps:get(wx, Acc) + maps:get(vx, S) * I,
                        wy := maps:get(wy, Acc) + maps:get(vy, S) * I
                    };
                fog ->
                    Acc#{fog := min(1.0, maps:get(fog, Acc) + I)};
                wind ->
                    Acc#{
                        wind := min(1.0, maps:get(wind, Acc) + I),
                        wx := maps:get(wx, Acc) + maps:get(vx, S) * I,
                        wy := maps:get(wy, Acc) + maps:get(vy, S) * I
                    };
                _ ->
                    Acc
            end
        end,
        #{rain => 0.0, snow=>0.0, fog => 0.0, wind => 0.0, wx => 0.0, wy => 0.0},
        Systems
    ).

sample(Clim,X,Y,Elevation)->
    Raw=sample(maps:get(systems,Clim),X,Y),
    F=snow_fraction(ambient_temperature(Clim,X,Y)-max(0.0,Elevation)*0.015),Rain=maps:get(rain,Raw),
    Raw#{rain:=Rain*(1-F),snow:=min(1.0,maps:get(snow,Raw)+Rain*F)}.

%% 0–100. Day/night sine plus rain/wind/fog at this point. O(weather systems).
ambient_temperature(#{temperature_override:=T},_,_)->T;
ambient_temperature(Clim, X, Y) ->
    {Rain,Fog,Wind}=temperature_sample(maps:get(systems,Clim),X,Y,0.0,0.0,0.0),
    Abs=case get({?MODULE,temperature_clock}) of undefined->maps:get(now_ms,Clim,erlang:system_time(millisecond));T0->T0 end,
    Hour = pos_rem(Abs+maps:get(offset_ms,Clim,0),?DAY_MS) / float(?DAY_MS) * 24.0,
    Day=max(0,timestamp_day(Abs+maps:get(offset_ms,Clim,0))),
    Cool=4.0*Rain+3.0*Wind+Fog,
    temperature(Y/max(1,maps:get(height,Clim)),0.0,Day,Hour,Cool).

%% A motion batch observes one real instant. Weather fields are still sampled
%% at each player's exact position; no spatial approximation or persistent cache.
with_temperature_clock(Fun)->
    Previous=put({?MODULE,temperature_clock},erlang:system_time(millisecond)),
    try Fun() after case Previous of undefined->erase({?MODULE,temperature_clock});_->put({?MODULE,temperature_clock},Previous) end end.
temperature_sample([],_,_,Rain,Fog,Wind)->{Rain,Fog,Wind};
temperature_sample([S|Rest],X,Y,Rain,Fog,Wind)->
    I=maps:get(intensity,S)/255.0*weight(X-maps:get(x,S),Y-maps:get(y,S),maps:get(radius,S)),
    case maps:get(kind,S) of
        rain->temperature_sample(Rest,X,Y,min(1.0,Rain+I),min(1.0,Fog+I*0.35),min(1.0,Wind+I*0.22));
        fog->temperature_sample(Rest,X,Y,Rain,min(1.0,Fog+I),Wind);
        wind->temperature_sample(Rest,X,Y,Rain,Fog,min(1.0,Wind+I));
        _->temperature_sample(Rest,X,Y,Rain,Fog,Wind)
    end.

kind_id(rain) -> 1;
kind_id(fog) -> 2;
kind_id(wind) -> 3;
kind_id(snow) -> 4.

kind_from_id(1) -> rain;
kind_from_id(2) -> fog;
kind_from_id(3) -> wind;
kind_from_id(4) -> snow;
kind_from_id(_) -> undefined.

time_of_day_ms(Clim) ->
    pos_rem(abs_ms(Clim), ?DAY_MS).

abs_ms(Clim) ->
    maps:get(now_ms,Clim,erlang:system_time(millisecond)) + maps:get(offset_ms, Clim, 0).

set_abs(Clim, DayIndex, Tod) ->
    Abs = ?EPOCH_MS + max(0, DayIndex) * ?DAY_MS + pos_rem(Tod, ?DAY_MS),
    Clim#{offset_ms := Abs - erlang:system_time(millisecond)}.

split_day(DayIndex) ->
    InYear = pos_rem(DayIndex,?DAYS_PER_YEAR),
    Year = (DayIndex-InYear) div ?DAYS_PER_YEAR,
    Month = InYear div ?DAYS_PER_MONTH + 1,
    Day = InYear rem ?DAYS_PER_MONTH + 1,
    Phase = (InYear rem ?DAYS_PER_MONTH) / ?DAYS_PER_MONTH,
    {Year, Month, Day, Phase}.

moon_spec(new) -> 0.0;
moon_spec(waxing_crescent) -> 0.125;
moon_spec(first_quarter) -> 0.25;
moon_spec(waxing_gibbous) -> 0.375;
moon_spec(full) -> 0.5;
moon_spec(waning_gibbous) -> 0.625;
moon_spec(last_quarter) -> 0.75;
moon_spec(waning_crescent) -> 0.875;
moon_spec(P) when is_number(P) ->
    X = float(P),
    case X of
        _ when X < 0.0 -> 0.0;
        _ when X > 1.0 -> 1.0;
        _ -> X
    end.

to_int(V) when is_integer(V) -> V;
to_int(V) when is_float(V) -> erlang:round(V).

intensity_of(I) when is_integer(I) ->
    max(1, min(255, I));
intensity_of(I) when is_float(I) ->
    max(1, min(255, erlang:round(I))).

weight(_Dx, _Dy, Radius) when Radius =< 0.0 ->
    0.0;
weight(Dx, Dy, Radius) ->
    D = math:sqrt(Dx * Dx + Dy * Dy),
    Inner = Radius * 0.55,
    if
        D >= Radius -> 0.0;
        D =< Inner -> 1.0;
        true -> 1.0 - (D - Inner) / (Radius - Inner)
    end.

pos_rem(A, M) ->
    R = A rem M,
    case R < 0 of
        true -> R + M;
        false -> R
    end.

clamp(V, Lo, _Hi) when V < Lo -> Lo;
clamp(V, _Lo, Hi) when V > Hi -> Hi;
clamp(V, _Lo, _Hi) -> V.
