-module(fixture_pg).
-export([load_player/1,load_world/0,load_tree_overlays/0,buried/1,cooldown/1,fault_player/1,faulted/1,save_player/1,next_item_id/0,peek_item_id/0,commit_economy/1,commit_transfer/1,commit_ground_decay/2,save_ground_item/1,save_buried/1,save_tree/1,save_wall/3,delete_tree/2,save_corner/2]).
-export([prepare/1,seed_player/1,seed_player/2,allocate/1,close/0,seed_tree/1,conflict/2]).

%% Test-only explicit preparation. This module is compiled by fixture scripts,
%% never packaged in the server. The Python owner supplies an isolated service.
prepare(Path) ->
    %% Non-civic fixtures isolate their original combat and spawn scenarios.
    application:set_env(yonder,starter_refuge,disabled),
    {ok,_}=application:ensure_all_started(epgsql),
    Connection=yonder_db_config:connection(),
    "yonder_test"=maps:get(username,Connection),
    {ok,C}=epgsql:connect(Connection),ok=yonder_pg:migrate(C),
    Name = <<"fixture">>,
    {ok,W,_}=yonder_world_admin:prepare(C,Name,Path),ok=yonder_world_admin:publish(C,W),
    application:set_env(yonder,world_name,Name),
    application:set_env(yonder,postgres,#{connection=>Connection,size=>4,queue_limit=>64}),
    put(?MODULE,{C,W}),persistent_term:put(?MODULE,{C,W}),
    ets:new(fixture_faults,[named_table,public,set]),ok.
query(Q) -> {C,_}=get(?MODULE),yonder_pg:execute(C,Q).
allocate(Kind) -> {ok,[Id]}=query({allocate,Kind,1}),Id.
seed_player(P) -> seed_player(P,<<"fixture">>).
seed_player(P,Password) ->
    {_,W}=get(?MODULE),User=maps:get(username,P),
    Salt=crypto:strong_rand_bytes(16),Hash=crypto:hash(sha256,<<Salt/binary,Password/binary>>),
    {ok,created}=query({create_account,User,Salt,Hash}),
    Id=allocate(player), Empty=P#{inventory=>[],selected=>none,entity_id=>Id},
    PR=row(Id,player,null,yonder_transfer_pg:player_snapshot_payload(Empty),P),
    {ok,Id,created}=query({create_player_identity,W,1,User,PR}),
    P1=P#{entity_id=>Id},
    Items=lists:append([forest(I,Id,P) || I<-maps:get(inventory,P)]),
    Expected=[{Id,1,1}|[{maps:get(id,R),0,0} || R<-Items]],
    Writes=[{put,PR#{payload=>yonder_transfer_pg:player_snapshot_payload(P1)}}|[{put,R} || R<-Items]],
    Q={mutate,W,Id,uuid(),1,crypto:hash(sha256,term_to_binary(P1)),Expected,Writes,<<"fixture seed">>},
    {ok,_,committed}=query(Q),ok.
forest(Item,Parent,P) ->
    [row(maps:get(id,Item),item,Parent,yonder_transfer_pg:item_payload(Item),P)|
        lists:append([forest(I,maps:get(id,Item),P) || I<-yonder_lock:children(Item)])].
row(Id,Kind,Parent,Payload,P) ->
    X=trunc(maps:get(x,P)),Y=trunc(maps:get(y,P)),
    #{id=>Id,kind=>Kind,owner_epoch=>1,container_id=>Parent,payload=>Payload,payload_version=>1,
      region_x=>X div 256,region_y=>Y div 256,chunk_x=>X div 32,chunk_y=>Y div 32}.
uuid() ->
    <<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),
    iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).
close() -> {C,_}=erase(?MODULE),epgsql:close(C).

