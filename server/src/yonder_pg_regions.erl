-module(yonder_pg_regions).
-export([guard/3, entity_keys/3, change_keys/1, checkpoint_keys/1, claim/6, page/5]).

%% All callers hold the generation/runtime world SHARE lock, then entity locks
%% (where applicable), then these sorted region SHARE locks until commit.
%% Replacement takes only region UPDATE locks: it waits for prior writes and
%% cannot complete while an old owner's write can still commit.
guard(C,W,Keys0) ->
    case get({yonder_pg,region_owner}) of
        undefined -> ok; % explicit administrative/fixture operations
        animal_background ->
            Runtime=get({yonder_pg,runtime_epoch}),
            {G,Keys}=checked_keys(C,W,Keys0),
            [shared_boundary(C,W,G,Runtime,X,Y)||{X,Y}<-Keys],ok;
        {Region,Token}->
            Runtime=get({yonder_pg,runtime_epoch}),
            Extra=case get({yonder_pg,combat_owner}) of
                {_,{Region,OtherToken}} when OtherToken=/=Token->throw(stale_region_owner);
                {_,{CombatRegion,_}}->[CombatRegion];
                _->[] end,
            {G,Keys}=checked_keys(C,W,[Region|Extra++Keys0]),
            lists:foreach(fun({X,Y}=Key)->case Key=:=Region of
                true->ensure(C,W,G,Runtime,Token,X,Y);
                false->case get({yonder_pg,combat_owner}) of
                    {_,{Key,CombatToken}}->ensure(C,W,G,Runtime,CombatToken,X,Y);
                    _->shared_boundary(C,W,G,Runtime,X,Y) end
            end end,Keys);
        Owner ->
            Runtime=get({yonder_pg,runtime_epoch}),
            true=is_integer(Runtime) andalso Runtime>0,
            {G,Keys}=checked_keys(C,W,Keys0),
            ensure_keys(C,W,G,Runtime,Owner,Keys)
    end.

%% Cross-boundary actions are optimistic revision-checked transactions. They
%% hold the neighbouring authority stable but do not take ownership from it.
%% Dormant regions receive a fresh token which activation must CAS-replace.
shared_boundary(C,W,G,Runtime,X,Y)->
    {ok,_,Rows}=yonder_pg_query:cached(C,region_guard,"SELECT owner_token FROM yonder_region_owners"
        " WHERE world_id=$1 AND x=$2 AND y=$3 AND generation=$4 AND runtime_epoch=$5 FOR SHARE",[W,X,Y,G,Runtime]),
    case Rows of [_]->ok; []->
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_region_owners"
            " (world_id,x,y,generation,runtime_epoch,owner_token,epoch) VALUES($1,$2,$3,$4,$5,$6,1)"
            " ON CONFLICT(world_id,x,y) DO UPDATE SET generation=EXCLUDED.generation,"
            " runtime_epoch=EXCLUDED.runtime_epoch,owner_token=EXCLUDED.owner_token,epoch=yonder_region_owners.epoch+1"
            " WHERE yonder_region_owners.runtime_epoch<EXCLUDED.runtime_epoch",
            [W,X,Y,G,Runtime,yonder_regions:new_owner()]),
        {ok,_,[{G,Runtime}]}=epgsql:equery(C,"SELECT generation,runtime_epoch FROM yonder_region_owners"
            " WHERE world_id=$1 AND x=$2 AND y=$3 FOR SHARE",[W,X,Y]),ok
    end.

