-module(yonder_store_pg).
-export([load_map/0,load_or_new_player/2,get_account/1,register_account/3,load_player/1,save_player/1,commit_transfer/1,commit_economy/1,commit_ground_decay/2,load_world/0,load_buried/0,next_item_id/0,peek_item_id/0,load_forage_until/0,expire_forage/2,fenced/1,world_identity/0,checkpoint_identity/1,checkpoint_row/2,submit_transfer/2,commit_message/1,retry_commit/1,commit_status/0,pending_player/1]).

%% Transitional live adapter: the existing world owns this working set. Reads
%% and writes use the bounded PostgreSQL pool; no Mnesia fallback exists here.
%% Blocking world calls are deliberately visible and remain to be replaced by
%% owner continuations before the scalability/storage milestone can exit.
ctx() -> case get(?MODULE) of undefined -> error(storage_owner_not_loaded); C -> C end.
set(C) -> put(?MODULE,C), ok.
world() -> maps:get(world,ctx()).
generation() -> maps:get(generation,ctx()).
query(Q) ->
    case yonder_db_pool:request(fenced(Q)) of
        {error,outcome_unknown} -> exit(storage_outcome_unknown);
        {error,stale_runtime} -> exit(storage_owner_replaced);
        Reply -> Reply
    end.
