-module(yonder_motion).

%% A bounded slot per authenticated player, tied to the world instance's ETS
%% identifier. Destroying the world destroys its slots; old sessions can never
%% write through a registered name to a replacement world's player IDs.
-export([new/0, submit/8, submit/9, remove/2, newer/2, step_seconds/4, resident_chunks/4]).

new() -> ets:new(?MODULE, [set, public, {write_concurrency, true}]).

submit(Table, Id, Session, Seq, Yaw, Fwd, Strafe, ReceivedUs) ->
    submit(Table,Id,Session,Seq,Yaw,Fwd,Strafe,0,ReceivedUs).
submit(Table, Id, Session, Seq, Yaw, Fwd, Strafe, Vertical, ReceivedUs) ->
    try ets:insert(Table, {Id, Session, Seq, Yaw, Fwd, Strafe, Vertical, ReceivedUs}) of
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

%% A capped 100 ms surface step travels at most 1.5 tiles at the 60 m/s
%% terminal velocity. Four tiles cover that sweep, the tree query's adjacent
%% tile and bilinear height corners. Waiting on the entire 3x3 chunk halo can
%% otherwise freeze an actor for a mutation tens of tiles outside its reach.
%% Callers retain their larger halo for vessels and unusually fast settings.
resident_chunks(X,Y,W,H)->
    [{Cx,Cy} || Cx<-lists:seq(max(0,floor(X-4)) div 32,min(W-1,floor(X+4)) div 32),
        Cy<-lists:seq(max(0,floor(Y-4)) div 32,min(H-1,floor(Y+4)) div 32)].
