-module(yonder_debug).

-export([
    give/2, give/3, give/4,
    hurt/3, hurt/4,
    set_condition/3, set_speed/2,
    kill/1,
    set_hour/1,
    set_date/3, temperature/1, season/1, ice/2,
    set_moon/1,
    weather/1, weather/2, weather/3, weather/4
]).

-define(WEATHER_RADIUS, 48.0).
-define(WEATHER_INTENSITY, 180).

%% From `rebar3 shell` while the client is logged in:
%%   yonder_debug:give(alice, rock).
%%   yonder_debug:give(alice, rock, 40.0, 1.0).
%%   yonder_debug:give(alice, crude_knife).
%%   yonder_debug:give(alice, stew).
%%   yonder_debug:give(alice, stew, 1.0).
%%   yonder_debug:hurt(alice, right_arm, 20).
%%   yonder_debug:hurt(alice, left_leg, scratch, 2).
%%   yonder_debug:hurt(alice, left_leg, bite, 12).
%%   yonder_debug:hurt(alice, torso, water, 20).
%%   yonder_debug:set_condition(alice, hunger, 80).
%%   yonder_debug:set_condition(alice, temperature, 80).
%%   yonder_debug:set_speed(alice, 5).  %% 5x foot travel; 1 resets.
%%   yonder_debug:kill(alice).
%%
%% Quality defaults to 40. Weight defaults to the type's usual mass.
%% Eating food pulls malnutrition toward 100 minus quality.
%% If the player is online the client inventory updates immediately.
%%
%% Climate (visual). Intensity 1–255; 255 is whiteout / gale.
%% Player-centred: weather(User, Kind, RadiusInTiles, Intensity).
%% weather(User, Kind, RadiusInTiles) always uses intensity 180.
%% Calendar: years start at 0 CE; 8 months of 24 days, new moon on 1st/full on 13th.
%%   yonder_debug:set_hour(12).
%%   yonder_debug:set_hour(0).
%%   yonder_debug:set_moon(new).
%%   yonder_debug:set_moon(full).
%%   yonder_debug:set_date(1, 1, 13).
%%   yonder_debug:weather(rain).
%%   yonder_debug:weather(rain, 40).
%%   yonder_debug:weather(rain, 255).
%%   yonder_debug:weather(wind).
%%   yonder_debug:weather(alice, rain).
%%   yonder_debug:weather(alice, fog, 20).
%%   yonder_debug:weather(alice, rain, 48, 5).
%%   yonder_debug:weather(alice, rain, 48, 100).
%%   yonder_debug:weather(alice, wind, 40, 220).
%%   yonder_debug:weather(clear).
%%   yonder_debug:weather(natural).

give(User, Type) ->
    give(User, Type, 40.0, default).

give(User, Type, Quality) ->
    give(User, Type, Quality, default).

give(User, Type, Quality, Weight) ->
    T = type_of(Type),
    _ = yonder:item_type_id(T),
    W = case Weight of
        default -> yonder_item:default_weight(T);
        _ -> to_float(Weight)
    end,
    yonder_world:give(user_bin(User), T, to_float(Quality), W).

hurt(User, Part, Amount) ->
    yonder_world:hurt(user_bin(User), Part, to_float(Amount)).

hurt(User, Part, Type, Amount) ->
    yonder_world:hurt(user_bin(User), Part, Type, to_float(Amount)).

set_condition(User, Key, Value) ->
    yonder_world:set_condition(user_bin(User), Key, to_float(Value)).

%% Online-only, for this login. Region crossings preserve the override.
set_speed(User, Multiplier) ->
    yonder_world:set_speed(user_bin(User), Multiplier).

kill(User) ->
    yonder_world:kill(user_bin(User)).

%% yonder_debug:set_hour(12).  %% noon
%% yonder_debug:set_hour(0).   %% midnight
%% yonder_debug:set_hour(18).  %% dusk
set_hour(Hour) ->
    yonder_world:set_hour(to_float(Hour)).

%% yonder_debug:set_date(1, 1, 13).  %% year, month 1–8, day 1–24 (full moon)
set_date(Year, Month, Day) ->
    yonder_world:set_date(Year, Month, Day).

%% yonder_debug:set_moon(new | full | first_quarter | last_quarter).
%% yonder_debug:set_moon(0.0).  %% 0 new, 0.5 full
set_moon(Spec) ->
    yonder_world:set_moon(moon_spec(Spec)).

%% Map-wide: rain | fog | wind | clear | natural.
weather(Kind) ->
    case weather_kind(Kind) of
        {error, Reason} -> {error, Reason};
        K -> yonder_world:set_weather(K, ?WEATHER_INTENSITY)
    end.

%% weather(rain, 255) map-wide intensity, or weather(alice, rain) local cell.
weather(A, B) when is_number(B) ->
    case weather_kind(A) of
        {error, Reason} -> {error, Reason};
        clear -> yonder_world:set_weather(clear);
        natural -> yonder_world:set_weather(natural);
        K -> yonder_world:set_weather(K, B)
    end;
weather(User, Kind) ->
    weather(User, Kind, ?WEATHER_RADIUS, ?WEATHER_INTENSITY).

%% The third argument controls area, not strength. Use /4 to set intensity.
weather(User, Kind, Radius) ->
    weather(User, Kind, Radius, ?WEATHER_INTENSITY).

weather(User, Kind, Radius, Intensity) ->
    case weather_kind(Kind) of
        {error, Reason} ->
            {error, Reason};
        clear ->
            yonder_world:set_weather(clear);
        natural ->
            yonder_world:set_weather(natural);
        K ->
            yonder_world:put_weather(
                user_bin(User), K, to_float(Radius), Intensity
            )
    end.

user_bin(U) when is_atom(U) -> atom_to_binary(U, utf8);
user_bin(U) when is_binary(U) -> U;
user_bin(U) -> iolist_to_binary(U).

type_of(T) when is_atom(T) -> T;
type_of(T) when is_list(T) -> list_to_existing_atom(T);
type_of(T) when is_binary(T) -> binary_to_existing_atom(T, utf8).

weather_kind(K) ->
    try type_of(K) of
        rain -> rain;
        snow -> snow;
        fog -> fog;
        wind -> wind;
        clear -> clear;
        natural -> natural;
        _ -> {error, unknown_weather}
    catch
        _:_ -> {error, unknown_weather}
    end.

moon_spec(S) when is_float(S); is_integer(S) -> S;
moon_spec(S) -> type_of(S).

to_float(V) when is_integer(V) -> float(V);
to_float(V) when is_float(V) -> V.

%% Operator overrides use the existing climate broadcast path. Temperature is 0--100.
temperature(natural)->yonder_router:set_climate(maps:remove(temperature_override,yonder_router:climate()));
temperature(T) when is_number(T),T>=0,T=<100->yonder_router:set_climate((yonder_router:climate())#{temperature_override=>float(T)}).
season(spring)->set_date(0,1,13);
season(summer)->set_date(0,3,13);
season(autumn)->set_date(0,5,13);
season(winter)->set_date(0,7,13).
ice(X,Y)->yonder_environment_cache:cell(X,Y).
