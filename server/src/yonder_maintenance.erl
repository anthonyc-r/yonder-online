-module(yonder_maintenance).
-behaviour(gen_server).
-export([start_link/0,init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).

%% One asynchronous consolidation at a time; the durable per-chunk queue is
%% coalesced by mutations, independent of which terrain pages are resident.
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
init([])->self()!tick,{ok,none}.
handle_call(status,_,State)->{reply,State=/=none,State};
handle_call(_,_,State)->{reply,{error,unknown},State}.
handle_cast(_,State)->{noreply,State}.
handle_info(tick,none)->
    case yonder_db_pool:submit({maintain_terrain,application:get_env(yonder,world_name,<<"development">>)}) of
        {ok,Pool,Ref}->{noreply,{Ref,monitor(process,Pool)}};
        _->later(),{noreply,none}
    end;
handle_info({yonder_db,Ref,_},{Ref,M})->demonitor(M,[flush]),later(),{noreply,none};
handle_info({'DOWN',M,process,_,_},{_,M})->later(),{noreply,none};
handle_info(_,State)->{noreply,State}.
later()->erlang:send_after(250,self(),tick).
terminate(_,_) -> ok.