seed_tree(Tree) ->
    {_,W}=get(?MODULE),X=maps:get(tile_x,Tree),Y=maps:get(tile_y,Tree),
    {ok,Rows}=query({entity_page,W,X div 32,Y div 32,0,256}),
    [R]=[Row || #{kind:=tree}=Row<-Rows],Id=maps:get(id,R),
    Body=Tree#{id=>Id},
    {ok,_,committed}=query({mutate,W,Id,uuid(),1,crypto:hash(sha256,term_to_binary(Body)),
        [{Id,maps:get(revision,R),maps:get(owner_epoch,R)}],[{put,R#{payload=>term_to_binary(Body,[deterministic])}}],<<"seed tree">>}),Id.
conflict(User,Command) ->
    {C,W}=get(?MODULE),{ok,Id}=query({get_player_identity,W,1,User}),
    {ok,_,[{Revision}]}=epgsql:equery(C,"SELECT revision FROM yonder_entities WHERE world_id=$1 AND id=$2",[W,Id]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET revision=revision+1 WHERE world_id=$1 AND id=$2",[W,Id]),
    try gen_server:call(yonder_world,Command)
    after {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET revision=$3 WHERE world_id=$1 AND id=$2",[W,Id,Revision]) end.

%% Read-only fixture assertions query PostgreSQL directly; they do not repair
%% or refresh the live owner's cache and therefore cannot hide stale writes.
load_player(User) -> load_player(User,3).
load_player(User,Retries) ->
    try read_player(User)
    catch error:{badmatch,{error,revision_conflict}} when Retries>0 ->
        %% Each page checks its parent revision. A live aging/logout write
        %% between these read-only queries requires a fresh assertion snapshot.
        load_player(User,Retries-1)
    end.
read_player(User) ->
    {_,W}=get(?MODULE),
    case query({get_player_identity,W,1,User}) of
        not_found -> none;
        {ok,Id} ->
            {ok,#{entity:=R,checkpoint:=CP}}=query({get_entity_state,W,1,Id}),
            {ok,Life}=yonder_checkpoints:restore(1,R,CP),
            #{skills:=Skills,inventory_order:=Order,selected:=Selected}=binary_to_term(maps:get(payload,R),[safe]),
            Children=children(Id,maps:get(revision,R)),Index=maps:from_list([{maps:get(id,I),I} || I<-Children]),
            Slot=case Selected of none->none; _->length(lists:takewhile(fun(I)->I=/=Selected end,Order)) end,
            {ok,(maps:merge(maps:remove(version,Life),maps:with([equipment|yonder_strength:fields()],binary_to_term(maps:get(payload,R),[safe]))))#{username=>User,entity_id=>Id,skills=>Skills,
                inventory=>[maps:get(I,Index) || I<-Order],selected=>Slot,
                selected_water=>maps:get(selected_water,binary_to_term(maps:get(payload,R),[safe]),none)}}
    end.
children(Id,Revision) ->
    {_,W}=get(?MODULE),{ok,Rows}=query({container_page,W,Id,Revision,0,256}),
    true=length(Rows)<256,[decode_item(R) || R<-Rows].
decode_item(#{id:=Id,payload:=Payload,revision:=Rev}) ->
    #{item:=Body}=binary_to_term(Payload,[safe]),Item=Body#{id=>Id},
    case yonder_lock:has_children(Item) of
        true->yonder_lock:restore(Item,yonder_transfer_pg:ordered_contents(Payload,children(Id,Rev)));
        false->Item
    end.
all_rows() ->
    {C,W}=get(?MODULE),
    {ok,_,Ids}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 ORDER BY id LIMIT 4097",[W]),
    true=length(Ids)=<4096,
    [begin {ok,R}=query({get_entity,W,Id}),R end || {Id}<-Ids].
load_world() ->
    {C,_}=get(?MODULE),
    epgsql:with_transaction(C,fun(_)->
        {ok,[],[]}=epgsql:squery(C,"SET TRANSACTION ISOLATION LEVEL REPEATABLE READ"),
        load_world_snapshot() end).
load_world_snapshot() ->
    {C,W}=get(?MODULE),
    {ok,_,ChunkIds}=epgsql:equery(C,"SELECT x,y FROM yonder_chunks WHERE world_id=$1",[W]),
    Corners=lists:foldl(fun({X,Y},Acc) ->
        {ok,#{width:=Width,overlays:=Overlays}}=query({get_chunk,W,X,Y}),
        lists:foldl(fun({I,_,<<H:32/little-signed,M:8,Rock:32/little-signed>>},A) ->
            A#{{X*32+I rem Width,Y*32+I div Width}=>{H,yonder:material_from_id(M),Rock}}
        end,Acc,Overlays)
    end,#{},ChunkIds),
    Rows=all_rows(),
    Walls=maps:from_list([begin #{edge:=E,type:=T,quality:=Q}=binary_to_term(maps:get(payload,R),[safe]),{E,{T,Q}} end
        || #{kind:=wall,deleted:=false}=R<-Rows]),
    Items=maps:from_list([{maps:get(id,R),decode_item(R)} || #{kind:=item,deleted:=false,buried:=false,container_id:=null}=R<-Rows]),
    {case map_size(Corners) of 0->none; _->Corners end,Walls,Items}.
load_tree_overlays() -> maps:from_list([{maps:get(id,R),case maps:get(deleted,R) of true->gone;
    false->binary_to_term(maps:get(payload,R),[safe]) end} || #{kind:=tree}=R<-all_rows()]).
buried(Id) ->
    {_,W}=get(?MODULE),case query({get_entity,W,Id}) of
        {ok,#{buried:=true,deleted:=false}=R}->I=decode_item(R),[{buried,Id,maps:get(tile_x,I),maps:get(tile_y,I),I}];
        _->[]
    end.
cooldown({X,Y}) -> {_,W}=get(?MODULE),query({get_cooldown,W,forage,X,Y}).

%% Faults advance the actual stored revision while leaving the owner untouched.
%% Their original revision is held in a test table so completion callbacks and
%% the controlling fixture can restore it without sharing process dictionaries.
fault_player(User) ->
    {C,W}=persistent_term:get(?MODULE),
    case ets:lookup(fixture_faults,User) of
        [_]->ok;
        [] ->
            {ok,Id}=yonder_pg:execute(C,{get_player_identity,W,1,User}),
            {ok,1,_,[{Revision}]}=epgsql:equery(C,"UPDATE yonder_entities SET revision=revision+1 WHERE world_id=$1 AND id=$2 RETURNING revision-1",[W,Id]),
            ets:insert(fixture_faults,{User,Id,Revision}),ok
    end.
faulted(User) -> ets:member(fixture_faults,User).
save_player(P) ->
    User=maps:get(username,P),
    case ets:take(fixture_faults,User) of
        [{User,Id,Revision}] ->
            {C,W}=get(?MODULE),{ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET revision=$3 WHERE world_id=$1 AND id=$2",[W,Id,Revision]),ok;
        [] -> seed_player(P)
    end.
owner(Fun) ->
    Parent=self(),Ref=make_ref(),
    sys:replace_state(yonder_world,fun(State) ->
        Result=try {ok,Fun()} catch Class:Reason:Stack->{raised,Class,Reason,Stack} end,
        Parent!{Ref,Result},State
    end),
    receive {Ref,{ok,R}}->R; {Ref,{raised,C,R,S}}->erlang:raise(C,R,S) after 5000->error(owner_timeout) end.
next_item_id() -> case whereis(yonder_world) of undefined->allocate(item); _->owner(fun yonder_store:next_item_id/0) end.
peek_item_id() -> owner(fun yonder_store:peek_item_id/0).
commit_economy(Plan) -> commit_plan(commit_economy,Plan).
commit_transfer(Plan) -> commit_plan(commit_transfer,Plan).
commit_plan(Function,#{before:=Before,player:=After}=Plan) ->
    User=maps:get(username,Before),
    owner(fun() ->
        {ok,Current}=yonder_store:load_player(User),Id=maps:get(entity_id,Current),
        apply(yonder_store,Function,[Plan#{before=>Before#{entity_id=>Id},player=>After#{entity_id=>Id}}])
    end).
commit_ground_decay(Old,New) -> owner(fun()->yonder_store:commit_ground_decay(Old,New) end).
save_ground_item(Item) -> save_item(Item,false).
save_buried(Item) -> save_item(Item,true).
save_item(Item,Buried) ->
    {_,W}=get(?MODULE),Id=maps:get(id,Item),Pos=#{x=>maps:get(tile_x,Item),y=>maps:get(tile_y,Item)},
    [Root|Children]=forest(Item,null,Pos),
    write_rows(W,Id,[Root#{buried=>Buried}|Children]).
save_tree(Tree) ->
    {_,W}=get(?MODULE),Id=maps:get(id,Tree),
    R=row(Id,tree,null,term_to_binary(Tree,[deterministic]),#{x=>maps:get(tile_x,Tree),y=>maps:get(tile_y,Tree)}),
    write_rows(W,Id,[R]).
save_wall({Axis,X,Y}=Edge,T,Q) ->
    {_,W}=get(?MODULE),Id=allocate(wall),
    R=row(Id,wall,null,term_to_binary(#{version=>1,edge=>Edge,type=>T,quality=>Q},[deterministic]),#{x=>X,y=>Y}),
    Key=iolist_to_binary(io_lib:format("wall:~s:~B:~B",[Axis,X,Y])),
    write_rows(W,Id,[R#{spatial_key=>Key}]).
write_rows(W,Actor,Rows) ->
    Expected=[case query({get_entity,W,maps:get(id,R)}) of not_found->{maps:get(id,R),0,0};
        {ok,Old}->{maps:get(id,R),maps:get(revision,Old),maps:get(owner_epoch,Old)} end || R<-Rows],
    {ok,_,committed}=query({mutate,W,Actor,uuid(),1,crypto:hash(sha256,term_to_binary(Rows)),Expected,[{put,R} || R<-Rows],<<"fixture objects">>}),
    refresh_rows(W,[maps:get(id,R) || R<-Rows]),ok.
refresh_rows(W,Ids) ->
    Loaded=maps:from_list([begin {ok,R}=query({get_entity,W,I}),{I,R} end || I<-Ids]),
    case whereis(yonder_world) of
        undefined->ok;
        _->owner(fun()->C=get(yonder_store_pg),put(yonder_store_pg,C#{rows=>maps:merge(maps:get(rows,C),Loaded)}),ok end)
    end.
delete_tree(Id,tombstone) ->
    {_,W}=get(?MODULE),{ok,R}=query({get_entity,W,Id}),
    {ok,_,committed}=query({mutate,W,Id,uuid(),1,crypto:hash(sha256,<<"delete tree">>),
        [{Id,maps:get(revision,R),maps:get(owner_epoch,R)}],[{delete,Id}],<<"deleted">>}),refresh_rows(W,[Id]),ok.
save_corner({X,Y},{H,M,Rock}) ->
    {_,W}=get(?MODULE),{ok,#{width:=Width,revision:=Revision}}=query({get_chunk,W,X div 32,Y div 32}),
    {ok,_,committed}=query({mutate,W,0,uuid(),1,crypto:hash(sha256,<<"fixture terrain">>),[],
        [{terrain,X div 32,Y div 32,Revision,[{(Y rem 32)*Width+X rem 32,<<H:32/little-signed,(yonder:material_id(M)):8,Rock:32/little-signed>>}]}],<<"terrain">>}),ok.
