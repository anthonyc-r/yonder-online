-module(yonder_climate).

-export([
    day_length_ms/0,
    tick_ms/0,
    days_per_month/0,
    months_per_year/0,
    new/2,
    tick/2,
    msg/1,
    calendar_day/1,
    calendar/1,
    moon_phase/1,
    moon_illumination/1,
    set_hour/2,
    set_date/4,
    set_moon/2,
    set_weather/2,
    set_weather/3,
    put_front/5,
    put_front/6,
    sample/3,
    ambient_temperature/3,
    kind_id/1,
    kind_from_id/1
]).

%% One game day is 24 real minutes: 1 real minute = 1 game hour.
-define(DAY_MS, 1440000).
-define(TICK_MS, 5000).
-define(MAX_SYSTEMS, 6).
-define(MAX_WIRE, 16).
%% 2025-01-01 00:00:00 UTC. Divides evenly by DAY_MS, so midnight lines up.
-define(EPOCH_MS, 1735689600000).
-define(DAYS_PER_MONTH, 24).
-define(MONTHS_PER_YEAR, 8).
-define(DAYS_PER_YEAR, 192).
%% Air temperature on the same 0–100 scale as player temperature.
%% Comfort 50 at 09:00/21:00; peak ~65 at 15:00; trough ~35 at 03:00.
-define(TEMP_COMFORT, 50.0).
-define(TEMP_DIURNAL, 15.0).
-define(TEMP_RAIN_COOL, 22.0).
-define(TEMP_WIND_COOL, 12.0).
-define(TEMP_FOG_COOL, 6.0).

day_length_ms() ->
    ?DAY_MS.

tick_ms() ->
    ?TICK_MS.

days_per_month() ->
    ?DAYS_PER_MONTH.

months_per_year() ->
    ?MONTHS_PER_YEAR.

new(W, H) ->
    #{
        width => W,
        height => H,
        offset_ms => 0,
        locked => false,
        systems => spawn_many(W, H, 3 + rand:uniform(3))
    }.

tick(#{locked := true} = Clim, _DtMs) ->
    Clim;
tick(Clim, DtMs) ->
    Dt = DtMs / 1000.0,
    W = maps:get(width, Clim),
    H = maps:get(height, Clim),
    Systems = [advance(S, Dt, W, H) || S <- maps:get(systems, Clim)],
    Systems1 = maybe_replace(Systems, W, H),
    Clim#{systems := Systems1}.

msg(Clim) ->
    {climate, #{
        time_of_day_ms => time_of_day_ms(Clim),
        day_length_ms => ?DAY_MS,
        calendar_day => calendar_day(Clim),
        systems => lists:sublist(maps:get(systems, Clim), ?MAX_WIRE)
    }}.

calendar_day(Clim) ->
    Abs = abs_ms(Clim),
    max(0, (Abs - ?EPOCH_MS) div ?DAY_MS).

%% {Year, Month, DayOfMonth, Phase} with Year/Month/Day 1-based.
%% Phase is 0.0 new moon … 0.5 full … approaching 1.0 new again.
calendar(Clim) ->
    split_day(calendar_day(Clim)).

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
    Y = max(1, to_int(Year)),
    M = max(1, min(?MONTHS_PER_YEAR, to_int(Month))),
    D = max(1, min(?DAYS_PER_MONTH, to_int(DayOfMonth))),
    Index = (Y - 1) * ?DAYS_PER_YEAR + (M - 1) * ?DAYS_PER_MONTH + (D - 1),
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
    (new(W, H))#{offset_ms := Off};
set_weather(Clim, Kind, Intensity) when Kind =:= rain; Kind =:= fog; Kind =:= wind ->
    W = float(maps:get(width, Clim)),
    H = float(maps:get(height, Clim)),
    R = math:sqrt(W * W + H * H),
    put_front(Clim, Kind, W * 0.5, H * 0.5, R, Intensity).

%% Stationary cell for testing. Locks random fronts so the 5 s tick
%% does not replace it. Intensity 1–255.
put_front(Clim, Kind, X, Y, Radius) ->
    put_front(Clim, Kind, X, Y, Radius, 180).

put_front(Clim, Kind, X, Y, Radius, Intensity)
  when Kind =:= rain; Kind =:= fog; Kind =:= wind ->
    R = clamp(float(Radius), 8.0, 200.0),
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

sample(Clim, X, Y) when is_map(Clim) ->
    sample(maps:get(systems, Clim), X, Y);
sample(Systems, X, Y) when is_list(Systems) ->
    lists:foldl(
        fun(S, Acc) ->
            W = weight(X - maps:get(x, S), Y - maps:get(y, S), maps:get(radius, S)),
            I = maps:get(intensity, S) / 255.0 * W,
            case maps:get(kind, S) of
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
        #{rain => 0.0, fog => 0.0, wind => 0.0, wx => 0.0, wy => 0.0},
        Systems
    ).

