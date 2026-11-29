-module(yonder_store_pg).
-export([terrain_ready/1,height_request/1,motion_request/1,refresh_stale_objects/0,residency_epoch/0,cooldown_pending/1,cooldown_request/1,cooldown_message/1,terrain_pending/1,request_chunk/1,replica_pending/1,terrain_blockers/1]).
-export([tree_delivery_stamp/2,accept_tree_delivery/3]).
-export([create_player_request/2]).
-export([combat_rows/1,combat_import_rows/1,combat_forget_rows/1]).
-export([objects_loaded/1,request_objects/1,checkpoint_held/1,hold_checkpoints/1,release_checkpoints/1,invalidate_replica/1,load_region/2,load_map/0,load_or_new_player/2,get_account/1,register_account/3,load_player/1,save_player/1,commit_transfer/1,commit_economy/1,commit_ground_decay/2,load_world/0,load_buried/0,next_item_id/0,next_animal_id/0,submit_animals/1,submit_animals/2,peek_item_id/0,load_forage_until/0,expire_forage/2,fenced/1,world_identity/0,checkpoint_identity/1,checkpoint_row/2,player_revision/1,submit_transfer/2,submit_economy/2,submit_decay/3,submit_expiry/2,player_request/2,accept_player/1,terrain_request/1,terrain_message/1,forget_chunks/1,terrain_status/0,object_message/1,forget_objects/1,object_status/0,prune_rows/1,stream_revision/1,commit_message/1,retry_commit/1,commit_status/0,pending_player/1]).

%% Live owner adapter: bounded committed terrain/object working sets and
%% asynchronous economic continuations. Blocking helpers below serve explicit
%% startup, administrative calls and test fixtures.
ctx() -> case get(?MODULE) of undefined -> error(storage_owner_not_loaded); C -> C end.
set(C) ->
    Previous=put(?MODULE,C),
    %% Residency pruning depends only on rows, resident object chunks, pending
    %% commit holds and the active player pins supplied by prune_rows/1. Terrain
    %% reads and checkpoint bookkeeping cannot make an entity disposable.
    case is_map(Previous) andalso lists:all(fun(K)->maps:get(K,Previous,none)=:=maps:get(K,C,none) end,
            [rows,object_chunks,commits]) of
        true->ok;false->put({?MODULE,prune_dirty},true),ok end.
world() -> maps:get(world,ctx()).
generation() -> maps:get(generation,ctx()).
query(Q) ->
    case yonder_db_pool:request(fenced(Q)) of
        {error,outcome_unknown} -> exit(storage_outcome_unknown);
        {error,Reason} when Reason=:=stale_runtime; Reason=:=stale_region_owner -> exit(storage_owner_replaced);
        Reply -> Reply
    end.
