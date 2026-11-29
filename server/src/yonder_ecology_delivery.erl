-module(yonder_ecology_delivery).
-export([start/2,retry/1,prepare/1,handle/2,rows/2,stop/1]).

%% One batch, at most two identities, 32 existing regional recipients and the
%% existing overview owner. The worker reserves all retained references.
%% An owner stamps its committed object state BEFORE the bounded fresh read.
%% Local writes, replica invalidations and page replacement fence application.
%% No reservation blocks a player mutation while background delivery waits.
start(W,[{_,_,X,Y}|_]=Notices) when length(Notices)=<2->
    yonder_metrics:gauge(ecology_delivery_started_ms,erlang:system_time(millisecond)),
    yonder_router:begin_tree_delivery({X,Y}),
    Resources=[{objects,W,X,Y}|[{entity,W,Id}||{Id,_,_,_}<-Notices]],
    case yonder_read_cache:invalidate(Resources) of
        {ok,Cache,Ref}->{wait,arm(#{phase=>cache,key=>{X,Y},notices=>Notices,ref=>Ref,
            pending=>#{Cache=>monitor(process,Cache)},stamps=>#{},failed=>false})};
        _->{retry,none}
    end.
handle({yonder_cache,Ref,invalidated},#{phase:=cache,ref:=Ref}=D)->
    stop(D),{prepare,D#{phase=>prepare_ready,pending=>#{}}};
handle({ecology_tree_prepared,Ref,Pid,Reply},#{phase:=prepare,ref:=Ref,pending:=Pending}=D) when is_map_key(Pid,Pending)->
    Next=remove(Pid,D),
    Updated=case Reply of {ok,Stamp}->Next#{stamps=>(maps:get(stamps,Next))#{Pid=>Stamp}};
        _->yonder_metrics:add(ecology_delivery_prepare_rejections),Next#{failed=>true} end,
    prepared(Updated);
handle({ecology_tree_applied,Ref,Pid,Reply},#{phase:=apply,ref:=Ref,pending:=Pending}=D) when is_map_key(Pid,Pending)->
    case Reply of ok->ok;{error,residency_budget}->yonder_metrics:add(ecology_delivery_budget_rejections);
        _->yonder_metrics:add(ecology_delivery_stale_rejections) end,
    applied((remove(Pid,D))#{failed=>maps:get(failed,D) orelse Reply=/=ok});
handle({'DOWN',M,process,Pid,_},#{pending:=Pending,phase:=Phase}=D) when is_map_key(Pid,Pending)->
    case maps:get(Pid,Pending)=:=M of
        false->{wait,D};
        true->Next=(remove(Pid,D))#{stamps=>maps:remove(Pid,maps:get(stamps,D))},
            case Phase of cache->{retry,none};prepare->prepared(Next);apply->applied(Next) end
    end;
handle({ecology_delivery_timeout,Ref},#{ref:=Ref,phase:=Phase}=D)
    when Phase=:=cache;Phase=:=prepare;Phase=:=apply ->
    stop(D),yonder_metrics:add(ecology_delivery_timeouts),
    case Phase of cache->{retry,none};_->{retry,D} end;
handle(_,D)->{wait,D}.

prepare(#{key:=Key}=D)->
    Pids=recipients(Key),
    case length(Pids)=<33 of
        false->{retry,D};
        true->Ref=make_ref(),Pending=maps:from_list([{P,monitor(process,P)}||P<-Pids]),
            Ids=[Id||{Id,_,_,_}<-maps:get(notices,D)],
            [P!{ecology_tree_prepare,self(),Ref,Key,Ids}||P<-Pids],
            prepared(arm(D#{phase=>prepare,ref=>Ref,pending=>Pending,stamps=>#{},failed=>false}))
    end.
prepared(#{pending:=Pending}=D) when map_size(Pending)>0->{wait,D};
prepared(#{failed:=true}=D)->stop(D),{retry,D};

prepared(D)->stop(D),{read,D#{phase=>read}}.
%% A retry reads fresh durable rows, but the cache invalidation already finished.
%% Repeating it would start foreground page reads that invalidate our next stamp
%% and can keep a busy subscribed chunk in a permanent publication loop.
retry(#{phase:=retry}=D)->prepare(D).
rows(#{phase:=read,key:=Key,stamps:=Stamps}=D,Rows) when length(Rows)=<2->
    Ref=make_ref(),Pids=[P||P<-maps:keys(Stamps),is_process_alive(P)],
    Pending=maps:from_list([{P,monitor(process,P)}||P<-Pids]),
    [case maps:get(P,Stamps) of
        {overview,_}=Stamp->P!{ecology_tree_overview_apply,self(),Ref,Stamp,Key,maps:get(tree_counts,D)};
        Stamp->P!{ecology_tree_apply,self(),Ref,Stamp,Key,Rows}
    end||P<-Pids],
    applied(arm(D#{phase=>apply,ref=>Ref,pending=>Pending,failed=>false,stamps=>maps:with(Pids,Stamps)})).
applied(#{pending:=Pending}=D) when map_size(Pending)>0->{wait,D};
applied(#{failed:=true}=D)->stop(D),{retry,D};
applied(#{key:=Key,stamps:=Stamps}=D)->
    stop(D),
    %% A handoff may replace an owner while the read is in flight. Include its
    %% new subscribers through another fenced read, never a full chunk restart.
    case recipients(Key)--maps:keys(Stamps) of
        []->complete(D);
        _->{prepare,D#{phase=>prepare_ready}}
    end.
recipients(Key)->lists:usort([P||P<-[whereis(yonder_router)|yonder_router:tree_recipients(Key)],is_pid(P),is_process_alive(P)]).
remove(Pid,#{pending:=Pending}=D)->
    {M,Rest}=maps:take(Pid,Pending),demonitor(M,[flush]),D#{pending=>Rest}.
stop(none)->ok;
stop(D)->
    case maps:get(timeout,D,none) of none->ok;Timer->erlang:cancel_timer(Timer) end,
    [demonitor(M,[flush])||M<-maps:values(maps:get(pending,D,#{}))],ok.
arm(#{ref:=Ref}=D)->
    %% A live but unresponsive owner must not retain the sole global worker
    %% forever. Durable notices survive; late replies are fenced by batch Ref.
    case maps:get(timeout,D,none) of none->ok;Timer->erlang:cancel_timer(Timer) end,
    D#{timeout=>erlang:send_after(1000,self(),{ecology_delivery_timeout,Ref})}.

complete(D)->{done,maps:get(notices,D)}.
