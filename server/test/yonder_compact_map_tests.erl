-module(yonder_compact_map_tests).
-include_lib("eunit/include/eunit.hrl").

%% Flat 32x32 owned corners, full ecology planes, three deterministic trees.
fixture(Mode)->
    Heights=binary:copy(<<200,1,0:248>>,32),Depths=binary:copy(<<80,0:248>>,32),
    Material=binary:copy(<<0>>,1024),
    Planes=iolist_to_binary([binary:copy(<<V>>,1024)||V<-[0,4,100,110,0,0,1,190,0]]),
    TreePlanes=case Mode of
        1-><<0,1,31,0,1,3,0,1,3,3,2,1>>;
        0-><<0,1,31,0,1,3,0,1,3,3,2,1, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18>>
    end,
    <<1,Mode,3:16/little,3:16/little,1:32/little,123:32/little,
      Heights/binary,Depths/binary,Material/binary,Planes/binary,0:2048,TreePlanes/binary>>.
decode(B)->yonder_compact_map:decode(64,64,0,0,byte_size(B),zlib:compress(B)).

chunk_roundtrip_test()->
    lists:foreach(fun(Mode)->
        B=fixture(Mode),M=decode(B),
        ?assertEqual(binary:copy(<<100:32/little,0,60:32/little>>,1024),maps:get(snapshot,M)),
        ?assertEqual(binary:copy(<<0,4,100,110,0,0,1,190,0>>,1024),maps:get(tiles,M)),
        ?assertEqual(<<0:2048>>,maps:get(habitat,M)),
        ?assertEqual(3,maps:get(tree_capacity,M)),
        [A,C,D]=maps:get(trees,M),
        ?assertEqual({0,0,1},{maps:get(tile_x,A),maps:get(tile_y,A),maps:get(source_id,A)}),
        ?assertEqual({1,8,2},{maps:get(tile_x,C),maps:get(tile_y,C),maps:get(source_id,C)}),
        ?assertEqual({31,24,3},{maps:get(tile_x,D),maps:get(tile_y,D),maps:get(source_id,D)}),
        ?assertEqual(maps:without([snapshot,tiles,habitat,trees],M),
            yonder_compact_map:validate(64,64,0,0,byte_size(B),zlib:compress(B))),
        case Mode of
            0->?assertEqual(1025/65536,maps:get(ox,A)),?assertEqual(18,maps:get(scale,D));
            1->?assertEqual(53666,round(maps:get(ox,A)*65536))
        end
    end,[0,1]).

