-module(yonder_animal_jobs).
-behaviour(gen_server).
-export([start_link/0,init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
init([])->put(animal_job_cycle,0),self()!tick,{ok,none}.
handle_call(status,_,S)->{reply,S=/=none,S};
handle_call(_,_,S)->{reply,{error,unknown},S}.
handle_cast(_,S)->{noreply,S}.
handle_info(tick,none)->
    Boot=yonder_router:boot(),C=maps:get(context,Boot),
    Cycle=get(animal_job_cycle),put(animal_job_cycle,Cycle+1),
    Kind=case Cycle rem 4 of 3->animal_maintenance;_->animal_work end,
    Q={runtime,maps:get(runtime_epoch,C),{Kind,maps:get(world,C),maps:get(generation,C),erlang:system_time(millisecond)}},
    case yonder_db_pool:submit(Q) of
        {ok,Pool,Ref}->{noreply,{work,Ref,monitor(process,Pool)}};
        _->later(),{noreply,none}
    end;
handle_info({yonder_db,Ref,{ok,Notices}},{work,Ref,M})->
    demonitor(M,[flush]),
    Resources=[binary_to_term(B,[safe])||{B,_}<-Notices],
    case Resources of []->later(),{noreply,none};_->
        case yonder_read_cache:invalidate(Resources) of
            {ok,Cache,CacheRef}->{noreply,{cache,CacheRef,monitor(process,Cache),Notices,Resources}};
            _->later(),{noreply,none}
        end
    end;
handle_info({yonder_cache,Ref,invalidated},{cache,Ref,M,Notices,Resources})->
    demonitor(M,[flush]),yonder_router:changed(Resources),
    C=maps:get(context,yonder_router:boot()),
    Q={runtime,maps:get(runtime_epoch,C),{animal_ack,maps:get(world,C),maps:get(generation,C),Notices}},
    case yonder_db_pool:submit(Q) of
        {ok,Pool,Ack}->{noreply,{ack,Ack,monitor(process,Pool)}};
        _->later(),{noreply,none} end;
handle_info({'DOWN',M,process,_,_},{cache,_,M,_,_})->later(),{noreply,none};
handle_info({yonder_db,Ref,ok},{ack,Ref,M})->
    demonitor(M,[flush]),yonder_metrics:add(animal_background_batches),later(),{noreply,none};
handle_info({yonder_db,Ref,{error,E}},{_,Ref,M})->
    demonitor(M,[flush]),yonder_metrics:add(animal_background_failures),
    logger:warning("animal lifecycle batch failed: ~p",[E]),later(),{noreply,none};
handle_info({'DOWN',M,process,_,_},{_,_,M})->later(),{noreply,none};
handle_info(_,S)->{noreply,S}.
later()->erlang:send_after(yonder_animal:cfg(jobs_ms),self(),tick).
terminate(_,_) -> ok.
