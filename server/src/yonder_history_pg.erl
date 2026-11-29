-module(yonder_history_pg).
-export([install/6,protect_chunk/4]).

%% Preparation owns an unpublished world. Its one history insert and every
%% physical object/document are atomic; a failed import cannot publish them.
install(C,W,Bin,#{seed:=Seed,sites:=Sites,relics:=Relics}=History,Width,Height)->
    epgsql:with_transaction(C,fun(_)->
        {ok,_,[{false,false}]}=epgsql:equery(C,"SELECT w.active,i.complete FROM yonder_worlds w"
            " JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.id=$1 FOR UPDATE OF w,i",[W]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_history(world_id,schema_version,seed,present_year,sha256,canonical,sites,relics)"
            " VALUES($1,1,$2,2000,$3,$4,$5,$6)",[W,Seed,crypto:hash(sha256,Bin),Bin,length(Sites),length(Relics)]),
        Now=erlang:system_time(millisecond),
        BySite=lists:foldl(fun(R,A)->K=maps:get(site,R),A#{K=>[R|maps:get(K,A,[])]} end,#{},Relics),
        {Count,Mines,Caches}=lists:foldl(fun(S,{Total,Ms,Cs})->
            Terrain=site_terrain(C,W,S,Width,Height),
            Buildings=yonder_history:items(S,Seed,Now),
            %% Validate every actual house against its entire foundation. Sites
            %% may have terraces, but each building must be level and dry.
            lists:foreach(fun(I)->validate_foundation(I,Terrain) end,Buildings),
            Mine=mine(S,Terrain,Now),
            R=[yonder_history:relic(Relic,S,Seed,Now)||Relic<-lists:reverse(maps:get(maps:get(id,S),BySite,[]))],
            Objects=[{I,none}||I<-Buildings++Mine]++R,
            Rows=save(C,W,Objects),
            ok=yonder_pg_objects:touch(C,W,[],[{put,Row}||Row<-Rows]),
            ok=yonder_pg_objects:validate_density(C,W,[{put,Row}||Row<-Rows]),
            {Total+length(Rows),Ms+length(Mine),Cs+length([I||#{history:=#{cache:=true}}=I<-Buildings])}
        end,{0,0,0},Sites),
        #{sites=>length(Sites),relics=>length(Relics),entities=>Count,mine_entrances=>Mines,caches=>Caches,sha256=>binary:encode_hex(crypto:hash(sha256,Bin)),events=>length(maps:get(events,History))}
    end,#{ensure_committed=>true,reraise=>true}).

site_terrain(C,W,#{x:=X,y:=Y,width:=Sw,height:=Sh,elevation:=Elevation},Width,Height)->
    Points=[{A,B}||A<-lists:seq(X,X+Sw),B<-lists:seq(Y,Y+Sh)],
    Keys=lists:usort([{Cx,Cy}||{Cx,Cy,_}<-[yonder_ymap_stream:owner(Width,Height,A,B)||{A,B}<-Points]]),
    Chunks=maps:from_list([begin {ok,T}=yonder_pg_terrain:get(C,W,Cx,Cy),{{Cx,Cy},yonder_terrain:packed(T)} end||{Cx,Cy}<-Keys]),
    {ok,_,Trees}=epgsql:equery(C,"SELECT 1 FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted"
        " AND chunk_x BETWEEN $2 AND $3 AND chunk_y BETWEEN $4 AND $5 LIMIT 1",[W,X div 32,(X+Sw) div 32,Y div 32,(Y+Sh) div 32]),
    %% The exact occupancy test includes compact baseline trees without
    %% activating terrain; this catches forged history over an intact forest.
    case Trees of []->ok;_->
        {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted"
            " AND chunk_x BETWEEN $2 AND $3 AND chunk_y BETWEEN $4 AND $5",[W,X div 32,(X+Sw) div 32,Y div 32,(Y+Sh) div 32]),
        lists:foreach(fun({P})->tree_clear(yonder_tree_payload:decode(P),X,Y,Sw,Sh) end,Rows)
    end,
    maps:foreach(fun(_,T)->tree_clear(T,X,Y,Sw,Sh) end,yonder_world_baseline:unvisited_trees(C,W,Keys)),
    maps:from_list([begin {Cx,Cy,I}=yonder_ymap_stream:owner(Width,Height,A,B),
        <<Z:32/little-signed,M,Rock:32/little-signed>>=binary:part(maps:get({Cx,Cy},Chunks),I*9,9),
        case Z>=0 of true->ok;false->throw(history_wet_site) end,
        case Z=:=Elevation of true->ok;false->throw(history_elevation_mismatch) end,
        case M=:=15 of true->throw(history_spring_collision);false->ok end,
        {{A,B},{Z,yonder:material_from_id(M),Rock}}
    end||{A,B}<-Points]).
tree_clear(#{tile_x:=X,tile_y:=Y},A,B,W,H)->
    case X>=A andalso X<A+W andalso Y>=B andalso Y<B+H of true->throw(history_tree_collision);false->ok end.
validate_foundation(#{tiles:=Tiles},Terrain)->
    Zs=lists:usort([element(1,maps:get(P,Terrain))||{X,Y}<-Tiles,P<-[{X,Y},{X+1,Y},{X,Y+1},{X+1,Y+1}]]),
    case Zs of [Z] when Z>=0->ok;_->throw(history_uneven_foundation) end;
validate_foundation(_,_) -> ok.

%% Templates contain no live crops, lit fuel or other scheduled state.
%% Cache containers have bounded, ordinary child rows and ordered membership.
%% Batch their ordinary entity rows and projections per site instead of issuing
%% dozens of network round trips per wall tile. Player mutations subsequently
%% use the unchanged expansion-storage hooks, including repair and demolition.
save(C,W,Objects)->
    {ok,_,Numbers}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence') FROM generate_series(1,$1::integer)",[lists:sum([1+length(yonder_item:contents(I))||{I,_}<-Objects])]),
    {Prepared,[]}=lists:mapfoldl(fun({I,P},Ns)->{Assigned,Rest}=assign(I,Ns),{{Assigned,P},Rest} end,Numbers,Objects),
    Rows=lists:append([forest(I,null,{maps:get(tile_x,I),maps:get(tile_y,I)})||{I,_}<-Prepared]),
    batch(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,container_id,payload) VALUES($1,$2,2,$3,$4,$5,$6,$7,$8)",
        [[W,Id,Rx,Ry,Cx,Cy,Parent,Payload]||#{id:=Id,region_x:=Rx,region_y:=Ry,chunk_x:=Cx,chunk_y:=Cy,container_id:=Parent,payload:=Payload}<-Rows]),
    batch(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,$2,$3)",
        [[W,Slot,maps:get(id,I)]||{I,_}<-Prepared,Slot<-yonder_expansion_storage:claims(I)]),
    batch(C,"INSERT INTO yonder_object_footprints(world_id,entity_id,x,y) VALUES($1,$2,$3,$4)",
        [[W,maps:get(id,I),X,Y]||{I,_}<-Prepared,maps:is_key(tiles,I) orelse maps:is_key(edge,I),{X,Y}<-yonder_expansion_storage:chunks(I)]),
    batch(C,"INSERT INTO yonder_document_pages(world_id,page_id,revision,payload) VALUES($1,$2,1,$3)",
        [[W,maps:get(id,I),term_to_binary(P,[compressed,deterministic])]||{I,P}<-Prepared,P=/=none]),
    batch(C,"INSERT INTO yonder_document_members(world_id,document_id,page_number,page_id) VALUES($1,$2,1,$2)",
        [[W,maps:get(id,I)]||{I,P}<-Prepared,P=/=none]),
    [ok=yonder_ecology_pg:mine_update(C,W,I)||{#{type:=mine_section}=I,_}<-Prepared],Rows.
assign(I,[{N}|Numbers])->
    {Contents,Rest}=lists:mapfoldl(fun(Child,Ns)->assign(Child,Ns) end,Numbers,yonder_item:contents(I)),
    Assigned=I#{id=>yonder_identity:entity(item,N)},
    {case maps:is_key(contents,I) of true->Assigned#{contents=>Contents};false->Assigned end,Rest}.
forest(I,Parent,{X,Y}=XY)->
    Row=#{id=>maps:get(id,I),kind=>item,owner_epoch=>1,container_id=>Parent,payload_version=>1,
        region_x=>X div 256,region_y=>Y div 256,chunk_x=>X div 32,chunk_y=>Y div 32,payload=>yonder_transfer_pg:item_payload(I)},
    [Row|lists:append([forest(Child,maps:get(id,I),XY)||Child<-yonder_item:contents(I)])].
batch(_,_,[])->ok;
batch(C,Sql,Rows)->
    %% Driver batches are also bounded for a maximally populated city.
    {This,Rest}=lists:split(min(1024,length(Rows)),Rows),
    {_,Results}=epgsql:execute_batch(C,Sql,This),
    lists:foreach(fun({ok,1})->ok;(Error)->logger:error("History import batch: ~p",[Error]),throw(import_database_error) end,Results),
    batch(C,Sql,Rest).

%% An exhausted collapsed entrance uses the existing mining movement, clear
%% rubble action, geology claims and rendering. Soil sites retain their camp;
%% no artificial tunnel or ore deposit is invented beneath unsuitable ground.
mine(#{kind:=4,x:=X,y:=Y,width:=W,height:=H}=S,Terrain,Now)->
    Tx=X+W-1,Ty=Y+H-1,Corners=[maps:get(P,Terrain)||P<-[{Tx,Ty},{Tx+1,Ty},{Tx,Ty+1},{Tx+1,Ty+1}]],
    case lists:all(fun({Z,_,R})->Z=:=R end,Corners) of
        false->[];
        true->Floor=element(1,hd(Corners))/10,
            Base=(yonder_item:new(0,mine_section,40.0))#{fixed=>true,tile_x=>Tx,tile_y=>Ty,ox=>0.5,oy=>0.5,last_decay_ms=>Now,
                history=>#{site=>maps:get(id,S),name=>maps:get(name,S),founded=>maps:get(founded,S),abandoned=>maps:get(abandoned,S)}},
            [Base#{mining=>#{floor=>Floor,rise=> -1,dir=>0,entrance=>true,geological=>{Tx,Ty,yonder_geology:floor_div(Floor-1,4)},
                mineral=>rock,faces=>#{0=>rock,1=>rock,2=>rock,3=>rock},quality=>40.0,remaining=>0,initial_reserve=>800,
                status=>rubble,links=>#{},support_until=>0,collapse_at=>0,created_at=>Now,source_cell=>0}}]
    end;
mine(_,_,_)->[].

%% Cold compact chunks acquire their ecology pages after history installation.
%% Restore protection from authoritative construction claims on first visit.
protect_chunk(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT e.id,e.payload FROM yonder_entities e JOIN yonder_world_history h ON h.world_id=e.world_id"
        " WHERE e.world_id=$1 AND e.kind=2 AND NOT e.deleted AND e.container_id IS NULL AND e.chunk_x=$2 AND e.chunk_y=$3"
        " UNION SELECT e.id,e.payload FROM yonder_object_footprints f JOIN yonder_entities e ON e.world_id=f.world_id AND e.id=f.entity_id"
        " JOIN yonder_world_history h ON h.world_id=e.world_id WHERE f.world_id=$1 AND f.x=$2 AND f.y=$3 AND e.kind=2"
        " AND NOT e.deleted AND e.container_id IS NULL LIMIT 4097",[W,X,Y]),
    case length(Rows)=<4096 of true->ok;false->throw(object_density_budget) end,
    lists:foreach(fun({Id,B})->case yonder_expansion_storage:decode(B) of
        #{item:=#{tiles:=Ts}}->lists:foreach(fun({Tx,Ty})->case Tx div 32=:=X andalso Ty div 32=:=Y of
            true->{ok,_,_}=epgsql:equery(C,"SELECT yonder_ecology_refresh_protection($1,$2,$3)",[W,Tx,Ty]);false->ok end end,Ts);
        #{item:=#{type:=mine_section}=I}->
            ok=yonder_ecology_pg:mine_update(C,W,I#{id=>Id});
        _->ok end
    end,Rows),ok.
