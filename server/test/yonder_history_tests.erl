-module(yonder_history_tests).
-include_lib("eunit/include/eunit.hrl").
-export([fixture/0,fixture/3]).
fixture()->fixture(2,12,12).
fixture(Kind,Width,Height)->
    Age=iolist_to_binary([<<1:16/little,0:16/little,999:16/little>>,str(<<"First Age">>),<<2:16/little,1000:16/little,2000:16/little>>,str(<<"Last Age">>)]),
    Polity=iolist_to_binary([<<1:16/little,10:16/little,1900:16/little>>,str(<<"Ash Kingdom">>),str(<<"Stonecutters">>),str(<<"The winter bread tithe">>)]),
    Event=iolist_to_binary([<<1:32/little,1200:16/little,1:16/little,0:16/little,3,1:32/little>>,str(<<"The lord took the grain; tenants fled.">>)]),
    Site=iolist_to_binary([<<1:32/little,1:16/little,200:16/little,1500:16/little,Kind,65,29:16/little,29:16/little,Width:16/little,Height:16/little,80:32/little>>,str(<<"Ash Keep">>)]),
    Relic=iolist_to_binary([<<1:32/little,1:32/little,1:32/little,0,31:16/little,31:16/little,5>>,str(<<"A tenant's account">>),str(<<"In year 1200 our bread paid for the lord's wars.">>)]),
    iolist_to_binary([<<"YHIS",1:16/little,42:32/little,2000:16/little,2:16/little>>,Age,<<1:16/little>>,Polity,
        <<1:32/little>>,Event,<<1:32/little>>,Site,<<1:32/little>>,Relic]).
str(B)-><<(byte_size(B)):16/little,B/binary>>.

bounds_and_references_test()->
    B=fixture(),{ok,H}=yonder_history:decode(B,64,64),?assertEqual(42,maps:get(seed,H)),
    ?assertEqual({error,invalid_history},yonder_history:decode(B,40,40)),
    lists:foreach(fun(Bad)->?assertEqual({error,invalid_history},yonder_history:decode(Bad,64,64)) end,
        [<<B/binary,0>>,binary:part(B,0,byte_size(B)-1),replace(B,4,<<2:16/little>>),
         replace(B,12,<<17:16/little>>),replace(B,10,<<1999:16/little>>),
         binary:replace(B,<<"Ash Keep">>,<<255,"sh Keep">>),
         binary:replace(B,<<1:32/little,1:32/little,1:32/little,0,31:16/little>>,<<1:32/little,1:32/little,2:32/little,0,31:16/little>>)]).
replace(B,At,V)-><<(binary:part(B,0,At))/binary,V/binary,(binary:part(B,At+byte_size(V),byte_size(B)-At-byte_size(V)))/binary>>.

