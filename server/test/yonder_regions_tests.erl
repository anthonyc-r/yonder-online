-module(yonder_regions_tests).
-include_lib("eunit/include/eunit.hrl").

geometry_test() ->
    ?assertEqual({0,0},yonder_regions:from_tile({255.999,0.0})),
    ?assertEqual({1,1},yonder_regions:from_tile({256.0,256})),
    ?assertEqual({255,255},yonder_regions:from_tile({65534.999,65534.999})),
    ?assertEqual({0,0},yonder_regions:from_chunk({7,7})),
    ?assertEqual({1,1},yonder_regions:from_chunk({8,8})).

admission_test() ->
    O=yonder_regions:new_owner(),
    ?assertEqual(32,byte_size(O)),
    ?assertNotEqual(O,yonder_regions:new_owner()),
    Q={claim_regions,<<"world">>,1,O,[{0,0,0},{1,0,4}]},
    ?assert(yonder_pg:valid_request({runtime,1,Q})),
    ?assertNot(yonder_pg:valid_request(setelement(5,Q,[]))),
    ?assertNot(yonder_pg:valid_request(setelement(5,Q,[{0,0,0},{0,0,1}]))),
    ?assertNot(yonder_pg:valid_request(setelement(5,Q,[{256,0,0}]))),
    ?assertNot(yonder_pg:valid_request(setelement(5,Q,[{0,0,-1}]))),
    ?assertNot(yonder_pg:valid_request(setelement(5,Q,[bad]))),
    ?assertNot(yonder_pg:valid_request(setelement(5,Q,[{X,0,0} || X<-lists:seq(0,64)]))),
    ?assertNot(yonder_pg:valid_request({region_owner,O,Q})),
    ?assertNot(yonder_pg:valid_request({region_owner,O,{probe,1}})),
    ?assertNot(yonder_pg:valid_request({region_owner,O,{region_owner,O,{checkpoint,<<"w">>,1,[#{}]}}})),
    ?assert(yonder_pg:valid_request({region_page,<<"w">>,1,-1,-1,128})),
    ?assertNot(yonder_pg:valid_request({region_page,<<"w">>,1,0,0,129})).

footprint_test() ->
    R=#{region_x=>1,region_y=>0,chunk_x=>8,chunk_y=>1},
    ?assertEqual([{1,0},{0,0},{0,1}],yonder_pg_regions:change_keys([
        {put,R},{terrain,7,0,1,[]},{cooldown,forage,1,256,0,1},{delete,99}])),
    ?assertThrow(invalid_region_location,yonder_pg_regions:change_keys([{put,R#{region_x=>0}}])),
    ?assertEqual([{1,0}],yonder_pg_regions:checkpoint_keys([#{payload=>term_to_binary(#{x=>256.1,y=>10.0})}])),
    ?assertNot(yonder_regions:owned_request({get_chunk,<<"w">>,0,0})),
    ?assertNot(yonder_regions:owned_request({consolidate_chunk,<<"w">>,1,0,0,1})),
    ?assert(yonder_regions:owned_request({checkpoint,<<"w">>,1,[]})).
