-module(yonder_craft).

-export([
    roll_quality/1,
    roll_quality/2,
    tick_skill/1,
    craft_wall/1,
    knap_knife/2,
    wall_stick_count/0,
    forage_find/0
]).

-define(SKILL_CAP, 100.0).
-define(QL_MIN, 1.0).
-define(QL_MAX, 100.0).
-define(WALL_STICKS, 5).

wall_stick_count() -> ?WALL_STICKS.

roll_quality(Skill) ->
    roll_quality(Skill, 100.0).

roll_quality(Skill, MaterialAvg) ->
    Base = min(MaterialAvg, Skill),
    Factor = 0.70 + rand:uniform() * 0.30,
    clamp(Base * Factor, ?QL_MIN, ?QL_MAX).

tick_skill(Skill) when Skill >= ?SKILL_CAP ->
    ?SKILL_CAP;
tick_skill(Skill) ->
    Gain = 0.15 * (1.0 - Skill / ?SKILL_CAP) + 0.01,
    min(?SKILL_CAP, Skill + Gain).

%% Consumes 5 sticks (lowest quality first). Returns
%% {ok, WallQl, RemainingInv, NewCarpentry} | {error, Reason}.
craft_wall(#{inventory := Inv, skills := Skills}) ->
    Sticks = [I || I <- Inv, maps:get(type, I) =:= stick],
    case length(Sticks) >= ?WALL_STICKS of
        false ->
            {error, <<"Need 5 sticks to craft a wooden wall">>};
        true ->
            Sorted = lists:sort(
                fun(A, B) -> maps:get(quality, A) =< maps:get(quality, B) end,
                Sticks
            ),
            {Used, _KeepSticks} = lists:split(?WALL_STICKS, Sorted),
            UsedIds = [maps:get(id, I) || I <- Used],
            Remaining = [I || I <- Inv, not lists:member(maps:get(id, I), UsedIds)],
            AvgQl = lists:sum([maps:get(quality, I) || I <- Used]) / ?WALL_STICKS,
            WallW = lists:sum([yonder_item:weight(I) || I <- Used]),
            Carp0 = maps:get(carpentry, Skills),
            WallQl = roll_quality(Carp0, AvgQl),
            Carp1 = tick_skill(Carp0),
            {ok, WallQl, Remaining, Carp1, WallW}
    end.

clamp(V, Lo, Hi) ->
    max(Lo, min(Hi, V)).

%% 50% stick, 20% rock, 30% nothing.
forage_find() ->
    case rand:uniform(100) of
        N when N =< 50 -> stick;
        N when N =< 70 -> rock;
        _ -> empty
    end.

%% Use an activated rock on another inventory rock.
%% {ok, KnifeQl, NewForaging} | {error, Reason}.
knap_knife(Player, TargetId) ->
    case yonder_player:selected_item(Player) of
        {ok, #{id := ToolId, type := rock} = Tool} when ToolId =/= TargetId ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, #{type := rock} = Target} ->
                    Skills = maps:get(skills, Player),
                    Forage0 = maps:get(foraging, Skills, 1.0),
                    AvgQl = (maps:get(quality, Tool) + maps:get(quality, Target)) / 2.0,
                    Ql = roll_quality(Forage0, AvgQl),
                    {ok, Ql, tick_skill(Forage0)};
                _ ->
                    {error, <<"Need a rock to work">>}
            end;
        {ok, #{type := rock}} ->
            {error, <<"Need another rock">>};
        _ ->
            {error, <<"Activate a rock first">>}
    end.
