-module(yonder_compact_map).
-export([decode/6, validate/6, header/5, fold/4]).

%% Immutable v6 baseline: inflate one bounded frame at a time. Validation uses
%% the same decoder as activation, without allocating tree maps or tile rows.
decode(W,H,X,Y,RawSize,Compressed) -> chunk(W,H,X,Y,RawSize,Compressed,decode).
validate(W,H,X,Y,RawSize,Compressed) -> chunk(W,H,X,Y,RawSize,Compressed,validate).
chunk(W,H,X,Y,RawSize,Compressed,Mode) ->
    try
        true = W>0 andalso W=<65535 andalso H>0 andalso H=<65535,
        true = X>=0 andalso Y>=0 andalso X*32<W andalso Y*32<H,
        true = RawSize>0 andalso RawSize=<32768 andalso byte_size(Compressed)>0 andalso byte_size(Compressed)=<32768,
        Raw=inflate(Compressed,RawSize),
        <<1,TreeMode,Capacity:16/little,Count:16/little,First:32/little,Seed:32/little,Data/binary>>=Raw,
        true=(TreeMode=:=0 orelse TreeMode=:=1) andalso Capacity=<256 andalso Count=<Capacity,
        true=(Count=:=0 andalso First=:=0) orelse (Count>0 andalso First>0 andalso First+Count-1=<16#ffffffff),
        {Cw,Ch}=yonder_ymap_stream:extent(W,H,{X,Y}), N=Cw*Ch,
        {Heights,D1}=deltas(Data,Cw,Ch), {Depths,D2}=deltas(D1,Cw,Ch),
        Tw=min(32,W-X*32),Th=min(32,H-Y*32),Tn=Tw*Th,PlaneBytes=Tn*9,
        <<Materials:N/binary,Planes:PlaneBytes/binary,Habitat:256/binary,TreeData/binary>>=D2,
        Snapshot=corners(Heights,Depths,Materials,Mode,[]),
        ok=valid_planes(Planes,Tn),ok=valid_habitat(Habitat,Tw,Th),
        Trees=trees(TreeData,Count,TreeMode,First,Seed,X,Y,Tw,Th,Mode),
        Common=#{tree_capacity=>Capacity,tree_count=>Count,first_source_id=>First,
                 last_source_id=>case Count of 0->0;_->First+Count-1 end,generator_seed=>Seed},
        case Mode of validate->Common;decode->Common#{snapshot=>Snapshot,habitat=>binary:copy(Habitat),
            tiles=>unplane(Planes,Tn),trees=>Trees} end
    catch _:_ -> throw(invalid_compact_chunk) end.

inflate(Compressed,Size) ->
    Z=zlib:open(),
    try
        ok=zlib:inflateInit(Z,15,error),
        Data=inflate_parts(Z,zlib:safeInflate(Z,Compressed),Size,[]),
        ok=zlib:inflateEnd(Z),Data
    after zlib:close(Z) end.
inflate_parts(Z,{Status,Output},Remaining,Acc) when Status=:=continue;Status=:=finished ->
    N=iolist_size(Output),true=N=<Remaining,
    case Status of
        finished->true=N=:=Remaining,iolist_to_binary(lists:reverse([Output|Acc]));
        continue->inflate_parts(Z,zlib:safeInflate(Z,[]),Remaining-N,[Output|Acc])
    end.

deltas(Bin,Width,Rows)->deltas(Bin,Width,Width,Rows,0,[]).
deltas(Bin,_,_,0,_,Acc)->{lists:reverse(Acc),Bin};
deltas(Bin,Width,0,Rows,_,Acc)->deltas(Bin,Width,Width,Rows-1,0,Acc);
deltas(Bin,Width,Left,Rows,Previous,Acc)->
    {Encoded,Rest}=varint(Bin,0,0),Delta=(Encoded bsr 1) bxor -(Encoded band 1),
    Value=Previous+Delta,true=Value>=-10000 andalso Value=<110000,
    deltas(Rest,Width,Left-1,Rows,Value,[Value|Acc]).
varint(<<B,Rest/binary>>,Shift,Acc) when Shift<28;Shift=:=28,B=<15 ->
    Value=Acc bor ((B band 127) bsl Shift),
    case B band 128 of 0->{Value,Rest};_->varint(Rest,Shift+7,Value) end.
corners([],[],<<>>,validate,_)->ok;
corners([],[],<<>>,decode,Acc)->iolist_to_binary(lists:reverse(Acc));
corners([H|Hs],[Depth|Ds],<<M,Ms/binary>>,Mode,Acc)
  when H>=-10000,H=<100000,Depth>=0,H-Depth>=-10000,M<22 ->
    Next=case Mode of decode->[<<H:32/little-signed,M,(H-Depth):32/little-signed>>|Acc];validate->Acc end,
    corners(Hs,Ds,Ms,Mode,Next).
