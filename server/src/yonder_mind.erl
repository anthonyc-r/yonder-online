-module(yonder_mind).
-export([capacity/1, gain/1, complete/1, complete/2]).

%% Waiting actions, in addition to the action currently running.
capacity(Player) ->
    Mind = maps:get(mind, maps:get(skills, Player, #{}), 1.0),
    min(100, max(1, floor(Mind))).

%% Exponential effort curve, scaled by the shared skill gain multiplier.
%% Award only in the committed outcome of a completed gameplay action.
gain(Player) ->
    Skills = maps:get(skills, Player),
    Mind = maps:get(mind, Skills, 1.0),
    Next = yonder_craft:gain_skill(Mind, 0.015 * math:exp(-Mind / 15.0)),
    Player#{skills => Skills#{mind => Next}}.

%% Admission, intermediate sips and background simulation are not completed
%% actions. The final plan carries its skill award into the same transaction.
complete(Plan,#{kind:=Kind}) when Kind=:=call;Kind=:=job;Kind=:=transfer -> complete(Plan);
complete(Plan,#{kind:=consume,mode:=complete})->complete(Plan);
complete(Plan,_)->Plan.

complete(#{continuation:=_}=Plan)->Plan;
complete(#{before:=Before,player:=After0}=Plan)->
    BeforeMind=maps:get(mind,maps:get(skills,Before),1.0),
    AfterMind=maps:get(mind,maps:get(skills,After0),1.0),
    %% Crafting already trains Mind in its pure result. Preserve that single
    %% award, and make re-preparing a retained transaction plan idempotent.
    After=case AfterMind>BeforeMind of true->After0;false->gain(After0) end,
    Messages=[case M of {Tag,_} when Tag=:=inventory;Tag=:=skills;Tag=:=player_condition->{Tag,After};_->M end
        ||M<-maps:get(messages,Plan,[])],
    Plan#{player=>After,messages=>case lists:keymember(skills,1,Messages) of
        true->Messages;false->Messages++[{skills,After}] end}.
