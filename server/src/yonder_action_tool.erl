-module(yonder_action_tool).
-export([with/3,selection/1,available/3]).

%% Actions retain the item chosen at admission. Scope that selection to the
%% synchronous validation/planning call, leaving the player's visible activation
%% and the economic before/after snapshots untouched.
with(P,Tool,Fun)->
    Key=key(P),Previous=get(Key),put(Key,Tool),
    try Fun()
    after case Previous of undefined->erase(Key);_->put(Key,Previous) end end.

selection(P)->case get(key(P)) of undefined->current;Tool->Tool end.
key(P)->{?MODULE,maps:get(id,P,maps:get(username,P,undefined))}.

available(_,_,none)->true;
available(W,P,{water,_}=Tool)->
    with(P,Tool,fun()->yonder_water:selected(W,P)=/=none end);
available(_,P,Tool)->yonder_player:item_by_id(P,Tool)=/=none.
