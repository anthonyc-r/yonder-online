-module(yonder_map_ecology_tests).
-include_lib("eunit/include/eunit.hrl").

metadata()->#{format_version=>1,generation_version=>7,generation_seed=><<219,0:240,87>>,
    tiles=>binary:copy(<<0,12,173,80,0,6,3,200,70>>,66),tree_capacity=><<256:16/little,1:16/little>>}.
roundtrip_and_legacy_test()->
    E=metadata(),{ok,B}=yonder_map_ecology:encode(E,33,2),
    ?assertEqual({ok,E},yonder_map_ecology:decode(B,33,2)),
    ?assertEqual({ok,none},yonder_map_ecology:sections(<<>>,33,2,3)),
    ?assertEqual({error,missing_ecology_metadata},yonder_map_ecology:sections(<<>>,33,2,4)),
    Section= <<4:32/little,(byte_size(B)):32/little,B/binary>>,
    ?assertEqual({ok,E},yonder_map_ecology:sections(Section,33,2,4)),
    ?assertEqual({error,bad_ecology_section},yonder_map_ecology:sections(Section,33,2,3)),
    ?assertEqual({error,bad_ecology_section},yonder_map_ecology:sections(<<Section/binary,Section/binary>>,33,2,4)),
    ?assertMatch({error,_},yonder_map_ecology:encode(E#{tiles=><<>>,tree_capacity=>B},33,2)),
    ?assertMatch({error,_},yonder_map_ecology:encode(E#{tree_capacity=><<257:16/little,1:16/little>>},33,2)),
    ?assertMatch({error,_},yonder_map_ecology:decode(<<2,(binary:part(B,1,byte_size(B)-1))/binary>>,33,2)).

bounded_partial_pages_test()->
    {ok,B}=yonder_map_ecology:encode(metadata(),33,2),
    Path=filename:join("/tmp","yonder-ecology-map-"++integer_to_list(erlang:unique_integer([positive]))),
    try
        ok=file:write_file(Path,B),{ok,F}=file:open(Path,[read,raw,binary]),
        Pages=try yonder_map_ecology:fold_pages(F,0,#{width=>33,height=>2},fun
            ({ecology_page,X,Y,P},A)->?assert(byte_size(maps:get(baseline,P))=:=8192),
                ?assert(byte_size(maps:get(surface,P))=:=1024),A#{{X,Y}=>P}
        end,#{}) after file:close(F) end,
        ?assertEqual(2,map_size(Pages)),
        Last=maps:get({1,0},Pages),?assertEqual(1,maps:get(tree_capacity,Last)),
        ?assertEqual({1,2},{maps:get(tiles_w,Last),maps:get(tiles_h,Last)}),
        ?assertEqual(<<70,0:248,70,0:7928>>,maps:get(surface,Last))
    after file:delete(Path) end.

map_readers_preserve_optional_metadata_test()->
    W=33,H=2,E=metadata(),
    Corners=maps:from_list([{{X,Y},{20,grass,10}}||Y<-lists:seq(0,H),X<-lists:seq(0,W)]),
    Map=#{width=>W,height=>H,spawn=>{1.0,1.0,0.0},corners=>Corners,ecology=>E},
    Path=filename:join("/tmp","yonder-ecology-ymap-"++integer_to_list(erlang:unique_integer([positive]))),
    try
        ok=yonder_map:save(Path,Map),
        {ok,#{ecology:=E,corners:=Corners}}=yonder_map:load(Path),
        {ok,#{version:=4,ecology:=#{generation_version:=7}},2}=yonder_ymap_stream:fold(Path,fun
            ({ecology_page,_,_,_},N)->N+1;(_,N)->N end,0),
        ok=yonder_map:save(Path,maps:remove(ecology,Map)),
        {ok,Legacy}=yonder_map:load(Path),?assertNot(maps:is_key(ecology,Legacy)),
        {ok,#{version:=3,ecology:=none},0}=yonder_ymap_stream:fold(Path,fun
            ({ecology_page,_,_,_},N)->N+1;(_,N)->N end,0)
    after file:delete(Path) end.

shared_editor_golden_file_test()->
    Path=filename:join(["..","editor","tests","fixtures","ecology-v4.ymap"]),
    {ok,#{width:=2,height:=1,corners:=Corners,ecology:=E}}=yonder_map:load(Path),
    ?assertEqual({25,grass,10},maps:get({2,1},Corners)),
    ?assertEqual(7,maps:get(generation_version,E)),
    ?assertEqual(list_to_binary(lists:seq(0,31)),maps:get(generation_seed,E)),
    ?assertEqual(<<2:16/little>>,maps:get(tree_capacity,E)),
    ?assertEqual(<<0,12,173,80,0,6,1,200,70,1,13,220,40,0,15,2,180,15>>,maps:get(tiles,E)).
