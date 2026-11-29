-module(yonder_ecology_jobs).
-behaviour(gen_server).
-export([start_link/0,start_link/1,set_enabled/1,status/0]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).

%% Supervised server-wide worker. Natural succession is enabled by default;
%% the administrative pause switch preserves due work.
%% No page cache or per-chunk in-memory queue: only one pending bounded read.
start_link()->start_link((maps:get(context,yonder_router:boot()))#{publish=>true,enabled=>application:get_env(yonder,natural_succession,true)}).
start_link(Context)->gen_server:start_link({local,?MODULE},?MODULE,Context,[]).
set_enabled(Enabled) when is_boolean(Enabled)->gen_server:call(?MODULE,{enabled,Enabled}).
status()->gen_server:call(?MODULE,status).
init(Context)->
    Enabled=maps:get(enabled,Context,false),case Enabled of true->self()!tick;false->ok end,
    HasEcology=maps:get(ecology,Context,true),
    case maps:get(publish,Context,false) andalso HasEcology of true->self()!weather_tick;false->ok end,
    case maps:get(publish,Context,false) andalso HasEcology of true->self()!traffic_tick;false->ok end,
    {ok,#{context=>Context,enabled=>Enabled,ack=>none,tree_ack=>[],delivery=>none,pending=>none,timer=>none,failures=>0,capacity_wait=>none,
          weather_timer=>none,weather_pending=>none,weather_history=>none,weather_sent=>none,weather_legacy=>not HasEcology,
          traffic=>none,traffic_cursor=>none,traffic_turn=>true,traffic_scan=>false,traffic_timer=>none,
          starts=>0,completed=>0,reserved_bytes=>0}}.
handle_call({enabled,Enabled},_,S)->
    Next=S#{enabled=>Enabled},
    {reply,ok,case {Enabled,maps:get(pending,S)} of
        {true,none}->later(0,Next);{false,_}->later(0,Next);_->Next end};
