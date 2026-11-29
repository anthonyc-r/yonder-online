-module(yonder_environment_cache).
-behaviour(gen_server).
-export([start_link/0,watch/1,snapshot/1,send_snapshot/2,send_snapshot/3,ready/1,motion_ready/1,with_motion/2,peek/1,cell/2,break/2,break_thin/3,load/3,load_player/3,handle_call/3,handle_cast/2,handle_info/2,init/1,terminate/2]).
limit()->max(16,min(65536,application:get_env(yonder,environment_cache_pages,2048))).
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
watch(Key)->case whereis(?MODULE) of undefined->ok;_->gen_server:cast(?MODULE,{watch,Key}) end.
ready(Key)->
    case ets:whereis(?MODULE) of undefined->true;_->case ets:member(?MODULE,Key) of
        true->true;
        false->Now=erlang:monotonic_time(millisecond),
            case admitted(admission,Key,Now) of true->ok;false->watch(Key) end,false end end.
motion_ready(Key)->
    %% Lease the same ETS row that eviction removes. A separate pin map would
    %% race between checking readiness and reading authoritative ice/snow.
    Now=erlang:monotonic_time(millisecond),
    case ets:whereis(?MODULE) of
        undefined->true;
        _->case ets:update_element(?MODULE,Key,{4,Now+2000}) of
            true->true;
            false->
                case admitted(urgent,Key,Now) of
                    true->ok;false->gen_server:cast(?MODULE,{urgent,Key}) end,false
        end
    end.
%% Movement reads immutable page binaries captured before it starts. A
%% scheduler pause can outlive a cache lease without turning ice into defaults.
with_motion(Keys,Fun) when is_list(Keys),length(Keys)=<9,is_function(Fun,0)->
    case ets:whereis(?MODULE) of
        undefined->{ready,Fun()};
        _->Pages=[{K,peek(K)}||K<-Keys],
            case [K||{K,none}<-Pages] of
                [_|_]=Missing->[motion_ready(K)||K<-Missing],pending;
                []->
                    %% Lease only complete snapshots: retaining ready prefixes
                    %% across retries can fill the cache with blocked actors.
                    Leases=[motion_ready(K)||K<-Keys],
                    case lists:all(fun(V)->V end,Leases) of
                        false->pending;
                        true->Previous=get({?MODULE,motion_snapshot}),
                            put({?MODULE,motion_snapshot},maps:from_list([{K,B}||{K,{_,B}}<-Pages])),
                            try {ready,Fun()} after
                                case Previous of undefined->erase({?MODULE,motion_snapshot});
                                    _->put({?MODULE,motion_snapshot},Previous) end end
                    end
            end
    end.
