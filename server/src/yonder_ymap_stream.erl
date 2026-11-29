-module(yonder_ymap_stream).
-export([fold/3, owner/4, extent/3, validate_snapshot/1, normalize/2]).

%% Administrative ingestion, never a full corner map. At most one 33x33 chunk,
%% a 33-row terrain band, 1024 tree records, and a 1 MiB hashing buffer are
%% retained for physical pages. Optional canonical history is bounded to 64 MiB.
%% Bands avoid millions of tiny file reads.
%% Fun(Event, Acc) receives {manifest,Metadata}, {chunk,X,Y,Packed},
%% {trees,Records} or {habitat_rows,Y,Binary} (at most 16 rows per event).
%% Terrain/tree ingestion accumulators must also remain bounded.
fold(Path, Fun, Initial) ->
    case file:open(Path,[read,raw,binary,{read_ahead,1048576}]) of
        {ok,F} ->
            try
                Hash = checksum(F,0,crypto:hash_init(sha256)),
                Meta = header(F),
                Acc = sections(F,Meta,Fun,Fun({manifest,Meta#{checksum=>Hash}},Initial)),
                case checksum(F,0,crypto:hash_init(sha256)) of
                    Hash -> {ok,Meta#{checksum=>Hash},Acc};
                    _ -> {error,map_changed_during_import}
                end
            catch throw:Reason -> {error,Reason}
            after file:close(F) end;
        {error,Reason} -> {error,Reason}
    end.

header(F) ->
    case read(F,0,26) of
        <<"YMAP",6:16/little,W:16/little,H:16/little,
          Sx:32/little-float,Sy:32/little-float,Yaw:32/little-float,N:32/little>> ->
            Spawn={max(0.05,min(W-0.05,Sx)),max(0.05,min(H-0.05,Sy)),Yaw},
            yonder_compact_map:header(F,W,H,Spawn,N);
        <<"YMAP",Version:16/little,W:16/little,H:16/little,
          Sx:32/little-float,Sy:32/little-float,Yaw:32/little-float,N:32/little>>
          when (Version >= 1 andalso Version =< 5), W > 0, H > 0, N > 0, N =< 64 ->
            {ok,Size} = file:position(F,eof),
            Sections = section_headers(F,26,N,Size,Version,[]),
            RecordSize = case Version>=3 of true -> 9; false -> 5 end,
            case [S || {3,_,_}=S <- Sections] of []->ok;[{3,_,Size3}] when Size3=:=W*H->ok;_->throw(bad_habitat_section) end,
            case [S || {1,_,_}=S <- Sections] of
                [{1,_,TerrainSize}] when TerrainSize =:= RecordSize*(W+1)*(H+1) -> ok;
                [] -> throw(missing_terrain);
                [_] -> throw(terrain_size);
                _ -> throw(duplicate_terrain)
            end,
            Ecology=case {Version,[S||{4,_,_}=S<-Sections]} of
                {V,[{4,EO,ES}]} when V>=4->case yonder_map_ecology:header(read(F,EO,min(44,ES)),W,H,ES) of
                    {ok,Info}->Info;{error,Why}->throw(Why) end;
                {V,[]} when V>=4->throw(missing_ecology_metadata);
                {_,[]}->none;
                _->throw(bad_ecology_section)
            end,
            #{version=>Version,width=>W,height=>H,sections=>Sections,ecology=>Ecology,history=>case Version>=3 of true->yonder_history:section(F,Sections,W,H);false->none end,
              spawn=>{max(0.05,min(W-0.05,Sx)),max(0.05,min(H-0.05,Sy)),Yaw}};
        _ -> throw(bad_header)
    end.
section_headers(_,End,0,End,_,Acc) -> lists:reverse(Acc);
section_headers(_,_,0,_,_,_) -> throw(trailing_data);
section_headers(F,Offset,N,End,Version,Acc) ->
    HeaderSize=case Version>=5 of true->12;false->8 end,
    {Type,Size}=case read(F,Offset,HeaderSize) of
        <<T:32/little,S:64/little>>->{T,S};
        <<T:32/little,S:32/little>>->{T,S}
    end,
    Next = Offset+HeaderSize+Size,
    case Next =< End of true -> ok; false -> throw(truncated_section) end,
    section_headers(F,Next,N-1,End,Version,[{Type,Offset+HeaderSize,Size}|Acc]).

sections(F,#{version:=6}=Meta,Fun,Initial) -> history(Meta,Fun,yonder_compact_map:fold(F,Meta,Fun,Initial));
sections(F,#{sections:=Sections}=Meta,Fun,Initial) ->
    Acc=lists:foldl(fun
        ({1,Offset,_},Acc) -> terrain(F,Offset,Meta,Fun,Acc);
        ({2,Offset,Size},Acc) when Size >= 4 ->
            <<N:32/little>> = read(F,Offset,4),
            case Size =:= 4+N*16 of true -> ok; false -> throw(bad_trees) end,
            trees(F,Offset+4,N,Meta,Fun,Acc);
        ({2,_,_},_) -> throw(bad_trees);
        ({3,Offset,_},Acc)->habitat_rows(F,Offset,Meta,Fun,Acc);
        ({4,Offset,_},Acc)->yonder_map_ecology:fold_pages(F,Offset,Meta,Fun,Acc);
        (_,Acc) -> Acc
    end,Initial,lists:sort(fun({A,_,_},{B,_,_})->section_order(A)=<section_order(B) end,Sections)),
    history(Meta,Fun,Acc).
history(Meta,Fun,Acc)->case maps:get(history,Meta,none) of none->Acc;{Bin,M}->Fun({history,Bin,M},Acc) end.
%% Ecology needs physical chunk identities; tree occupancy needs ecology pages.
section_order(1)->0;section_order(4)->1;section_order(2)->2;section_order(_)->3.
terrain(F,Offset,#{width:=W,height:=H,version:=Version},Fun,Initial) ->
    RecordSize = case Version>=3 of true -> 9; false -> 5 end,
    %% A coordinate on an interior seam belongs to the east/south chunk.
    %% Read contiguous rows once per band, then copy only each owned chunk.
    lists:foldl(fun(Cy,RowAcc) ->
        {_,Rows}=extent(W,H,{0,Cy}),
        Band=read(F,Offset+Cy*32*(W+1)*RecordSize,Rows*(W+1)*RecordSize),
        lists:foldl(fun(Cx,Acc) ->
            {Cw,Ch} = extent(W,H,{Cx,Cy}),
            Packed = normalize(iolist_to_binary([binary:part(Band,(Y*(W+1)+Cx*32)*RecordSize,Cw*RecordSize)
                || Y <- lists:seq(0,Ch-1)]),Version),
            Fun({chunk,Cx,Cy,Packed},Acc)
        end,RowAcc,lists:seq(0,(W-1) div 32))
    end,Initial,lists:seq(0,(H-1) div 32)).

extent(W,H,{Cx,Cy}) when Cx >= 0, Cy >= 0, Cx*32 < W, Cy*32 < H ->
    {axis_extent(W,Cx),axis_extent(H,Cy)}.
axis_extent(Size,Chunk) ->
    case Chunk =:= (Size-1) div 32 of true -> Size-Chunk*32+1; false -> 32 end.
owner(W,H,X,Y) when X >= 0, Y >= 0, X =< W, Y =< H ->
    Cx = min(X div 32,(W-1) div 32), Cy = min(Y div 32,(H-1) div 32),
    {Cw,_} = extent(W,H,{Cx,Cy}),
    {Cx,Cy,(Y-Cy*32)*Cw+X-Cx*32}.

normalize(Bin,Version) when Version>=3,Version=<5 ->
    case validate_snapshot(Bin) of true -> Bin; false -> throw(bad_corner) end;
normalize(Bin,Version) when Version =:= 1; Version =:= 2 ->
    case byte_size(Bin) rem 5 of 0 -> ok; _ -> throw(bad_corner) end,
    Converted = << <<(convert(H,Version)):32/little-signed,M:8,(convert(R,Version)):32/little-signed>>
        || <<H:16/little-signed,M:8,R:16/little-signed>> <= Bin >>,
    normalize(Converted,3).
convert(Cm,1) -> round(Cm/10);
convert(Steps,2) -> Steps*5.
validate_snapshot(<<>>) -> true;
validate_snapshot(<<H:32/little-signed,M:8,R:32/little-signed,Rest/binary>>)
  when H >= -10000, H =< 100000, R >= -10000, R =< H, M < 22 -> validate_snapshot(Rest);
validate_snapshot(_) -> false.

trees(_,_,0,_,_,Acc) -> Acc;
trees(F,Offset,Count,#{width:=W,height:=H}=Meta,Fun,Acc) ->
    N = min(1024,Count),
    Records = [begin
        case Id > 0 andalso Tx < W andalso Ty < H of true -> ok; false -> throw(bad_tree) end,
        #{source_id=>Id,type=>Type,stage=>Stage,tile_x=>Tx,tile_y=>Ty,
          ox=>Ox/65536.0,oy=>Oy/65536.0,yaw=>Yaw,scale=>Scale,planted_ms=>0}
    end || <<Id:32/little,Type:8,Stage:8,Tx:16/little,Ty:16/little,
             Ox:16/little,Oy:16/little,Yaw:8,Scale:8>> <= read(F,Offset,N*16)],
    trees(F,Offset+N*16,Count-N,Meta,Fun,Fun({trees,Records},Acc)).
read(F,Offset,Size) ->
    case file:pread(F,Offset,Size) of
        {ok,Bin} when byte_size(Bin) =:= Size -> Bin;
        _ -> throw(truncated_file)
    end.
checksum(F,Offset,Context) ->
    case file:pread(F,Offset,1048576) of
        {ok,Bin} -> checksum(F,Offset+byte_size(Bin),crypto:hash_update(Context,Bin));
        eof -> crypto:hash_final(Context);
        {error,Reason} -> throw(Reason)
    end.

habitat_rows(F,Offset,#{width:=W,height:=H},Fun,Initial)->
    lists:foldl(fun(Y,Acc)->
        N=min(16,H-Y),B=read(F,Offset+Y*W,N*W),
        case lists:all(fun(V)->V=<3 end,binary_to_list(B)) of true->ok;false->throw(bad_habitat) end,
        Fun({habitat_rows,Y,B},Acc)
    end,Initial,lists:seq(0,H-1,16)).
