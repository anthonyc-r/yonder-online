-module(yonder_climate).

-export([
    day_length_ms/0,
    tick_ms/0,
    new/2,
    tick/2,
    msg/1,
    set_hour/2,
    set_weather/2,
    set_weather/3,
    put_front/5,
    put_front/6,
    sample/3,
    kind_id/1,
    kind_from_id/1
]).

%% One game day is 24 real minutes: 1 real minute = 1 game hour.
-define(DAY_MS, 1440000).
-define(TICK_MS, 5000).
-define(MAX_SYSTEMS, 6).
-define(MAX_WIRE, 16).

day_length_ms() ->
    ?DAY_MS.

tick_ms() ->
    ?TICK_MS.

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
        systems => lists:sublist(maps:get(systems, Clim), ?MAX_WIRE)
    }}.

set_hour(Clim, Hour) ->
    Day = ?DAY_MS,
    Want = erlang:floor(clamp(Hour, 0.0, 24.0) / 24.0 * Day),
    Now = pos_rem(erlang:system_time(millisecond), Day),
    Clim#{offset_ms := Want - Now}.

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

kind_id(rain) -> 1;
kind_id(fog) -> 2;
kind_id(wind) -> 3.

kind_from_id(1) -> rain;
kind_from_id(2) -> fog;
kind_from_id(3) -> wind;
kind_from_id(_) -> undefined.

time_of_day_ms(#{offset_ms := Off}) ->
    pos_rem(erlang:system_time(millisecond) + Off, ?DAY_MS).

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
