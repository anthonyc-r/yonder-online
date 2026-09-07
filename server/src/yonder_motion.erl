-module(yonder_motion).

%% A bounded slot per authenticated player, tied to the world instance's ETS
%% identifier. Destroying the world destroys its slots; old sessions can never
%% write through a registered name to a replacement world's player IDs.
-export([new/0, submit/8, remove/2, newer/2, step_seconds/4]).

new() -> ets:new(?MODULE, [set, public, {write_concurrency, true}]).

submit(Table, Id, Session, Seq, Yaw, Fwd, Strafe, ReceivedUs) ->
    try ets:insert(Table, {Id, Session, Seq, Yaw, Fwd, Strafe, ReceivedUs}) of
        true -> ok
    catch error:badarg -> {error, world_stopped}
    end.

remove(Table, Id) -> ets:delete(Table, Id).

%% Fresh packets change the held intent, not the clock. Otherwise a high packet
%% rate would shorten every step to the age of the newest packet.
step_seconds(WasMoving, Start, Now, Received) ->
    From = case WasMoving of true -> Start; false -> max(Start, Received) end,
    max(0, min(Now, Received+250000)-From)/1000000.

newer(Seq, none) when is_integer(Seq), Seq >= 0, Seq =< 16#ffffffff -> true;
newer(Seq, Previous) when is_integer(Seq), Seq >= 0, Seq =< 16#ffffffff,
                          is_integer(Previous), Previous >= 0, Previous =< 16#ffffffff ->
    Delta = (Seq - Previous) band 16#ffffffff,
    Delta > 0 andalso Delta < 16#80000000;
newer(_, _) -> false.
