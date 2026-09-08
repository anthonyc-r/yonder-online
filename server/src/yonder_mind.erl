-module(yonder_mind).
-export([capacity/1, gain/1]).

%% Waiting actions, in addition to the action currently running.
capacity(Player) ->
    Mind = maps:get(mind, maps:get(skills, Player, #{}), 1.0),
    min(10, max(1, 1 + trunc(max(0.0, Mind) * 9 / 100))).

%% Exponential effort curve: about 6,550 attempts to 30 and 769,000
%% to 100. At 500 attempts/day that is 13 days and 4.2 years.
%% Award only in the committed outcome of a valid crafting attempt.
gain(Player) ->
    Skills = maps:get(skills, Player),
    Mind = maps:get(mind, Skills, 1.0),
    Next = min(100.0, Mind + 0.015 * math:exp(-Mind / 15.0)),
    Player#{skills => Skills#{mind => Next}}.
