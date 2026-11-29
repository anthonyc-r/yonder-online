-module(yonder_catalogue_tests).
-include_lib("eunit/include/eunit.hrl").

indexed_durable_catalogue_roundtrip_test()->
    Items=yonder_catalogue:items(),
    ?assertEqual(length(Items),length(lists:usort([maps:get(id,I)||I<-Items]))),
    ?assertEqual(length(Items),length(lists:usort([maps:get(type,I)||I<-Items]))),
    [begin ?assertEqual(I,yonder_catalogue:item(T)),
        ?assertEqual(Id,yonder_catalogue:type_id(T)),
        ?assertEqual(T,yonder_catalogue:from_id(Id)) end||#{type:=T,id:=Id}=I<-Items],
    ?assertEqual(packed_dirt,yonder_catalogue:from_id(91)),
    ?assertEqual(#{},yonder_catalogue:item(flattened_dirt)),
    ?assertEqual(#{},yonder_catalogue:item(unknown_material)),
    ?assertEqual(scrap,yonder_catalogue:from_id(999999)),
    ?assertError({badkey,id},yonder_catalogue:type_id(unknown_material)).
