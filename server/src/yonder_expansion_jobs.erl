-module(yonder_expansion_jobs).
-behaviour(gen_server).
-export([start_link/0,init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2]).
%% The scheduler only discovers due work. Region owners load and settle roots
%% through their normal fenced cache/commit path; this process never mutates one.
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
init([])->self()!tick,{ok,none}.
handle_call(_,_,S)->{reply,ok,S}.
handle_cast(_,S)->{noreply,S}.
handle_info(tick,none)->
 Context=maps:get(context,yonder_router:boot()),
 Query={runtime,maps:get(runtime_epoch,Context),{expansion_due,application:get_env(yonder,world_name,<<"development">>)}},
 case yonder_db_pool:submit(Query) of
 {ok,Pool,Ref}->{noreply,{Ref,monitor(process,Pool)}};
 _->later(),{noreply,none} end;
handle_info({yonder_db,Ref,{ok,Jobs}},{Ref,M})->
 demonitor(M,[flush]),lists:foreach(fun({Rx,Ry,X,Y,Id})->
  W=maps:get(world,maps:get(context,yonder_router:boot())),
  %% Interest may have changed while the database request was in flight.
  %% A visible neighbouring region may wake; dormant jobs never create one.
  case yonder_simulation_interest:active(W,X,Y) of
   false->ok;
   true->Region={Rx,Ry},
    Owner=case yonder_router:owner(Region) of none->case yonder_region_sup:start_region(Region) of {ok,P}->{ok,P,none};{error,{already_started,P}}->{ok,P,none};_->none end;Found->Found end,
    case Owner of {ok,Pid,_}->Pid!{expansion_wake,X,Y,Id};_->ok end
  end
 end,Jobs),later(),{noreply,none};
handle_info({yonder_db,Ref,_},{Ref,M})->demonitor(M,[flush]),later(),{noreply,none};
handle_info({'DOWN',M,process,_,_},{_,M})->later(),{noreply,none};
handle_info(_,S)->{noreply,S}.
later()->erlang:send_after(2000,self(),tick).
terminate(_,_) -> ok.
