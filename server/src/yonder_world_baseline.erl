-module(yonder_world_baseline).
-export([ensure/4,ensure_many/3,terrain/4,overview/4,references/4,unvisited_trees/3]).

%% A refuge is a bounded first visit across several chunks. Acquire the union
%% of their activation locks in one order before creating any of those pages.
ensure_many(C,W,Keys) when length(Keys)=<9->
    Halo=lists:usort([{A+Dx,B+Dy}||{A,B}<-Keys,{Dx,Dy}<-[{0,0},{1,0},{-1,0},{0,1},{0,-1}],
        A+Dx>=0,A+Dx<2048,B+Dy>=0,B+Dy<2048]),
    lock_keys(C,W,Halo),
    %% Lock every target's object revision before any ecology neighbour. A
    %% multi-chunk visit must retain that order across its individual ensures.
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_object_chunks(world_id,x,y)"
        " SELECT $1,k.x,k.y FROM unnest($2::integer[],$3::integer[]) k(x,y) ORDER BY k.x,k.y ON CONFLICT DO NOTHING",
        [W,[X||{X,_}<-Keys],[Y||{_,Y}<-Keys]]),
    {ok,_,_}=epgsql:equery(C,"SELECT c.revision FROM yonder_object_chunks c"
        " JOIN unnest($2::integer[],$3::integer[]) k(x,y) ON c.x=k.x AND c.y=k.y"
        " WHERE c.world_id=$1 ORDER BY c.x,c.y FOR UPDATE OF c",
        [W,[X||{X,_}<-Keys],[Y||{_,Y}<-Keys]]),
    lists:foreach(fun({X,Y})->ok=ensure(C,W,X,Y) end,lists:sort(Keys)),ok.

%% Explicit foreground activation only. Generic terrain reads below may serve
%% animal habitat and geology halos; those must never expand visited land.
%% The caller owns a writable, world-fenced transaction.
ensure(C,W,X,Y)->
    {ok,_,[{Present}]}=epgsql:equery(C,"SELECT EXISTS(SELECT 1 FROM yonder_chunks WHERE world_id=$1 AND x=$2 AND y=$3)",[W,X,Y]),
    case Present of
        true->ok;
        false->case decoded(C,W,[{X,Y}]) of
            {_,_,Pages} when map_size(Pages)=:=0->ok;
            {Width,Height,_}->activate(C,W,X,Y,Width,Height)
        end
    end.