required(Q) -> case query(Q) of {ok,V}->V; Error->error({storage_read,Q,Error}) end.
load_map() ->
    wait_ready(erlang:monotonic_time(millisecond)+5000),
    persistent_term:put({yonder_decay,quality_epoch},required(quality_decay_epoch)),
    Name = application:get_env(yonder,world_name,<<"development">>),
    case query({active_world,Name}) of
        {ok,#{width:=W,height:=H}=Manifest} ->
            Epoch=required({claim_runtime,maps:get(world,Manifest),maps:get(generation,Manifest)}),
            set(Manifest#{runtime_epoch=>Epoch,region_owner=>yonder_regions:new_owner(),commits=>yonder_commits:new(),allocations=>#{},expiry=>none,loading=>true,terrain_limit=>application:get_env(yonder,terrain_resident_pages,4096),terrain_reads=>#{},object_retry=>#{},object_reads=>#{},object_chunks=>#{},object_bytes=>0,object_limit=>application:get_env(yonder,object_resident_bytes,536870912),rows=>#{},chunks=>#{},cooldowns=>#{},walls=>#{},items=>#{},buried=>#{}}),
            {Sx,Sy}=required({civic_bootstrap,world(),generation()}),
            {_,_,SpawnYaw}=maps:get(spawn,Manifest),BootManifest=Manifest#{spawn=>{Sx,Sy,SpawnYaw}},
            set((ctx())#{spawn=>{Sx,Sy,SpawnYaw}}),
            Resident=[{X,Y} || X<-lists:seq(max(0,trunc(Sx) div 32-1),min((W-1) div 32,trunc(Sx) div 32+1)),
                Y<-lists:seq(max(0,trunc(Sy) div 32-1),min((H-1) div 32,trunc(Sy) div 32+1))],
            Limit=maps:get(terrain_limit,ctx()),true=is_integer(Limit) andalso Limit>=128 andalso Limit=<65536,
            Corners=lists:foldl(fun({X,Y},Cs)->
                Raw=required({get_chunk,world(),X,Y}),Chunk=Raw#{snapshot=>yonder_terrain:packed(Raw),overlays=>[]},
                C=ctx(),set(C#{chunks=>(maps:get(chunks,C))#{{X,Y}=>Chunk}}),yonder_terrain:install(Cs,X,Y,Chunk)
            end,yonder_terrain:new(W,H),Resident),
            Grid=yonder_distant:new(W,H),Empty=array:new(maps:get(sx,Grid)*maps:get(sy,Grid),{default,0}),
            {Distant,SampledTrees}=load_distant(-1,-1,Grid,Empty),
            Occupancy=case maps:get(ecology,Manifest,false) of
                true->SampledTrees;
                false->load_tree_overview(0,Empty,Grid)
            end,
            Trees=lists:foldl(fun({X,Y},Ts)->
                Bundle=required({object_bundle,world(),generation(),X,Y}),
                {NewTrees,_,_,_,_}=accept_objects({X,Y},Bundle),maps:merge(Ts,NewTrees)
            end,#{},Resident),
            lists:foreach(fun(Kind)->
                Ids=required({allocate,Kind,128}),put({?MODULE,ids,Kind},Ids)
            end,[item,wall,player,animal]),
            {ok,BootManifest#{corners=>Corners,distant=>Distant,trees=>Trees,tree_occupancy=>Occupancy}};
        Error -> Error
    end.
%% A region joins the existing VM runtime; it never advances the world fence.
load_region(Boot,Region) ->
    Token=yonder_regions:new_owner(),Original=maps:get(context,Boot),
    W=maps:get(world,Original),G=maps:get(generation,Original),Runtime=maps:get(runtime_epoch,Original),
    {Rx,Ry}=Region,
    ok=yonder_router:register(Region,Token),
    {ok,Page}=yonder_db_pool:request({runtime,Runtime,{region_page,W,G,Rx,Ry-1,1}}),
    Expected=case Page of [#{region:=Region,epoch:=E}|_]->E; _->0 end,
    {ok,[_]}=yonder_db_pool:request({runtime,Runtime,{claim_regions,W,G,Token,[{Rx,Ry,Expected}]}}),
    %% Claim waits for every old scoped write. Discard shared cached pages only
    %% after that barrier, before this incarnation admits any player or stream.
    Halo=[{X,Y} || X<-lists:seq(max(0,Rx*8-4),min((maps:get(width,Boot)-1) div 32,Rx*8+11)),
        Y<-lists:seq(max(0,Ry*8-4),min((maps:get(height,Boot)-1) div 32,Ry*8+11))],
    Resources=lists:append([[{chunk,W,X,Y},{objects,W,X,Y}] || {X,Y}<-Halo]),
    {ok,_,CacheRef}=yonder_read_cache:invalidate(Resources),
    receive {yonder_cache,CacheRef,invalidated}->ok after 5000->exit(region_cache_barrier_timeout) end,
    C=Original#{region_owner=>{Region,Token},commits=>yonder_commits:new(),allocations=>#{},expiry=>none,
        terrain_reads=>#{},object_reads=>#{},object_retry=>#{},loading=>true,
        chunks=>#{},object_chunks=>#{},object_bytes=>0,rows=>#{},cooldowns=>#{},walls=>#{},items=>#{},buried=>#{}},
    set(C),put(yonder_region_identity,{Region,Token}),
    lists:foreach(fun(Kind)->{ok,Ids}=query({allocate,Kind,128}),put({?MODULE,ids,Kind},Ids) end,[player,item,wall,animal]),
    Loaded=Boot#{corners=>yonder_terrain:new(maps:get(width,Boot),maps:get(height,Boot)),trees=>#{}} ,
    {ok,Loaded}.

terrain_request(Keys) ->
    case terrain_ready(Keys) of true->true; false->lists:foreach(fun(K)->request_chunk(K),request_objects(K) end,Keys),false end.
terrain_ready(Keys) ->
    C=ctx(),Chunks=maps:get(chunks,C),Objects=maps:get(object_chunks,C),
    lists:all(fun(Key)->maps:is_key(Key,Chunks) andalso not maps:is_key(Key,maps:get(stale_terrain,C,#{})) andalso maps:is_key(Key,Objects) andalso not maps:is_key(Key,maps:get(stale_objects,C,#{})) end,Keys).
%% Actions whose outcomes use only physical corners need no object refresh.
height_request(Keys)->
    C=ctx(),Ready=lists:all(fun(Key)->maps:is_key(Key,maps:get(chunks,C)) andalso
        not maps:is_key(Key,maps:get(stale_terrain,C,#{})) end,Keys),
    case Ready of true->true;false->[request_chunk(K)||K<-Keys],false end.
%% Stale objects are retained only after a verified nonstructural mutation.
%% Their tree, wall, door and mine collision state is still authoritative.
motion_request(Keys)->
    C=ctx(),Ready=lists:all(fun(Key)->maps:is_key(Key,maps:get(chunks,C)) andalso
        not maps:is_key(Key,maps:get(stale_terrain,C,#{})) andalso maps:is_key(Key,maps:get(object_chunks,C)) end,Keys),
    case Ready of true->true;false->terrain_request(Keys) end.
refresh_stale_objects()->
    %% Existing residency tick and two-read limit provide bounded retry work.
    Keys=lists:sort(maps:keys(maps:get(stale_objects,ctx(),#{}))),
    Last=case get({?MODULE,stale_object_cursor}) of undefined->none;V->V end,
    {Before,After}=lists:splitwith(fun(K)->K=<Last end,Keys),
    Page=lists:sublist(After++Before,2),[request_objects(K)||K<-Page],
    case Page of []->erase({?MODULE,stale_object_cursor});_->put({?MODULE,stale_object_cursor},lists:last(Page)) end,ok.
%% Movement can reuse a successful readiness check within the same tile page.
%% Removing either collision terrain or objects invalidates every such check
%% in this owner. The owner PID also fences cached checks across handoffs.
residency_epoch()->case get({?MODULE,residency_epoch}) of undefined->0;N->N end.
terrain_pending(Keys)->
    lists:any(fun({X,Y})->yonder_commits:holds(gate(),{chunk,world(),X,Y}) end,Keys).
%% Failure diagnostics only; bounded by the action's corner read footprint.
terrain_blockers(Keys) when length(Keys)=<16->
    C=ctx(),Now=erlang:monotonic_time(millisecond),
    [#{key=>K,dirty=>ets:member(yonder_replica_dirty,{self(),K}),
       terrain_write=>terrain_pending([K]),terrain_holder=>terrain_holder(K,Now),terrain_resident=>maps:is_key(K,maps:get(chunks,C)),
       terrain_stale=>maps:is_key(K,maps:get(stale_terrain,C,#{})),
       terrain_read=>lists:member(K,maps:values(maps:get(terrain_reads,C))),
       ecology_wait=>maps:is_key(K,maps:get(ecology_waiting,C,#{})),
       objects_resident=>maps:is_key(K,maps:get(object_chunks,C)),
       objects_stale=>maps:is_key(K,maps:get(stale_objects,C,#{})),
       object_read=>lists:member(K,maps:values(maps:get(object_reads,C))),
       object_retry_ms=>max(0,maps:get(K,maps:get(object_retry,C),Now)-Now)}||K<-Keys].
terrain_holder({X,Y},Now)->
    G=gate(),case maps:find({chunk,world(),X,Y},maps:get(resources,G)) of
        error->none;
        {ok,Token}->E=maps:get(Token,maps:get(entries,G)),{_,Context}=maps:get(context,E),
            (maps:with([phase],E))#{age_ms=>Now-maps:get(admitted_ms,E,Now),
                action=>maps:get(action,Context,none),kind=>maps:get(kind,Context,none),
                player=>maps:get(player,Context,none)}
    end.
replica_pending({cache_invalidated,Key})->replica_pending(Key);
replica_pending({cache_invalidated,Key,_Revision})->replica_pending(Key);
replica_pending({cooldowns,_,_})->false;
replica_pending({Scope,X,Y}) when Scope=:=objects;Scope=:=animal_objects;Scope=:=loose_objects->
    yonder_commits:replica_pending(gate(),{X,Y});
replica_pending({X,Y})->yonder_commits:replica_pending(gate(),{terrain,X,Y}).
invalidate_residency()->put({?MODULE,residency_epoch},residency_epoch()+1),ok.
%% There is one server-wide delivery in flight. Each recipient retains only
%% its current ticket, not an ever-growing map of visited chunk revisions.
%% Unrelated player writes and chunk loads must not invalidate this ticket.
object_changed(Key)->
    case get({?MODULE,tree_delivery}) of
        {Key,_}->erase({?MODULE,tree_delivery}),ok;
        _->ok
    end.
tree_delivery_stamp(Key,Ids) when length(Ids)=<2->
    case tree_delivery_ready(Key,Ids) of
        true->Stamp={self(),make_ref(),Ids},put({?MODULE,tree_delivery},{Key,Stamp}),{ok,Stamp};
        false->{error,busy}
    end.
tree_delivery_ready({X,Y}=Key,Ids)->
    Dirty=case ets:whereis(yonder_replica_dirty) of undefined->false;_->
        lists:any(fun(K)->ets:member(yonder_replica_dirty,{self(),K}) end,[Key,{objects,X,Y},{animal_objects,X,Y}]) end,
    %% Unrelated foreground writes cannot block publication indefinitely. A
    %% pending mutation of either delivered identity still fences its row; all
    %% completed writes to this chunk invalidate the ticket via object_changed.
    Gate=gate(),World=world(),
    not lists:any(fun(Id)->yonder_commits:holds(Gate,{entity,World,Id}) end,Ids) andalso not Dirty andalso
        not lists:member(Key,maps:values(maps:get(object_reads,ctx()))).
accept_tree_delivery({_,_,Ids}=Stamp,Key,NewRows) when length(NewRows)=<2->
    case get({?MODULE,tree_delivery})=:= {Key,Stamp} andalso
            lists:all(fun(#{id:=Id})->lists:member(Id,Ids) end,NewRows) andalso tree_delivery_ready(Key,Ids) of
        true->
            Resident=objects_loaded(Key),C=ctx(),Old=rows(),
            Changes=[R||#{id:=Id,revision:=Rev}=R<-NewRows,
                not Resident orelse case maps:find(Id,Old) of {ok,#{revision:=Have}}->Rev>Have;error->true end],
            Visible=[R||#{id:=Id,revision:=Rev}=R<-NewRows,
                not Resident orelse case maps:find(Id,Old) of {ok,#{revision:=Have}}->Rev>=Have;error->true end],
            case Resident of
                false->object_changed(Key),{ok,Changes,false};
                true->
                    Updated=lists:foldl(fun(#{id:=Id,deleted:=Deleted}=R,A)->
                        case Deleted of true->maps:remove(Id,A);false->A#{Id=>R} end end,Old,Changes),
                    Delta=lists:sum([tree_charge(maps:get(maps:get(id,R),Updated,none))-
                        tree_charge(maps:get(maps:get(id,R),Old,none))||R<-Changes]),
                    Prev=maps:get(Key,maps:get(object_chunks,C)),Cost=max(1024,Prev+Delta),Growth=Cost-Prev,
                    case maps:get(object_bytes,C)+Growth=<maps:get(object_limit,C) of
                        false->{error,residency_budget};
                        true->case yonder_router:reserve(objects,Growth) of
                            {error,_}->{error,residency_budget};
                            ok->object_changed(Key),set(C#{rows=>Updated,object_bytes=>maps:get(object_bytes,C)+Growth,
                                object_chunks=>(maps:get(object_chunks,C))#{Key=>Cost}}),{ok,Visible,true}
                        end
                    end
            end;
        _->{error,stale_delivery}
    end.
tree_charge(none)->0;
tree_charge(#{deleted:=true})->0;
tree_charge(R)->row_charge(R).
request_chunk({X,Y}=Key) ->
    yonder_router:watch(Key),
    C=ctx(),Pending=maps:get(terrain_reads,C),
    case (maps:is_key(Key,maps:get(chunks,C)) andalso not maps:is_key(Key,maps:get(stale_terrain,C,#{}))) orelse maps:is_key(Key,maps:get(ecology_waiting,C,#{})) orelse lists:member(Key,maps:values(Pending)) orelse map_size(Pending)+map_size(maps:get(ecology_waiting,C,#{}))>=8 orelse
        map_size(maps:get(chunks,C))+map_size(Pending)+map_size(maps:get(ecology_waiting,C,#{}))>=maps:get(terrain_limit,C) of
        true->ok;
        false->case yonder_router:reserve(terrain,1) of
            {error,_}->ok;
            ok->case case maps:get(ecology,C,false) of true->yonder_ecology_cache:watch(Key);false->ok end of
            {error,_}->yonder_router:reserve(terrain,-1);
            ok->case yonder_read_cache:submit(fenced({get_chunk,world(),X,Y})) of
            {ok,_,Ref}->set(C#{terrain_reads=>Pending#{Ref=>Key}});
            {error,_}->yonder_router:reserve(terrain,-1),unwatch_unresident_terrain(Key)
        end end end
    end.
terrain_message({ecology_ready,Key})->
    C=ctx(),Waiting=maps:get(ecology_waiting,C,#{}),
    case maps:take(Key,Waiting) of error->none;{Raw,Rest}->set(C#{ecology_waiting=>Rest}),install_terrain(Key,Raw) end;
terrain_message({yonder_cache,Ref,_}=Message)->
    case maps:take(Ref,maps:get(retired_reads,ctx(),#{})) of
        {Kind,Rest}->C=ctx(),set(C#{retired_reads=>Rest}),
            yonder_router:reserve(Kind,case Kind of terrain-> -1; objects-> -41943040 end),none;
        error->terrain_result(Message)
    end.
terrain_result({yonder_cache,Ref,Reply}) ->
    C=ctx(),
    case maps:take(Ref,maps:get(terrain_reads,C)) of
        error->none;
        {Key,Rest}->
            set(C#{terrain_reads=>Rest}),
            case Reply of
                {ok,Raw}->
                    case {maps:get(ecology,C,false),yonder_ecology_cache:peek(Key)} of
                        {true,pending}->set((ctx())#{ecology_waiting=>(maps:get(ecology_waiting,ctx(),#{}))#{Key=>Raw}}),none;
                        _->install_terrain(Key,Raw) end;
                _->yonder_router:reserve(terrain,-1),unwatch_unresident_terrain(Key),{retry,Key}
            end
    end.
install_terrain({X,Y}=Key,Raw)->
    C=ctx(),Chunks=maps:get(chunks,C),
    Required=case maps:get(Key,maps:get(stale_terrain,C,#{}),0) of R when is_integer(R)->R;_->0 end,
    case {maps:find(Key,Chunks),maps:get(revision,Raw)>=Required} of
        {_,false}->yonder_router:reserve(terrain,-1),{retry,Key};
        {{ok,#{revision:=Have}},_} when Have>map_get(revision,Raw)->
            %% A local commit may have overtaken this read's response. Keep
            %% the newer resident bytes; the next request retries the read.
            yonder_router:reserve(terrain,-1),{retry,Key};
        {Existing,true}->
            Chunk=Raw#{snapshot=>yonder_terrain:packed(Raw),overlays=>[]},
            %% Both old page and replacement read are charged until this swap.
            case Existing of {ok,_}->yonder_router:reserve(terrain,-1);error->ok end,
            set(C#{chunks=>Chunks#{Key=>Chunk},stale_terrain=>maps:remove(Key,maps:get(stale_terrain,C,#{}))}),
            {loaded,X,Y,Chunk}
    end.
unwatch_unresident_terrain(Key)->
    case maps:is_key(Key,maps:get(chunks,ctx())) of true->ok;false->yonder_ecology_cache:unwatch(Key) end.
terrain_status()->C=ctx(),#{pages=>map_size(maps:get(chunks,C)),pending=>map_size(maps:get(terrain_reads,C))+map_size(maps:get(ecology_waiting,C,#{})),limit=>maps:get(terrain_limit,C)}.
forget_chunks(Keys)->C=ctx(),
    Next=maps:without(Keys,maps:get(chunks,C)),Waiting=maps:get(ecology_waiting,C,#{}),
    NextWaiting=maps:without(Keys,Waiting),
    case map_size(Next)=/=map_size(maps:get(chunks,C)) of true->invalidate_residency();false->ok end,
    ok=yonder_router:reserve(terrain,map_size(Next)-map_size(maps:get(chunks,C))+map_size(NextWaiting)-map_size(Waiting)),
    set(C#{chunks=>Next,ecology_waiting=>NextWaiting,stale_terrain=>maps:without(Keys,maps:get(stale_terrain,C,#{}))}),[begin yonder_ecology_cache:unwatch(K),unwatch_unused(K) end || K<-Keys],ok.

wait_ready(Deadline) ->
    case yonder_db_pool:status() of
        #{connected:=N} when N>0 -> ok;
        _ -> case erlang:monotonic_time(millisecond)<Deadline of
            true -> receive after 20 -> wait_ready(Deadline) end;
            false -> error(postgresql_not_ready)
        end
    end.

load_distant(Y,X,Grid,Occ)->
    #{points:=Points,occupancy:=Trees,next:=Next}=required({terrain_overview,world(),generation(),Y,X}),
    Updated=lists:foldl(fun({{Tx,Ty},Corner},Acc)->yonder_distant:update(Acc,Tx,Ty,Corner) end,Grid,Points),
    #{sx:=Sx,stride:=S}=Grid,
    Occupancy=lists:foldl(fun({{Tx,Ty},N},A)->array:set(((Ty+S-1) div S)*Sx+(Tx+S-1) div S,min(255,N),A) end,Occ,Trees),
    case Next of done->{Updated,Occupancy}; {Ny,Nx}->load_distant(Ny,Nx,Updated,Occupancy) end.
load_tree_overview(After,Occ,#{stride:=S,sx:=Sx}=Grid)->
    Rows=required({tree_overview,world(),generation(),After}),
    Next=lists:foldl(fun({_,Payload},A)->
        #{tile_x:=Tx,tile_y:=Ty}=yonder_tree_payload:decode(Payload),
        case Tx rem S<16 andalso Ty rem S<16 of
            true->K=(Ty div S)*Sx+Tx div S,array:set(K,min(255,array:get(K,A)+1),A);false->A end
    end,Occ,Rows),
    case Rows of []->Next; _->{Id,_}=lists:last(Rows),load_tree_overview(Id,Next,Grid) end.
request_objects({X,Y}=Key)->
    yonder_router:watch(Key),
    C=ctx(),Pending=maps:get(object_reads,C),
    case maps:get(Key,maps:get(object_retry,C),erlang:monotonic_time(millisecond)-1)>erlang:monotonic_time(millisecond) orelse (maps:is_key(Key,maps:get(object_chunks,C)) andalso not maps:is_key(Key,maps:get(stale_objects,C,#{}))) orelse lists:member(Key,maps:values(Pending)) orelse map_size(Pending)>=2
        orelse maps:get(object_bytes,C)+(map_size(Pending)+1)*41943040>maps:get(object_limit,C) of
        true->ok;
        false->case yonder_router:reserve(objects,41943040) of
            {error,_}->ok;
            ok->case yonder_read_cache:submit(fenced({object_bundle,world(),generation(),X,Y})) of
                {ok,_,Ref}->set(C#{object_reads=>Pending#{Ref=>Key}}); _->yonder_router:reserve(objects,-41943040) end end
    end.
object_message({yonder_cache,Ref,Reply})->
    C=ctx(),case maps:take(Ref,maps:get(object_reads,C)) of
        error->none;
        {Key,Rest}->set(C#{object_reads=>Rest}),case Reply of
            {ok,Bundle}->
                Replacing=maps:is_key(Key,maps:get(object_chunks,C)),
                case Replacing of true->Revision=stream_revision(Key),forget_objects(Key),
                    put({?MODULE,stream_revision,Key},Revision);false->ok end,
                put(regional_object_reservation,41943040),{loaded,Key,accept_objects(Key,Bundle),Replacing};
            _->yonder_router:reserve(objects,-41943040),C1=ctx(),Retry=maps:get(object_retry,C1),
                Delay=object_retry_delay(Reply),
                case map_size(Retry)<1024 of true->set(C1#{object_retry=>Retry#{Key=>erlang:monotonic_time(millisecond)+Delay}}); false->ok end,
                {retry,Key}
        end
    end.
%% An invalidated snapshot is a successful read overtaken by a committed edit,
%% not a storage outage. The next terrain tick may retry it; one-second pauses
%% here otherwise freeze nearby movement even with no database work in flight.
%% Admission refusal gets a modest delay, while storage faults retain backoff.
%% Existing two-read/owner, shared eight-read and memory reservations still apply.
object_retry_delay({error,revision_conflict})->yonder_metrics:add(object_read_revision_conflict),20;
object_retry_delay({error,container_not_found})->yonder_metrics:add(object_read_revision_conflict),20;
object_retry_delay({error,invalidated})->yonder_metrics:add(object_read_invalidated),20;
object_retry_delay({error,busy})->yonder_metrics:add(object_read_admission_busy),100;
object_retry_delay(Reply)->yonder_metrics:add(object_read_failed),
    logger:warning("object replica read failed: ~P",[Reply,5]),1000.
accept_objects(Key,#{surface:=Objects,buried:=Buried,rows:=Rows,cooldowns:=Cool}=Bundle)->
    object_changed(Key),
    ReferenceCost=case maps:find(geology,Bundle) of {ok,Reference}->yonder_mining:load_reference(Key,Reference);error->0 end,
    {Trees,Walls,Items}=lists:foldl(fun
        ({tree,T},{Ts,Ws,Is})->{Ts#{maps:get(id,T)=>T},Ws,Is};
        ({wall,#{edge:=E,type:=T,quality:=Q}},{Ts,Ws,Is})->{Ts,Ws#{E=>{T,Q}},Is};
        ({item,I},{Ts,Ws,Is})->{Ts,Ws,Is#{maps:get(id,I)=>I}}
    end,{#{},#{},#{}},Objects),
    BuriedMap=lists:foldl(fun({item,I},A)->K={maps:get(tile_x,I),maps:get(tile_y,I)},A#{K=>[I|maps:get(K,A,[])]} end,#{},Buried),
    C=ctx(),Cost=erlang:external_size(maps:remove(geology,Bundle))*8+map_size(Rows)*1024+1024,
    true=maps:get(object_bytes,C)+Cost+ReferenceCost=<maps:get(object_limit,C),
    Reserved=case erase(regional_object_reservation) of undefined->0; N->N end,
    ok=yonder_router:reserve(objects,Cost+ReferenceCost-Reserved),
    Boot=case maps:get(loading,C) of true->C#{walls=>maps:merge(maps:get(walls,C),Walls),items=>maps:merge(maps:get(items,C),Items),buried=>maps:merge(maps:get(buried,C),BuriedMap)}; false->C end,
    set(Boot#{rows=>maps:merge(maps:get(rows,C),Rows),cooldowns=>maps:merge(maps:get(cooldowns,C),Cool),
        object_bytes=>maps:get(object_bytes,C)+Cost+ReferenceCost,object_chunks=>(maps:get(object_chunks,C))#{Key=>Cost}}),
    {Trees,Walls,Items,BuriedMap,Cool}.
object_status()->C=ctx(),#{pages=>map_size(maps:get(object_chunks,C)),pending=>map_size(maps:get(object_reads,C)),
    bytes=>maps:get(object_bytes,C),limit=>maps:get(object_limit,C),rows=>map_size(rows())}.
forget_objects(Key)->
    C=ctx(),case maps:take(Key,maps:get(object_chunks,C)) of
        error->ok;
        {Cost,Rest}->
            invalidate_residency(),
            object_changed(Key),
            ReferenceFreed=yonder_mining:clear_cache(Key),
            ok=yonder_router:reserve(objects,-Cost-ReferenceFreed),
            put({?MODULE,stream_revision,Key},stream_revision(Key)+1),
            Rows=maps:get(rows,C),
            Keep=maps:filter(fun(Id,R)->object_owner(Id,Rows,64)=/=Key orelse referenced_expansion(R,Rest,Rows,64) end,Rows),
            set(C#{rows=>Keep,object_chunks=>Rest,object_bytes=>maps:get(object_bytes,C)-Cost-ReferenceFreed,
                cooldowns=>maps:filter(fun({X,Y},_)->{X div 32,Y div 32}=/=Key end,maps:get(cooldowns,C)),
                cooldown_stale=>maps:remove(Key,maps:get(cooldown_stale,C,#{})),
                stale_objects=>maps:remove(Key,maps:get(stale_objects,C,#{}))}),
            unwatch_unused(Key)
    end.
load_world() -> C=ctx(),{maps:get(walls,C),maps:get(items,C)}.
load_buried() -> C=ctx(),B=maps:get(buried,C),set(C#{loading=>false,walls=>#{},items=>#{},buried=>#{}}),B.
load_forage_until() -> maps:map(fun(_,#{until_ms:=U})->U end,maps:get(cooldowns,ctx())).

get_account(User) ->
    case query({get_account,User}) of not_found->none; {ok,#{salt:=S,hash:=H}}->{ok,S,H}; Error->Error end.
register_account(User,Salt,Hash) ->
    case query({create_account,User,Salt,Hash}) of
        {ok,created} -> {ok,Salt,Hash};
        {error,account_exists} -> get_account(User);
        Error -> Error
    end.
cache(#{id:=Id}=Row) -> C=ctx(),set(C#{rows=>(maps:get(rows,C))#{Id=>Row}}).
rows() -> maps:get(rows,ctx()).
row(Id) -> maps:get(Id,rows()).
load_player(User) ->
    case query({get_player_identity,world(),generation(),User}) of
        not_found -> none;
        {ok,Id} ->
            case maps:get(region_owner,ctx(),none) of
                {_,_}->ok=query({recover_player,world(),generation(),Id}); _->ok end,
            #{entity:=Row,checkpoint:=CP} = required({get_entity_state,world(),generation(),Id}),
            cache(Row),
            put({?MODULE,checkpoint,Id},case CP of #{sequence:=SavedSequence}->SavedSequence; _->0 end),
            {ok,Life} = yonder_checkpoints:restore(generation(),Row,CP),
            #{version:=1,username:=User,skills:=Skills,inventory_order:=Order,selected:=Selected} =
                binary_to_term(maps:get(payload,Row),[safe]),
            Children = load_children(Row,0,maps:get(revision,Row),[],#{Id=>true},64),
            Index = maps:from_list([{maps:get(id,I),I} || I<-Children]),
            true = lists:sort(Order)=:=lists:sort(maps:keys(Index)),
            Inv = [maps:get(I,Index) || I<-Order],
            Slot = selected_slot(Selected,Order,0),
            {ok,(maps:without([version],Life))#{username=>User,entity_id=>Id,
                owner_epoch=>maps:get(owner_epoch,Row),entity_revision=>maps:get(revision,Row),
                selected_water=>maps:get(selected_water,binary_to_term(maps:get(payload,Row),[safe]),none),
                strength_trained_at=>maps:get(strength_trained_at,binary_to_term(maps:get(payload,Row),[safe]),0),
                strength_decay_at=>maps:get(strength_decay_at,binary_to_term(maps:get(payload,Row),[safe]),0),
                skills=>maps:merge(maps:from_list([{S,1.0}||S<-yonder_catalogue:skills()]),Skills),equipment=>maps:get(equipment,binary_to_term(maps:get(payload,Row),[safe]),#{main_hand=>0,off_hand=>0}),inventory=>Inv,selected=>Slot}};
        Error -> error({player_load_failed,Error})
    end.
selected_slot(none,_,_) -> none;
selected_slot(Id,[Id|_],N) -> N;
selected_slot(Id,[_|Rest],N) -> selected_slot(Id,Rest,N+1);
selected_slot(_,[],_) -> error(invalid_selected_identity).
player_request(User,{X,Y}) ->
    %% Returning players need no candidate character or starter identities.
    %% A missing identity continues asynchronously through the creation path.
    {load_player,world(),generation(),User,{X,Y},none}.
create_player_request(User,{X,Y}=Spawn) ->
    %% Reserve enough local capacity before consuming any IDs. A first-join
    %% burst can wait for the existing bounded refill without wasting a kit.
    ensure_join_ids(),
    P=yonder_player:new(User,Spawn),Id=allocate(player),
    Row=located(#{id=>Id,kind=>player,owner_epoch=>1,container_id=>null,payload_version=>1,
        payload=>yonder_transfer_pg:player_snapshot_payload(P)},X,Y),
    {load_player,world(),generation(),User,Spawn,yonder_starter:attach(P,Row,fun next_item_id/0)}.
ensure_join_ids()->
    Missing=[Kind||{Kind,Count}<-[{player,1},{item,yonder_starter:item_count()}],
        case get({?MODULE,ids,Kind}) of Ids when is_list(Ids)->length(Ids)<Count;_->true end],
    case Missing of []->ok;_->[refill_ids(Kind)||Kind<-Missing],throw({storage_busy,identities}) end.
accept_player(#{player:=#{entity_id:=Id}=Player,rows:=Rows,checkpoint:=Sequence}) ->
    C=ctx(),set(C#{rows=>maps:merge(maps:get(rows,C),Rows)}),
    put({?MODULE,checkpoint,Id},Sequence),Player.

load_or_new_player(User,Spawn) ->
    case load_player(User) of
        none ->
            Player = yonder_player:new(User,Spawn), Id = allocate(player),
            R = located(#{id=>Id,kind=>player,owner_epoch=>1,container_id=>null,payload_version=>1,
                payload=>yonder_transfer_pg:player_snapshot_payload(Player)},element(1,Spawn),element(2,Spawn)),
            case query({create_player_identity,world(),generation(),User,yonder_starter:attach(Player,R,fun next_item_id/0)}) of
                {ok,_,_} -> load_or_new_player(User,Spawn);
                Error -> error({player_creation_failed,Error})
            end;
        {ok,Data} ->
            P = maps:merge(yonder_player:new(User,Spawn),Data),
            P#{condition=>yonder_condition:from_store(maps:get(condition,Data))}
    end.
load_item(_,_,0) -> error(container_depth_budget);
load_item(#{id:=Id,payload:=Payload}=Row,Seen,Depth) ->
    false = maps:is_key(Id,Seen), cache(Row),
    #{version:=1,item:=Body} = binary_to_term(Payload,[safe]),
    Item = yonder_item:canonical_surface(Body#{id=>Id}),
    case yonder_lock:has_children(Item) of
        false -> Item;
        true ->
            Children=load_children(Row,0,maps:get(revision,Row),[],Seen#{Id=>true},Depth-1),
            yonder_lock:restore(Item,yonder_transfer_pg:ordered_contents(Payload,Children))
    end.
load_children(#{id:=Id}=Parent,After,Expected,Acc,Seen,Depth) ->
    #{rows:=Rows,revision:=Revision,next:=Next,more:=More} = required(
        {container_slice,world(),generation(),Id,Expected,After,128,65536}),
    Items = [load_item(R,Seen,Depth) || R<-Rows],
    Added = lists:reverse(Items,Acc),
    case More of false->lists:reverse(Added); true->load_children(Parent,Next,Revision,Added,Seen,Depth) end.

allocate(Kind) ->
    Key = {?MODULE,ids,Kind},
    case get(Key) of
        [Id|Rest] ->
            put(Key,Rest),absent(Id),
            case length(Rest)=<64 of true->refill_ids(Kind); false->ok end,Id;
        _ -> refill_ids(Kind),throw({storage_busy,identities})
    end.
refill_ids(Kind) ->
    Pending=maps:get(allocations,ctx()),
    case lists:any(fun({K,_})->K=:=Kind end,maps:values(Pending)) of
        true->ok;
        false->case yonder_db_pool:submit({allocate,Kind,128}) of
            {ok,Pool,Ref}->
                C=ctx(),set(C#{allocations=>Pending#{Ref=>{Kind,monitor(process,Pool)}}});
            {error,_}->ok
        end
    end.
allocation_message({yonder_db,Ref,Reply}) ->
    C=ctx(),
    case maps:take(Ref,maps:get(allocations,C)) of
        error->ok;
        {{Kind,Monitor},Rest}->
            demonitor(Monitor,[flush]),set(C#{allocations=>Rest}),
            case Reply of
                {ok,Ids}->Key={?MODULE,ids,Kind},put(Key,get(Key)++Ids);
                _->ok
            end
    end;
allocation_message({'DOWN',Monitor,process,_,_}) ->
    C=ctx(),set(C#{allocations=>maps:filter(fun(_,{_,M})->M=/=Monitor end,maps:get(allocations,C))});
allocation_message(_)->ok.

absent(Id) -> C=ctx(),set(C#{rows=>(maps:get(rows,C))#{Id=>absent}}).
next_item_id() -> allocate(item).
next_animal_id() -> allocate(animal).
peek_item_id() ->
    Key={?MODULE,ids,item},case get(Key) of
        [Id|_] -> Id;
        _ -> Id=allocate(item),put(Key,[Id|get(Key)]),Id
    end.
located(R,X,Y) -> R#{region_x=>trunc(X) div 256,region_y=>trunc(Y) div 256,
    chunk_x=>trunc(X) div 32,chunk_y=>trunc(Y) div 32}.
operation() ->
    <<A:32,B:16,C:16,D:16,E:48>> = crypto:strong_rand_bytes(16),
    iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).

save_player(#{entity_id:=Id}=P) ->
    R=row(Id),
    case yonder_transfer_pg:player_matches(maps:get(payload,R),P) of
        true -> checkpoint(P,R);
        false -> {ok,Old}=load_player(maps:get(username,P)),
            commit_economy(yonder_economy:plan(Old,P,[]))
    end.
checkpoint(P,R) ->
    %% A restart uses the saved sequence as the baseline, not a VM-local counter.
    Id=maps:get(id,R), Key={?MODULE,checkpoint,Id},
    Seq = case get(Key) of
        undefined -> case query({get_checkpoint,world(),Id}) of {ok,#{sequence:=S}}->S+1; not_found->1 end;
        S -> S+1
    end,
    put(Key,Seq),
    query({checkpoint,world(),generation(),[#{id=>Id,owner_epoch=>maps:get(owner_epoch,R),
        entity_revision=>maps:get(revision,R),sequence=>Seq,payload=>yonder_checkpoints:payload(P)}]}).
commit_transfer(Plan) ->
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary(Plan,[deterministic])),
    case yonder_civic_actions:decorate(yonder_transfer_pg:request(world(),generation(),Op,Hash,Plan,rows()),Plan) of
        {ok,Q}->commit(Q); Error->Error
    end.
%% All continuations run in the world owner, alongside its row cache. The gate
%% retains the exact materialized request through an uncertain completion.
gate() -> maps:get(commits,ctx()).
set_gate(Gate) -> C=ctx(),set(C#{commits=>Gate}).
commit_status() -> yonder_commits:status(gate()).
pending_player(Id) -> checkpoint_held(Id) orelse yonder_commits:holds(gate(),{entity,world(),Id}).
checkpoint_held(Id) -> maps:is_key(Id,maps:get(checkpoint_holds,ctx(),#{})).
hold_checkpoints(Ids) -> C=ctx(),set(C#{checkpoint_holds=>maps:merge(maps:get(checkpoint_holds,C,#{}),maps:from_keys(Ids,true))}).
release_checkpoints(Ids) -> C=ctx(),set(C#{checkpoint_holds=>maps:without(Ids,maps:get(checkpoint_holds,C,#{}))}).
player_revision(Id)->maps:get(revision,maps:get(Id,rows(),#{}),0).
command_request(Q,Plan,Context)->
    case maps:get(kind,Context,none) of
        Kind when Kind=:=logout; Kind=:=death -> {interrupt_mutate,Q};
        _->case maps:find(command,Plan) of
            {ok,Command}->
                {Final,Status}=yonder_commands:completion(Plan,Context),
                {command_mutate,maps:without([from,wire],Command#{final=>Final,status=>Status}),Q};
            error->Q
        end
    end.

submit_transfer(Plan,Context) ->
    case yonder_trade:guard(Plan) andalso yonder_document_actions:movable(Plan) of false->{error,item_reserved};true->submit_transfer_unreserved(Plan,Context) end.
submit_transfer_unreserved(Plan,Context) ->
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary(Plan,[deterministic])),
    case yonder_civic_actions:decorate(yonder_transfer_pg:request(world(),generation(),Op,Hash,Plan,rows()),Plan) of
        {ok,Q} ->
            case submit_live(fenced({live_mutate,command_request(Q,Plan,Context)}),Plan,{Q,Context}) of
                {ok,Token,Next} -> set_gate(Next),{ok,Token};
                {error,Reason,_} -> {error,Reason}
            end;
        Error -> Error
    end.
checkpoint_conflict({mutate,_,Actor,_,_,_,Expected,_,_})->
    lists:any(fun checkpoint_held/1,[Actor|[Id || {Id,_,_}<-Expected]]).
submit_live(Wire,Plan,{Q,_}=Entry)->
    case checkpoint_conflict(Q) of
        true->{error,conflict_in_flight,gate()};
        false->submit_live_ready(Wire,Plan,Entry)
    end.
submit_live_ready(Wire,Plan,{Q,Context})->
    C=ctx(),Delta=object_deltas(Q,Plan),Growth=lists:sum([max(0,D) || D<-maps:values(Delta)]),
    {mutate,_,_,_,_,_,Expected,Changes,_}=Q,
    Footprint=[R || {_,R}<-maps:to_list(maps:with([I || {I,_,_}<-Expected],rows()))]++[R || {put,R}<-Changes],
    Context1=Context#{replica_chunks=>replica_chunks(Footprint,Changes),
        replica_terrain=>maps:from_keys([{X,Y}||{terrain,X,Y,_,_}<-Changes],true)},
    [yonder_router:watch({maps:get(chunk_x,R),maps:get(chunk_y,R)}) || R<-Footprint,is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null],
    #{bytes:=Pending}=commit_status(),
    case Growth=:=0 orelse maps:get(object_bytes,C)+map_size(maps:get(object_reads,C))*41943040+Pending+Growth=<maps:get(object_limit,C) of
        true->case yonder_router:reserve(objects,Growth) of
            ok->
                Cost=erlang:external_size({Wire,Plan,{Q,Context1}})*8+131072,
                case yonder_router:reserve(commits,Cost) of
                    {error,R}->yonder_router:reserve(objects,-Growth),{error,R,gate()};
                    ok->case yonder_commits:submit(gate(),Wire,Plan,{Q,Context1#{regional_growth=>Growth,regional_commit_bytes=>Cost}}) of
                        {error,_,_}=Error->yonder_router:reserve(objects,-Growth),yonder_router:reserve(commits,-Cost),Error;
                        {deferred,Token,Next}->
                            yonder_metrics:add(commit_admission_deferred),
                            erlang:send_after(25,self(),{retry_commit,Token}),{ok,Token,Next};
                        Accepted->Accepted end
                end;
            {error,R}->{error,R,gate()} end;
        false->
            %% Admission failure diagnostics: bounded scalar costs, no entity
            %% payloads or per-player labels. Distinguish retained data from
            %% temporary read/commit reservations before changing any budget.
            yonder_metrics:add(mutation_residency_rejections),
            logger:warning("mutation residency rejected: resident=~p reads=~p commits=~p growth=~p limit=~p",
                [maps:get(object_bytes,C),map_size(maps:get(object_reads,C))*41943040,
                 Pending,Growth,maps:get(object_limit,C)]),
            {error,residency_budget,gate()}
    end.
replica_chunks(Rows,Changes)->
    Roots=[R||R<-Rows,is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null],
    ObjectKeys=lists:append([begin
        Anchor={maps:get(chunk_x,R),maps:get(chunk_y,R)},
        Extra=case maps:get(kind,R) of
            K when K=:=item;K=:=wall->case yonder_expansion_storage:decode(maps:get(payload,R)) of
                #{item:=I}->yonder_expansion_storage:chunks(I);
                #{edge:=E}->yonder_expansion_storage:chunks(#{edge=>E});
                _->[] end;
            _->[] end,
        [Anchor|Extra]
    end||R<-Roots]),
    %% Height pages have their own write fence and remain resident while
    %% refreshing. Only the authoritative cooldown page needs an object fence.
    Keys=ObjectKeys++[{X div 32,Y div 32}||{cooldown,_,X,Y,_,_}<-Changes],
    maps:from_keys(Keys,true).

object_deltas({mutate,_,_,_,_,_,_,Changes,_},Plan)->
    Old=rows(),New=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R}; ({delete,I},A)->maps:remove(I,A); (_,A)->A end,Old,Changes),
    Changed=[case E of {put,R}->maps:get(id,R); {delete,I}->I end || E<-Changes,element(1,E)=:=put orelse element(1,E)=:=delete],
    Items=maps:get(inventory,maps:get(before,Plan,#{}),[])++maps:get(inventory,maps:get(player,Plan,#{}),[])++
        [I || {put,I}<-maps:get(ground,Plan,[])]++[I || {_,I}<-maps:get(expected_ground,Plan,[]),is_map(I)]++
        [I || K<-[old,next],{ok,I}<-[maps:find(K,Plan)],is_map(I)],
    Ids=lists:usort(Changed++lists:append([item_ids(I) || I<-Items])),
    lists:foldl(fun(I,A)->charge_object(I,New,1,charge_object(I,Old,-1,A)) end,#{},Ids).
item_ids(I)->[maps:get(id,I)|lists:append([item_ids(C) || C<-yonder_lock:children(I)])].
row_charge(R)->
    Defaults=#{owner_epoch=>1,container_id=>null,payload_version=>1,spatial_key=>null,buried=>false},
    Stable=maps:with([id,kind,owner_epoch,region_x,region_y,chunk_x,chunk_y,container_id,payload_version,payload,spatial_key,buried],maps:merge(Defaults,R)),
    erlang:external_size(Stable)*8+1024.

charge_object(Id,Rows,Sign,Acc)->
    case object_owner(Id,Rows,64) of
        none->Acc;
        Key->case maps:is_key(Key,maps:get(object_chunks,ctx())) of
            false->Acc;
            true->R=maps:get(Id,Rows),Cost=row_charge(R),
                Acc#{Key=>maps:get(Key,Acc,0)+Sign*Cost}
        end
    end.
object_owner(_,_,0)->none;
object_owner(Id,Rows,N)->
    case maps:get(Id,Rows,absent) of
        #{kind:=player}->none;
        #{deleted:=true}->none;
        #{container_id:=Parent} when Parent=/=null->object_owner(Parent,Rows,N-1);
        #{chunk_x:=X,chunk_y:=Y}->{X,Y};
        _->none
    end.

commit_message(Message) ->
    allocation_message(Message),
    ExpiryEffects=expiry_message(Message),
    {Effects,Next}=yonder_commits:handle(Message,gate()),set_gate(Next),
    [case Effect of
        {apply,Token,Plan,{Result,Metadata},{Q,Context}} ->
            yonder_router:reserve(commits,-maps:get(regional_commit_bytes,Context,0)),
            applied(Q,Metadata#{residency_plan=>Plan,animal_deltas=>maps:get(kind,Context,none)=:=animal_sim,
                object_event_deltas=>complete_object_events(Q,Plan),
                collision_stable=>collision_stable_changes(Q,Plan),
                regional_growth=>maps:get(regional_growth,Context,0)}),{apply,Token,Plan,Result,Context};
        {failed,Token,Reason,{_,Context}} -> yonder_router:reserve(commits,-maps:get(regional_commit_bytes,Context,0)),yonder_router:reserve(objects,-maps:get(regional_growth,Context,0)),{failed,Token,Reason,Context};
        {uncertain,Token,{_,Context}} -> {uncertain,Token,Context};
        Other -> Other
    end || Effect<-Effects]++ExpiryEffects.
%% Ground transfers already send reliable identity-based spawn/remove events.
%% Use that path only when every affected root is represented, and leave
%% structural/tree mutations on their existing full recovery path.
complete_object_events({mutate,_,_,_,_,_,Expected,Changes,_},Plan)->
    case maps:get(trees,Plan,[])=:=[] andalso maps:get(walls,Plan,[])=:=[] andalso maps:get(legacy_remove,Plan,[])=:=[] of
        false->false;
        true->
            Events=maps:from_keys([maps:get(id,I)||{Kind,I}<-maps:get(events,Plan,[]),
                Kind=:=spawn orelse Kind=:=remove],true),
            Roots=[R||R<-[maps:get(Id,rows(),absent)||{Id,_,_}<-Expected]++[R||{put,R}<-Changes],
                is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null],
            lists:all(fun(R)->lists:member(maps:get(kind,R),[item,animal]) andalso
                maps:is_key(maps:get(id,R),Events) end,Roots)
    end.

collision_stable_changes({mutate,_,_,_,_,_,Expected,Changes,_},Plan)->
    Roots=[R||R<-[maps:get(Id,rows(),absent)||{Id,_,_}<-Expected]++[R||{put,R}<-Changes],
        is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null],
    lists:all(fun({Id,Revision,_})->Revision=:=0 orelse is_map(maps:get(Id,rows(),absent)) end,Expected) andalso
    maps:get(trees,Plan,[])=:=[] andalso maps:get(walls,Plan,[])=:=[] andalso
    maps:get(legacy_remove,Plan,[])=:=[] andalso lists:all(fun collision_stable_row/1,Roots).
collision_stable_row(#{kind:=animal})->true;
collision_stable_row(#{kind:=item,payload:=Payload})->
    case binary_to_term(Payload,[safe]) of
        #{item:=I}->maps:get(type,I,none)=/=mine_section andalso
            not lists:any(fun(K)->maps:is_key(K,I) end,[edge,sections,tiles,vessel,mining]);
        _->false end;
collision_stable_row(_)->false.

retry_commit(Token) ->
    case yonder_commits:retry(Token,gate()) of
        {ok,Next} -> set_gate(Next),ok;
        {deferred,Delay,Next} -> set_gate(Next),{deferred,Delay};
        {error,Reason,_} -> {error,Reason}
    end.

submit_decay(Old,Next,Context) ->
    Now=maps:get(now,Context,erlang:system_time(millisecond)),
    Spilled=yonder_burial_pg:decay_spills(Old,Next,Now),
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary({Old,Next},[deterministic])),
    case yonder_burial_pg:ground_decay(world(),generation(),Op,Hash,{Old,Next},rows(),Spilled) of
        {ok,{mutate,W,A,O,G,H,Locks,Writes,R}} ->
            %% A command waiting for its decay preflight also reserves its actor.
            Extra=case maps:get(player,Context,none) of
                none -> [];
                Id -> PR=row(Id),[{Id,maps:get(revision,PR),maps:get(owner_epoch,PR)}]
            end,
            Q={mutate,W,A,O,G,H,lists:usort(Extra++Locks),Writes,R},
            case submit_live(fenced({live_mutate,Q}),#{old=>Old,next=>Next,spilled=>Spilled},{Q,Context}) of
                {ok,Token,Gate} -> set_gate(Gate),{ok,Token};
                {error,Reason,_} -> {error,Reason}
            end;
        Error -> Error
    end.

submit_economy(Plan,Context) ->
    %% Passive damage must invalidate an offer, never provide protection from
    %% combat because the damaged equipment happens to be reserved.
    case maps:get(kind,Context,none) of
        K when K=:=pvp_hit;K=:=combat_hit;K=:=combat_begin;K=:=animal_attack;K=:=condition ->
            yonder_trade:cancel(maps:get(id,maps:get(before,Plan))),
            case maps:get(pvp_attacker,Plan,none) of #{before:=Attacker}->yonder_trade:cancel(maps:get(id,Attacker));_->ok end;
        _->ok end,
    case yonder_trade:guard(Plan) of
        false->case maps:get(settled_inventory,Plan,false) of
            true->yonder_trade:cancel(maps:get(id,maps:get(before,Plan))),submit_economy_unreserved(Plan,Context);
            false->case maps:get(kind,Context,none) of
            settlement->yonder_trade:cancel(maps:get(id,maps:get(before,Plan))),submit_economy_unreserved(Plan,Context);
            Kind when Kind=:=death;Kind=:=pvp_hit;Kind=:=combat_hit;Kind=:=combat_begin;Kind=:=animal_attack;Kind=:=condition->yonder_trade:cancel(maps:get(id,maps:get(before,Plan))),submit_economy_unreserved(Plan,Context);
            _->{error,item_reserved_for_trade} end end;
        true->submit_economy_unreserved(Plan,Context) end.
submit_economy_unreserved(Plan,Context) ->
    case economy_request(Plan) of
        {ok,Q} ->
            Wire=case maps:find(pvp_owner,Plan) of
                {ok,{Id,Owner}}->{combat_owner,Id,Owner,{live_mutate,Q}};
                error->{live_mutate,command_request(Q,Plan,Context)} end,
            case submit_live(fenced(Wire),Plan,{Q,Context}) of
                {ok,Token,Next} -> set_gate(Next),{ok,Token};
                {error,Reason,_} -> {error,Reason}
            end;
        Error -> Error
    end.

commit_economy(Plan) ->
    case economy_request(Plan) of {ok,Q}->commit(Q); Error->Error end.
economy_request(Plan) ->
    try economy_projection(Plan)
    catch throw:{storage_busy,_}->{error,identity_unavailable} end.
economy_projection(Plan) ->
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary(Plan,[deterministic])),
    WallIds=maps:from_list([{Edge,allocate(wall)} || {Edge,_,_}<-maps:get(walls,Plan,[])]),
    View=(maps:with([width,height,chunks],ctx()))#{wall_ids=>WallIds,cooldowns=>maps:get(cooldowns,ctx())},
    %% Missing cooldowns in an activated local chunk are authoritative absence.
    Cool=lists:foldl(fun({XY,_,_},A)->case maps:is_key(XY,A) of true->A; false->A#{XY=>absent} end end,
        maps:get(cooldowns,View),maps:get(cooldowns,Plan,[])),
    yonder_civic_actions:decorate(yonder_economy_pg:request(world(),generation(),Op,Hash,Plan,maps:merge(rows(),maps:get(pvp_rows,Plan,#{})),View#{cooldowns=>Cool}),Plan).

commit(Q) ->
    case checkpoint_conflict(Q) orelse yonder_commits:conflicts(gate(),Q) of
        true -> {error,conflict_in_flight};
        false -> commit_unlocked(Q)
    end.
commit_unlocked(Q) ->
    case query(Q) of
        {ok,_,committed} -> applied(Q),ok;
        {ok,_,replayed} -> exit(storage_replay_requires_reload);
        {error,database_error} -> exit(storage_outcome_unknown);
        Error -> Error
    end.
applied({mutate,_,_,_,_,_,_,Changes,_}=Q) ->
    Cooldowns=maps:from_list([begin
        {ok,V}=query({get_cooldown,world(),K,X,Y}),{{X,Y},V}
    end || {cooldown,K,X,Y,_,_}<-Changes]),
    Surfaces=maps:from_list([begin {ok,Packet}=query({ecology_surface,world(),generation(),X,Y}),{{X,Y},Packet}
        end||{ecology,X,Y,_,_,_,_}<-Changes]),
    applied(Q,#{cooldowns=>Cooldowns,ecology=>Surfaces}).
applied({mutate,W,_,_,_,_,Expected,Changes,_},Metadata) ->
    maps:foreach(fun(Key,<<1,0,R:64/little,_/binary>>=Packet)->
        _=yonder_ecology_cache:publish(Key,R,Packet) end,maps:get(ecology,Metadata,#{})),
    CachedBefore=[maps:get(Id,rows(),absent) || {Id,_,_}<-Expected],
    ChangedRows=[R || {put,R}<-Changes],
    ObjectKeys=lists:usort(lists:append([object_resource_keys(W,R) || R<-CachedBefore++ChangedRows,is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null])),
    [object_changed({X,Y})||{objects,_,X,Y}<-ObjectKeys],
    Neighbours=lists:usort([{objects,W,X+Dx,Y+Dy} || {objects,_,X,Y}<-ObjectKeys,Dx<-[-1,0,1],Dy<-[-1,0,1],X+Dx>=0,Y+Dy>=0]),
    invalidate_stream_revisions(Neighbours,maps:get(animal_deltas,Metadata,false) orelse maps:get(object_event_deltas,Metadata,false)),
    CooldownResources=lists:usort([{objects,W,X div 32,Y div 32} || {cooldown,_,X,Y,_,_}<-Changes]),
    SceneResources=lists:usort(ObjectKeys++[{chunk,W,X,Y} || {terrain,X,Y,_,_}<-Changes]++
        lists:append([[{entity,W,Id},{container,W,Id}] || {Id,_,_}<-Expected])),
    Resources=lists:usort(SceneResources++CooldownResources),
    Deltas=maps:get(animal_deltas,Metadata,false) orelse maps:get(object_event_deltas,Metadata,false),
    Mode=case {Deltas,maps:get(collision_stable,Metadata,false)} of
        {true,true}->loose_deltas;{true,false}->object_deltas;_->full end,
    Delta=object_deltas({mutate,W,0,unused,0,unused,Expected,Changes,unused},maps:get(residency_plan,Metadata,#{})),
    C0=ctx(),{Costs,Bytes}=maps:fold(fun(K,D,{Costs0,B})->
        Previous=maps:get(K,Costs0),NextCost=max(1024,Previous+D),{Costs0#{K=>NextCost},B+NextCost-Previous}
    end,{maps:get(object_chunks,C0),maps:get(object_bytes,C0)},Delta),
    ok=yonder_router:reserve(objects,Bytes-maps:get(object_bytes,C0)-maps:get(regional_growth,Metadata,0)),
    set(C0#{object_chunks=>Costs,object_bytes=>Bytes}),
    Old=rows(), EntityChanges=[C || C<-Changes,element(1,C)=:=put orelse element(1,C)=:=delete],
    Changed=[case C of {put,R}->maps:get(id,R); {delete,I}->I end || C<-EntityChanges],
    Parents=lists:usort(lists:append([begin
        Id=case C of {put,R}->maps:get(id,R); {delete,I}->I end,
        Previous=case maps:get(Id,Old,absent) of absent->null; Prev->maps:get(container_id,Prev,null) end,
        New=case C of {put,Next}->maps:get(container_id,Next,null); _->null end,
        [P || P<-[Previous,New],P=/=null]
    end || C<-EntityChanges])),
    Updated=lists:foldl(fun
        ({put,R},A) -> Id=maps:get(id,R),Rev=case maps:get(Id,Old,absent) of absent->0; V->maps:get(revision,V) end,
            A#{Id=>maps:merge(#{payload_version=>1,container_id=>null,spatial_key=>null,buried=>false},R#{revision=>Rev+1,deleted=>false})};
        ({delete,Id},A) -> R=maps:get(Id,A),A#{Id=>R#{revision=>maps:get(revision,R)+1,deleted=>true,container_id=>null}}
    end,Old,EntityChanges),
    Bumped=lists:foldl(fun(Id,A)->R=maps:get(Id,A),A#{Id=>R#{revision=>maps:get(revision,R)+1}} end,Updated,Parents--Changed),
    C=ctx(),set(C#{rows=>Bumped}),
    lists:foreach(fun
        ({terrain,X,Y,R,Edits}) ->
            C1=ctx(),Chunk=maps:get({X,Y},maps:get(chunks,C1)),
            Overlay=maps:from_list([{I,{Rev,B}} || {I,Rev,B}<-maps:get(overlays,Chunk)]),
            UpdatedOverlay=lists:foldl(fun({I,B},A)->A#{I=>{R+1,B}} end,Overlay,Edits),
            UpdatedChunk=Chunk#{revision=>R+1,overlays=>[{I,Rev,B} || {I,{Rev,B}}<-lists:sort(maps:to_list(UpdatedOverlay))]},
            set(C1#{chunks=>(maps:get(chunks,C1))#{{X,Y}=>UpdatedChunk}});
        ({cooldown,forage,X,Y,_,_}) ->
            V=maps:get({X,Y},maps:get(cooldowns,Metadata)),C1=ctx(),
            set(C1#{cooldowns=>(maps:get(cooldowns,C1))#{{X,Y}=>V}});
        (_) -> ok
    end,Changes),
    Proposals=[begin Chunk=maps:get({X,Y},maps:get(chunks,ctx())),
        {fenced({get_chunk,W,X,Y}),Chunk#{snapshot=>yonder_terrain:packed(Chunk),overlays=>[]}} end ||
        {terrain,X,Y,_,_}<-lists:sublist([Change||{terrain,_,_,_,_}=Change<-Changes],4)],
    case yonder_read_cache:invalidate_publish(Resources,{SceneResources,Mode,CooldownResources--ObjectKeys},Proposals) of
        {ok,_,_}->ok;{error,unavailable}->ok;_->exit(read_cache_invalidation_overloaded) end.

%% Legacy forage timestamps are independent of collision residency. A stale
%% replica settles only the requested tile, through one bounded foreground
%% read per owner. The 4 KiB reservation covers its reference and decoded row.
cooldown_request({X,Y}=Key)->
    C=ctx(),Page={X div 32,Y div 32},Now=erlang:monotonic_time(millisecond),
    case ets:member(yonder_replica_dirty,{self(),{cooldowns,element(1,Page),element(2,Page)}}) of
        true->false;
        false->case maps:find(Page,maps:get(cooldown_stale,C,#{})) of
            error->true;
            {ok,Generation}->case maps:get(cooldown_read,C,none) of
                #{phase:=ready,key:=Key,generation:=Generation,expires:=Until} when Until>Now->
                    release_cooldown_read(),true;
                #{phase:=ready,expires:=Until} when Until=<Now->
                    release_cooldown_read(),cooldown_request(Key);
                #{phase:=ready,key:=Key}->release_cooldown_read(),cooldown_request(Key);
                none->
                    Cost=4096,
                    case maps:get(object_bytes,C)+map_size(maps:get(object_reads,C))*41943040+Cost=<maps:get(object_limit,C) of
                        false->false;
                        true->case yonder_router:reserve(objects,Cost) of
                            {error,_}->false;
                            ok->case yonder_db_pool:submit(fenced({get_cooldown,world(),forage,X,Y})) of
                                {ok,_,Ref}->set(C#{object_bytes=>maps:get(object_bytes,C)+Cost,
                                    cooldown_read=>#{phase=>pending,key=>Key,generation=>Generation,ref=>Ref,charge=>Cost,
                                        base=>maps:get(Key,maps:get(cooldowns,C),none)}}),false;
                                _->yonder_router:reserve(objects,-Cost),false
                            end
                        end
                    end;
                _->false
            end
        end
    end.
release_cooldown_read()->
    C=ctx(),#{charge:=Cost}=maps:get(cooldown_read,C),
    yonder_router:reserve(objects,-Cost),set(C#{object_bytes=>maps:get(object_bytes,C)-Cost,cooldown_read=>none}).
cooldown_message({yonder_db,Ref,Reply})->
    C=ctx(),case maps:get(cooldown_read,C,none) of
        #{phase:=pending,ref:=Ref,key:={X,Y}=Key,generation:=Gen,charge:=Cost}=Read->
            Page={X div 32,Y div 32},
            Result=case Reply of not_found->{ok,#{revision=>0,until_ms=>0}};_->Reply end,
            Unchanged=maps:get(base,Read,none)=:=maps:get(Key,maps:get(cooldowns,C),none),
            case {Result,maps:get(Page,maps:get(cooldown_stale,C,#{}),none),maps:is_key(Page,maps:get(object_chunks,C)),Unchanged} of
                {{ok,New},Gen,true,true}->
                    Extra=case maps:is_key(Key,maps:get(cooldowns,C)) orelse maps:get(revision,New)=:=0 of true->0;false->1024 end,
                    Cool=case maps:get(revision,New) of 0->maps:remove(Key,maps:get(cooldowns,C));_->(maps:get(cooldowns,C))#{Key=>New} end,
                    Chunks=maps:get(object_chunks,C),
                    %% Convert part of the read reservation into retained row
                    %% charge, without temporarily releasing budget to others.
                    set(C#{cooldowns=>Cool,object_chunks=>Chunks#{Page=>maps:get(Page,Chunks)+Extra},
                        cooldown_read=>Read#{phase=>ready,charge=>Cost-Extra,expires=>erlang:monotonic_time(millisecond)+3000}}),
                    {loaded,Key,New};
                _->release_cooldown_read(),none
            end;
        _->none
    end.

cooldown_pending({X,Y}=Key)->
    %% Another player can own a reservation before its cooldown is published
    %% in this region. Defer planning until that commit applies, then recheck
    %% exhaustion; do not turn ordinary competition into a persistence error.
    yonder_commits:holds(gate(),{cooldown,world(),forage,X,Y}) orelse
        case maps:get(expiry,ctx(),none) of {_,_,Old}->maps:is_key(Key,Old);none->false end.
submit_expiry([],_) -> ok;
submit_expiry(Keys,Now) ->
    Held=lists:any(fun({X,Y})->yonder_commits:holds(gate(),{cooldown,world(),forage,X,Y}) end,Keys),
    case {maps:get(expiry,ctx()),Held} of
        {none,false} ->
            Cool=maps:get(cooldowns,ctx()),
            Versions=[begin #{revision:=R,until_ms:=U}=maps:get(XY,Cool),{X,Y,R,U} end || {X,Y}=XY<-Keys],
            case yonder_db_pool:submit(fenced({expire_cooldown_keys,world(),generation(),Now,Versions})) of
                {ok,Pool,Ref}->C=ctx(),set(C#{expiry=>{Ref,monitor(process,Pool),maps:with(Keys,Cool)}}),ok;
                Error->Error
            end;
        _->{error,busy}
    end.
expiry_message({yonder_db,Ref,Reply}) ->
    C=ctx(),
    case maps:get(expiry,C) of
        {Ref,Monitor,Old}->
            demonitor(Monitor,[flush]),
            Cool=maps:get(cooldowns,C),
            CurrentKeys=[K || {K,V}<-maps:to_list(Old),maps:get(K,Cool,absent)=:=V],
            Updated=case Reply of {ok,_}->maps:without(CurrentKeys,Cool); _->Cool end,
            case Reply of {ok,_}->invalidate_cooldown_chunks(CurrentKeys); _->ok end,
            set(C#{expiry=>none,cooldowns=>Updated}),
            [{expiry,Old,Reply}];
        _->[]
    end;
expiry_message({'DOWN',Monitor,process,_,_}) ->
    case maps:get(expiry,ctx()) of
        {Ref,Monitor,_}->expiry_message({yonder_db,Ref,{error,unavailable}});
        _->[]
    end;
expiry_message(_)->[].

expire_forage([],_) -> ok;
expire_forage(Keys,Now) ->
    C=ctx(),Cool=maps:get(cooldowns,C),
    Versions=[begin #{revision:=R,until_ms:=U}=maps:get(XY,Cool),{X,Y,R,U} end || {X,Y}=XY<-Keys],
    case query({expire_cooldown_keys,world(),generation(),Now,Versions}) of
        {ok,_}->invalidate_cooldown_chunks(Keys),set(C#{cooldowns=>maps:without(Keys,Cool)});
        Error->Error
    end.
commit_ground_decay(Old,Next) ->
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary({Old,Next},[deterministic])),
    case yonder_burial_pg:ground_decay(world(),generation(),Op,Hash,{Old,Next},rows()) of
        {ok,Q}->commit(Q); Error->Error
    end.

world_identity() -> {world(),generation()}.
checkpoint_identity(#{entity_id:=Id}) ->
    R=row(Id), Sequence=case get({?MODULE,checkpoint,Id}) of undefined->0; S->S end,
    {Id,maps:get(owner_epoch,R),Sequence}.
checkpoint_row(#{entity_id:=Id}=Player,#{sequence:=Sequence,owner_epoch:=Epoch}) ->
    R=row(Id),Epoch=maps:get(owner_epoch,R),
    Key={?MODULE,checkpoint,Id},
    Current=case get(Key) of undefined->0; S->S end,
    Next=max(Sequence,Current+1),put(Key,Next),
    #{id=>Id,owner_epoch=>Epoch,entity_revision=>maps:get(revision,R),sequence=>Next,
      payload=>yonder_checkpoints:payload(Player)}.

fenced({claim_runtime,_,_}=Q) -> Q;
fenced({active_world,_}=Q) -> Q;
fenced(Q) -> case get(?MODULE) of
    #{runtime_epoch:=Epoch,region_owner:=Owner}->
        Inner=case yonder_regions:owned_request(Q) of true->{region_owner,Owner,Q}; false->Q end,
        {runtime,Epoch,Inner};
    #{runtime_epoch:=Epoch}->{runtime,Epoch,Q};
    _->Q
end.

stream_revision(Key)->case get({?MODULE,stream_revision,Key}) of undefined->0; V->V end.

prune_rows(Active)->
    C=ctx(),Rows=maps:get(rows,C),
    case get({?MODULE,prune_active})=:=Active of
        true->ok;false->put({?MODULE,prune_active},Active),put({?MODULE,prune_dirty},true) end,
    Iter=case get({?MODULE,prune_iterator}) of
        undefined->case get({?MODULE,prune_dirty}) of
            true->erase({?MODULE,prune_dirty}),yonder_metrics:add(residency_prune_passes),maps:iterator(Rows);
            _->none end;
        Existing->Existing end,
    Context={maps:get(commits,C),maps:get(world,C),maps:get(object_chunks,C),Active},
    {Next,Removed}=prune_rows(Iter,Rows,Context,1024,[]),
    case Next of none->erase({?MODULE,prune_iterator}); _->put({?MODULE,prune_iterator},Next) end,
    lists:foreach(fun(Id)->erase({?MODULE,checkpoint,Id}) end,Removed),
    Now=erlang:monotonic_time(millisecond),
    %% Our own removals need no second pass. Changes between bounded slices
    %% retain prune_dirty and trigger another pass after this cursor completes.
    put(?MODULE,C#{rows=>maps:without(Removed,Rows),object_retry=>maps:filter(fun(_,Until)->Until>Now end,maps:get(object_retry,C))}),ok.
prune_rows(Iter,_,_,0,Removed)->{Iter,Removed};
prune_rows(none,_,_,_,Removed)->{none,Removed};
prune_rows(Iter,Rows,{Gate,World,_,_}=Context,N,Removed)->
    case maps:next(Iter) of
        none->{none,Removed};
        {Id,_,Next}->
            Keep=yonder_commits:holds(Gate,{entity,World,Id}) orelse retained_row(Id,Rows,Context,64),
            prune_rows(Next,Rows,Context,N-1,case Keep of true->Removed; false->[Id|Removed] end)
    end.
retained_row(_,_,_,0)->false;
retained_row(Id,Rows,{Gate,World,Objects,Active}=Context,N)->
    case maps:get(Id,Rows,absent) of
        #{kind:=player}->maps:is_key(Id,Active);
        #{deleted:=false,container_id:=Parent} when Parent=/=null->
            yonder_commits:holds(Gate,{entity,World,Parent}) orelse retained_row(Parent,Rows,Context,N-1);
        #{deleted:=false,chunk_x:=X,chunk_y:=Y}=R->maps:is_key({X,Y},Objects) orelse referenced_expansion(R,Objects,Rows,64);
        _->false
    end.

invalidate_cooldown_chunks(Keys)->
    Resources=lists:usort([{objects,world(),X div 32,Y div 32} || {X,Y}<-Keys]),
    case yonder_read_cache:invalidate(Resources) of {ok,_,_}->ok; {error,unavailable}->ok; _->exit(read_cache_invalidation_overloaded) end.

%% Ordered animal deltas already reach subscribers. Keyset object pagination
%% remains valid when an animal moves; restarting here starves the tree pages.
invalidate_stream_revisions(_,true)->ok;
invalidate_stream_revisions(Neighbours,false)->
    lists:foreach(fun({objects,_,X,Y})->case maps:is_key({X,Y},maps:get(object_chunks,ctx())) of
        true->K={?MODULE,stream_revision,{X,Y}},put(K,stream_revision({X,Y})+1); false->ok end end,Neighbours).

invalidate_replica({cache_invalidated,Key,Revision})->invalidate_terrain_committed(Key,Revision);
invalidate_replica({cache_invalidated,{cooldowns,_,_}=Key})->invalidate_replica(Key);
invalidate_replica({cache_invalidated,{loose_objects,X,Y}})->invalidate_replica_ready({X,Y},loose_objects);
invalidate_replica({cache_invalidated,{animal_objects,X,Y}})->invalidate_replica_ready({X,Y},animal_objects);
invalidate_replica({cache_invalidated,{objects,X,Y}})->invalidate_replica_ready({X,Y},objects);
invalidate_replica({cache_invalidated,{X,Y}})->invalidate_replica_ready({X,Y},terrain);
invalidate_replica({cooldowns,X,Y})->
    C=ctx(),Key={X,Y},
    %% One marker per admitted object page, covered by its metadata charge.
    case maps:is_key(Key,maps:get(object_chunks,C)) orelse lists:member(Key,maps:values(maps:get(object_reads,C))) of
        true->set(C#{cooldown_stale=>(maps:get(cooldown_stale,C,#{}))#{Key=>erlang:unique_integer([positive,monotonic])}});
        false->ok end,ok;
invalidate_replica({animal_objects,X,Y})->
    case yonder_read_cache:invalidate([{objects,world(),X,Y}]) of
        {ok,_,_}->invalidate_replica_ready({X,Y},animal_objects); Error->Error end;
invalidate_replica({objects,X,Y})->
    case yonder_read_cache:invalidate([{objects,world(),X,Y}]) of
        {ok,_,_}->invalidate_replica_ready({X,Y},objects); Error->Error end;
invalidate_replica({X,Y}=Key)->
    case yonder_read_cache:invalidate([{chunk,world(),X,Y}]) of
        {ok,_,_}->invalidate_replica_ready(Key,terrain); Error->Error end.
invalidate_terrain_committed(Key,Revision)->
    C=ctx(),Stale=maps:get(stale_terrain,C,#{}),
    Tracked=maps:is_key(Key,maps:get(chunks,C)) orelse
        lists:member(Key,maps:values(maps:get(terrain_reads,C))) orelse
        maps:is_key(Key,maps:get(ecology_waiting,C,#{})),
    case {Tracked,maps:get(Key,Stale,0)} of
        {false,_}->ok;
        {true,true}->invalidate_replica_ready(Key,terrain);
        {true,Floor}->
            %% Keep the bounded outstanding read. Its response is usable only
            %% at or beyond every known commit, even if notices arrive out of
            %% order. Repeated edits must not continually retire that read.
            Required=max(Floor,Revision),
            case maps:get(Key,maps:get(chunks,C),none) of
                #{revision:=Have} when Have>=Required->ok;
                _->invalidate_residency(),set(C#{stale_terrain=>Stale#{Key=>Required}}),
                    K={?MODULE,stream_revision,Key},put(K,stream_revision(Key)+1),ok
            end
    end.
invalidate_replica_ready(Key,Scope)->
    case Scope of terrain->ok;_->object_changed(Key) end,
    C=ctx(),StreamRevision=stream_revision(Key),
    %% Discard old read references before submitting replacements. Their pool
    %% outcomes can arrive later but cannot re-install an obsolete replica.
    Retired=maps:merge(maps:get(retired_reads,C,#{}),maps:from_list(
        [{Ref,terrain} || {Ref,K}<-maps:to_list(maps:get(terrain_reads,C)),K=:=Key,Scope=:=terrain]++
        [{Ref,objects} || {Ref,K}<-maps:to_list(maps:get(object_reads,C)),K=:=Key,Scope=/=terrain])),
    set(C#{retired_reads=>Retired,terrain_reads=>maps:filter(fun(_,K)->Scope=/=terrain orelse K=/=Key end,maps:get(terrain_reads,C)),
        object_reads=>maps:filter(fun(_,K)->Scope=:=terrain orelse K=/=Key end,maps:get(object_reads,C)),
        object_retry=>case Scope of terrain->maps:get(object_retry,C);_->maps:remove(Key,maps:get(object_retry,C)) end}),
    %% A page waiting for ecology also owns a read reservation. Retire its
    %% bytes on geometry invalidation, preserving any resident page's watch.
    case Scope=:=terrain andalso maps:is_key(Key,maps:get(ecology_waiting,ctx(),#{})) of
        true->Waiting=ctx(),set(Waiting#{ecology_waiting=>maps:remove(Key,maps:get(ecology_waiting,Waiting))}),
            yonder_router:reserve(terrain,-1),unwatch_unresident_terrain(Key);
        false->ok
    end,
    K={?MODULE,stream_revision,Key},put(K,stream_revision(Key)+1),
    put(regional_invalidating,true),
    try
        case Scope of
            terrain->
                invalidate_residency(),Current=ctx(),
                case maps:is_key(Key,maps:get(chunks,Current)) of
                    true->set(Current#{stale_terrain=>(maps:get(stale_terrain,Current,#{}))#{Key=>true}});
                    false->ok end;
            loose_objects->Current=ctx(),
                case maps:is_key(Key,maps:get(object_chunks,Current)) of
                    true->set(Current#{stale_objects=>(maps:get(stale_objects,Current,#{}))#{Key=>true}});
                    false->ok end;
            _->forget_objects(Key)
        end,
        case Scope of S when S=:=animal_objects;S=:=loose_objects->put(K,StreamRevision);_->ok end,ok
    after erase(regional_invalidating) end.

unwatch_unused(Key)->
    C=ctx(),
    case get(regional_invalidating)=/=true andalso maps:get(pending,commit_status())=:=0 andalso not maps:is_key(Key,maps:get(chunks,C))
        andalso not maps:is_key(Key,maps:get(object_chunks,C))
        andalso not maps:is_key(Key,maps:get(ecology_waiting,C,#{}))
        andalso not lists:member(Key,maps:values(maps:get(terrain_reads,C)))
        andalso not lists:member(Key,maps:values(maps:get(object_reads,C))) of
        true->object_changed(Key),yonder_router:unwatch(Key); false->ok
    end.

objects_loaded(Key) -> C=ctx(),maps:is_key(Key,maps:get(object_chunks,C)) andalso not maps:is_key(Key,maps:get(stale_objects,C,#{})).
referenced_expansion(_,_,_,0) -> false;
referenced_expansion(#{container_id:=Parent},Chunks,Rows,N) when Parent=/=null ->
    referenced_expansion(maps:get(Parent,Rows,#{}),Chunks,Rows,N-1);
referenced_expansion(#{kind:=item,payload:=Payload},Chunks,_,_) ->
    #{item:=I}=binary_to_term(Payload,[safe]),
    lists:any(fun(K)->maps:is_key(K,Chunks) end,yonder_expansion_storage:chunks(I));
referenced_expansion(_,_,_,_) -> false.
object_resource_keys(W,#{kind:=item,payload:=Payload}=R) ->
    #{item:=I}=binary_to_term(Payload,[safe]),
    lists:usort([{objects,W,maps:get(chunk_x,R),maps:get(chunk_y,R)}|[{objects,W,X,Y}||{X,Y}<-yonder_expansion_storage:chunks(I)]]);
object_resource_keys(W,R) -> [{objects,W,maps:get(chunk_x,R),maps:get(chunk_y,R)}].

submit_animals(Pairs)->submit_animals(Pairs,#{}).
submit_animals(InputPairs,Context)->
    try
        RootPairs=yonder_animal_care:release_pairs(InputPairs,erlang:system_time(millisecond)),
        Pairs=RootPairs++lists:append([trap_attachment_pairs(O,N)||{O,N}<-RootPairs]),
        Old=[I||{I,_}<-Pairs,is_map(I)],New=[I||{_,I}<-Pairs,is_map(I)],
        Ground=[case N of gone->{delete,maps:get(id,O)};_->{put,N} end||{O,N}<-Pairs],
        Expected=[case O of absent->{maps:get(id,N),0,0};_ ->
            R=row(maps:get(id,O)),true=yonder_transfer_pg:item_matches(maps:get(payload,R),O),yonder_animal_pg:lock(R) end||{O,N}<-Pairs],
        Writes=[case N of gone->{delete,maps:get(id,O)};_->
            Base=case maps:is_key(tile_x,N) of true->yonder_animal_pg:row(N);false->(row(maps:get(id,N)))#{payload=>yonder_transfer_pg:item_payload(N)} end,Epoch=case O of absent->1;_->
                Prev=row(maps:get(id,O)),maps:get(owner_epoch,Prev)+case {maps:get(region_x,Prev),maps:get(region_y,Prev)}=:=
                    {maps:get(region_x,Base),maps:get(region_y,Base)} of true->0;false->1 end end,
            {put,Base#{owner_epoch=>Epoch}} end||{O,N}<-Pairs],
        RootIds=[maps:get(id,case O of absent->N;_->O end)||{O,N}<-RootPairs],
        RootGround=[E||E<-Ground,lists:member(case E of {put,I}->maps:get(id,I);{delete,Id}->Id end,RootIds)],
        Plan=#{ground=>RootGround,events=>animal_events([I||I<-Old,lists:member(maps:get(id,I),RootIds)],[I||I<-New,lists:member(maps:get(id,I),RootIds)])},
        Op=operation(),Q={mutate,world(),maps:get(id,hd(Old)),Op,generation(),crypto:hash(sha256,term_to_binary(Pairs)),Expected,Writes,<<>>},
        case submit_live(fenced({live_mutate,Q}),Plan,{Q,Context#{kind=>animal_sim}}) of
            {ok,Token,Gate}->set_gate(Gate),{ok,Token};{error,R0,_}->{error,R0} end
    catch error:_->{error,animal_state_conflict} end.

trap_attachment_pairs(O,N) when is_map(O),is_map(N)->
    Previous=maps:from_list([{maps:get(id,I),I}||I<-yonder_lock:attachments(O)]),
    [{Old,I}||I<-yonder_lock:attachments(N),Old<-[maps:get(maps:get(id,I),Previous,I)],I=/=Old];
trap_attachment_pairs(_,_) -> [].

animal_events(Old,New)->
    ById=maps:from_list([{maps:get(id,I),I}||I<-New]),
    %% Observers of the old chunk may not subscribe to the new chunk. Remove
    %% the old pose first; shared observers then receive the replacement spawn.
    [{remove,I}||I<-Old,case maps:find(maps:get(id,I),ById) of
        error->true;
        {ok,N}->yonder_expansion_storage:chunks(I)--yonder_expansion_storage:chunks(N)=/=[]
    end]++[{spawn,I}||I<-New].

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
committed_terrain_refresh_keeps_read_and_checks_latest_revision_test()->
    Key={7,0},Ref=make_ref(),Old=#{revision=>5,snapshot=><<200:32/little-signed,0,100:32/little-signed>>,overlays=>[]},
    put(?MODULE,#{terrain_reads=>#{Ref=>Key},object_reads=>#{},object_chunks=>#{Key=>1024},
        chunks=>#{Key=>Old},object_retry=>#{}}),
    try
        [ok=invalidate_replica({cache_invalidated,Key,R})||R<-[6,8,7]],
        ?assertEqual(#{Ref=>Key},maps:get(terrain_reads,ctx())),
        ?assertEqual(#{},maps:get(retired_reads,ctx(),#{})),
        ?assertEqual(8,maps:get(Key,maps:get(stale_terrain,ctx()))),
        ?assertEqual({retry,Key},terrain_message({yonder_cache,Ref,{ok,Old#{revision=>7}}})),
        ?assertEqual(8,maps:get(Key,maps:get(stale_terrain,ctx()))),
        Ref2=make_ref(),set((ctx())#{terrain_reads=>#{Ref2=>Key}}),
        New=Old#{revision=>8,snapshot=><<190:32/little-signed,0,100:32/little-signed>>},
        ?assertEqual({loaded,7,0,New},terrain_message({yonder_cache,Ref2,{ok,New}})),
        Epoch=residency_epoch(),ok=invalidate_replica({cache_invalidated,Key,6}),
        ?assertEqual(Epoch,residency_epoch()),?assert(motion_request([Key])),
        %% Unknown recovery still retires outstanding reads, and cannot be
        %% weakened by a delayed commit with a known older revision.
        Ref3=make_ref(),set((ctx())#{terrain_reads=>#{Ref3=>Key}}),
        ok=invalidate_replica_ready(Key,terrain),
        ok=invalidate_replica({cache_invalidated,Key,7}),
        ?assertEqual(true,maps:get(Key,maps:get(stale_terrain,ctx()))),
        ?assertEqual(#{Ref3=>terrain},maps:get(retired_reads,ctx()))
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}),erase({?MODULE,residency_epoch}) end.

invalidated_object_read_retries_without_outage_delay_test()->
    Key={1,1},Ref=make_ref(),World= <<"00000000-0000-0000-0000-000000000001">>,
    ets:new(yonder_read_cache,[named_table,public,set]),A=atomics:new(2,[]),
    ets:insert(yonder_read_cache,{handle,self(),A}),
    put(?MODULE,#{world=>World,generation=>1,object_reads=>#{Ref=>Key},object_retry=>#{},
        object_chunks=>#{},object_bytes=>0,object_limit=>268435456}),
    try
        ?assertEqual({retry,Key},object_message({yonder_cache,Ref,{error,invalidated}})),
        ?assertEqual(#{},maps:get(object_reads,ctx())),
        %% Next simulation ticks can fetch the newer committed snapshot rather
        %% than losing a full second of player movement to an outage backoff.
        timer:sleep(50),request_objects(Key),
        NewRef=receive {read,_,ReadRef,{object_bundle,World,1,1,1}}->ReadRef
            after 100->error(invalidated_read_not_retried) end,
        request_objects(Key),
        receive {read,_,_,_}->error(duplicate_read_admitted) after 0->ok end,
        ?assertEqual(#{NewRef=>Key},maps:get(object_reads,ctx())),
        %% Real storage failure still backs off, without installing stale data.
        ?assertEqual({retry,Key},object_message({yonder_cache,NewRef,{error,unavailable}})),
        timer:sleep(50),request_objects(Key),
        receive {read,_,_,_}->error(storage_outage_retried_early) after 0->ok end,
        ?assertEqual(#{},maps:get(object_chunks,ctx()))
    after erase(?MODULE),erase({?MODULE,prune_dirty}),ets:delete(yonder_read_cache) end.
pruning_reacts_to_residency_holds_and_player_pins_test()->
    Gate=yonder_commits:new(),
    Ground=#{kind=>tree,deleted=>false,container_id=>null,chunk_x=>1,chunk_y=>1},
    Rows=#{1=>#{kind=>player},2=>#{kind=>item,deleted=>false,container_id=>1},3=>Ground,4=>absent},
    try
        set(#{world=>world,rows=>Rows,object_chunks=>#{{1,1}=>100},object_retry=>#{},commits=>Gate}),
        prune_rows(#{1=>true}),?assertEqual([1,2,3],lists:sort(maps:keys(rows()))),
        ?assertEqual(undefined,get({?MODULE,prune_dirty})),
        %% Repeated calls and unrelated terrain state do not restart a scan.
        set((ctx())#{chunks=>#{{4,4}=>terrain}}),prune_rows(#{1=>true}),
        ?assertEqual(undefined,get({?MODULE,prune_iterator})),
        ?assertEqual(undefined,get({?MODULE,prune_dirty})),
        prune_rows(#{}),?assertEqual(#{3=>Ground},rows()),
        Held=Gate#{resources=>#{{entity,world,3}=>held}},
        set((ctx())#{object_chunks=>#{},commits=>Held}),prune_rows(#{}),?assertEqual(#{3=>Ground},rows()),
        set((ctx())#{commits=>Gate}),prune_rows(#{}),?assertEqual(#{},rows()),
        %% A new row after a finished pass is examined too.
        cache(#{id=>5,kind=>item,deleted=>true}),prune_rows(#{}),?assertEqual(#{},rows())
    after erase(?MODULE),[erase({?MODULE,K})||K<-[prune_dirty,prune_active,prune_iterator]] end.

pruning_changes_during_a_bounded_pass_are_not_lost_test()->
    Rows=maps:from_list([{I,#{kind=>player}}||I<-lists:seq(1,1500)]),
    Active=maps:from_keys(lists:seq(1,1500),true),
    try
        set(#{world=>world,rows=>Rows,object_chunks=>#{},object_retry=>#{},commits=>yonder_commits:new()}),
        prune_rows(Active),?assertNotEqual(undefined,get({?MODULE,prune_iterator})),
        %% Removing all pins halfway through a pass must revisit earlier rows.
        prune_rows(#{}),?assert(map_size(rows())>0),
        prune_rows(#{}),prune_rows(#{}),?assertEqual(#{},rows())
    after erase(?MODULE),[erase({?MODULE,K})||K<-[prune_dirty,prune_active,prune_iterator]] end.

cooldown_refresh_keeps_collision_and_rejects_stale_reads_test()->
    Page={1,1},Key={33,34},Ref=make_ref(),
    ets:new(yonder_replica_dirty,[named_table,public,set]),
    put(?MODULE,#{object_chunks=>#{Page=>2048},object_reads=>#{},object_bytes=>6144,
        chunks=>#{Page=>unchanged_height},cooldowns=>#{},
        cooldown_stale=>#{Page=>0},cooldown_read=>#{phase=>pending,ref=>Ref,key=>Key,generation=>0,charge=>4096}}),
    try
        Epoch=residency_epoch(),ok=invalidate_replica({cooldowns,1,1}),
        ?assertEqual(Epoch,residency_epoch()),
        ?assertEqual(#{Page=>2048},maps:get(object_chunks,ctx())),
        ?assertEqual(#{Page=>unchanged_height},maps:get(chunks,ctx())),
        %% A notice arriving during the read invalidates only its timestamp.
        ?assertEqual(none,cooldown_message({yonder_db,Ref,{ok,#{revision=>1,until_ms=>100}}})),
        ?assertEqual(2048,maps:get(object_bytes,ctx())),
        Gen=maps:get(Page,maps:get(cooldown_stale,ctx())),
        C=ctx(),set(C#{object_bytes=>6144,cooldown_read=>#{phase=>pending,ref=>Ref,key=>Key,generation=>Gen,charge=>4096}}),
        Value=#{revision=>2,until_ms=>200},
        ?assertEqual({loaded,Key,Value},cooldown_message({yonder_db,Ref,{ok,Value}})),
        ?assert(cooldown_request(Key)),
        ?assertEqual(none,maps:get(cooldown_read,ctx())),
        ?assertEqual(3072,maps:get(object_bytes,ctx())),
        ?assertEqual(3072,maps:get(Page,maps:get(object_chunks,ctx()))),
        ?assertEqual(Value,maps:get(Key,maps:get(cooldowns,ctx()))),
        ?assertEqual(Epoch,residency_epoch())
    after erase(?MODULE),ets:delete(yonder_replica_dirty) end.

cooldown_expiry_respects_foreground_reservations_test()->
    Key={1,2},Gate=yonder_commits:new(),
    try
        put(?MODULE,#{world=>world,expiry=>none,commits=>Gate#{resources=>#{{cooldown,world,forage,1,2}=>held}}}),
        ?assertEqual({error,busy},submit_expiry([Key],100)),
        ?assert(cooldown_pending(Key)),?assertNot(cooldown_pending({2,2})),
        put(?MODULE,(ctx())#{commits=>Gate}),?assertNot(cooldown_pending(Key)),
        put(?MODULE,(ctx())#{expiry=>{make_ref(),make_ref(),#{Key=>#{revision=>1,until_ms=>100}}}}),
        ?assert(cooldown_pending(Key)),?assertNot(cooldown_pending({2,2}))
    after erase(?MODULE) end.

complete_ground_events_require_every_changed_root_test()->
    Root=#{id=>1,kind=>item,container_id=>null},
    Q=fun(Changes)->{mutate,world,0,op,1,hash,[{1,1,1}],Changes,result} end,
    put(?MODULE,#{rows=>#{1=>Root}}),
    try
        ?assert(complete_object_events(Q([{delete,1}]),#{events=>[{remove,#{id=>1}}]})),
        ?assert(complete_object_events(Q([{put,Root}]),#{events=>[{spawn,#{id=>1}}]})),
        ?assertNot(complete_object_events(Q([{put,Root}]),#{events=>[]})),
        ?assertNot(complete_object_events(Q([{put,Root#{id=>2}}]),#{events=>[{spawn,#{id=>2}}]})),
        ?assertNot(complete_object_events(Q([{put,Root}]),#{events=>[{spawn,#{id=>1}}],walls=>[changed]}))
    after erase(?MODULE) end.

replica_mutation_footprint_includes_old_new_and_shared_edges_test()->
    Row=fun(Kind,X,Y,Body)->#{kind=>Kind,chunk_x=>X,chunk_y=>Y,
        payload=>term_to_binary(Body),container_id=>null} end,
    Old=Row(item,0,0,#{item=>#{tile_x=>31,tile_y=>4}}),
    New=Row(item,1,0,#{item=>#{tile_x=>32,tile_y=>4}}),
    Building=Row(item,4,4,#{item=>#{tiles=>[{128,128},{160,128}],sections=>#{{h,128,128}=>#{}}}}),
    Wall=Row(wall,8,8,#{edge=>{v,256,256}}),
    Player=Row(player,9,9,#{}),Carried=Old#{chunk_x=>10,container_id=>123},
    Keys=replica_chunks([absent,Old,New,Building,Wall,Player,Carried],
        [{terrain,6,6,1,[]},{cooldown,forage,224,160,0,1000}]),
    ?assertEqual(lists:sort([{0,0},{1,0},{4,3},{4,4},{5,4},{7,8},{8,8},{7,5}]),
        lists:sort(maps:keys(Keys))),
    ?assertEqual([{0,0}],lists:sort(maps:keys(
        replica_chunks([],[{cooldown,forage,31,31,0,1000}])))),
    Gate=yonder_commits:new(),Entry=#{context=>{request,#{replica_chunks=>Keys,replica_terrain=>#{{6,6}=>true}}}},
    try
        [begin
            set(#{commits=>Gate#{entries=>#{token=>Entry#{phase=>Phase}}}}),
            ?assert(replica_pending({objects,1,0})),
            ?assert(replica_pending({animal_objects,4,3})),
            ?assert(replica_pending({6,6})),
            ?assertNot(replica_pending({9,9})),?assertNot(replica_pending({10,0})),
            ?assertNot(replica_pending({1,0}))
        end||Phase<-[pending,retry,refresh]],
        set(#{commits=>Gate}),?assertNot(replica_pending({1,0})),
        set(#{commits=>Gate#{entries=>#{legacy=>#{context=>unknown}}}}),
        ?assert(replica_pending({9,9}))
    after erase(?MODULE),erase({?MODULE,prune_dirty}) end.

tree_delivery_only_waits_for_its_own_entity_writes_test()->
    Key={1,1},Gate=yonder_commits:new(),
    try
        set(#{world=>world,rows=>#{},object_chunks=>#{},object_reads=>#{},
            commits=>Gate#{resources=>#{{entity,world,777}=>unrelated_write}}}),
        {ok,Stamp}=tree_delivery_stamp(Key,[123]),
        ?assertMatch({ok,[],false},accept_tree_delivery(Stamp,Key,[])),
        set((ctx())#{commits=>Gate#{resources=>#{{entity,world,123}=>felling}}}),
        ?assertEqual({error,busy},tree_delivery_stamp(Key,[123])),
        set((ctx())#{commits=>Gate}),{ok,Ready}=tree_delivery_stamp(Key,[123]),
        set((ctx())#{commits=>Gate#{resources=>#{{entity,world,123}=>felling}}}),
        ?assertEqual({error,stale_delivery},accept_tree_delivery(Ready,Key,[]))
    after erase(?MODULE),erase({?MODULE,tree_delivery}),erase({?MODULE,prune_dirty}) end.

tree_delivery_fences_mutation_and_preserves_stream_test()->
    Key={1,1},Id=123,
    R=#{id=>Id,kind=>tree,revision=>1,owner_epoch=>1,chunk_x=>1,chunk_y=>1,region_x=>0,region_y=>0,
        container_id=>null,deleted=>false,payload=><<"bounded tree body">>},
    Cost=1024+row_charge(R),
    put(?MODULE,#{world=>world,chunks=>#{Key=>retained_height},object_chunks=>#{Key=>Cost},object_bytes=>Cost,object_limit=>1048576,
        rows=>#{Id=>R},cooldowns=>#{},commits=>yonder_commits:new(),object_reads=>#{}}),
    put({?MODULE,stream_revision,Key},41),
    try
        {ok,Stamp}=tree_delivery_stamp(Key,[Id,Id+1]),
        %% Model a felling transaction applied while the background read ran.
        C=ctx(),Deleted=R#{revision=>3,deleted=>true},set(C#{rows=>#{Id=>Deleted}}),object_changed(Key),
        ?assertEqual({error,stale_delivery},accept_tree_delivery(Stamp,Key,[R#{revision=>2}])),
        ?assertEqual(Deleted,maps:get(Id,rows())),
        {ok,Fresh}=tree_delivery_stamp(Key,[Id,Id+1]),
        {ok,Replacement}=tree_delivery_stamp(Key,[Id,Id+1]),
        ?assertEqual({error,stale_delivery},accept_tree_delivery(Fresh,Key,[Deleted])),
        ?assertMatch({ok,[#{deleted:=true}],true},accept_tree_delivery(Replacement,Key,[Deleted])),
        ?assertEqual(Deleted,maps:get(Id,rows())),?assertEqual(41,stream_revision(Key)),
        ?assertEqual(#{Key=>retained_height},maps:get(chunks,ctx())),
        {ok,BirthStamp}=tree_delivery_stamp(Key,[Id,Id+1]),
        %% Streaming an unrelated chunk cannot force this delivery to restart.
        object_changed({2,2}),
        ?assertMatch({ok,[_],true},accept_tree_delivery(BirthStamp,Key,[R#{id=>124}])),
        Bytes=maps:get(object_bytes,ctx()),{ok,RetryStamp}=tree_delivery_stamp(Key,[Id,Id+1]),
        %% Replaying a delivery still repairs a new subscriber, but cannot
        %% double-charge the resident object budget or restart its stream.
        ?assertMatch({ok,[_],true},accept_tree_delivery(RetryStamp,Key,[R#{id=>124}])),
        ?assertEqual(Bytes,maps:get(object_bytes,ctx())),?assertEqual(41,stream_revision(Key))
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}),erase({?MODULE,tree_delivery}) end.
motion_readiness_eviction_test()->
    Key={1,1},Initial=residency_epoch(),
    put(?MODULE,#{chunks=>#{Key=>retained_ground},object_chunks=>#{Key=>1024},object_bytes=>1024,
        rows=>#{},cooldowns=>#{},commits=>yonder_commits:new(),terrain_reads=>#{},object_reads=>#{}}),
    try
        forget_objects(Key),?assertEqual(Initial+1,residency_epoch()),
        forget_objects(Key),?assertEqual(Initial+1,residency_epoch()),
        forget_chunks([Key]),?assertEqual(Initial+2,residency_epoch()),
        forget_chunks([Key]),?assertEqual(Initial+2,residency_epoch())
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}),erase({?MODULE,residency_epoch}) end.
animal_delta_crossing_test()->
    I=yonder_animal:new(yonder_identity:entity(animal,1),dog,{31.9,10.5},1000000,1),
    Same=yonder_animal:locate(I,{31.8,10.5}),Crossed=yonder_animal:locate(I,{32.1,10.5}),
    ?assertEqual([{spawn,Same}],animal_events([I],[Same])),
    ?assertEqual([{remove,I},{spawn,Crossed}],animal_events([I],[Crossed])),
    ?assertEqual([{remove,I}],animal_events([I],[])).
collision_stable_changes_reject_structure_removal_test()->
    Item=fun(I)->#{id=>1,kind=>item,container_id=>null,payload=>term_to_binary(#{item=>I})} end,
    Loose=Item(#{type=>rock}),Door=Item(#{type=>wooden_wall,edge=>{h,1,1}}),
    Q=fun(Changes)->{mutate,world,1,op,1,hash,[{1,1,1}],Changes,receipt} end,
    put(?MODULE,#{rows=>#{1=>Loose}}),
    try
        ?assert(collision_stable_changes(Q([{delete,1}]),#{})),
        ?assertNot(collision_stable_changes(Q([{put,Door}]),#{})),
        ?assertNot(collision_stable_changes(Q([{put,Item(#{type=>mine_section})}]),#{})),
        ?assertNot(collision_stable_changes(Q([{put,Item(#{type=>rowboat,vessel=>#{}})}]),#{})),
        ?assertNot(collision_stable_changes(Q([]),#{trees=>[changed]})),
        set(#{rows=>#{1=>Door}}),
        ?assertNot(collision_stable_changes(Q([{delete,1}]),#{})),
        ?assertNot(collision_stable_changes(Q([{put,Loose}]),#{}))
    after erase(?MODULE) end.

loose_refresh_keeps_collision_until_atomic_replacement_test()->
    Key={1,1},Ref=make_ref(),OldTree=#{id=>1,type=>0,tile_x=>33,tile_y=>33},
    OldRow=#{id=>1,kind=>tree,chunk_x=>1,chunk_y=>1,container_id=>null},
    put(?MODULE,#{world=>world,loading=>false,commits=>yonder_commits:new(),
        chunks=>#{Key=>unchanged_height},terrain_reads=>#{},object_chunks=>#{Key=>4096},
        object_bytes=>4096,object_limit=>268435456,object_reads=>#{},object_retry=>#{},
        rows=>#{1=>OldRow},cooldowns=>#{}}),
    try
        Epoch=residency_epoch(),
        ok=invalidate_replica({cache_invalidated,{loose_objects,1,1}}),
        ?assertEqual(Epoch,residency_epoch()),?assert(motion_request([Key])),
        ?assertNot(objects_loaded(Key)),?assertEqual(4096,maps:get(object_bytes,ctx())),
        ?assertEqual(#{1=>OldRow},rows()),
        Revision=stream_revision(Key),set((ctx())#{object_reads=>#{Ref=>Key}}),
        Bundle=#{surface=>[{tree,OldTree}],buried=>[],rows=>#{1=>OldRow},cooldowns=>#{}},
        ?assertMatch({loaded,Key,{#{1:=OldTree},_,_,_,_},true},object_message({yonder_cache,Ref,{ok,Bundle}})),
        ?assert(objects_loaded(Key)),?assert(terrain_request([Key])),
        ?assertEqual(Revision,stream_revision(Key)),
        ?assertEqual(maps:get(Key,maps:get(object_chunks,ctx())),maps:get(object_bytes,ctx())),
        %% A full structural notice must revoke retained collision readiness.
        ok=invalidate_replica({cache_invalidated,{objects,1,1}}),
        ?assertEqual(#{},maps:get(object_chunks,ctx())),?assertEqual(#{},maps:get(stale_objects,ctx()))
    after erase(?MODULE),erase({?MODULE,residency_epoch}),erase({?MODULE,stream_revision,Key}),erase(regional_object_reservation) end.

object_refresh_keeps_terrain_test()->
    Key={7,0},Terrain=make_ref(),Objects=make_ref(),
    put(?MODULE,#{terrain_reads=>#{Terrain=>Key},object_reads=>#{Objects=>Key},
        object_chunks=>#{},chunks=>#{Key=>retained_ground},object_retry=>#{Key=>123}}),
    try
        ok=invalidate_replica({cache_invalidated,{objects,7,0}}),C=ctx(),
        ?assertEqual(#{Terrain=>Key},maps:get(terrain_reads,C)),
        ?assertEqual(#{Key=>retained_ground},maps:get(chunks,C)),
        ?assertEqual(#{},maps:get(object_reads,C)),
        ?assertEqual(#{Objects=>objects},maps:get(retired_reads,C)),
        ?assertEqual(#{},maps:get(object_retry,C)),
        ?assertEqual(1,stream_revision(Key))
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}) end.
terrain_refresh_is_atomic_and_rejects_overtaken_reads_test()->
    Key={7,0},Terrain=make_ref(),Objects=make_ref(),
    Old=#{revision=>5,snapshot=><<200:32/little-signed,0,100:32/little-signed>>,overlays=>[]},
    put(?MODULE,#{terrain_reads=>#{Terrain=>Key},object_reads=>#{Objects=>Key},
        object_chunks=>#{Key=>1024},chunks=>#{Key=>Old},object_retry=>#{Key=>123},
        ecology_waiting=>#{Key=>Old}}),
    try
        ok=invalidate_replica_ready(Key,terrain),C=ctx(),
        ?assertEqual(#{Key=>Old},maps:get(chunks,C)),
        ?assertEqual(#{Key=>true},maps:get(stale_terrain,C)),
        ?assertEqual(#{Key=>1024},maps:get(object_chunks,C)),
        ?assertEqual(#{Objects=>Key},maps:get(object_reads,C)),
        ?assertEqual(#{Terrain=>terrain},maps:get(retired_reads,C)),
        ?assertEqual(#{},maps:get(ecology_waiting,C)),
        ?assertEqual({retry,Key},install_terrain(Key,Old#{revision=>4})),
        ?assertEqual(#{Key=>Old},maps:get(chunks,ctx())),
        ?assertEqual(#{Key=>true},maps:get(stale_terrain,ctx())),
        New=Old#{revision=>6,snapshot=><<190:32/little-signed,0,100:32/little-signed>>},
        ?assertEqual({loaded,7,0,New},install_terrain(Key,New)),
        ?assertEqual(#{Key=>New},maps:get(chunks,ctx())),
        ?assertEqual(#{},maps:get(stale_terrain,ctx())),
        ?assert(terrain_request([Key]))
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}),erase({?MODULE,residency_epoch}) end.

animal_motion_keeps_stream_cursor_test()->
    Key={7,0},Terrain=make_ref(),Objects=make_ref(),
    put(?MODULE,#{terrain_reads=>#{Terrain=>Key},object_reads=>#{Objects=>Key},
        object_chunks=>#{},chunks=>#{Key=>retained_ground},object_retry=>#{}}),
    put({?MODULE,stream_revision,Key},41),
    try
        ok=invalidate_replica_ready(Key,animal_objects),
        ?assertEqual(41,stream_revision(Key)),
        ?assertEqual(#{Terrain=>Key},maps:get(terrain_reads,ctx())),
        ?assertEqual(#{},maps:get(object_reads,ctx())),
        %% The simulation owner's commits must obey the same rule as replicas.
        set((ctx())#{object_chunks=>#{Key=>1024}}),
        invalidate_stream_revisions([{objects,world,7,0}],true),
        ?assertEqual(41,stream_revision(Key)),
        invalidate_stream_revisions([{objects,world,7,0}],false),
        ?assertEqual(42,stream_revision(Key))
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}) end.

-endif.

%% Only used while the owning region has reserved this character. Import the
%% committed rows before releasing that reservation, preserving exact revisions.
combat_rows(P)->maps:with([maps:get(id,P)|lists:append([item_ids(I)||I<-maps:get(inventory,P)])],rows()).
combat_import_rows(Rows)->C=ctx(),set(C#{rows=>maps:merge(rows(),Rows)}).
combat_forget_rows(Ids)->C=ctx(),set(C#{rows=>maps:without(Ids,rows())}).