physical_templates_test()->
    {ok,#{sites:=[Site]}}=yonder_history:decode(fixture(),64,64),
    lists:foreach(fun({Kind,W,H})->
        S=Site#{kind=>Kind,width=>W,height=>H},Is=yonder_history:items(S,42,1000),
        ?assertEqual(Is,yonder_history:items(S,42,1000)),
        Claims=lists:append([yonder_expansion_storage:claims(I)||I<-Is]),
        ?assertEqual(length(Claims),length(lists:usort(Claims))),
        lists:foreach(fun(I)->
            ?assertNotEqual(#{},yonder_catalogue:item(maps:get(type,I))),
            ?assert(maps:get(tile_x,I)>=29 andalso maps:get(tile_x,I)<29+W),
            ?assert(maps:get(tile_y,I)>=29 andalso maps:get(tile_y,I)<29+H),
            ?assert(length(yonder_expansion:render(I,1000))>0)
        end,Is)
    end,[{K,W,H}||K<-lists:seq(0,7),{W,H}<-[{1,1},{3,3},{6,6},{12,12},{28,24},{32,32},{64,64}]]),
    Is=yonder_history:items(Site,42,1000),
    ?assert(map_size(yonder_expansion:blocked_edges(maps:from_list(lists:zip(lists:seq(1,length(Is)),Is))))>0),
    ?assert(lists:any(fun(I)->length(yonder_expansion_storage:chunks(I))>1 end,yonder_history:items(Site#{kind=>0},42,1000))).

readable_documents_test()->
    {ok,#{sites:=[S],relics:=[R]}}=yonder_history:decode(fixture(),64,64),
    {I,P}=yonder_history:relic(R,S,42,1000),
    #{pages:=1,characters:=N}=maps:get(document,I),
    ?assertEqual({maps:get(text,R),<<>>},yonder_documents:read(P,N,maps:get(damage,I),0)),
    ?assertEqual(nomatch,binary:match(yonder_history:describe(I),maps:get(text,R))),
    ?assertEqual(maps:get(name,R),yonder_item_identity:name(I#{last_decay_ms=>erlang:system_time(millisecond)})).

ruined_houses_have_no_planning_frames_test()->
    {ok,#{sites:=[S]}}=yonder_history:decode(fixture(),64,64),
    Houses=[I||#{type:=building_plan}=I<-yonder_history:items(S#{kind=>6,width=>32,height=>32},42,1000)],
    ?assert(length(Houses)>1),
    lists:foreach(fun(H)->
        Ss=maps:get(sections,H),
        ?assert(lists:any(fun(Section)->maps:get(ruined,Section,false) end,maps:values(Ss))),
        %% Existing imported payloads have history provenance but no marker.
        Legacy=H#{sections=>maps:map(fun(_,Section)->maps:remove(ruined,Section) end,Ss)},
        ?assertEqual(yonder_expansion:render(H,1000),yonder_expansion:render(Legacy,1000)),
        lists:foreach(fun(Part)->?assertNot(lists:member(element(1,Part),[building_plan,boundary_frame])) end,
            yonder_expansion:render(H,1000)),
        Empty=Legacy#{roofs=>#{},sections=>maps:map(fun(_,_) ->
            #{type=>boundary_frame,progress=>0,required=>10,damage=>0,quality=>1.0} end,Ss)},
        ?assertEqual([],yonder_expansion:render(Empty,1000)),
        ?assertEqual(yonder_expansion_storage:claims(H),yonder_expansion_storage:claims(Empty))
    end,Houses).

optional_sections_and_order_test()->
    Path=filename:join("/tmp","yonder-history-"++integer_to_list(erlang:unique_integer([positive]))++".ymap"),
    H=fixture(),Terrain=binary:copy(<<80:32/little,0,20:32/little>>,65*65),
    Header= <<"YMAP",3:16/little,64:16/little,64:16/little,1.0:32/little-float,1.0:32/little-float,0.0:32/little-float,2:32/little>>,
    try
        %% History deliberately precedes terrain in the file. Emission must be
        %% last so the importer can validate foundations and register objects.
        ok=file:write_file(Path,[Header,<<8:32/little,(byte_size(H)):32/little>>,H,<<1:32/little,(byte_size(Terrain)):32/little>>,Terrain]),
        {ok,_,Events}=yonder_ymap_stream:fold(Path,fun(E,A)->[element(1,E)|A] end,[]),
        ?assertEqual(history,hd(Events)),?assertEqual(manifest,lists:last(Events)),
        {ok,B}=file:read_file("../editor/tests/fixtures/compact-v6.ymap"),
        Compact=replace(B,22,<<5:32/little>>),
        ok=file:write_file(Path,[Compact,<<8:32/little,(byte_size(H)):64/little>>,H]),
        %% The fixture is 65x37, so the history's 41-high footprint is invalid.
        ?assertEqual({error,invalid_compact_map},yonder_ymap_stream:fold(Path,fun(_,A)->A end,none))
    after file:delete(Path) end.

settlement_scale_test()->
    {ok,#{sites:=[S]}}=yonder_history:decode(fixture(),64,64),
    Count=fun(K,W,H)->length([I||#{type:=building_plan}=I<-yonder_history:items(S#{kind=>K,width=>W,height=>H},42,1000)]) end,
    ?assertEqual(25,Count(6,32,32)),?assertEqual(80,Count(6,64,64)),
    ?assertEqual(4,Count(1,16,16)),?assertEqual(12,Count(1,36,36)),
    ?assertEqual(2,Count(0,10,10)),?assertEqual(4,Count(0,18,18)),
    ?assertEqual(1,Count(7,6,6)),?assertEqual(2,Count(7,10,10)).

finite_stores_test()->
    {ok,#{sites:=[S]}}=yonder_history:decode(fixture(),64,64),
    Is=yonder_history:items(S,42,1000),[Chest]=[I||#{history:=#{cache:=true}}=I<-Is],
    Goods=yonder_item:contents(Chest),
    ?assert(lists:all(fun(I)->not maps:is_key(identity,I) end,Goods)),
    ?assertMatch(<<"Stores of ",_/binary>>,maps:get(name,maps:get(identity,Chest))),
    ?assert(length(Goods)>0 andalso length(Goods)<10),
    ?assert(lists:all(fun(I)->not yonder_item:is_container(I) andalso yonder_water:can_store(Chest,I) end,Goods)),
    ?assert(lists:sum([yonder_item:weight(I)||I<-Goods])<20),
    ?assertEqual(Is,yonder_history:items(S,42,1000)).