activate(C,W,X,Y,Width,Height)->
    %% get_chunk also has an administrative, generation-free form. First-visit
    %% writes still share-lock the active world and respect a runtime wrapper,
    %% so reset/archive cannot race an activation after its exported snapshot.
    {ok,_,WorldRows}=epgsql:equery(C,"SELECT active,runtime_epoch FROM yonder_worlds WHERE id=$1 FOR SHARE",[W]),
    case WorldRows of
        [{true,Epoch}]->case get({yonder_pg,runtime_epoch}) of undefined->ok;Epoch->ok;_->throw(stale_runtime) end;
        _->throw(stale_generation)
    end,
    Keys=[{A,B}||{A,B}<-lists:sort([{X,Y},{X-1,Y},{X+1,Y},{X,Y-1},{X,Y+1}]),
        A>=0,B>=0,A*32<Width,B*32<Height],
    %% Adjacent first visits share these locks. Existing ecology writers lock
    %% only existing pages, also in coordinate order; no whole-world lock.
    lock_keys(C,W,Keys),
    {ok,_,[{Present}]}=epgsql:equery(C,"SELECT EXISTS(SELECT 1 FROM yonder_chunks WHERE world_id=$1 AND x=$2 AND y=$3)",[W,X,Y]),
    case Present of true->ok;false->
        {Width,Height,Pages}=decoded(C,W,Keys),
        %% A footprint may already have registered this object chunk. Match
        %% foreground writes' object-before-ecology lock order in that case.
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_object_chunks(world_id,x,y) VALUES($1,$2,$3) ON CONFLICT DO NOTHING",[W,X,Y]),
        {ok,_,[_]}=epgsql:equery(C,"SELECT revision FROM yonder_object_chunks WHERE world_id=$1 AND x=$2 AND y=$3 FOR UPDATE",[W,X,Y]),
        {ok,_,LiveRows}=epgsql:equery(C,"SELECT p.x,p.y,p.surface,p.trees FROM yonder_ecology_pages p"
            " JOIN unnest($2::integer[],$3::integer[]) k(x,y) ON p.x=k.x AND p.y=k.y"
            " WHERE p.world_id=$1 ORDER BY p.x,p.y FOR UPDATE OF p",
            [W,[A||{A,_}<-Keys],[B||{_,B}<-Keys]]),
        Live=maps:from_list([{{A,B},{S,T}}||{A,B,S,T}<-LiveRows]),
        Now=erlang:system_time(second) div 60,
        Page=maps:get({X,Y},Pages),
        #{snapshot:=Snapshot,habitat:=Habitat,tiles:=Tiles,tree_capacity:=Capacity,trees:=Trees}=Page,
        Tw=min(32,Width-X*32),Th=min(32,Height-Y*32),
        {Baseline,Surface,Protected,Candidates}=pad(Tiles,Tw,Th),
        {Borders,TreeBorders}=borders(X,Y,Width,Height,Pages,Live,Now),
        State= << <<(S band 31),(S bsr 5),0:16,Now:32/little,0:32,Now:32/little,0:64>> || <<S>> <= Surface >>,
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot,fishing_habitat) VALUES($1,$2,$3,$4,$5)",[W,X,Y,Snapshot,Habitat]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,surface,protected,borders,tree_borders,tree_capacity)"
            " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)",[W,X,Y,Baseline,State,Surface,Protected,Borders,TreeBorders,Capacity]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,$2,$3,$4,$4,$5)",[W,X,Y,Now,Candidates]),
        install_trees(C,W,Trees,Now),
        ok=yonder_history_pg:protect_chunk(C,W,X,Y),
        %% Unlike offline import, neighbours may already have completed their
        %% due work. Wake their boundaries after occupancy is registered.
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)"
            " SELECT p.world_id,p.x,p.y,$4,$4,$5 FROM yonder_ecology_pages p"
            " JOIN unnest($2::integer[],$3::integer[]) k(x,y) ON p.x=k.x AND p.y=k.y WHERE p.world_id=$1"
            " ON CONFLICT(world_id,x,y) DO UPDATE SET cursor=0,next_minute=NULL,"
            " due_minute=least(yonder_ecology_due.due_minute,EXCLUDED.due_minute),"
            " oldest_minute=least(yonder_ecology_due.oldest_minute,EXCLUDED.oldest_minute),candidates=EXCLUDED.candidates",
            [W,[A||{A,_}<-Keys],[B||{_,B}<-Keys],Now,binary:copy(<<255>>,128)]),ok
    end.