valid_planes(Planes,N)->
    %% Range checks run in the binary matcher rather than building billions of
    %% transient ecology tuples during a large import.
    Specs=patterns(),
    lists:foreach(fun({I,Pattern})->nomatch=re:run(binary:part(Planes,I*N,N),Pattern,[{capture,none}]) end,Specs),ok.
patterns()->
    case persistent_term:get({?MODULE,plane_patterns},undefined) of
        undefined->
            Specs=[{0,<<"[^\\x00-\\x05]">>},{1,<<"[^\\x00\\x04\\x0c\\x0d]">>},
           {5,<<"[^\\x00-\\x15]">>},{6,<<"[^\\x00-\\x03]">>},
           {8,<<"[^\\x00-\\x15\\x20-\\x35\\x40-\\x55]">>}],
            Compiled=[begin {ok,R}=re:compile(P),{I,R} end||{I,P}<-Specs],
            persistent_term:put({?MODULE,plane_patterns},Compiled),Compiled;
        Compiled->Compiled
    end.
unplane(Planes,N)->
    << <<(binary:at(Planes,P*N+I))>> || I<-lists:seq(0,N-1),P<-lists:seq(0,8) >>.
valid_habitat(_,32,32)->ok;
valid_habitat(B,Tw,Th)->
    lists:foreach(fun(I)->case I rem 32>=Tw orelse I div 32>=Th of
        true->0=(binary:at(B,I div 4) bsr (2*(I rem 4))) band 3;false->ok end
    end,lists:seq(0,1023)),ok.
trees(Bin,N,Mode,First,Seed,X,Y,Tw,Th,Action)->
    Fields=case Mode of 0->10;1->4 end,true=byte_size(Bin)=:=N*Fields,
    trees(Bin,N,Mode,First,Seed,X,Y,Tw,Th,Action,0,-1,[]).