ensure_keys(_,_,_,_,_,[]) -> ok;
ensure_keys(C,W,G,Runtime,Owner,[{X,Y}]) -> ensure(C,W,G,Runtime,Owner,X,Y);
ensure_keys(C,W,G,Runtime,Owner,Keys) ->
    Args=[W,G,Runtime,[X || {X,_}<-Keys],[Y || {_,Y}<-Keys]],
    Query="SELECT r.x,r.y,r.owner_token FROM yonder_region_owners r JOIN"
        " unnest($4::integer[],$5::integer[]) AS k(x,y) ON r.x=k.x AND r.y=k.y"
        " WHERE r.world_id=$1 AND r.generation=$2 AND r.runtime_epoch=$3 ORDER BY r.x,r.y",
    {ok,_,Existing}=epgsql:equery(C,Query,Args),
    case length(Existing)=:=length(Keys) of
        true->
            %% One bounded SQL batch for dispersed checkpoints/transactions.
            {ok,_,Locked}=epgsql:equery(C,Query++" FOR SHARE OF r",Args),
            case length(Locked)=:=length(Keys) andalso
                    lists:all(fun({_,_,O})->O=:=Owner end,Locked) of
                true->ok; false->throw(stale_region_owner)
            end;
        false->
            %% No locks were taken by the probe. Cold inserts and existing
            %% locks must follow the SAME global order as a replacement batch.
            lists:foreach(fun({X,Y})->ensure(C,W,G,Runtime,Owner,X,Y) end,Keys)
    end.

checked_keys(C,W,Keys0) ->
    Keys=lists:usort(Keys0),
    true=length(Keys)=<256,
    {ok,_,[{G,Width,Height}]}=yonder_pg_query:cached(C,region_dimensions,
        "SELECT generation,width,height FROM yonder_worlds WHERE id=$1",[W]),
    case lists:all(fun({X,Y})->is_integer(X) andalso X>=0 andalso X*256<Width
        andalso is_integer(Y) andalso Y>=0 andalso Y*256<Height end,Keys) of
        true->{G,Keys}; false->throw(region_out_of_bounds)
    end.

ensure(C,W,G,Runtime,Owner,X,Y) ->
    %% The steady path uses a SHARE lock, so independent writes in the same
    %% region do not serialize on an ownership UPDATE or a global coordinator.
    {ok,_,Rows}=yonder_pg_query:cached(C,region_guard,"SELECT owner_token FROM yonder_region_owners"
        " WHERE world_id=$1 AND x=$2 AND y=$3 AND generation=$4 AND runtime_epoch=$5 FOR SHARE",
        [W,X,Y,G,Runtime]),
    case Rows of
        [{Owner}]->ok;
        [_]->throw(stale_region_owner);
        []->
            %% Only a new world runtime may lazily replace an obsolete row.
            %% Contending first writers cannot steal authority in this runtime.
            {ok,_}=epgsql:equery(C,"INSERT INTO yonder_region_owners"
                " (world_id,x,y,generation,runtime_epoch,owner_token,epoch) VALUES($1,$2,$3,$4,$5,$6,1)"
                " ON CONFLICT(world_id,x,y) DO UPDATE SET generation=EXCLUDED.generation,"
                " runtime_epoch=EXCLUDED.runtime_epoch,owner_token=EXCLUDED.owner_token,epoch=yonder_region_owners.epoch+1"
                " WHERE yonder_region_owners.runtime_epoch<EXCLUDED.runtime_epoch",
                [W,X,Y,G,Runtime,Owner]),
            {ok,_,Current}=epgsql:equery(C,"SELECT generation,runtime_epoch,owner_token FROM yonder_region_owners"
                " WHERE world_id=$1 AND x=$2 AND y=$3 FOR SHARE",[W,X,Y]),
            case Current of [{G,Runtime,Owner}]->ok; _->throw(stale_region_owner) end
    end.

%% Source locations are read from locked database rows, never trusted to the
%% caller. Include expected parents too: containment bumps are writes.
entity_keys(_,_,[]) -> [];
entity_keys(C,W,Ids) ->
    {ok,_,Rows}=yonder_pg_query:cached(C,entity_regions,"SELECT id,region_x,region_y,kind,simulation_owner FROM yonder_entities"
        " WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id",[W,Ids]),
    case get({yonder_pg,region_owner}) of
        {_,Token}->case lists:all(fun({Id,_,_,K,T})->K=/=1 orelse T=:=Token orelse
            case get({yonder_pg,combat_owner}) of {Id,{_,T}}->true;_->false end end,Rows) of
            true->ok; false->throw(stale_owner) end;
        _->ok
    end,
    [{X,Y} || {_,X,Y,_,_}<-Rows].