install_trees(_,_,[],_)->ok;
install_trees(C,W,Trees,Now)->
    {ok,_,Numbers}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence') FROM generate_series(1,$1::integer)",[length(Trees)]),
    Rows=[begin
        Id=yonder_identity:entity(tree,N),
        Initial=T#{id=>maps:get(source_id,T),natural=>true,planted_ms=>case maps:get(stage,T,3)<3 of true->Now*60000;false->0 end},
        Payload=term_to_binary((yonder_wood:ensure_stats(Initial))#{id=>Id},[deterministic]),
        #{id=>Id,x=>maps:get(tile_x,T),y=>maps:get(tile_y,T),payload=>Payload}
    end||{T,{N}}<-lists:zip(Trees,Numbers)],
    {_,Results}=epgsql:execute_batch(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
        " VALUES($1,$2,4,$3,$4,$5,$6,$7)",
        [[W,Id,X div 256,Y div 256,X div 32,Y div 32,P]||#{id:=Id,x:=X,y:=Y,payload:=P}<-Rows]),
    true=lists:all(fun({ok,1})->true;(_)->false end,Results),
    yonder_ecology_pg:import_trees(C,W,Rows,Now).

pad(Tiles,Tw,Th)->
    Padded=iolist_to_binary([[binary:part(Tiles,Y*Tw*9,Tw*9),binary:copy(<<0>>,9*(32-Tw))]||Y<-lists:seq(0,Th-1)]++
        [binary:copy(<<0>>,9*32*(32-Th))]),
    {<< <<B/binary>> || <<B:8/binary,_>> <= Padded >>,
     << <<S>> || <<_:8/binary,S>> <= Padded >>,
     yonder_ecology:candidates([I||I<-lists:seq(0,1023),I rem 32>=Tw orelse I div 32>=Th]),
     yonder_ecology:candidates([Y*32+X||Y<-lists:seq(0,Th-1),X<-lists:seq(0,Tw-1)])}.

borders(X,Y,W,H,Pages,Live,Now)->
    Coordinates=[{X*32+I,Y*32-1}||I<-lists:seq(0,31)]++[{X*32+32,Y*32+I}||I<-lists:seq(0,31)]++
        [{X*32+I,Y*32+32}||I<-lists:seq(0,31)]++[{X*32-1,Y*32+I}||I<-lists:seq(0,31)],
    Cells=[border(A,B,W,H,Pages,Live,Now)||{A,B}<-Coordinates],
    {<< <<S>> || {S,_}<-Cells >>,<< <<M:32/little>> || {_,M}<-Cells >>}.
border(X,Y,W,H,_,_,_) when X<0;Y<0;X>=W;Y>=H->{0,0};
border(X,Y,W,_,Pages,Live,Now)->
    Key={X div 32,Y div 32},I=(Y rem 32)*32+X rem 32,
    case maps:find(Key,Live) of
        {ok,{Surface,Trees}}->{binary:at(Surface,I) band 31,element(1,yonder_ecology_trees:cell(Trees,I))};
        error->#{tiles:=Tiles,trees:=Trees}=maps:get(Key,Pages),Tw=min(32,W-(X div 32)*32),
            S=binary:at(Tiles,((Y rem 32)*Tw+X rem 32)*9+8) band 31,
            M=case [T||#{tile_x:=Tx,tile_y:=Ty}=T<-Trees,Tx=:=X,Ty=:=Y] of
                []->0;[T]->case maps:get(type,T)>3 of true->16#ffffffff;false->case maps:get(stage,T,3)<3 of true->Now+172800;false->1 end end end,
            {S,M}
    end.

lock_keys(C,W,Keys)->
    {ok,_,_}=epgsql:equery(C,"SELECT pg_advisory_xact_lock(hashtext($1),k.x*2048+k.y) FROM"
        " (SELECT x,y FROM unnest($2::integer[],$3::integer[]) q(x,y) ORDER BY x,y) k",
        [W,[A||{A,_}<-Keys],[B||{_,B}<-Keys]]),ok.

%% Civic collision preflight must see trees on unvisited land, without creating
%% all candidate sites. Tuple IDs are private collision keys, never entity IDs.
unvisited_trees(C,W,Keys)->
    {_,_,Pages}=decoded(C,W,Keys,true),
    maps:from_list([begin Id={baseline_tree,maps:get(source_id,T)},
        {Id,#{id=>Id,tile_x=>maps:get(tile_x,T),tile_y=>maps:get(tile_y,T)}}
        end||P<-maps:values(Pages),T<-maps:get(trees,P)]).

decoded(C,W,Keys)->decoded(C,W,Keys,false).
decoded(C,W,Keys,OnlyUnvisited)->
    Extra=case OnlyUnvisited of false->"";true->" AND NOT EXISTS(SELECT 1 FROM yonder_chunks c WHERE c.world_id=b.world_id AND c.x=b.x AND c.y=b.y)" end,
    {ok,_,Rows}=epgsql:equery(C,"SELECT w.width,w.height,b.x,b.y,b.raw_size,b.payload FROM yonder_baseline_chunks b"
        " JOIN yonder_worlds w ON w.id=b.world_id JOIN unnest($2::integer[],$3::integer[]) k(x,y) ON b.x=k.x AND b.y=k.y"
        " WHERE b.world_id=$1"++Extra,[W,[X||{X,_}<-Keys],[Y||{_,Y}<-Keys]]),
    case Rows of []->{0,0,#{}};[{Width,Height,_,_,_,_}|_]->
        {Width,Height,maps:from_list([{{X,Y},yonder_compact_map:decode(Width,Height,X,Y,N,P)}||{_,_,X,Y,N,P}<-Rows])} end.

terrain(C,W,X,Y)->
    case decoded(C,W,[{X,Y}]) of
        {Width,Height,#{{X,Y}:=#{snapshot:=Snapshot,habitat:=Habitat}}}->
            {Cw,Ch}=yonder_ymap_stream:extent(Width,Height,{X,Y}),
            {ok,#{width=>Cw,height=>Ch,revision=>1,snapshot_revision=>1,snapshot=>Snapshot,
                habitat=>Habitat,overlays=>[],needs_consolidation=>false}};
        _->not_found
    end.

%% Mining needs original terrain from a fixed 9x9 halo. Reading reference
%% snapshots cannot activate that halo or enqueue ecology/animal background work.
references(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT x,y,snapshot FROM yonder_geology_reference WHERE world_id=$1"
        " AND x BETWEEN $2-4 AND $2+4 AND y BETWEEN $3-4 AND $3+4 ORDER BY y,x LIMIT 81",[W,X,Y]),
    Have=maps:from_list([{{A,B},true}||{A,B,_}<-Rows]),
    Missing=[{A,B}||B<-lists:seq(max(0,Y-4),Y+4),A<-lists:seq(max(0,X-4),X+4),not maps:is_key({A,B},Have)],
    {_,_,Pages}=decoded(C,W,Missing),
    Rows++[{A,B,maps:get(snapshot,P)}||{{A,B},P}<-maps:to_list(Pages)].

%% Cursor X is a row-major overview index for compact worlds. Return bounded
%% slices of the immutable overview and overlay current visited chunk values.
overview(C,W,_Y,X)->
    Start=max(0,X),Count=512,
    {ok,_,Rows}=epgsql:equery(C,"SELECT w.width,w.height,substring(b.overview FROM 1 FOR 6),"
        " substring(b.overview FROM $2::integer FOR $3::integer) FROM yonder_world_baselines b"
        " JOIN yonder_worlds w ON w.id=b.world_id WHERE b.world_id=$1",[W,7+Start*10,Count*10]),
    case Rows of []->not_found;[{Width,Height,<<Stride:16/little,Sx:16/little,Sy:16/little>>,Bin}]->
        Base=[begin N=Start+I,Tx=min((N rem Sx)*Stride,Width),Ty=min((N div Sx)*Stride,Height),
            {Cx,Cy,Index}=yonder_ymap_stream:owner(Width,Height,Tx,Ty),
            {Tx,Ty,Cx,Cy,Index,V,Occ}
        end||{I,<<V:9/binary,Occ>>}<-lists:zip(lists:seq(0,byte_size(Bin) div 10-1),[P||<<P:10/binary>><=Bin])],
        Live=overview_live(C,W,Base),
        Values=[begin {Corner,N}=maps:get({Tx,Ty},Live,{V,Occ}),
            <<Z:32/little-signed,M,R:32/little-signed>>=Corner,
            {{{Tx,Ty},{Z,yonder:material_from_id(M),R}},{{Tx,Ty},N}}
        end||{Tx,Ty,_,_,_,V,Occ}<-Base],
        {Points,Trees}=lists:unzip(Values),End=Start+length(Base),
        {ok,#{points=>Points,occupancy=>Trees,next=>case End>=Sx*Sy of true->done;false->{0,End} end}}
    end.
overview_live(_,_,[])->#{};
overview_live(C,W,Base)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT k.tx,k.ty,coalesce(o.value,substring(c.snapshot FROM k.i*9+1 FOR 9)),"
        " (SELECT count(*) FROM yonder_ecology_tree_cells t WHERE t.world_id=$1 AND t.x=k.x AND t.y=k.y"
        " AND t.cell%32 BETWEEN k.tx-k.x*32 AND k.tx-k.x*32+15"
        " AND t.cell/32 BETWEEN k.ty-k.y*32 AND k.ty-k.y*32+15)"
        " FROM unnest($2::integer[],$3::integer[],$4::integer[],$5::integer[],$6::integer[]) k(tx,ty,x,y,i)"
        " JOIN yonder_chunks c ON c.world_id=$1 AND c.x=k.x AND c.y=k.y"
        " LEFT JOIN yonder_corner_overlays o ON o.world_id=$1 AND o.chunk_x=k.x AND o.chunk_y=k.y AND o.corner_index=k.i",
        [W,[Tx||{Tx,_,_,_,_,_,_}<-Base],[Ty||{_,Ty,_,_,_,_,_}<-Base],
         [X||{_,_,X,_,_,_,_}<-Base],[Y||{_,_,_,Y,_,_,_}<-Base],[I||{_,_,_,_,I,_,_}<-Base]]),
    maps:from_list([{{X,Y},{V,min(255,N)}}||{X,Y,V,N}<-Rows]).