required(Q) -> case query(Q) of {ok,V}->V; Error->error({storage_read,Q,Error}) end.
load_map() ->
    wait_ready(erlang:monotonic_time(millisecond)+5000),
    Name = application:get_env(yonder,world_name,<<"development">>),
    case query({active_world,Name}) of
        {ok,#{width:=W,height:=H}=Manifest} ->
            Epoch=required({claim_runtime,maps:get(world,Manifest),maps:get(generation,Manifest)}),
            set(Manifest#{runtime_epoch=>Epoch,commits=>yonder_commits:new(),rows=>#{},chunks=>#{},cooldowns=>#{},walls=>#{},items=>#{},buried=>#{}}),
            {Corners,Trees} = lists:foldl(fun(Y,Acc) ->
                lists:foldl(fun(X,{Cs,Ts}) ->
                    Chunk = required({get_chunk,world(),X,Y}),
                    C = ctx(), set(C#{chunks=>(maps:get(chunks,C))#{{X,Y}=>Chunk}}),
                    Cs1 = unpack_chunk(X,Y,Chunk,Cs),
                    Ts1 = load_objects(X,Y,surface,any,0,Ts),
                    {Cs1,load_objects(X,Y,buried,any,0,Ts1)}
                end,Acc,lists:seq(0,(W-1) div 32))
            end,{#{},#{}},lists:seq(0,(H-1) div 32)),
            load_cooldowns(-1,-1),
            {ok,Manifest#{corners=>Corners,trees=>Trees}};
        Error -> Error
    end.
wait_ready(Deadline) ->
    case yonder_db_pool:status() of
        #{connected:=N} when N>0 -> ok;
        _ -> case erlang:monotonic_time(millisecond)<Deadline of
            true -> receive after 20 -> wait_ready(Deadline) end;
            false -> error(postgresql_not_ready)
        end
    end.
unpack_chunk(X,Y,#{width:=W,height:=H,snapshot:=Bin,overlays:=Overlay},Acc) ->
    Edits = maps:from_list([{I,B} || {I,_,B}<-Overlay]),
    lists:foldl(fun(I,A) ->
        <<Height:16/little-signed,M:8,Rock:16/little-signed>> = maps:get(I,Edits,binary:part(Bin,I*5,5)),
        A#{{X*32+I rem W,Y*32+I div W}=>{Height,yonder:material_from_id(M),Rock}}
    end,Acc,lists:seq(0,W*H-1)).
load_objects(X,Y,Location,Revision,After,Trees) ->
    #{rows:=Rows,revision:=R,next:=Next,more:=More} =
        required({object_page,world(),generation(),X,Y,Location,Revision,After,128,65536}),
    Result = lists:foldl(fun(Row,A) ->
        cache(Row), Id = maps:get(id,Row),
        case maps:get(kind,Row) of
            tree -> A#{Id=>binary_to_term(maps:get(payload,Row),[safe])};
            wall ->
                #{version:=1,edge:=Edge,type:=Type,quality:=Q} = binary_to_term(maps:get(payload,Row),[safe]),
                C = ctx(), set(C#{walls=>(maps:get(walls,C))#{Edge=>{Type,Q}}}), A;
            item ->
                Item = load_item(Row,#{},64), C = ctx(),
                case maps:get(buried,Row,false) of
                    false -> set(C#{items=>(maps:get(items,C))#{Id=>Item}});
                    true ->
                        Key = {maps:get(tile_x,Item),maps:get(tile_y,Item)}, B = maps:get(buried,C),
                        set(C#{buried=>B#{Key=>maps:get(Key,B,[])++[Item]}})
                end, A
        end
    end,Trees,Rows),
    case More of false -> Result; true -> load_objects(X,Y,Location,R,Next,Result) end.
load_cooldowns(X,Y) ->
    Rows = required({cooldown_page,world(),generation(),X,Y}),
    C = ctx(), set(C#{cooldowns=>maps:merge(maps:get(cooldowns,C),maps:from_list(Rows))}),
    case Rows of [] -> ok; _ -> {{Nx,Ny},_}=lists:last(Rows),load_cooldowns(Nx,Ny) end.
load_world() -> C=ctx(),{maps:get(walls,C),maps:get(items,C)}.
load_buried() -> maps:get(buried,ctx()).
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
                skills=>Skills,inventory=>Inv,selected=>Slot}};
        Error -> error({player_load_failed,Error})
    end.
selected_slot(none,_,_) -> none;
selected_slot(Id,[Id|_],N) -> N;
selected_slot(Id,[_|Rest],N) -> selected_slot(Id,Rest,N+1);
selected_slot(_,[],_) -> error(invalid_selected_identity).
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
    Item = Body#{id=>Id},
    case yonder_item:is_container(Item) of
        false -> Item;
        true ->
            Children=load_children(Row,0,maps:get(revision,Row),[],Seen#{Id=>true},Depth-1),
            Item#{contents=>yonder_transfer_pg:ordered_contents(Payload,Children)}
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
        [Id|Rest] -> put(Key,Rest), absent(Id), Id;
        _ -> [Id|Rest]=required({allocate,Kind,128}),put(Key,Rest),absent(Id),Id
    end.
absent(Id) -> C=ctx(),set(C#{rows=>(maps:get(rows,C))#{Id=>absent}}).
next_item_id() -> allocate(item).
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
    case yonder_transfer_pg:request(world(),generation(),Op,Hash,Plan,rows()) of
        {ok,Q}->commit(Q); Error->Error
    end.
%% All continuations run in the world owner, alongside its row cache. The gate
%% retains the exact materialized request through an uncertain completion.
gate() -> maps:get(commits,ctx()).
set_gate(Gate) -> C=ctx(),set(C#{commits=>Gate}).
commit_status() -> yonder_commits:status(gate()).
pending_player(Id) -> yonder_commits:holds(gate(),{entity,world(),Id}).
submit_transfer(Plan,Context) ->
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary(Plan,[deterministic])),
    case yonder_transfer_pg:request(world(),generation(),Op,Hash,Plan,rows()) of
        {ok,Q} ->
            case yonder_commits:submit(gate(),fenced(Q),Plan,{Q,Context}) of
                {ok,Token,Next} -> set_gate(Next),{ok,Token};
                {error,Reason,_} -> {error,Reason}
            end;
        Error -> Error
    end.
commit_message(Message) ->
    {Effects,Next}=yonder_commits:handle(Message,gate()),set_gate(Next),
    [case Effect of
        {apply,Token,Plan,Result,{Q,Context}} ->
            applied(Q),{apply,Token,Plan,Result,Context};
        {failed,Token,Reason,{_,Context}} -> {failed,Token,Reason,Context};
        {uncertain,Token,{_,Context}} -> {uncertain,Token,Context};
        Other -> Other
    end || Effect<-Effects].
retry_commit(Token) ->
    case yonder_commits:retry(Token,gate()) of
        {ok,Next} -> set_gate(Next),ok;
        {error,Reason,_} -> {error,Reason}
    end.

commit_economy(Plan) ->
    Op=operation(),Hash=crypto:hash(sha256,term_to_binary(Plan,[deterministic])),
    WallIds=maps:from_list([{Edge,allocate(wall)} || {Edge,_,_}<-maps:get(walls,Plan,[])]),
    Cooldowns=lists:foldl(fun({XY,_,_},A)->
        {X,Y}=XY,Value=case query({get_cooldown,world(),forage,X,Y}) of not_found->absent; {ok,V}->V end,
        A#{XY=>Value}
    end,maps:get(cooldowns,ctx()),maps:get(cooldowns,Plan,[])),
    View=(maps:with([width,height,chunks],ctx()))#{wall_ids=>WallIds,cooldowns=>Cooldowns},
    case yonder_economy_pg:request(world(),generation(),Op,Hash,Plan,rows(),View) of
        {ok,Q}->commit(Q); Error->Error
    end.
commit(Q) ->
    case yonder_commits:conflicts(gate(),Q) of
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
applied({mutate,_,_,_,_,_,_,Changes,_}) ->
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
        ({terrain,X,Y,_,_}) -> Chunk=required({get_chunk,world(),X,Y}),C1=ctx(),set(C1#{chunks=>(maps:get(chunks,C1))#{{X,Y}=>Chunk}});
        ({cooldown,forage,X,Y,_,_}) -> V=required({get_cooldown,world(),forage,X,Y}),C1=ctx(),set(C1#{cooldowns=>(maps:get(cooldowns,C1))#{{X,Y}=>V}});
        (_) -> ok
    end,Changes).

expire_forage([],_) -> ok;
expire_forage(Keys,Now) ->
    C=ctx(),Cool=maps:get(cooldowns,C),
    Versions=[begin #{revision:=R,until_ms:=U}=maps:get(XY,Cool),{X,Y,R,U} end || {X,Y}=XY<-Keys],
    case query({expire_cooldown_keys,world(),generation(),Now,Versions}) of
        {ok,_}->set(C#{cooldowns=>maps:without(Keys,Cool)});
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
fenced(Q) -> case get(?MODULE) of #{runtime_epoch:=Epoch}->{runtime,Epoch,Q}; _->Q end.