change_keys(Changes) ->
    lists:append([case Change of
        {put,#{region_x:=X,region_y:=Y,chunk_x:=Cx,chunk_y:=Cy}}->
            %% Reject a location that routes the chunk around its actual owner.
            case yonder_regions:from_chunk({Cx,Cy}) of {X,Y}->[{X,Y}]; _->throw(invalid_region_location) end;
        {ecology,X,Y,_,_,_,_}->[yonder_regions:from_chunk({X,Y})];
        {terrain,X,Y,_,_}->[yonder_regions:from_chunk({X,Y})];
        {quarry,_,_,_,_}->[]; %% The exact physical edit carries its region fence.
        {cooldown,_,X,Y,_,_}->[yonder_regions:from_tile({X,Y})];
        {delete,_}->[]
    end || Change<-Changes]).
checkpoint_keys(Rows) ->
    [begin #{x:=X,y:=Y}=binary_to_term(maps:get(payload,R),[safe]),
        yonder_regions:from_tile({X,Y}) end || R<-Rows].

%% Compare-and-swap, at most 64 regions. A retry with the SAME incarnation and
%% expected epochs returns the original grants. Delayed retries after another
%% replacement cannot win. The whole batch succeeds or rolls back.
claim(C,W,G,Runtime,Owner,Expected) ->
    {G,_}=checked_keys(C,W,[{X,Y} || {X,Y,_}<-Expected]),
    Grants=[begin
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_region_owners"
            " (world_id,x,y,generation,runtime_epoch,owner_token,epoch) VALUES($1,$2,$3,$4,$5,$6,1)"
            " ON CONFLICT DO NOTHING",[W,X,Y,G,Runtime,Owner]),
        {ok,_,[{OldG,OldRuntime,Previous,Epoch}]}=epgsql:equery(C,
            "SELECT generation,runtime_epoch,owner_token,epoch FROM yonder_region_owners"
            " WHERE world_id=$1 AND x=$2 AND y=$3 FOR UPDATE",[W,X,Y]),
        Next=case {OldG,OldRuntime,Previous,Epoch} of
            {G,Runtime,Owner,E} when E=:=Want+1->E;
            {G,Runtime,Old,Want} when Old=/=Owner->replace(C,W,G,Runtime,Owner,X,Y),Want+1;
            {_,PreviousRuntime,_,Want} when PreviousRuntime<Runtime->
                replace(C,W,G,Runtime,Owner,X,Y),Want+1;
            _->throw(region_claim_conflict)
        end,
        {X,Y,Next}
    end || {X,Y,Want}<-lists:sort(Expected)],
    {ok,Grants}.

replace(C,W,G,Runtime,Owner,X,Y) ->
    {ok,1}=epgsql:equery(C,"UPDATE yonder_region_owners SET owner_token=$4,epoch=epoch+1,"
        " generation=$5,runtime_epoch=$6 WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Owner,G,Runtime]),ok.

page(C,W,AfterX,AfterY,Limit) ->
    {ok,_,Rows}=epgsql:equery(C,"SELECT x,y,generation,runtime_epoch,owner_token,epoch"
        " FROM yonder_region_owners WHERE world_id=$1 AND (x,y)>($2,$3) ORDER BY x,y LIMIT $4",
        [W,AfterX,AfterY,Limit]),
    {ok,[#{region=>{X,Y},generation=>G,runtime_epoch=>R,owner=>O,epoch=>E} || {X,Y,G,R,O,E}<-Rows]}.