%% 0–100. Day/night sine plus rain/wind/fog at this point. O(weather systems).
ambient_temperature(Clim, X, Y) ->
    Sample = sample(Clim, X, Y),
    Hour = time_of_day_ms(Clim) / float(?DAY_MS) * 24.0,
    Diurnal = math:sin((Hour - 9.0) * math:pi() * 2.0 / 24.0),
    Cool = ?TEMP_RAIN_COOL * maps:get(rain, Sample, 0.0) +
        ?TEMP_WIND_COOL * maps:get(wind, Sample, 0.0) +
        ?TEMP_FOG_COOL * maps:get(fog, Sample, 0.0),
    T = ?TEMP_COMFORT + ?TEMP_DIURNAL * Diurnal - Cool,
    max(0.0, min(100.0, T)).

kind_id(rain) -> 1;
kind_id(fog) -> 2;
kind_id(wind) -> 3.

kind_from_id(1) -> rain;
kind_from_id(2) -> fog;
kind_from_id(3) -> wind;
kind_from_id(_) -> undefined.

time_of_day_ms(Clim) ->
    pos_rem(abs_ms(Clim), ?DAY_MS).

abs_ms(Clim) ->
    erlang:system_time(millisecond) + maps:get(offset_ms, Clim, 0).

set_abs(Clim, DayIndex, Tod) ->
    Abs = ?EPOCH_MS + max(0, DayIndex) * ?DAY_MS + pos_rem(Tod, ?DAY_MS),
    Clim#{offset_ms := Abs - erlang:system_time(millisecond)}.

split_day(DayIndex) when DayIndex < 0 ->
    split_day(0);
split_day(DayIndex) ->
    Year = DayIndex div ?DAYS_PER_YEAR + 1,
    InYear = DayIndex rem ?DAYS_PER_YEAR,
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

spawn_many(_W, _H, N) when N =< 0 ->
    [];
spawn_many(W, H, N) ->
    [spawn_one(W, H) || _ <- lists:seq(1, N)].

spawn_one(W, H) ->
    Kind = case rand:uniform(5) of
        1 -> fog;
        2 -> wind;
        3 -> wind;
        _ -> rain
    end,
    Ang = rand:uniform() * math:pi() * 2.0,
    Spd = case Kind of
        wind -> 1.6 + rand:uniform() * 2.4;
        _ -> 0.35 + rand:uniform() * 1.4
    end,
    #{
        kind => Kind,
        intensity => spawn_intensity(),
        x => rand:uniform() * float(W),
        y => rand:uniform() * float(H),
        radius => 28.0 + rand:uniform() * 70.0,
        vx => math:cos(Ang) * Spd,
        vy => math:sin(Ang) * Spd
    }.

spawn_intensity() ->
    case rand:uniform(8) of
        1 -> 28 + rand:uniform(50);
        2 -> 210 + rand:uniform(46);
        _ -> 70 + rand:uniform(110)
    end.

intensity_of(I) when is_integer(I) ->
    max(1, min(255, I));
intensity_of(I) when is_float(I) ->
    max(1, min(255, erlang:round(I))).

advance(S, Dt, W, H) ->
    X0 = maps:get(x, S) + maps:get(vx, S) * Dt,
    Y0 = maps:get(y, S) + maps:get(vy, S) * Dt,
    {X1, Vx} = bounce(X0, maps:get(vx, S), float(W)),
    {Y1, Vy} = bounce(Y0, maps:get(vy, S), float(H)),
    {Vx1, Vy1} = jitter(Vx, Vy),
    I0 = maps:get(intensity, S),
    I1 = max(20, min(255, I0 + rand:uniform(17) - 8)),
    S#{x := X1, y := Y1, vx := Vx1, vy := Vy1, intensity := I1}.

bounce(P, V, Max) ->
    case P of
        _ when P < 0.0 -> {-P, -V};
        _ when P > Max -> {Max - (P - Max), -V};
        _ -> {P, V}
    end.

jitter(Vx, Vy) ->
    J = 0.08,
    {Vx + (rand:uniform() - 0.5) * J, Vy + (rand:uniform() - 0.5) * J}.

maybe_replace(Systems, W, H) ->
    N = length(Systems),
    case {N < ?MAX_SYSTEMS, N > 1, rand:uniform(10)} of
        {true, _, 1} ->
            [spawn_one(W, H) | Systems];
        {_, true, 2} ->
            tl(Systems) ++ [spawn_one(W, H)];
        _ ->
            Systems
    end.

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
