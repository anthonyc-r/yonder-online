-module(yonder_map_ecology).
-export([size/2,header/4,decode/3,encode/3,sections/4,fold_pages/5]).

%% YMAP v4 section 4, ecological format 1. The corner section stays at nine
%% bytes/corner. Metadata is opt-in: absence in v1--v3 never creates ecology.
%% 44-byte header: format:u16, tile-size:u16, generator:u32, seed:32, flags:u32.
%% Row-major tiles: eight baseline bytes plus one packed initial surface byte.
%% Row-major chunk capacities follow, little-endian u16, each at most 256.
size(W,H)->44+W*H*9+2*((W+31) div 32)*((H+31) div 32).
header(<<1:16/little,9:16/little,Generator:32/little,Seed:32/binary,0:32/little>>,W,H,Bytes)
  when Generator>0,W>0,H>0,W=<65535,H=<65535 ->
    case Bytes=:=size(W,H) of
        true->{ok,#{format_version=>1,generation_version=>Generator,generation_seed=>binary:copy(Seed)}};
        false->{error,bad_ecology_size}
    end;
header(_,_,_,_)->{error,bad_ecology_header}.

decode(Bin,W,H) when is_binary(Bin),byte_size(Bin)>=44 ->
    <<Head:44/binary,Rest/binary>>=Bin,
    case header(Head,W,H,byte_size(Bin)) of
        {ok,Meta}->
            Bytes=W*H*9,<<Tiles:Bytes/binary,Capacities/binary>>=Rest,
            case valid_tiles(Tiles) andalso valid_capacities(Capacities) of
                true->{ok,Meta#{tiles=>binary:copy(Tiles),tree_capacity=>binary:copy(Capacities)}};
                false->{error,bad_ecology_values}
            end;
        Error->Error
    end;
decode(_,_,_)->{error,bad_ecology_header}.
encode(#{format_version:=1,generation_version:=G,generation_seed:=Seed,tiles:=Tiles,tree_capacity:=Cap},W,H)
  when is_integer(G),G>0,G<16#100000000,is_binary(Seed),byte_size(Seed)=:=32,is_binary(Tiles),is_binary(Cap) ->
    case byte_size(Tiles)=:=W*H*9 andalso byte_size(Cap)=:=2*((W+31) div 32)*((H+31) div 32) of
        false->{error,bad_ecology_size};
        true->Bin= <<1:16/little,9:16/little,G:32/little,Seed/binary,0:32/little,Tiles/binary,Cap/binary>>,
            case decode(Bin,W,H) of {ok,_}->{ok,Bin};Error->Error end
    end;
encode(_,_,_)->{error,bad_ecology_metadata}.
valid_tiles(<<>>)->true;
valid_tiles(<<Substrate,Geology,_Moisture,_Drainage,_Salinity,Habitat,Flags,_Fertility,Surface,Rest/binary>>)
  when Substrate=<5,(Geology=:=0 orelse Geology=:=4 orelse Geology=:=12 orelse Geology=:=13),
       Habitat=<21,Flags=<3,Surface band 31=<21,Surface bsr 5=<2 ->valid_tiles(Rest);
valid_tiles(_)->false.
valid_capacities(<<>>)->true;
valid_capacities(<<N:16/little,Rest/binary>>) when N=<256->valid_capacities(Rest);
valid_capacities(_)->false.

sections(Bin,W,H,Version)->sections(Bin,W,H,Version,none).
sections(<<>>,_,_,4,none)->{error,missing_ecology_metadata};
sections(<<>>,_,_,_,Acc)->{ok,Acc};
sections(<<4:32/little,N:32/little,B:N/binary,Rest/binary>>,W,H,4,none)->
    case decode(B,W,H) of {ok,E}->sections(Rest,W,H,4,E);Error->Error end;
sections(<<4:32/little,_/binary>>,_,_,_,_)->{error,bad_ecology_section};
sections(<<_:32,N:32/little,_:N/binary,Rest/binary>>,W,H,V,Acc)->sections(Rest,W,H,V,Acc);
sections(_,_,_,_,_)->{error,bad_section}.

%% At most one 32x32 initial page is decoded per callback. Large/unvisited maps
%% do not require a dense environmental allocation during server import.
fold_pages(F,Offset,#{width:=W,height:=H},Fun,Initial)->
    ChunksX=(W+31) div 32,ChunksY=(H+31) div 32,
    lists:foldl(fun(Y,Row)->
        First=max(0,Y*32-1),Last=min(H-1,Y*32+32),
        Band=read(F,Offset+44+First*W*9,(Last-First+1)*W*9),
        Capacities=read(F,Offset+44+W*H*9+Y*ChunksX*2,ChunksX*2),
        lists:foldl(fun(X,Acc)->
        Tw=min(32,W-X*32),Th=min(32,H-Y*32),
        TileRows=[binary:part(Band,((Y*32+Dy-First)*W+X*32)*9,Tw*9)||Dy<-lists:seq(0,Th-1)],
        TileData=iolist_to_binary(TileRows),
        <<Capacity:16/little>>=binary:part(Capacities,X*2,2),
        case valid_tiles(TileData) andalso Capacity=<256 of true->ok;false->throw(bad_ecology_values) end,
        Padded=iolist_to_binary([[R,binary:copy(<<0>>,9*(32-Tw))]||R<-TileRows]++[binary:copy(<<0>>,9*32*(32-Th))]),
        Baseline= << <<B/binary>> || <<B:8/binary,_>> <= Padded >>,
        Surface= << <<C>> || <<_:8/binary,C>> <= Padded >>,
        BorderCoordinates=[{X*32+I,Y*32-1}||I<-lists:seq(0,31)]++
            [{X*32+32,Y*32+I}||I<-lists:seq(0,31)]++
            [{X*32+I,Y*32+32}||I<-lists:seq(0,31)]++
            [{X*32-1,Y*32+I}||I<-lists:seq(0,31)],
        Borders= << <<(surface_in_band(Band,First,W,H,Bx,By) band 31)>> || {Bx,By}<-BorderCoordinates >>,
        Fun({ecology_page,X,Y,#{baseline=>Baseline,surface=>Surface,borders=>Borders,
            tree_capacity=>Capacity,tiles_w=>Tw,tiles_h=>Th}},Acc)
    end,Row,lists:seq(0,ChunksX-1)) end,Initial,lists:seq(0,ChunksY-1)).
read(F,Offset,Bytes)->case file:pread(F,Offset,Bytes) of
    {ok,Bin} when byte_size(Bin)=:=Bytes->Bin;_->throw(truncated_file) end.

surface_in_band(_,_,W,H,X,Y) when X<0;Y<0;X>=W;Y>=H->0;
surface_in_band(Band,First,W,_,X,Y)->binary:at(Band,((Y-First)*W+X)*9+8).