handle_call(status,_,S)->
    Public=maps:without([context,timer,weather_timer,weather_history,weather_pending,weather_sent],S),
    {reply,Public#{weather_pending=>maps:get(weather_pending,S)=/=none},S};
handle_call(_,_,S)->{reply,{error,unknown},S}.
handle_cast(_,S)->{noreply,S}.
handle_info({ecology_capacity,Ref},#{capacity_wait:={_,Ref}}=S)->
    {noreply,later(0,S#{capacity_wait=>none})};
handle_info({ecology_capacity,_},S)->{noreply,S};
handle_info(traffic_tick,S)->
    Timer=erlang:send_after(60000,self(),traffic_tick),
    {noreply,later(0,S#{traffic_timer=>Timer,traffic_scan=>true,traffic_turn=>true})};
handle_info(weather_tick,#{weather_legacy:=false}=S)->
    Now=erlang:system_time(second) div 60,
    Rain=yonder_ecology_weather:sample(yonder_router:climate()),
    Timer=erlang:send_after(60000,self(),weather_tick),
    {Origin,Previous}=case maps:get(weather_history,S) of none->{Now,none};History->History end,
    %% Compact every observed minute independently of database admission.
    %% Retaining totals (not samples) has constant size during prolonged load.
    case yonder_ecology_weather:advance_grid(Previous,Now,Rain) of
        {error,time_reversed}->{noreply,S#{weather_timer=>Timer}};
        {ok,Grid}->
            Next=S#{weather_timer=>Timer,weather_pending=>{Origin,Grid},weather_history=>{Origin,Grid}},
            {noreply,case maps:get(pending,S) of none->later(0,Next);_->Next end}
    end;
handle_info(weather_tick,S)->{noreply,S#{weather_timer=>none}};
handle_info(tick,#{pending:=none,weather_pending:={Origin,Grid},context:=C}=S)->
    submit({ecology_weather,maps:get(world,C),maps:get(generation,C),Origin,Grid},S);
handle_info(tick,#{pending:=none,traffic:={{X,Y},Mask,At,Started},context:=C}=S)->
    submit({ecology_traffic,maps:get(world,C),maps:get(generation,C),X,Y,Mask,At,max(At,Started)},S);
handle_info(tick,#{pending:=none,delivery:=none,traffic_turn:=true,traffic_scan:=true}=S)->
    case yonder_road_traffic:take(maps:get(traffic_cursor,S),erlang:system_time(second) div 60) of
        {none,Cursor}->handle_info(tick,S#{traffic_cursor=>Cursor,traffic_turn=>false,traffic_scan=>Cursor=/=none});
        {Flight,Cursor}->handle_info(tick,S#{traffic=>Flight,traffic_cursor=>Cursor,traffic_turn=>false}) end;
handle_info(tick,#{pending:=none,delivery:=#{phase:=prepare_ready}=D}=S)->
    delivery(yonder_ecology_delivery:prepare(D),S#{timer=>none});
handle_info(tick,#{pending:=none,delivery:=#{phase:=retry}=D}=S)->
    delivery(yonder_ecology_delivery:retry(D),S#{timer=>none});
handle_info(tick,#{pending:=none,delivery:=#{phase:=read,notices:=Notices},context:=C}=S)->
    submit({ecology_tree_read,maps:get(world,C),maps:get(generation,C),Notices},S);
handle_info(tick,#{enabled:=true,pending:=none,delivery:=none,context:=C}=S)->
    Now=erlang:system_time(second) div 60,
    Q0=case maps:get(publish,C,false) of
        true->{ecology_cycle,maps:get(world,C),maps:get(generation,C),Now,#{surface=>maps:get(ack,S),trees=>maps:get(tree_ack,S)}};
        false->{ecology_work,maps:get(world,C),maps:get(generation,C),Now} end,
    submit(Q0,S);
handle_info(tick,S)->{noreply,later(250,S#{timer=>none,traffic_turn=>true})};
handle_info({yonder_db,Ref,{ok,#{traffic:=true,changed:=Count,input_bytes:=Bytes}}},#{pending:={Ref,_},traffic:=Flight}=S)->
    Remaining=case yonder_road_traffic:ack(Flight) of ok->none;busy->Flight end,
    yonder_metrics:add(ecology_traffic_jobs),yonder_metrics:add(ecology_traffic_tiles,Count),
    yonder_metrics:maximum(ecology_job_changed_tiles_max,Count),
    yonder_metrics:add(ecology_input_bytes,Bytes),yonder_metrics:maximum(ecology_job_input_bytes_max,Bytes),
    {noreply,later(yonder_db_pool:ecology_interval_ms(),(finished(S#{traffic=>Remaining}))#{traffic_turn=>false})};
handle_info({yonder_db,Ref,{ok,#{weather:=Weather,input_bytes:=Bytes}}},#{pending:={Ref,_}}=S)->
    yonder_metrics:add(ecology_weather_jobs),
    yonder_metrics:add(ecology_input_bytes,Bytes),
    yonder_metrics:maximum(ecology_job_input_bytes_max,Bytes),
    Pending=case {maps:get(weather_sent,S,none),maps:get(weather_pending,S)} of
        {Sent,Sent}->none;
        {none,_}->none;
        {_,Latest}->Latest
    end,
    Clean=finished(S#{weather_pending=>Pending,weather_sent=>none,weather_legacy=>Weather=:=legacy}),
    {noreply,later(yonder_db_pool:ecology_interval_ms(),Clean)};
handle_info({yonder_db,Ref,{ok,#{result:=Result,notices:=Notices,oldest_due:=Oldest}=Reply}},#{pending:={Ref,_}}=S)->
    At=case Oldest of none->0;_->Oldest*60000 end,
    yonder_metrics:gauge(ecology_oldest_due_ms,At),
    yonder_metrics:gauge(ecology_backlog_age_ms,case At of 0->0;_->max(0,erlang:system_time(millisecond)-At) end),
    Ack=case Notices of []->none;[{X,Y,R,Packet}]->
        case yonder_ecology_cache:publish({X,Y},R,Packet) of ok->{X,Y,R};_->none end end,
    record_result(Result),Clean=finished(S#{ack=>Ack,tree_ack=>[]}),
    case maps:get(tree_notices,Reply,[]) of
        []->{noreply,later(yonder_db_pool:ecology_interval_ms(),Clean)};
        Trees->delivery(yonder_ecology_delivery:start(maps:get(world,maps:get(context,S)),Trees),Clean)
    end;
handle_info({yonder_db,Ref,{ok,#{tree_rows:=Rows,tree_counts:=Counts,input_bytes:=Bytes}}},#{pending:={Ref,_},delivery:=D}=S)->
    yonder_metrics:add(ecology_input_bytes,Bytes),
    yonder_metrics:maximum(ecology_job_input_bytes_max,Bytes),
    delivery(yonder_ecology_delivery:rows(D#{tree_counts=>Counts},Rows),finished(S));
handle_info({yonder_db,Ref,{ok,Result}},#{pending:={Ref,_}}=S)->
    record_result(Result),{noreply,later(yonder_db_pool:ecology_interval_ms(),finished(S))};
handle_info({yonder_db,Ref,{error,{weather_rebase,<<1,8,0:16,At:32/little,Cells:3072/binary>>}}},#{pending:={Ref,_}}=S)->
    %% A restarted sampler may encounter a durable timestamp ahead of its
    %% origin after a clock correction. Never duplicate that interval or keep
    %% retrying an impossible origin forever. Resume at the durable boundary.
    Rain= << <<R>> || <<1,R,_:46/binary>> <= Cells >>,
    {ok,Empty}=yonder_ecology_weather:advance_grid(none,At,Rain),
    yonder_metrics:add(ecology_weather_clock_rebases),
    {noreply,later(250,finished(S#{weather_pending=>none,weather_sent=>none,weather_history=>{At,Empty}}))};
handle_info({yonder_db,Ref,{error,Reason}},#{pending:={Ref,M}}=S)->
    demonitor(M,[flush]),
    yonder_metrics:add(case Reason of lock_timeout->ecology_lock_timeouts;
        statement_timeout->ecology_statement_timeouts;busy->ecology_deferred;_->ecology_storage_failures end),
    Clean=S#{pending=>none,reserved_bytes=>0},
    {noreply,case Reason of busy->later(250,wait_for_capacity(retry_delivery(Clean)));_->backoff(Clean) end};
handle_info({'DOWN',M,process,_,_},#{pending:={_,M}}=S)->
    yonder_metrics:add(ecology_storage_failures),
    {noreply,backoff(S#{pending=>none,reserved_bytes=>0})};
handle_info(Message,#{delivery:=D}=S) when is_map(D)->delivery(yonder_ecology_delivery:handle(Message,D),S);
handle_info(_,S)->{noreply,S}.

submit(Q0,#{context:=C}=S)->
    Q=case maps:find(runtime_epoch,C) of {ok,E}->{runtime,E,Q0};error->Q0 end,
    %% One permanent 128 KiB cache-ledger reservation covers input, result and
    %% all delivery references (at most two trees and 32 owner stamps/monitors).
    Reserved=131072,
    case yonder_db_pool:submit_ecology(Q) of
        {ok,Pool,Ref}->
            yonder_metrics:maximum(ecology_reserved_bytes,Reserved),
            Ready=cancel_capacity_wait(S),
            {noreply,Ready#{pending=>{Ref,monitor(process,Pool)},timer=>none,
                weather_sent=>case Q0 of {ecology_weather,_,_,Origin,Grid}->{Origin,Grid};_->none end,
                starts=>maps:get(starts,S)+1,reserved_bytes=>Reserved}};
        {error,busy}->
            %% No transaction was admitted. Capacity notifications catch short
            %% safe gaps; four fallback polls/second recover lost pool state
            %% without inheriting the storage-error exponential backoff.
            yonder_metrics:add(ecology_deferred),{noreply,later(250,wait_for_capacity(retry_delivery(S)))};
        _->{noreply,backoff(S#{timer=>none})}
    end.
finished(#{pending:={_,M}}=S)->
    %% A successful read is not a completed publication. Keep contention backoff
    %% across stale-stamp retries until every recipient has applied the change.
    Failures=case maps:get(delivery,S) of none->0;_->maps:get(failures,S) end,
    demonitor(M,[flush]),S#{pending=>none,failures=>Failures,reserved_bytes=>0,traffic_turn=>true,completed=>maps:get(completed,S)+1}.
delivery({wait,D},S)->{noreply,S#{delivery=>D,reserved_bytes=>131072}};
%% Apply the storage start cooldown BEFORE asking owners for stamps. Holding
%% stamps during that delay guarantees retries in an actively changing chunk.
%% Match the global pacing interval so owner stamps are obtained only when a
%% fresh read can be admitted, not repeatedly invalidated during the cooldown.
delivery({prepare,D},S)->{noreply,later(yonder_db_pool:ecology_interval_ms(),S#{delivery=>D,reserved_bytes=>131072})};
delivery({read,D},#{pending:=Pending}=S) when Pending=/=none->
    %% Owner replies and pool replies have different senders. The pool can
    %% release its admission slot before this process receives a weather
    %% reply, so submit_ecology's global reservation cannot protect our local
    %% request reference. Keep it until consumed, then acquire fresh stamps.
    {noreply,S#{delivery=>D#{phase=>retry,stamps=>#{},pending=>#{}},reserved_bytes=>131072}};
delivery({read,#{notices:=Notices}=D},#{context:=C}=S)->
    submit({ecology_tree_read,maps:get(world,C),maps:get(generation,C),Notices},S#{delivery=>D,reserved_bytes=>131072});
delivery({retry,D},S)->
    yonder_ecology_delivery:stop(maps:get(delivery,S)),yonder_metrics:add(ecology_delivery_retries),
    Retry=case D of none->none;_->(maps:remove(tree_counts,D))#{phase=>retry,pending=>#{},stamps=>#{}} end,
    {noreply,backoff(S#{delivery=>Retry,reserved_bytes=>case Retry of none->0;_->131072 end})};
delivery({done,Notices},S)->
    yonder_router:end_tree_delivery(),
    yonder_metrics:gauge(ecology_delivery_started_ms,0),
    yonder_metrics:add(ecology_tree_deliveries,length(Notices)),
    {noreply,later(yonder_db_pool:ecology_interval_ms(),S#{delivery=>none,tree_ack=>Notices,reserved_bytes=>0,failures=>0})}.
record_result(Result)->
    case Result of
        idle->yonder_metrics:add(ecology_idle_jobs);
        #{deferred:=object_density_budget}->yonder_metrics:add(ecology_density_deferrals);
        #{changed:=Changed,transitions:=Transitions,evaluated:=Evaluated,input_bytes:=Bytes,oldest_due:=Oldest,packet:=Packet}->
            yonder_metrics:maximum(ecology_job_candidates_max,Evaluated),
            yonder_metrics:maximum(ecology_job_input_bytes_max,Bytes),
            yonder_metrics:maximum(ecology_job_changed_tiles_max,Changed),
            yonder_metrics:maximum(ecology_job_tree_births_max,maps:get(births,Result,0)),
            yonder_metrics:add(ecology_transitions,Transitions),
            yonder_metrics:add(ecology_tree_births,maps:get(births,Result,0)),
            yonder_metrics:add(ecology_tree_maturations,maps:get(maturations,Result,0)),
            yonder_metrics:add(ecology_tree_growth_updates,maps:get(growth_updates,Result,maps:get(maturations,Result,0))),
            yonder_metrics:add(ecology_changed_tiles,Changed),
            yonder_metrics:add(ecology_candidates,Evaluated),
            yonder_metrics:add(ecology_input_bytes,Bytes),
            yonder_metrics:maximum(ecology_oldest_processed_lateness_ms,max(0,erlang:system_time(millisecond)-Oldest*60000)),
            yonder_metrics:add(ecology_notice_bytes,case Packet of none->0;_->byte_size(Packet) end)
    end.
later(Delay,S)->
    %% Pausing stops advancement, but already committed tree changes must
    %% finish publication, just as surface changes do. It also preserves
    %% regional observations for player actions. These kinds share one request
    %% and the global admission
    %% lane; the compact uptime grid occupies 3,080 bytes of the reservation.
    case maps:get(enabled,S) orelse maps:get(weather_pending,S,none)=/=none
         orelse maps:get(delivery,S,none)=/=none orelse maps:get(traffic,S,none)=/=none
         orelse maps:get(traffic_scan,S,false) of
        false->cancel_capacity_wait(S);
        true->
            case maps:get(timer,S) of none->ok;T->erlang:cancel_timer(T) end,
            S#{timer=>erlang:send_after(Delay,self(),tick)}
    end.
wait_for_capacity(S)->
    case maps:get(capacity_wait,S,none) of
        {Pool,_} when is_pid(Pool)->case is_process_alive(Pool) of
            true->S;false->wait_for_capacity(S#{capacity_wait=>none}) end;
        none->Ref=make_ref(),case yonder_db_pool:await_ecology_capacity(Ref) of
            {ok,Pool}->S#{capacity_wait=>{Pool,Ref}};
            _->S end
    end.
cancel_capacity_wait(S)->
    yonder_db_pool:cancel_ecology_capacity(maps:get(capacity_wait,S,none)),
    S#{capacity_wait=>none}.
backoff(Original)->
    %% A capacity hint must not bypass a real storage/delivery error delay.
    S=cancel_capacity_wait(Original),
    Failures=min(6,maps:get(failures,S)+1),
    %% A rejected/failed read must prepare again after the delay, rather than
    %% retain an increasingly stale owner ticket while foreground work proceeds.
    later(min(60000,1000 bsl (Failures-1)),(retry_delivery(S))#{failures=>Failures}).
retry_delivery(S)->case maps:get(delivery,S) of
    #{phase:=read}=D->S#{delivery=>D#{phase=>retry,stamps=>#{},pending=>#{}}};
    _->S end.
terminate(_,S)->
    cancel_capacity_wait(S),
    case maps:get(timer,S) of none->ok;T->erlang:cancel_timer(T) end,
    case maps:get(weather_timer,S,none) of none->ok;WT->erlang:cancel_timer(WT) end,
    case maps:get(traffic_timer,S,none) of none->ok;TT->erlang:cancel_timer(TT) end,
    yonder_ecology_delivery:stop(maps:get(delivery,S)),ok.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
capacity_hint_is_coalesced_fenced_and_cancelled_test()->
    Tab=ets:new(yonder_db_pool,[named_table,public,set]),
    A=atomics:new(2,[]),E=atomics:new(2,[]),atomics:put(A,2,4),
    atomics:put(E,2,erlang:monotonic_time(millisecond)-1),
    ets:insert(Tab,[{handle,self(),A,4},{ecology,E}]),
    W= <<0:128>>,{ok,S0}=init(#{enabled=>false,world=>W,generation=>1}),
    try
        S1=wait_for_capacity(S0#{enabled=>true}),
        {Pool,Ref}=maps:get(capacity_wait,S1),?assertEqual(self(),Pool),
        receive {await_ecology_capacity,Pool,Ref}->ok after 0->error(missing_capacity_watch) end,
        ?assertEqual(S1,wait_for_capacity(S1)),
        receive {await_ecology_capacity,_,_}->error(duplicate_watch) after 0->ok end,
        {noreply,S1}=handle_info({ecology_capacity,make_ref()},S1),
        {noreply,Awake}=handle_info({ecology_capacity,Ref},S1),
        ?assertEqual(none,maps:get(capacity_wait,Awake)),
        Delay=erlang:read_timer(maps:get(timer,Awake)),?assert(Delay=:=false orelse Delay=<1),
        erlang:cancel_timer(maps:get(timer,Awake)),
        {noreply,Submitted}=submit({ecology_work,W,1,erlang:system_time(second) div 60},S1),
        ?assertEqual(none,maps:get(capacity_wait,Submitted)),
        {noreply,Submitted}=handle_info({ecology_capacity,Ref},Submitted),
        {RequestRef,Monitor1}=maps:get(pending,Submitted),
        receive {submit_ecology,Pool,RequestRef,_}->ok after 0->error(missing_ecology_submit) end,
        receive {cancel_ecology_capacity,Pool,Ref}->ok after 0->error(submitted_waiter_retained) end,
        demonitor(Monitor1,[flush]),atomics:put(E,1,0),
        BackedOff=backoff(S1),
        ?assertEqual(none,maps:get(capacity_wait,BackedOff)),
        {noreply,BackedOff}=handle_info({ecology_capacity,Ref},BackedOff),
        erlang:cancel_timer(maps:get(timer,BackedOff)),
        receive {cancel_ecology_capacity,Pool,Ref}->ok after 0->error(backoff_waiter_retained) end,
        {reply,ok,Paused}=handle_call({enabled,false},none,S1),
        ?assertEqual(none,maps:get(capacity_wait,Paused)),
        receive {cancel_ecology_capacity,Pool,Ref}->ok after 0->error(paused_waiter_retained) end,
        %% A replaced pool cannot strand the single registered hint.
        {Dead,Monitor}=spawn_monitor(fun()->ok end),
        receive {'DOWN',Monitor,process,Dead,normal}->ok end,
        Reconnected=wait_for_capacity(S1#{capacity_wait=>{Dead,Ref}}),
        {Pool,NewRef}=maps:get(capacity_wait,Reconnected),?assert(NewRef=/=Ref),
        receive {await_ecology_capacity,Pool,NewRef}->ok after 0->error(pool_restart_not_watched) end,
        cancel_capacity_wait(Reconnected)
    after ets:delete(Tab) end.

tree_preparation_cannot_replace_unconsumed_weather_reply_test()->
    ets:new(yonder_db_pool,[named_table,public,set]),
    A=atomics:new(2,[]),E=atomics:new(2,[]),atomics:put(A,2,2),
    atomics:put(E,2,erlang:monotonic_time(millisecond)),
    ets:insert(yonder_db_pool,[{handle,self(),A,6},{ecology,E}]),
    Ref=make_ref(),Monitor=monitor(process,self()),
    SampleAt=erlang:system_time(second) div 60,
    {ok,Grid}=yonder_ecology_weather:advance_grid(none,SampleAt,<<0:512>>),
    Sample={SampleAt,Grid},
    {ok,S}=init(#{world=><<0:128>>,generation=>1,enabled=>false}),
    D=#{phase=>read,notices=>[{yonder_identity:entity(tree,1),1,0,0}],
        stamps=>#{self()=>old_stamp},pending=>#{}},
    try
        %% The slot is free, but the weather reply has not reached this worker.
        {noreply,Deferred}=delivery({read,D},S#{enabled=>true,pending=>{Ref,Monitor},
            weather_pending=>Sample,weather_sent=>Sample}),
        ?assertEqual({Ref,Monitor},maps:get(pending,Deferred)),
        ?assertEqual(Sample,maps:get(weather_sent,Deferred)),
        ?assertEqual(retry,maps:get(phase,maps:get(delivery,Deferred))),
        ?assertEqual(#{},maps:get(stamps,maps:get(delivery,Deferred))),
        ?assertEqual(0,atomics:get(E,1)),
        receive {submit_ecology,_,_,_}->error(overlapping_request) after 0->ok end,
        {noreply,Finished}=handle_info({yonder_db,Ref,{ok,#{weather=>Grid,input_bytes=>9272}}},Deferred),
        ?assertEqual(none,maps:get(pending,Finished)),
        ?assertEqual(none,maps:get(weather_pending,Finished)),
        ?assertEqual(1,maps:get(completed,Finished)),
        ?assertEqual(retry,maps:get(phase,maps:get(delivery,Finished))),
        erlang:cancel_timer(maps:get(timer,Finished)),
        {monitors,Monitors}=process_info(self(),monitors),
        ?assertNot(lists:member({process,self()},Monitors))
    after demonitor(Monitor,[flush]),ets:delete(yonder_db_pool) end.

publication_backoff_survives_reads_test()->
    D=#{phase=>read,notices=>[{1,1,0,0}],key=>{0,0},pending=>#{},stamps=>#{self()=>old}},
    S=#{enabled=>false,delivery=>D,pending=>none,failures=>2,completed=>0,reserved_bytes=>0,timer=>none},
    Backed=backoff(S),?assertEqual(3,maps:get(failures,Backed)),
    ?assertEqual(retry,maps:get(phase,maps:get(delivery,Backed))),
    ?assertEqual(#{},maps:get(stamps,maps:get(delivery,Backed))),
    %% Publication of already committed changes still retries while paused.
    BackoffTimer=maps:get(timer,Backed),?assert(is_reference(BackoffTimer)),erlang:cancel_timer(BackoffTimer),
    Read=finished(S#{pending=>{make_ref(),monitor(process,self())}}),
    ?assertEqual(2,maps:get(failures,Read)),
    {noreply,Done}=delivery({done,[]},Read),?assertEqual(0,maps:get(failures,Done)).

pause_drains_committed_delivery_without_advancing_ecology_test()->
    ets:new(yonder_db_pool,[named_table,public,set]),
    A=atomics:new(2,[]),E=atomics:new(2,[]),atomics:put(A,2,2),
    atomics:put(E,2,erlang:monotonic_time(millisecond)),
    ets:insert(yonder_db_pool,[{handle,self(),A,6},{ecology,E}]),
    W= <<0:128>>,Notices=[{yonder_identity:entity(tree,1),1,0,0}],
    {ok,S}=init(#{world=>W,generation=>1,enabled=>false}),
    D=#{phase=>read,notices=>Notices,stamps=>#{},pending=>#{}},
    try
        {noreply,Reading}=handle_info(tick,S#{delivery=>D}),
        {Ref,Monitor}=maps:get(pending,Reading),
        receive {submit_ecology,_,Ref,{ecology_tree_read,W,1,Notices}}->ok
        after 100->error(committed_delivery_not_read) end,
        demonitor(Monitor,[flush]),atomics:put(E,1,0),
        %% Completed delivery retains its durable ACK for resume, with no
        %% new cycle or habitat advancement admitted while disabled.
        {noreply,Done}=delivery({done,Notices},Reading#{pending=>none}),
        ?assertEqual(false,maps:get(enabled,Done)),
        ?assertEqual(Notices,maps:get(tree_ack,Done)),
        ?assertEqual(none,maps:get(timer,Done)),
        {noreply,Idle}=handle_info(tick,Done),
        ?assertEqual(none,maps:get(pending,Idle)),
        receive {submit_ecology,_,_,_}->error(paused_succession_advanced) after 0->ok end
    after ets:delete(yonder_db_pool) end.
-endif.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
admission_retry_does_not_inherit_storage_failure_backoff_test()->
    ets:new(yonder_db_pool,[named_table,public,set]),
    A=atomics:new(2,[]),E=atomics:new(2,[]),
    atomics:put(A,1,4),atomics:put(A,2,4),
    ets:insert(yonder_db_pool,[{handle,self(),A,68},{ecology,E}]),
    {ok,S}=init(#{world=><<0:128>>,generation=>1,enabled=>false}),
    try
        {noreply,N}=handle_info(tick,S#{enabled=>true,failures=>6}),
        ?assertEqual(none,maps:get(pending,N)),?assertEqual(0,maps:get(starts,N)),
        Timer=maps:get(timer,N),?assert(erlang:read_timer(Timer)=<250),
        ?assertEqual(6,maps:get(failures,N)),erlang:cancel_timer(Timer),
        %% Dispatch can lose its race with foreground admission too.
        Ref=make_ref(),M=monitor(process,self()),
        {noreply,N2}=handle_info({yonder_db,Ref,{error,busy}},S#{enabled=>true,failures=>6,pending=>{Ref,M},
            delivery=>#{phase=>read,stamps=>#{self()=>old},pending=>#{}}}),
        Timer2=maps:get(timer,N2),?assert(erlang:read_timer(Timer2)=<250),
        ?assertEqual(none,maps:get(pending,N2)),
        ?assertEqual(#{phase=>retry,stamps=>#{},pending=>#{}},maps:get(delivery,N2)),
        erlang:cancel_timer(Timer2),
        %% Weather uses the same admission lane while succession is paused.
        %% Foreground pressure retains one compact total for a later retry.
        SampleAt=erlang:system_time(second) div 60,
        {ok,SampleGrid}=yonder_ecology_weather:advance_grid(none,SampleAt,<<0:512>>),
        Sample={SampleAt,SampleGrid},
        {noreply,Weather}=handle_info(tick,S#{weather_pending=>Sample}),
        ?assertEqual(false,maps:get(enabled,Weather)),
        ?assertEqual(none,maps:get(pending,Weather)),
        ?assertEqual(Sample,maps:get(weather_pending,Weather)),
        WeatherTimer=maps:get(timer,Weather),?assert(erlang:read_timer(WeatherTimer)=<250),
        erlang:cancel_timer(WeatherTimer),
        %% A successful observation cannot accidentally resume succession.
        WeatherRef=make_ref(),WeatherMonitor=monitor(process,self()),
        {noreply,Observed}=handle_info({yonder_db,WeatherRef,{ok,#{weather=>legacy,input_bytes=>0}}},
            S#{weather_pending=>Sample,pending=>{WeatherRef,WeatherMonitor}}),
        ?assertEqual(none,maps:get(timer,Observed)),
        ?assertEqual(none,maps:get(weather_pending,Observed)),
        ?assertEqual(true,maps:get(weather_legacy,Observed)),
        %% A delayed reply (including a sleeping host) cannot erase a newer
        %% coalesced observation waiting behind that one in-flight request.
        {ok,LatestGrid}=yonder_ecology_weather:advance_grid(SampleGrid,SampleAt+1,<<0:512>>),Latest={SampleAt,LatestGrid},
        LateRef=make_ref(),LateMonitor=monitor(process,self()),
        {noreply,Retained}=handle_info({yonder_db,LateRef,{ok,#{weather=><<>>,input_bytes=>9272}}},
            S#{weather_pending=>Latest,weather_sent=>Sample,pending=>{LateRef,LateMonitor}}),
        ?assertEqual(Latest,maps:get(weather_pending,Retained)),
        erlang:cancel_timer(maps:get(timer,Retained)),
        RebaseRef=make_ref(),RebaseMonitor=monitor(process,self()),
        {noreply,Rebased}=handle_info({yonder_db,RebaseRef,{error,{weather_rebase,LatestGrid}}},
            S#{pending=>{RebaseRef,RebaseMonitor},weather_pending=>Sample}),
        ?assertEqual(none,maps:get(weather_pending,Rebased)),
        ?assertEqual(false,maps:get(enabled,Rebased)),
        {Boundary,RestartGrid}=maps:get(weather_history,Rebased),
        ?assertEqual(SampleAt+1,Boundary),
        {ok,RestartCell}=yonder_ecology_weather:region(RestartGrid,32,32,0,0),
        {ok,#{observed:=0,baseline:=0}}=yonder_ecology_weather:decode(RestartCell)
    after ets:delete(yonder_db_pool) end.
-endif.
