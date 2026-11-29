-module(yonder_pg_commands).
-export([claim/7,finish/6,apply/3,interrupt/3]).

%% The caller holds the world-generation fence and locks the actor before any
%% command row. Economic transactions use this same lock order.
claim(C,W,Actor,Id,Hash,Expected,Epoch) ->
    Owner=case get({yonder_pg,region_owner}) of {_,Token}->Token; _->null end,
    {ok,_,Rows}=yonder_pg_query:cached(C,command_actor,
        "SELECT revision FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted FOR UPDATE",[W,Actor]),
    case Rows of
        []->throw(invalid_actor);
        [{Revision}]->
            {ok,_,Existing}=yonder_pg_query:cached(C,command_existing,
                "SELECT request_hash,status,runtime_epoch,simulation_owner FROM yonder_commands WHERE world_id=$1 AND actor_id=$2 AND command_id=$3 FOR UPDATE",[W,Actor,Id]),
            case Existing of
                [{Hash,0,Epoch,Owner}]->{ok,pending,Revision};
                [{Hash,0,_,_}]->
                    finish(C,W,Actor,Id,Hash,3),{ok,interrupted,Revision};
                [{Hash,Status,_,_}]->{ok,status(Status),Revision};
                [_]->{error,command_id_reused};
                [] when Expected=/=0,Expected=/=Revision -> {error,revision_conflict};
                []->
                    {ok,1}=yonder_pg_query:cached(C,command_insert,
                        "INSERT INTO yonder_commands(world_id,actor_id,command_id,request_hash,runtime_epoch,simulation_owner) VALUES($1,$2,$3,$4,$5,$6)",[W,Actor,Id,Hash,Epoch,Owner]),
                    {ok,new,Revision}
            end
    end.
finish(C,W,Actor,Id,Hash,Status) ->
    {ok,Count}=yonder_pg_query:cached(C,command_finish,
        "UPDATE yonder_commands SET status=$5,updated_at=clock_timestamp() WHERE world_id=$1 AND actor_id=$2 AND command_id=$3 AND request_hash=$4 AND status=0",
        [W,Actor,Id,Hash,Status]),
    case Count of
        1->{ok,Status};
        0->
            {ok,_,Rows}=epgsql:equery(C,
                "SELECT status FROM yonder_commands WHERE world_id=$1 AND actor_id=$2 AND command_id=$3 AND request_hash=$4",[W,Actor,Id,Hash]),
            case Rows of [{Existing}] when Existing>0->{ok,Existing}; _->throw(command_not_pending) end
    end.
apply(C,W,#{actor:=Actor,id:=Id,hash:=Hash,final:=Final}=Command) ->
    {ok,_,Rows}=yonder_pg_query:cached(C,command_apply,
        "SELECT status,request_hash FROM yonder_commands WHERE world_id=$1 AND actor_id=$2 AND command_id=$3 FOR UPDATE",[W,Actor,Id]),
    case Rows of [{0,Hash}]->ok; _->throw(command_not_pending) end,
    case Final of true->finish(C,W,Actor,Id,Hash,maps:get(status,Command,1)); false->ok end.
interrupt(C,W,Actor) ->
    {ok,_}=epgsql:equery(C,
        "UPDATE yonder_commands SET status=3,updated_at=clock_timestamp() WHERE world_id=$1 AND actor_id=$2 AND status=0",[W,Actor]),ok.
status(1)->completed;
status(2)->failed;
status(3)->interrupted.
