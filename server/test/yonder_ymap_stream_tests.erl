-module(yonder_ymap_stream_tests).
-include_lib("eunit/include/eunit.hrl").

canonical_seams_test() ->
    %% Both exact target dimensions and partial final chunks have one owner.
    lists:foreach(fun({W,H}) ->
        Bytes = lists:sum([begin {Cw,Ch}=yonder_ymap_stream:extent(W,H,{X,Y}), Cw*Ch*9 end
            || X <- lists:seq(0,(W-1) div 32), Y <- lists:seq(0,(H-1) div 32)]),
        ?assertEqual((W+1)*(H+1)*9,Bytes),
        lists:foreach(fun({X,Y}) ->
            {Cx,Cy,I} = yonder_ymap_stream:owner(W,H,X,Y),
            {Cw,Ch} = yonder_ymap_stream:extent(W,H,{Cx,Cy}),
            ?assert(I >= 0 andalso I < Cw*Ch),
            ?assertEqual({X,Y},{Cx*32+I rem Cw,Cy*32+I div Cw})
        end,[{0,0},{31,31},{32,32},{W,H},{W-1,H-1}])
    end,[{33,65},{8000,8000},{8192,8192}]).

stream_matches_existing_reader_test() ->
    W = 33, H = 65,
    Corners = maps:from_list([{{X,Y},{X+Y,grass,0}} || Y<-lists:seq(0,H),X<-lists:seq(0,W)]),
    Path = temporary_path(),
    try
        ok = yonder_map:save(Path,#{width=>W,height=>H,spawn=>{1.0,2.0,0.0},corners=>Corners}),
        {ok,#{checksum:=Hash},Chunks} = yonder_ymap_stream:fold(Path,fun
            ({manifest,_},Acc) -> Acc;
            ({chunk,X,Y,Bin},Acc) -> ?assert(byte_size(Bin)=<9801),Acc#{{X,Y}=>Bin}
        end,#{}),
        {ok,#{checksum:=Hash,corners:=Corners}} = yonder_map:load(Path),
        maps:foreach(fun({X,Y},{Height,_,Rock}) ->
            {Cx,Cy,I} = yonder_ymap_stream:owner(W,H,X,Y),
            ?assertEqual(<<Height:32/little-signed,0,Rock:32/little-signed>>,
                binary:part(maps:get({Cx,Cy},Chunks),I*9,9))
        end,Corners)
    after file:delete(Path) end.

legacy_units_and_rejection_test() ->
    Path = temporary_path(),
    Header = <<"YMAP",1:16/little,1:16/little,1:16/little,
        0.5:32/little-float,0.5:32/little-float,0.0:32/little-float,1:32/little,1:32/little,20:32/little>>,
    try
        ok = file:write_file(Path,<<Header/binary,(binary:copy(<<100:16/little-signed,0,50:16/little-signed>>,4))/binary>>),
        {ok,_,Bin} = yonder_ymap_stream:fold(Path,fun
            ({manifest,_},Acc) -> Acc; ({chunk,0,0,B},_) -> B
        end,none),
        ?assertEqual(binary:copy(<<10:32/little-signed,0,5:32/little-signed>>,4),Bin),
        ok = file:write_file(Path,<<Header/binary,(binary:copy(<<100:16/little-signed,99,50:16/little-signed>>,4))/binary>>),
        ?assertEqual({error,bad_corner},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none)),
        ok = file:write_file(Path,<<Header/binary,0>>),
        ?assertEqual({error,truncated_section},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none))
    after file:delete(Path) end.
temporary_path() -> filename:join("/tmp","yonder-stream-"++integer_to_list(erlang:unique_integer([positive]))++".ymap").

legacy_high_elevation_and_clay_roundtrip_test() ->
    Old = <<20000:16/little-signed,4,(-2000):16/little-signed>>,
    ?assertEqual(<<100000:32/little-signed,4,(-10000):32/little-signed>>,
        yonder_ymap_stream:normalize(Old,2)),
    Path=temporary_path(),
    Corners=maps:from_list([{{X,Y},{40000,clay,-10000}}||X<-[0,1],Y<-[0,1]]),
    try
        ok=yonder_map:save(Path,#{width=>1,height=>1,spawn=>{0.5,0.5,0.0},corners=>Corners}),
        {ok,#{corners:=Corners}}=yonder_map:load(Path),
        {ok,#{version:=3},_}=yonder_ymap_stream:fold(Path,fun(_,A)->A end,none)
    after file:delete(Path) end.

all_terrain_ids_roundtrip_test() ->
    Path=temporary_path(),
    Corners=maps:from_list([{{X,Y},{200,yonder_terrain_traits:from_id(X rem 19),100}}
        || X<-lists:seq(0,19),Y<-[0,1]]),
    try
        ok=yonder_map:save(Path,#{width=>19,height=>1,spawn=>{0.5,0.5,0.0},corners=>Corners}),
        {ok,#{corners:=Corners}}=yonder_map:load(Path),
        {ok,_,Bin}=yonder_ymap_stream:fold(Path,fun
            ({manifest,_},A)->A;({chunk,0,0,B},_)->B
        end,none),
        ?assertEqual([X rem 19||_<-[0,1],X<-lists:seq(0,19)],
            [M||<<_:32,M,_:32>><=Bin]),
        ?assertThrow(bad_corner,yonder_ymap_stream:normalize(<<200:32/little,22,100:32/little>>,3))
    after file:delete(Path) end.

v5_section_headers_and_bands_test()->
    %% Cross both chunk axes and a partial edge with v5's 64-bit lengths.
    W=33,H=65,Path=temporary_path(),
    Terrain= << <<(Y*100+X):32/little,0,0:32/little>> ||Y<-lists:seq(0,H),X<-lists:seq(0,W)>>,
    Ecology=#{format_version=>1,generation_version=>1,generation_seed=><<0:256>>,
        tiles=>binary:copy(<<0,12,173,80,0,6,3,200,0>>,W*H),
        tree_capacity=>binary:copy(<<0:16/little>>,6)},
    {ok,E}=yonder_map_ecology:encode(Ecology,W,H),
    Header= <<"YMAP",5:16/little,W:16/little,H:16/little,0.5:32/little-float,0.5:32/little-float,0.0:32/little-float,2:32/little>>,
    try
        ok=file:write_file(Path,[Header,<<1:32/little,(byte_size(Terrain)):64/little>>,Terrain,
            <<4:32/little,(byte_size(E)):64/little>>,E]),
        {ok,#{version:=5},#{chunks:=6,pages:=6}}=yonder_ymap_stream:fold(Path,fun
            ({chunk,Cx,Cy,B},A)->
                {Cw,Ch}=yonder_ymap_stream:extent(W,H,{Cx,Cy}),
                Expected= << <<((Cy*32+Y)*100+Cx*32+X):32/little,0,0:32/little>>
                    ||Y<-lists:seq(0,Ch-1),X<-lists:seq(0,Cw-1)>>,
                ?assertEqual(Expected,B),A#{chunks:=maps:get(chunks,A)+1};
            ({ecology_page,_,_,_},A)->A#{pages:=maps:get(pages,A)+1};
            (_,A)->A
        end,#{chunks=>0,pages=>0}),
        %% This would wrap to 8 in a 32-bit section parser.
        ok=file:write_file(Path,[Header,<<1:32/little,4294967304:64/little,0:64>>]),
        ?assertEqual({error,truncated_section},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none))
    after file:delete(Path) end.
