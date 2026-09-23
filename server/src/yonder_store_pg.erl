-module(yonder_store_pg).
-export([combat_rows/1,combat_import_rows/1,combat_forget_rows/1]).
-export([objects_loaded/1,request_objects/1,checkpoint_held/1,hold_checkpoints/1,release_checkpoints/1,invalidate_replica/1,load_region/2,load_map/0,load_or_new_player/2,get_account/1,register_account/3,load_player/1,save_player/1,commit_transfer/1,commit_economy/1,commit_ground_decay/2,load_world/0,load_buried/0,next_item_id/0,next_animal_id/0,submit_animals/1,submit_animals/2,peek_item_id/0,load_forage_until/0,expire_forage/2,fenced/1,world_identity/0,checkpoint_identity/1,checkpoint_row/2,player_revision/1,submit_transfer/2,submit_economy/2,submit_decay/3,submit_expiry/2,player_request/2,accept_player/1,terrain_request/1,terrain_message/1,forget_chunks/1,terrain_status/0,object_message/1,forget_objects/1,object_status/0,prune_rows/1,stream_revision/1,commit_message/1,retry_commit/1,commit_status/0,pending_player/1]).

%% Live owner adapter: bounded committed terrain/object working sets and
%% asynchronous economic continuations. Blocking helpers below serve explicit
%% startup, administrative calls and test fixtures.
ctx() -> case get(?MODULE) of undefined -> error(storage_owner_not_loaded); C -> C end.
set(C) -> put(?MODULE,C), ok.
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
            set(Manifest#{runtime_epoch=>Epoch,region_owner=>yonder_regions:new_owner(),commits=>yonder_commits:new(),allocations=>#{},expiry=>none,loading=>true,terrain_limit=>application:get_env(yonder,terrain_resident_pages,4096),terrain_reads=>#{},object_retry=>#{},object_reads=>#{},object_chunks=>#{},object_bytes=>0,object_limit=>application:get_env(yonder,object_resident_bytes,268435456),rows=>#{},chunks=>#{},cooldowns=>#{},walls=>#{},items=>#{},buried=>#{}}),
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
            case ((W+15) div 16+1)*((H+15) div 16+1)=<1048576 of true->ok; false->error(distant_sample_budget) end,
            Distant=load_distant(-1,-1,yonder_distant:new(W,H)),
            Occupancy=load_tree_overview(0,array:new(((W+15) div 16+1)*((H+15) div 16+1),{default,0}),W,H),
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
    C=ctx(),Chunks=maps:get(chunks,C),Objects=maps:get(object_chunks,C),
    Ready=lists:all(fun(Key)->maps:is_key(Key,Chunks) andalso maps:is_key(Key,Objects) end,Keys),
    case Ready of true->true; false->lists:foreach(fun(K)->request_chunk(K),request_objects(K) end,Keys),false end.
request_chunk({X,Y}=Key) ->
    yonder_router:watch(Key),
    C=ctx(),Pending=maps:get(terrain_reads,C),
    case maps:is_key(Key,maps:get(chunks,C)) orelse lists:member(Key,maps:values(Pending)) orelse map_size(Pending)>=8 orelse
        map_size(maps:get(chunks,C))+map_size(Pending)>=maps:get(terrain_limit,C) of
        true->ok;
        false->case yonder_router:reserve(terrain,1) of
            {error,_}->ok;
            ok->case yonder_read_cache:submit(fenced({get_chunk,world(),X,Y})) of
            {ok,_,Ref}->set(C#{terrain_reads=>Pending#{Ref=>Key}});
            {error,_}->yonder_router:reserve(terrain,-1)
        end end
    end.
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
        {{X,Y}=Key,Rest}->
            set(C#{terrain_reads=>Rest}),
            case Reply of
                {ok,Raw}->
                    Chunk=Raw#{snapshot=>yonder_terrain:packed(Raw),overlays=>[]},
                    set(C#{terrain_reads=>Rest,chunks=>(maps:get(chunks,C))#{Key=>Chunk}}),{loaded,X,Y,Chunk};
                _->yonder_router:reserve(terrain,-1),{retry,Key}
            end
    end.
terrain_status()->C=ctx(),#{pages=>map_size(maps:get(chunks,C)),pending=>map_size(maps:get(terrain_reads,C)),limit=>maps:get(terrain_limit,C)}.
forget_chunks(Keys)->C=ctx(),
    Next=maps:without(Keys,maps:get(chunks,C)),
    ok=yonder_router:reserve(terrain,map_size(Next)-map_size(maps:get(chunks,C))),
    set(C#{chunks=>Next}),[unwatch_unused(K) || K<-Keys],ok.

wait_ready(Deadline) ->
    case yonder_db_pool:status() of
        #{connected:=N} when N>0 -> ok;
        _ -> case erlang:monotonic_time(millisecond)<Deadline of
            true -> receive after 20 -> wait_ready(Deadline) end;
            false -> error(postgresql_not_ready)
        end
    end.

load_distant(Y,X,Grid)->
    #{points:=Points,next:=Next}=required({terrain_overview,world(),generation(),Y,X}),
    Updated=lists:foldl(fun({{Tx,Ty},Corner},Acc)->yonder_distant:update(Acc,Tx,Ty,Corner) end,Grid,Points),
    case Next of done->Updated; {Ny,Nx}->load_distant(Ny,Nx,Updated) end.
load_tree_overview(After,Occ,W,H)->
    Rows=required({tree_overview,world(),generation(),After}),
    Next=lists:foldl(fun({_,Payload},A)->begin #{tile_x:=Tx,tile_y:=Ty}=yonder_tree_payload:decode(Payload),yonder_map:adjust_tree_occupancy(A,W,H,Tx,Ty,1) end end,Occ,Rows),
    case Rows of []->Next; _->{Id,_}=lists:last(Rows),load_tree_overview(Id,Next,W,H) end.
request_objects({X,Y}=Key)->
    yonder_router:watch(Key),
    C=ctx(),Pending=maps:get(object_reads,C),
    case maps:get(Key,maps:get(object_retry,C),erlang:monotonic_time(millisecond)-1)>erlang:monotonic_time(millisecond) orelse maps:is_key(Key,maps:get(object_chunks,C)) orelse lists:member(Key,maps:values(Pending)) orelse map_size(Pending)>=2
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
            {ok,Bundle}->put(regional_object_reservation,41943040),{loaded,Key,accept_objects(Key,Bundle)};
            _->yonder_router:reserve(objects,-41943040),C1=ctx(),Retry=maps:get(object_retry,C1),
                case map_size(Retry)<1024 of true->set(C1#{object_retry=>Retry#{Key=>erlang:monotonic_time(millisecond)+1000}}); false->ok end,
                {retry,Key}
        end
    end.
accept_objects(Key,#{surface:=Objects,buried:=Buried,rows:=Rows,cooldowns:=Cool}=Bundle)->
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
            ReferenceFreed=yonder_mining:clear_cache(Key),
            ok=yonder_router:reserve(objects,-Cost-ReferenceFreed),
            put({?MODULE,stream_revision,Key},stream_revision(Key)+1),
            Rows=maps:get(rows,C),
            Keep=maps:filter(fun(Id,R)->object_owner(Id,Rows,64)=/=Key orelse referenced_expansion(R,Rest,Rows,64) end,Rows),
            set(C#{rows=>Keep,object_chunks=>Rest,object_bytes=>maps:get(object_bytes,C)-Cost-ReferenceFreed,
                cooldowns=>maps:filter(fun({X,Y},_)->{X div 32,Y div 32}=/=Key end,maps:get(cooldowns,C))}),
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
player_request(User,{X,Y}=Spawn) ->
    P=yonder_player:new(User,Spawn),Id=allocate(player),
    Row=located(#{id=>Id,kind=>player,owner_epoch=>1,container_id=>null,payload_version=>1,
        payload=>yonder_transfer_pg:player_snapshot_payload(P)},X,Y),
    {load_player,world(),generation(),User,Spawn,Row}.
accept_player(#{player:=#{entity_id:=Id}=Player,rows:=Rows,checkpoint:=Sequence}) ->
    C=ctx(),set(C#{rows=>maps:merge(maps:get(rows,C),Rows)}),
    put({?MODULE,checkpoint,Id},Sequence),Player.

load_or_new_player(User,Spawn) ->
    case load_player(User) of
        none ->
            Player = yonder_player:new(User,Spawn), Id = allocate(player),
            R = located(#{id=>Id,kind=>player,owner_epoch=>1,container_id=>null,payload_version=>1,
                payload=>yonder_transfer_pg:player_snapshot_payload(Player)},element(1,Spawn),element(2,Spawn)),
            case query({create_player_identity,world(),generation(),User,R}) of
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
                Final=case {maps:get(kind,Context,none),maps:get(continuation,Plan,none)} of
                    {sip,_}->false;
                    {_,{forage,_,_}}->false;
                    {_,{resume,_,_}}->false;
                    _->true
                end,
                Status=case maps:get(continuation,Plan,none) of {error,_}->2; _->1 end,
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
    [yonder_router:watch({maps:get(chunk_x,R),maps:get(chunk_y,R)}) || R<-Footprint,is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null],
    #{bytes:=Pending}=commit_status(),
    case Growth=:=0 orelse maps:get(object_bytes,C)+map_size(maps:get(object_reads,C))*41943040+Pending+Growth=<maps:get(object_limit,C) of
        true->case yonder_router:reserve(objects,Growth) of
            ok->
                Cost=erlang:external_size({Wire,Plan,{Q,Context}})*8+131072,
                case yonder_router:reserve(commits,Cost) of
                    {error,R}->yonder_router:reserve(objects,-Growth),{error,R,gate()};
                    ok->case yonder_commits:submit(gate(),Wire,Plan,{Q,Context#{regional_growth=>Growth,regional_commit_bytes=>Cost}}) of
                        {error,_,_}=Error->yonder_router:reserve(objects,-Growth),yonder_router:reserve(commits,-Cost),Error;
                        Accepted->Accepted end
                end;
            {error,R}->{error,R,gate()} end;
        false->{error,residency_budget,gate()}
    end.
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
                regional_growth=>maps:get(regional_growth,Context,0)}),{apply,Token,Plan,Result,Context};
        {failed,Token,Reason,{_,Context}} -> yonder_router:reserve(commits,-maps:get(regional_commit_bytes,Context,0)),yonder_router:reserve(objects,-maps:get(regional_growth,Context,0)),{failed,Token,Reason,Context};
        {uncertain,Token,{_,Context}} -> {uncertain,Token,Context};
        Other -> Other
    end || Effect<-Effects]++ExpiryEffects.
retry_commit(Token) ->
    case yonder_commits:retry(Token,gate()) of
        {ok,Next} -> set_gate(Next),ok;
        {error,Reason,_} -> {error,Reason}
    end.

submit_decay(Old,Next,Context) ->
    Spilled=yonder_burial_pg:decay_spills(Old,Next),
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
    applied(Q,#{cooldowns=>Cooldowns}).
applied({mutate,W,_,_,_,_,Expected,Changes,_},Metadata) ->
    CachedBefore=[maps:get(Id,rows(),absent) || {Id,_,_}<-Expected],
    ChangedRows=[R || {put,R}<-Changes],
    ObjectKeys=lists:usort(lists:append([object_resource_keys(W,R) || R<-CachedBefore++ChangedRows,is_map(R),maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null])),
    Neighbours=lists:usort([{objects,W,X+Dx,Y+Dy} || {objects,_,X,Y}<-ObjectKeys,Dx<-[-1,0,1],Dy<-[-1,0,1],X+Dx>=0,Y+Dy>=0]),
    invalidate_stream_revisions(Neighbours,maps:get(animal_deltas,Metadata,false)),
    Resources=lists:usort(ObjectKeys++[{objects,W,X div 32,Y div 32} || {cooldown,_,X,Y,_,_}<-Changes]++[{chunk,W,X,Y} || {terrain,X,Y,_,_}<-Changes]++
        lists:append([[{entity,W,Id},{container,W,Id}] || {Id,_,_}<-Expected])),
    case yonder_read_cache:invalidate(Resources) of {ok,_,_}->ok; {error,unavailable}->ok; _->exit(read_cache_invalidation_overloaded) end,
    case maps:get(animal_deltas,Metadata,false) of
        true->yonder_router:changed_animals(Resources);
        false->yonder_router:changed(Resources)
    end,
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
    end,Changes).

submit_expiry([],_) -> ok;
submit_expiry(Keys,Now) ->
    case maps:get(expiry,ctx()) of
        none ->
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
    Iter=case get({?MODULE,prune_iterator}) of undefined->maps:iterator(Rows); Existing->Existing end,
    {Next,Removed}=prune_rows(Iter,Rows,Active,1024,[]),
    case Next of none->erase({?MODULE,prune_iterator}); _->put({?MODULE,prune_iterator},Next) end,
    lists:foreach(fun(Id)->erase({?MODULE,checkpoint,Id}) end,Removed),
    Now=erlang:monotonic_time(millisecond),
    set(C#{rows=>maps:without(Removed,Rows),object_retry=>maps:filter(fun(_,Until)->Until>Now end,maps:get(object_retry,C))}).
prune_rows(Iter,_,_,0,Removed)->{Iter,Removed};
prune_rows(Iter,Rows,Active,N,Removed)->
    case maps:next(Iter) of
        none->{none,Removed};
        {Id,_,Next}->
            Keep=yonder_commits:holds(gate(),{entity,world(),Id}) orelse retained_row(Id,Rows,Active,64),
            prune_rows(Next,Rows,Active,N-1,case Keep of true->Removed; false->[Id|Removed] end)
    end.
retained_row(_,_,_,0)->false;
retained_row(Id,Rows,Active,N)->
    case maps:get(Id,Rows,absent) of
        #{kind:=player}->maps:is_key(Id,Active);
        #{deleted:=false,container_id:=Parent} when Parent=/=null->
            yonder_commits:holds(gate(),{entity,world(),Parent}) orelse retained_row(Parent,Rows,Active,N-1);
        #{deleted:=false,chunk_x:=X,chunk_y:=Y}=R->maps:is_key({X,Y},maps:get(object_chunks,ctx())) orelse referenced_expansion(R,maps:get(object_chunks,ctx()),Rows,64);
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

invalidate_replica({animal_objects,X,Y})->
    case yonder_read_cache:invalidate([{objects,world(),X,Y}]) of
        {ok,_,_}->invalidate_replica_ready({X,Y},animal_objects); Error->Error end;
invalidate_replica({objects,X,Y})->
    case yonder_read_cache:invalidate([{objects,world(),X,Y}]) of
        {ok,_,_}->invalidate_replica_ready({X,Y},objects); Error->Error end;
invalidate_replica({X,Y}=Key)->
    case yonder_read_cache:invalidate([{chunk,world(),X,Y},{objects,world(),X,Y}]) of
        {ok,_,_}->invalidate_replica_ready(Key,terrain); Error->Error end.
invalidate_replica_ready(Key,Scope)->
    C=ctx(),StreamRevision=stream_revision(Key),
    %% Discard old read references before submitting replacements. Their pool
    %% outcomes can arrive later but cannot re-install an obsolete replica.
    Retired=maps:merge(maps:get(retired_reads,C,#{}),maps:from_list(
        [{Ref,terrain} || {Ref,K}<-maps:to_list(maps:get(terrain_reads,C)),K=:=Key,Scope=:=terrain]++
        [{Ref,objects} || {Ref,K}<-maps:to_list(maps:get(object_reads,C)),K=:=Key])),
    set(C#{retired_reads=>Retired,terrain_reads=>maps:filter(fun(_,K)->Scope=/=terrain orelse K=/=Key end,maps:get(terrain_reads,C)),
        object_reads=>maps:filter(fun(_,K)->K=/=Key end,maps:get(object_reads,C)),
        object_retry=>maps:remove(Key,maps:get(object_retry,C))}),
    K={?MODULE,stream_revision,Key},put(K,stream_revision(Key)+1),
    put(regional_invalidating,true),
    try
        case Scope of terrain->forget_chunks([Key]);_->ok end,
        forget_objects(Key),
        case Scope of animal_objects->put(K,StreamRevision);_->ok end,ok
    after erase(regional_invalidating) end.

unwatch_unused(Key)->
    C=ctx(),
    case get(regional_invalidating)=/=true andalso maps:get(pending,commit_status())=:=0 andalso not maps:is_key(Key,maps:get(chunks,C))
        andalso not maps:is_key(Key,maps:get(object_chunks,C))
        andalso not lists:member(Key,maps:values(maps:get(terrain_reads,C)))
        andalso not lists:member(Key,maps:values(maps:get(object_reads,C))) of
        true->yonder_router:unwatch(Key); false->ok
    end.

objects_loaded(Key) -> maps:is_key(Key,maps:get(object_chunks,ctx())).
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
submit_animals(Pairs,Context)->
    try
        Old=[I||{I,_}<-Pairs,is_map(I)],New=[I||{_,I}<-Pairs,is_map(I)],
        Ground=[case N of gone->{delete,maps:get(id,O)};_->{put,N} end||{O,N}<-Pairs],
        Expected=[case O of absent->{maps:get(id,N),0,0};_ ->
            R=row(maps:get(id,O)),true=yonder_transfer_pg:item_matches(maps:get(payload,R),O),yonder_animal_pg:lock(R) end||{O,N}<-Pairs],
        Writes=[case N of gone->{delete,maps:get(id,O)};_->
            Base=yonder_animal_pg:row(N),Epoch=case O of absent->1;_->
                Prev=row(maps:get(id,O)),maps:get(owner_epoch,Prev)+case {maps:get(region_x,Prev),maps:get(region_y,Prev)}=:=
                    {maps:get(region_x,Base),maps:get(region_y,Base)} of true->0;false->1 end end,
            {put,Base#{owner_epoch=>Epoch}} end||{O,N}<-Pairs],
        Plan=#{ground=>Ground,events=>animal_events(Old,New)},
        Op=operation(),Q={mutate,world(),maps:get(id,hd(Old)),Op,generation(),crypto:hash(sha256,term_to_binary(Pairs)),Expected,Writes,<<>>},
        case submit_live(fenced({live_mutate,Q}),Plan,{Q,Context#{kind=>animal_sim}}) of
            {ok,Token,Gate}->set_gate(Gate),{ok,Token};{error,R0,_}->{error,R0} end
    catch error:_->{error,animal_state_conflict} end.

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
animal_delta_crossing_test()->
    I=yonder_animal:new(yonder_identity:entity(animal,1),dog,{31.9,10.5},1000000,1),
    Same=yonder_animal:locate(I,{31.8,10.5}),Crossed=yonder_animal:locate(I,{32.1,10.5}),
    ?assertEqual([{spawn,Same}],animal_events([I],[Same])),
    ?assertEqual([{remove,I},{spawn,Crossed}],animal_events([I],[Crossed])),
    ?assertEqual([{remove,I}],animal_events([I],[])).
object_refresh_keeps_terrain_test()->
    Key={7,0},Terrain=make_ref(),Objects=make_ref(),
    put(?MODULE,#{terrain_reads=>#{Terrain=>Key},object_reads=>#{Objects=>Key},
        object_chunks=>#{},chunks=>#{Key=>retained_ground},object_retry=>#{Key=>123}}),
    try
        ok=invalidate_replica_ready(Key,objects),C=ctx(),
        ?assertEqual(#{Terrain=>Key},maps:get(terrain_reads,C)),
        ?assertEqual(#{Key=>retained_ground},maps:get(chunks,C)),
        ?assertEqual(#{},maps:get(object_reads,C)),
        ?assertEqual(#{Objects=>objects},maps:get(retired_reads,C)),
        ?assertEqual(#{},maps:get(object_retry,C)),
        ?assertEqual(1,stream_revision(Key))
    after erase(?MODULE),erase({?MODULE,stream_revision,Key}) end.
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
