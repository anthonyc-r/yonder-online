-module(yonder_playtime).
-export([start/2,stop/2,settle/2,total/1,total/2,retain_clock/2]).

%% Only the accumulated duration is persisted. Monotonic session timestamps
%% never survive a restart, so offline time cannot consume beginner protection.
%% Older characters start from zero because no historical playtime was stored.
start(P,Now)->(stop(P,Now))#{playtime_started_ms=>Now}.
stop(P,Now)->maps:remove(playtime_started_ms,P#{playtime_ms=>total(P,Now)}).
settle(P,Now)->case maps:is_key(playtime_started_ms,P) of
    true->start(P,Now);false->stop(P,Now) end.
total(P)->total(P,erlang:monotonic_time(millisecond)).
total(P,Now)->maps:get(playtime_ms,P,0)+case maps:find(playtime_started_ms,P) of
    {ok,Started}->max(0,Now-Started);error->0 end.

%% A disconnect can stop the session while an earlier death plan is saving.
%% Publishing that plan must keep the current clock's stopped/running state.
retain_clock(Current,After)->maps:merge(maps:without([playtime_ms,playtime_started_ms],After),
    maps:with([playtime_ms,playtime_started_ms],Current)).