trees(_,N,_,_,_,_,_,_,_,_,N,_,Acc)->lists:reverse(Acc);
trees(B,N,Mode,First,Seed,X,Y,Tw,Th,Action,I,Previous,Acc)->
    Cell=binary:at(B,I) bor (binary:at(B,N+I) bsl 8),
    Type=binary:at(B,2*N+I),Stage=binary:at(B,3*N+I),
    true=Cell>Previous andalso Cell rem 32<Tw andalso Cell div 32<Th andalso Type=<3 andalso Stage=<3,
    Tx=X*32+Cell rem 32,Ty=Y*32+Cell div 32,
    Next=case Action of
        validate->Acc;
        decode->
            {Ox,Oy,Yaw,Scale}=case Mode of
                0->{binary:at(B,4*N+I) bor (binary:at(B,5*N+I) bsl 8),
                    binary:at(B,6*N+I) bor (binary:at(B,7*N+I) bsl 8),binary:at(B,8*N+I),binary:at(B,9*N+I)};
                1->V=hash(Tx,Ty,Seed bxor 16#b22),
                    {6553+V rem 52429,6553+hash(Ty,Tx,Seed bxor 16#a11) rem 52429,V bsr 24,134+(V bsr 16) rem 39}
            end,
            [#{source_id=>First+I,type=>Type,stage=>Stage,tile_x=>Tx,tile_y=>Ty,
                ox=>Ox/65536.0,oy=>Oy/65536.0,yaw=>Yaw,scale=>Scale,planted_ms=>0}|Acc]
    end,
    trees(B,N,Mode,First,Seed,X,Y,Tw,Th,Action,I+1,Cell,Next).
hash(X,Y,Seed)->
    N=(Seed bxor ((X*16#9e3779b1) band 16#ffffffff) bxor ((Y*16#85ebca6b) band 16#ffffffff)),
    A=((N bxor (N bsr 16))*16#7feb352d) band 16#ffffffff,
    B=((A bxor (A bsr 15))*16#846ca68b) band 16#ffffffff,B bxor (B bsr 16).

header(F,W,H,Spawn,N) when W>0,H>0,(N=:=4 orelse N=:=5) ->
    try
        {ok,Size}=file:position(F,eof),
        {Eo,Es,At1}=section(F,26,4,Size),true=Es=:=44,
        <<1:16/little,9:16/little,G:32/little,Seed:32/binary,0:32/little>>=read(F,Eo,Es),true=G>0,
        {Po,Ps,At2}=section(F,At1,6,Size),true=Ps>=5 andalso Ps=<21000000,
        <<RawSize:32/little,Compressed/binary>>=read(F,Po,Ps),true=RawSize>=4 andalso RawSize=<20000000,
        Preview=inflate(Compressed,RawSize),ok=valid_preview(Preview),
        {Oo,Os,At3}=section(F,At2,7,Size),true=Os>=6 andalso Os=<3000000,
        Overview=read(F,Oo,Os),ok=valid_overview(Overview,W,H),
        {Co,Cs,End}=section(F,At3,5,Size),true=Cs>=4,
        Extra=case N of 4->true=End=:=Size,[];5->{Ho,Hs,Finish}=section(F,End,8,Size),true=Finish=:=Size,[{8,Ho,Hs}] end,
        History=yonder_history:section(F,Extra,W,H),
        <<Count:32/little>>=read(F,Co,4),true=Count=:=((W+31) div 32)*((H+31) div 32),
        #{version=>6,width=>W,height=>H,spawn=>Spawn,sections=>[{4,Eo,Es},{6,Po,Ps},{7,Oo,Os},{5,Co,Cs}]++Extra,history=>History,
          ecology=>#{format_version=>1,generation_version=>G,generation_seed=>binary:copy(Seed)},
          overview=>Overview,compact_offset=>Co+4,compact_end=>End}
    catch _:_ -> throw(invalid_compact_map) end;
header(_,_,_,_,_)->throw(invalid_compact_map).
section(F,At,Type,End)->
    <<Type:32/little,N:64/little>>=read(F,At,12),Next=At+12+N,true=Next=<End,{At+12,N,Next}.
valid_preview(<<W:16/little,H:16/little,Rest/binary>>) when W>0,W=<1024,H>0,H=<1024 ->
    C=(W+1)*(H+1)*9,T=W*H*9,N=W*H,
    <<Corners:C/binary,Tiles:T/binary,Habitat:N/binary>>=Rest,
    true=yonder_ymap_stream:validate_snapshot(Corners),ok=valid_tiles(Tiles),
    nomatch=re:run(Habitat,<<"[^\\x00-\\x03]">>,[{capture,none}]),ok.
valid_tiles(<<>>)->ok;
valid_tiles(<<S,G,_,_,_,H,F,_,C,Rest/binary>>)
  when S=<5,(G=:=0 orelse G=:=4 orelse G=:=12 orelse G=:=13),H=<21,F=<3,C band 31=<21,C bsr 5=<2->valid_tiles(Rest).
valid_overview(<<Stride:16/little,Sx:16/little,Sy:16/little,Points/binary>>,W,H)->
    Expected=stride(max(W,H),16),true=Stride=:=Expected,
    true=Sx=:=(W+Stride-1) div Stride+1 andalso Sy=:=(H+Stride-1) div Stride+1,
    true=byte_size(Points)=:=Sx*Sy*10,
    valid_points(Points,Sx,Sy,0).
stride(Size,S) when Size=<512*S->S;
stride(Size,S)->stride(Size,S*2).
valid_points(<<>>,_,_,_)->ok;
valid_points(<<H:32/little-signed,M,R:32/little-signed,O,Rest/binary>>,Sx,Sy,I)
  when H>=-10000,H=<100000,M<22,R>=-10000,R=<H ->
    true=O=:=0 orelse (I rem Sx<Sx-1 andalso I div Sx<Sy-1),
    valid_points(Rest,Sx,Sy,I+1).

fold(F,#{width:=W,height:=H,overview:=Overview,compact_offset:=At,compact_end:=End},Fun,Acc)->
    {ok,At}=file:position(F,At),
    Initial=Fun({compact_baseline,Overview},Acc),
    compact_chunks(F,W,H,0,0,At,End,1,Fun,Initial).
compact_chunks(_,_,H,0,Y,End,End,_,_,Acc) when Y*32>=H->Acc;
compact_chunks(F,W,H,X,Y,At,End,NextId,Fun,Acc) when Y*32<H,At+12=<End ->
    {Raw,Size}=case sequential(F,12) of
        <<X:16/little,Y:16/little,R:32/little,S:32/little>>->{R,S};
        _->throw(invalid_compact_chunk)
    end,
    case Size>0 andalso Size=<32768 andalso At+12+Size=<End of true->ok;false->throw(invalid_compact_chunk) end,
    Bin=sequential(F,Size),Info=validate(W,H,X,Y,Raw,Bin),
    Count=maps:get(tree_count,Info),First=maps:get(first_source_id,Info),
    case Count=:=0 orelse First=:=NextId of true->ok;false->throw(invalid_compact_tree_ids) end,
    Next=Fun({compact_chunk,X,Y,Raw,Bin,Count},Acc),
    {Nx,Ny}=case (X+1)*32>=W of true->{0,Y+1};false->{X+1,Y} end,
    compact_chunks(F,W,H,Nx,Ny,At+12+Size,End,NextId+Count,Fun,Next);
compact_chunks(_,_,_,_,_,_,_,_,_,_)->throw(invalid_compact_chunks).
read(F,At,N)->case file:pread(F,At,N) of {ok,B} when byte_size(B)=:=N->B;_->throw(truncated_file) end.
sequential(F,N)->case file:read(F,N) of {ok,B} when byte_size(B)=:=N->B;_->throw(truncated_file) end.