%% Bound per-caller request throttling even after travelling across a huge world.
admitted(Kind,Key,Now)->
    Cache=case get({?MODULE,Kind}) of M when is_map(M)->M;_->#{} end,
    case maps:get(Key,Cache,none) of
        T when is_integer(T),Now-T<1000->true;
        _->Fresh=case map_size(Cache)>=128 of true->#{};false->Cache end,
            put({?MODULE,Kind},Fresh#{Key=>Now}),false end.
peek(Key)->try ets:lookup(?MODULE,Key) of
    [{_,R,B,_}]->{R,B};[{_,R,B}]->{R,B};_->none catch error:badarg->none end.
snapshot(Key)->
    case ets:whereis(?MODULE) of
        undefined->{ready,none};
        _->case peek(Key) of none->ready(Key),pending;Value->{ready,Value} end
    end.
send_snapshot(Sid,Key)->
    case snapshot(Key) of {ready,Value}->send_snapshot(Sid,Key,Value);pending->ok end.
send_snapshot(_,_,none)->ok;
send_snapshot(Sid,{X,Y},{R,B})->yonder_session:push(Sid,{environment,X,Y,R,B}).
cell(X,Y) when X>=0,Y>=0->
    Tx=floor(X),Ty=floor(Y),
    Key={Tx div 32,Ty div 32},
    case get({?MODULE,motion_snapshot}) of
        Pages when is_map(Pages)->
            %% The authoritative movement footprint includes every sampled cell.
            %% An unexpected read outside it must not invent a clear surface.
            yonder_environment:cell(maps:get(Key,Pages),(Ty rem 32)*32+Tx rem 32);
        _->case peek(Key) of
            {_,B}->yonder_environment:cell(B,(Ty rem 32)*32+Tx rem 32);
            _->#{ice=>0.0,snow=>0.0} end
    end;
cell(_,_)->#{ice=>0.0,snow=>0.0}.
break(X,Y)->submit_break({break,floor(X),floor(Y),erlang:system_time(millisecond)}).
break_thin(X,Y,At)->submit_break({break_thin,floor(X),floor(Y),At}).
submit_break(Request)->
    case {whereis(?MODULE),whereis(yonder_router)} of
        {undefined,undefined}->ok;_->admit_break(Request) end.
admit_break(Request)->
    %% One caller retains one intent while the bounded write queue is full.
    %% Environment settlement only depends on PostgreSQL, never this region.
    %% Keep the original event time across backpressure and cache restarts.
    Reply=try gen_server:call(?MODULE,Request,infinity)
        catch exit:_->busy end,
    case Reply of ok->ok;busy->timer:sleep(20),admit_break(Request) end.
load_player(P,X,Y)->
    case maps:get(ice,cell(X,Y))>=20 of
        false->ok;
        true->Own=80.0+maps:get(kg,yonder_strength:load(P)),
            Others=try C=yonder_router:climate(),
                lists:sum([maps:get(supported_kg,V,80.0)||V<-yonder_router:nearby(X,Y,maps:get(width,C),maps:get(height,C),2),
                    maps:get(id,V)=/=maps:get(id,P,0),floor(maps:get(x,V))=:=floor(X),floor(maps:get(y,V))=:=floor(Y),
                    maps:get(ship_id,V,0)=:=0,maps:get(mine_cell,V,0)=:=0])
                catch error:badarg->0 end,
            load(X,Y,Own+Others)
    end.
load(X,Y,Kg)->
    #{ice:=Mm}=cell(X,Y),
    %% Stable per tile, load class and centimetre: packet rate cannot reroll ice.
    Roll=erlang:phash2({floor(X),floor(Y),floor(Kg/5),floor(Mm/10)},10000)/10000,
    case Mm>=20 andalso not yonder_environment:holds(Mm,Kg,Roll) of true->break(X,Y);false->ok end.
init([])->
    ets:new(?MODULE,[named_table,public,set,{read_concurrency,true},{write_concurrency,true}]),
    erlang:send_after(1000,self(),tick),{ok,#{pages=>#{},queue=>#{},pending=>none,urgent=>#{},retry=>false}}.
handle_call({break,X,Y,At},_,S)->queue_break(X,Y,At,unconditional,S);
handle_call({break_thin,X,Y,At},_,S)->queue_break(X,Y,At,thin,S);
handle_call(_,_,S)->{reply,{error,unknown},S}.
queue_break(X,Y,At,Mode,S)->
    K={X div 32,Y div 32},I=(Y rem 32)*32+X rem 32,
    InFlight=case maps:get(pending,S) of
        {_,K,Pending}->lists:any(fun(B)->break_covers(B,I,At,Mode) end,Pending);_->false end,
    case InFlight of
        true->{reply,ok,S};
        false->case break_room(K,S) of
            full->{reply,busy,S};
            Next->Q=maps:get(queue,Next),Entry=break_entry(I,At,Mode),
                {reply,ok,dispatch(Next#{queue=>Q#{K=>merge_breaks([Entry],maps:get(K,Q,[]))}})}
        end
    end.
break_covers({I,Stamp},I,At,_)->Stamp>=At;
break_covers({I,Stamp,thin},I,At,thin)->Stamp>=At;
break_covers(_,_,_,_)->false.
break_entry(I,At,unconditional)->{I,At};
break_entry(I,At,thin)->{I,At,thin}.
handle_cast({watch,K},S)->{noreply,dispatch(admit(K,normal,S))};
handle_cast({urgent,K},S)->{noreply,dispatch(admit(K,urgent,S))};
handle_cast(_,S)->{noreply,S}.
handle_info(retry,S)->{noreply,dispatch(S#{retry=>false})};
handle_info(tick,S)->
    erlang:send_after(1000,self(),tick),Now=erlang:system_time(millisecond),
    {Pages,Queue}=maps:fold(fun(K,At,{P,Q})->
        case yonder_router:subscribers([K]) of
            []->case protected_work(K,S) orelse not remove_unleased(K) of
                true->{P#{K=>At},Q};false->{P,maps:remove(K,Q)} end;
            _->{P#{K=>At},case Now-At>=60000 andalso queue_room(K,Q,S) of
                true->Q#{K=>maps:get(K,Q,[])};false->Q end}
        end end,{#{},maps:get(queue,S)},maps:get(pages,S)),
    yonder_metrics:gauge(environment_pages,map_size(Pages)),
    yonder_metrics:gauge(environment_backlog,map_size(Queue)),
    yonder_metrics:gauge(environment_oldest_ms,lists:foldl(fun(A,M)->max(M,case A of 0->0;_->Now-A end) end,0,maps:values(Pages))),
    Next=S#{pages=>Pages,queue=>Queue,urgent=>maps:with(maps:keys(Pages),maps:get(urgent,S))},
    {noreply,dispatch(refresh_views(Next,64))};
handle_info({yonder_db,Ref,{ok,#{complete:=false}}},#{pending:={Ref,K,Breaks}}=S)->
    %% Historical settlement commits bounded progress without exposing an
    %% unfinished physical surface. Yield to older work between those steps.
    yonder_metrics:add(environment_catchup_steps),
    {noreply,dispatch(requeue(K,Breaks,clear_retry(K,S#{pending=>none})))};
handle_info({yonder_db,Ref,{ok,#{revision:=R,cells:=Surface,moisture:=Wet,at:=At}}},#{pending:={Ref,K,_}}=S)->
    B= <<Surface/binary,Wet/binary>>,
    case maps:is_key(K,maps:get(pages,S)) of
        true->Old=peek(K),
            %% Preserve any movement lease renewed during this DB request.
            case ets:insert_new(?MODULE,{K,R,B,0}) of
                true->ok;false->true=ets:update_element(?MODULE,K,[{2,R},{3,B}]) end,
            publish_change(K,Old,R,B);
        false->publish_change(K,none,R,B) end,
    yonder_metrics:add(environment_commits),
    Pages=case maps:is_key(K,maps:get(pages,S)) of true->(maps:get(pages,S))#{K=>At};false->maps:get(pages,S) end,
    {noreply,dispatch(clear_retry(K,S#{pending=>none,pages=>Pages,urgent=>maps:remove(K,maps:get(urgent,S))}))};
handle_info({yonder_db,Ref,Reply},#{pending:={Ref,K,Breaks}}=S)->
    yonder_metrics:add(environment_storage_retries),
    {noreply,dispatch(failed(K,Reply,requeue(K,Breaks,S#{pending=>none})))};
handle_info(_,S)->{noreply,S}.
%% Only current subscription keys are visited. The cursor and each tick's
%% work are bounded; no history of explored chunks is retained.
refresh_views(S,Count)->
    case ets:whereis(yonder_chunk_subscribers) of
        undefined->S;
        _->try
            Key=case maps:get(view_cursor,S,'$end_of_table') of
                '$end_of_table'->ets:first(yonder_chunk_subscribers);K->K end,
            refresh_views(S,Count,Key)
        catch error:badarg->S#{view_cursor=>'$end_of_table'} end
    end.
refresh_views(S,0,Key)->S#{view_cursor=>Key};
refresh_views(S,_,'$end_of_table')->S#{view_cursor=>'$end_of_table'};
refresh_views(S,N,K)->
    Next=ets:next(yonder_chunk_subscribers,K),
    Updated=case yonder_router:subscribers([K]) of []->S;_->admit(K,normal,S) end,
    refresh_views(Updated,N-1,Next).

%% View subscriptions can cover more pages than the cache. Keep movement
%% pages and pending writes, but rotate completed far-view pages instead of
%% allowing the first views to occupy every slot forever.
admit(K,Priority,#{pages:=Pages}=S)->
    case maps:is_key(K,Pages) of
        true->mark_priority(K,Priority,S);
        false->case case Priority=:=normal andalso map_size(maps:get(queue,S))>=64
                andalso not maps:is_key(K,maps:get(queue,S)) of
                true->full;false->room(K,Priority,S) end of
            full->yonder_metrics:add(environment_admission_rejected),S;
            Next->mark_priority(K,Priority,Next#{pages=>(maps:get(pages,Next))#{K=>0},
                queue=>(maps:get(queue,Next))#{K=>maps:get(K,maps:get(queue,Next),[])}})
        end
    end.
mark_priority(K,urgent,S)->
    case ets:update_element(?MODULE,K,{4,erlang:monotonic_time(millisecond)+2000}) of
        true->S#{urgent=>maps:remove(K,maps:get(urgent,S))};
        false->ensure_queued(K,S#{urgent=>(maps:get(urgent,S))#{K=>true}}) end;
mark_priority(K,normal,S)->case peek(K) of none->ensure_queued(K,S);_->S end.
ensure_queued(K,S)->
    Q=maps:get(queue,S),case not in_flight(K,S) andalso queue_room(K,Q,S) of
        true->S#{queue=>Q#{K=>maps:get(K,Q,[])}};false->S end.
queue_room(K,Q,S)->maps:is_key(K,Q) orelse
    map_size(Q)+case maps:get(pending,S) of none->0;_->1 end<limit().
break_room(K,S)->
    Q=maps:get(queue,S),case queue_room(K,Q,S) of
        true->S;
        false->case lists:sort([Key||{Key,[]}<-maps:to_list(Q)]) of
            []->full;
            [Victim|_]->
                %% Cancel only an unstarted read, never an ice-break edit.
                Pages=case peek(Victim) of none->maps:remove(Victim,maps:get(pages,S));
                    _->maps:get(pages,S) end,
                S#{pages=>Pages,queue=>maps:remove(Victim,Q),urgent=>maps:remove(Victim,maps:get(urgent,S))}
        end
    end.
room(K,Priority,S)->
    %% Reserve a queue slot as well as a page. The pending DB job retains its
    %% slot so a failed query can always put its edits back without overflow.
    case queue_room(K,maps:get(queue,S),S) of
        false when Priority=:=urgent->
            Candidates=[Key||{Key,[]}<-maps:to_list(maps:get(queue,S)),not maps:is_key(Key,maps:get(urgent,S))],
            case Candidates of []->full;[Victim|_]->
                Next=S#{pages=>case peek(Victim) of none->maps:remove(Victim,maps:get(pages,S));_->maps:get(pages,S) end,
                    queue=>maps:remove(Victim,maps:get(queue,S))},page_room(Priority,Next) end;
        false->full;
        true->page_room(Priority,S)
    end.
page_room(Priority,#{pages:=Pages}=S)->
    case map_size(Pages)<limit() of
        true->S;
        false->Now=erlang:system_time(millisecond),
            %% Let stream consumers observe a newly completed far page before
            %% another prefetch evicts it. Urgent movement does not wait for it.
            Candidates=lists:sort([{At,K} || {K,At}<-maps:to_list(Pages),
                not in_flight(K,S),maps:get(K,maps:get(queue,S),[])=:=[],
                not maps:is_key(K,maps:get(urgent,S)),
                Priority=:=urgent orelse (At>0 andalso Now-At>=1000)]),
            evict_one(Candidates,S)
    end.
in_flight(K,#{pending:={_,K,_}})->true;
in_flight(_,_) ->false.
protected_work(K,S)->in_flight(K,S) orelse maps:get(K,maps:get(queue,S),[])=/=[].
remove_unleased(K)->
    %% Capture the cutoff before checking poses. If a player moves while this
    %% process is paused, its newer lease cannot expire relative to this cutoff.
    Now=erlang:monotonic_time(millisecond),
    case current_player_needs(K) of
        true->false;
        false->case ets:lookup(?MODULE,K) of
            []->true;
            [_]->ets:select_delete(?MODULE,[{{K,'_','_','$1'},[{'orelse',{'=:=','$1',0},{'=<','$1',Now}}],[true]}])=:=1
        end
    end.
current_player_needs({X,Y}=K)->
    %% Index lookup per eviction candidate, not a walk over all players or
    %% rendered chunks. Keep leaving players protected until router removal.
    try lists:any(fun({_,Id,Pid})->
        case yonder_router:public(Id) of
            #{owner:=Pid,x:=Px,y:=Py} when Px>=X*32-4,Px<(X+1)*32+4,
                    Py>=Y*32-4,Py<(Y+1)*32+4->is_process_alive(Pid);
            _->false end
    end,ets:lookup(yonder_chunk_subscribers,K))
    catch error:badarg->false end.
evict_one([],_) ->full;
evict_one([{_,K}|Rest],S)->
    case remove_unleased(K) of
        false->evict_one(Rest,S);
        true->yonder_metrics:add(environment_evictions),
            S#{pages=>maps:remove(K,maps:get(pages,S)),queue=>maps:remove(K,maps:get(queue,S)),
                urgent=>maps:remove(K,maps:get(urgent,S))}
    end.

%% Retry bookkeeping belongs only to bounded queued/in-flight work. A failed
%% page moves behind its peers and waits before retrying, so it cannot block
%% every subsequent movement page at the single environmental worker.
requeue(K,Breaks,S)->
    Q=maps:get(queue,S),S#{queue=>Q#{K=>merge_breaks(Breaks,maps:get(K,Q,[]))},
        queue_order=>maps:remove(K,maps:get(queue_order,S,#{}))}.
clear_retry(K,S)->S#{retry_at=>maps:remove(K,maps:get(retry_at,S,#{})),
    retry_attempts=>maps:remove(K,maps:get(retry_attempts,S,#{}))}.
failed(K,Reply,S)->
    Now=erlang:monotonic_time(millisecond),
    Attempts=maps:get(retry_attempts,S,#{}),N=min(6,maps:get(K,Attempts,0)+1),
    Transient=Reply=:={error,busy} orelse Reply=:={error,unavailable},
    Delay=case Transient of true->100;false->min(5000,250 bsl (N-1)) end,
    Next=S#{retry_at=>(maps:get(retry_at,S,#{}))#{K=>Now+Delay},retry_attempts=>Attempts#{K=>N}},
    case not Transient andalso Now-maps:get(error_logged_at,S,Now-30000)>=30000 of
        true->logger:warning("environment page ~p failed: ~P; retry in ~B ms (other pages continue)",[K,Reply,5,Delay]),
            Next#{error_logged_at=>Now};
        false->Next
    end.
order_queue(S)->
    Keys=maps:keys(maps:get(queue,S)),
    {Order,Sequence}=lists:foldl(fun(K,{O,N})->case maps:is_key(K,O) of
        true->{O,N};false->{O#{K=>N+1},N+1} end
    end,{maps:with(Keys,maps:get(queue_order,S,#{})),maps:get(queue_sequence,S,0)},Keys),
    S#{queue_order=>Order,queue_sequence=>Sequence,
        retry_at=>maps:with(Keys,maps:get(retry_at,S,#{})),
        retry_attempts=>maps:with(Keys,maps:get(retry_attempts,S,#{}))}.
retry_later(S)->
    case maps:get(retry,S) of false->erlang:send_after(20,self(),retry);true->ok end,S#{retry=>true}.
dispatch(#{pending:=none}=S0)->
    S=order_queue(S0),Q=maps:get(queue,S),Now=erlang:monotonic_time(millisecond),
    Eligible=[{case B of []->case maps:is_key(Key,maps:get(urgent,S)) of true->1;false->2 end;_->0 end,
        maps:get(Key,maps:get(queue_order,S)),Key}||{Key,B}<-maps:to_list(Q),
        maps:get(Key,maps:get(retry_at,S),Now)=<Now],
    case Eligible of
        [] when map_size(Q)=:=0->S;
        []->retry_later(S);
        _->{_,_,K}=lists:min(Eligible),dispatch_page(K,S)
    end;
dispatch(S)->S.
dispatch_page(K,#{queue:=Q}=S)->
    {X,Y}=K,Breaks=maps:get(K,Q),
    C=maps:get(context,yonder_router:boot()),
    Query={runtime,maps:get(runtime_epoch,C),{environment,maps:get(world,C),maps:get(generation,C),X,Y,
        erlang:system_time(millisecond),yonder_router:climate(),Breaks}},
    Submit=case Breaks=:=[] andalso not maps:is_key(K,maps:get(urgent,S)) of true->fun yonder_db_pool:submit_environment/1;false->fun yonder_db_pool:submit/1 end,
    case Submit(Query) of
        {ok,_,Ref}->S#{pending=>{Ref,K,Breaks},queue=>maps:remove(K,Q)};
        Error->retry_later(failed(K,Error,requeue(K,[],S))) end.
publish({X,Y}=K,R,B)->[yonder_session:push(Sid,{environment,X,Y,R,B})||Sid<-yonder_router:subscribers([K])].
terminate(_,_) ->ok.

merge_breaks(A,B)->
    Entries=lists:foldl(fun(Entry,Acc)->
        I=element(1,Entry),
        case maps:find(I,Acc) of
            error->Acc#{I=>Entry};
            {ok,Old}->Mode=case tuple_size(Entry)=:=2 orelse tuple_size(Old)=:=2 of
                true->unconditional;false->thin end,
                Acc#{I=>break_entry(I,max(element(2,Entry),element(2,Old)),Mode)}
        end
    end,#{},A++B),lists:sort(maps:values(Entries)).

publish_change(_, {R,_},R,_)->ok;
publish_change({X,Y}=K,{Base,Old},R,B)->
    Entries=[<<I:16/little,Cell/binary,Wet/binary>>||I<-lists:seq(0,1023),
        Cell<-[binary:part(B,I*4,4)],Wet<-[binary:part(B,4096+I*2,2)],
        Cell=/=binary:part(Old,I*4,4) orelse Wet=/=binary:part(Old,4096+I*2,2)],
    case length(Entries)=<256 of
        true->Packet=iolist_to_binary(Entries),[yonder_session:push(Sid,{environment_delta,X,Y,Base,R,Packet})||Sid<-yonder_router:subscribers([K])];
        false->publish(K,R,B) end;
publish_change(K,_,R,B)->publish(K,R,B).