corruption_test()->
    B=fixture(1),Compressed=zlib:compress(B),Size=byte_size(B),
    Bad=[<<0,(binary:part(B,1,Size-1))/binary>>,<<B/binary,0>>,
        replace(B,2,<<2:16/little>>),replace(B,6,<<16#ffffffff:32/little>>),
        replace(B,14,<<255,255,255,255,31>>),
        replace(B,14+1056+1024,<<22>>),
        replace(B,14+1056+1024+1024,<<6>>),
        replace(B,Size-12,<<0,0,31,0,0,3>>)],
    lists:foreach(fun(V)->?assertThrow(invalid_compact_chunk,decode(V)) end,Bad),
    ?assertThrow(invalid_compact_chunk,yonder_compact_map:decode(64,64,0,0,Size-1,Compressed)),
    ?assertThrow(invalid_compact_chunk,yonder_compact_map:decode(64,64,0,0,Size+1,Compressed)),
    ?assertThrow(invalid_compact_chunk,yonder_compact_map:decode(64,64,0,0,Size,<<Compressed/binary,0>>)),
    ?assertThrow(invalid_compact_chunk,yonder_compact_map:decode(64,64,0,0,Size,
        binary:part(Compressed,0,byte_size(Compressed)-1))),
    ?assertThrow(invalid_compact_chunk,yonder_compact_map:decode(64,64,0,0,32768,
        zlib:compress(binary:copy(<<0>>,1000000)))),
    ?assertThrow(invalid_compact_chunk,yonder_compact_map:decode(64,64,2,0,Size,Compressed)).
replace(B,At,Value)-> <<(binary:part(B,0,At))/binary,Value/binary,(binary:part(B,At+byte_size(Value),byte_size(B)-At-byte_size(Value)))/binary>>.

%% Produced by editor/tests/CompactMapFileTest.cpp, fileTests(), with
%% YONDER_COMPACT_FIXTURE=editor/tests/fixtures/compact-v6.ymap.
cross_language_fixture_test()->
    {ok,#{version:=6,width:=65,height:=37,ecology:=#{generation_seed:=Seed}},#{chunks:=6,trees:=12}}=
        yonder_ymap_stream:fold(fixture_path(),fun
            ({compact_chunk,X,Y,Raw,Bin,Count},#{chunks:=Chunks,trees:=Total})->
                M=yonder_compact_map:decode(65,37,X,Y,Raw,Bin),
                {Cw,Ch}=yonder_ymap_stream:extent(65,37,{X,Y}),
                Expected= << <<((X*32+I)*3+(Y*32+J)*5-110):32/little-signed,
                    ((X*32+I+Y*32+J) rem 22),
                    ((X*32+I)*3+(Y*32+J)*5-150):32/little-signed>>
                    ||J<-lists:seq(0,Ch-1),I<-lists:seq(0,Cw-1)>>,
                ?assertEqual(Expected,maps:get(snapshot,M)),
                Tw=min(32,65-X*32),Th=min(32,37-Y*32),
                Tiles= << <<((X*32+I) rem 6),4,((X*32+I)*3),((Y*32+J)*7),0,
                    ((X*32+I+Y*32+J) rem 22),((X*32+I) rem 4),255,((X*32+I+Y*32+J) rem 22)>>
                    ||J<-lists:seq(0,Th-1),I<-lists:seq(0,Tw-1)>>,
                ?assertEqual(Tiles,maps:get(tiles,M)),
                ?assertEqual(256,maps:get(tree_capacity,M)),
                lists:foreach(fun({T,I})->
                    ?assertEqual({X*32,Y*32+I,Total+I+1},
                        {maps:get(tile_x,T),maps:get(tile_y,T),maps:get(source_id,T)})
                end,lists:zip(maps:get(trees,M),[0,1])),
                #{chunks=>Chunks+1,trees=>Total+Count};
            (_,A)->A
        end,#{chunks=>0,trees=>0}),
    ?assertEqual(<<42,0:248>>,Seed).
fixture_path()->filename:join(["..","editor","tests","fixtures","compact-v6.ymap"]).

malformed_file_test()->
    {ok,B}=file:read_file(fixture_path()),
    Path=filename:join("/tmp","yonder-compact-invalid-"++integer_to_list(erlang:unique_integer([positive]))++".ymap"),
    try
        Bad=[<<B/binary,0>>,binary:part(B,0,byte_size(B)-1),
            replace(B,22,<<3:32/little>>),replace(B,26,<<6:32/little>>),
            replace(B,30,<<16#ffffffffffffffff:64/little>>)],
        lists:foreach(fun(V)->ok=file:write_file(Path,V),
            ?assertMatch({error,_},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none)) end,Bad),
        {ok,Meta,_}=yonder_ymap_stream:fold(fixture_path(),fun(_,A)->A end,none),
        Offset=maps:get(compact_offset,Meta),
        ok=file:write_file(Path,replace(B,Offset,<<1:16/little>>)),
        ?assertEqual({error,invalid_compact_chunk},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none)),
        ok=file:write_file(Path,replace(B,Offset+8,<<32769:32/little>>)),
        ?assertEqual({error,invalid_compact_chunk},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none)),
        %% Valid records with a broken global source-ID sequence are rejected.
        <<_:Offset/binary,X:16/little,Y:16/little,RawSize:32/little,OldSize:32/little,Old:OldSize/binary,Tail/binary>>=B,
        Raw=zlib:uncompress(Old),Changed=zlib:compress(replace(Raw,6,<<2:32/little>>)),
        Reframed= <<(binary:part(B,0,Offset))/binary,X:16/little,Y:16/little,RawSize:32/little,
            (byte_size(Changed)):32/little,Changed/binary,Tail/binary>>,
        {5,_,SectionSize}=lists:keyfind(5,1,maps:get(sections,Meta)),
        Broken=replace(Reframed,Offset-12,<<(SectionSize+byte_size(Changed)-OldSize):64/little>>),
        ok=file:write_file(Path,Broken),
        ?assertEqual({error,invalid_compact_tree_ids},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none))
    after file:delete(Path) end.
