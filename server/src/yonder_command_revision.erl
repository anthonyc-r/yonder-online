-module(yonder_command_revision).
-export([expected/3,advance/3]).

%% A command keeps its original wire revision and hash for reconnect replay.
%% Only local, committed aging updates may be crossed at admission. The actual
%% database claim still checks the current durable revision and owner fence.
expected(Revision,Floor,Current) when Revision>0,Revision>=Floor,Revision=<Current -> Current;
expected(Revision,_,_) -> Revision.

advance(Floor,Current,#{settled_inventory:=true,before:=Before,player:=After}) ->
    case references(Before)=:=references(After) of true->Floor; false->Current end;
advance(_,Current,_) -> Current.

%% Preserve every property except the decay clock and damage. In particular,
%% slots, selected tools, nested contents, item types, mass and skills must still
%% match. Disappearing or transforming items invalidate older commands.
references(Player) ->
    (maps:with([selected,selected_water,skills],Player))#{inventory=>[item(I) || I<-maps:get(inventory,Player,[])]}.
item(Item) ->
    Clean=maps:without([damage,last_decay_ms,decay_state],Item),
    case maps:find(contents,Clean) of
        {ok,Contents}->Clean#{contents=>[item(I) || I<-Contents]};
        error->Clean
    end.
