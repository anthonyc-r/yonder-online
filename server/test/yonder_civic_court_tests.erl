-module(yonder_civic_court_tests).
-include_lib("eunit/include/eunit.hrl").

item(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,70.0).
player(Id,Items)->(yonder_player:new(<<"Resident">>,{10.5,10.5}))#{id=>Id,inventory=>Items,selected=>0}.
world(Items)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Items]),width=>40,height=>40}.
table()->(item(10,table))#{tile_x=>11,tile_y=>10,ox=>0.5,oy=>0.5}.
now_ms()->erlang:system_time(millisecond).
resident(Id,Now)->(yonder_civic:person(Id,Now-8*86400000))#{parent=>9,days=>[Now div 86400000-N||N<-[0,1,2]],name=><<"Resident">>}.
with_cache(F)->
    ets:new(yonder_civic_cache,[named_table,public,set]),
    try ets:insert(yonder_civic_cache,{ready,true}),F()
    after ets:delete(yonder_civic_cache) end.
save(#{kind:=K,id:=Id}=R)->ets:insert(yonder_civic_cache,{{K,Id},R}).
allocate()->yonder_identity:entity(item,999).
file(P,Table,Now)->yonder_civic_court:plan(world([Table]),P,2219,{item,maps:get(id,Table)},0,99,<<>>,Now,fun allocate/0).
docket()->(item(999,court_docket))#{fixed=>true,tile_x=>11,tile_y=>10,civic=>#{court=>allocate(),table=>maps:get(id,table())}}.
court(Now)->#{kind=>court,id=>allocate(),parent=>99,lawkeeper=>1,case_type=>pardon_player,
    table=>maps:get(id,table()),docket=>allocate(),required=>3,eligible=>[],ballots=>#{},proposal=>#{},status=>open,closes=>Now+86400000}.
pen()->(item(20,fountain_pen))#{ink_ul=>20,ink_ql=>50.0}.

context_requires_gavel_and_nearby_ground_table_test()->
    P=player(1,[item(1,gavel)]),T=table(),Id=maps:get(id,T),
    ?assertEqual([{2219,<<"Hold court">>}],yonder_civic_court:actions(world([T]),P,{item,Id})),
    ?assertEqual([],yonder_civic_court:actions(world([T]),P#{selected=>none},{item,Id})),
    ?assertEqual([],yonder_civic_court:actions(world([T]),P#{x=>30.0},{item,Id})),
    ?assertEqual([],yonder_civic_court:actions(world([T#{type=>bed}]),P,{item,Id})),
    ?assertEqual([],yonder_civic_court:actions(world([maps:without([tile_x,tile_y],T)]),P,{item,Id})),
    ?assertEqual([],yonder_civic_court:actions(world([T]),P#{mine_cell=>1},{item,Id})),
    ?assert(yonder_civic_court:table(T#{type=>trestle_table})),
    ?assert(yonder_civic_court:table(T#{type=>rough_table})).

filing_consumes_blank_paper_and_creates_independent_docket_test()->with_cache(fun()->
    Now=now_ms(),save(resident(1,Now)),Paper=item(2,paper),Gavel=item(1,gavel),T=table(),
    {ok,Plan}=file(player(1,[Gavel,Paper]),T,Now),
    ?assertEqual([Gavel],maps:get(inventory,maps:get(player,Plan))),
    [{put,D}]=maps:get(ground,Plan),
    ?assertMatch(#{type:=court_docket,fixed:=true,tile_x:=11,tile_y:=10},D),
    ?assertEqual(0,yonder_item:decay_ms(D)),
    ?assertEqual([{maps:get(id,T),T}],maps:get(read_ground,Plan)),
    ?assertEqual([{allocate(),absent}],maps:get(expected_ground,Plan)),
    [{command,19,99,0,<<>>,{10,10},Assets}]=maps:get(civic,Plan),
    ?assertEqual(maps:get(id,T),maps:get(table,Assets)),
    ?assertEqual(allocate(),maps:get(docket,Assets)),
    ?assertMatch({error,_},file(player(1,[Gavel]),T,Now)),
    ?assertMatch({error,_},file(player(1,[Gavel,Paper#{document=>#{pages=>1}}]),T,Now))
end).

filing_revalidates_established_lawful_residency_test()->with_cache(fun()->
    Now=now_ms(),P=player(1,[item(1,gavel),item(2,paper)]),R=resident(1,Now),
    ?assertMatch({error,_},file(P,table(),Now)),
    save(R#{joined=>Now}),?assertMatch({error,_},file(P,table(),Now)),
    save(R#{outlaw=>true}),?assertMatch({error,_},file(P,table(),Now)),
    save(R),save(#{kind=>settlement,id=>9,outlaw=>true}),?assertMatch({error,_},file(P,table(),Now))
end).

voting_survives_table_removal_and_uses_ink_test()->with_cache(fun()->
    Now=now_ms(),save(resident(2,Now)),save(court(Now)),D=docket(),P=player(2,[pen()]),W=world([D]),
    ?assertEqual([{2237,<<"Read docket">>},{2220,<<"Support">>},{2239,<<"Oppose">>}],
        yonder_civic_court:actions(W,P,{item,allocate()})),
    {ok,Plan}=yonder_civic_court:plan(W,P,2220,{item,allocate()},1,0,<<>>,Now),
    [AfterPen]=maps:get(inventory,maps:get(player,Plan)),?assertEqual(19,maps:get(ink_ul,AfterPen)),
    ?assertEqual([],maps:get(ground,Plan)),
    ?assertEqual([{allocate(),D}],maps:get(read_ground,Plan)),
    ?assertMatch([{command,20,_,1,<<>>,{10,10},_}],maps:get(civic,Plan)),
    ?assertMatch({civic_state,_,[_]},yonder_civic_court:view(W,P,allocate())),
    {ok,Opposition}=yonder_civic_court:plan(W,P,2239,{item,allocate()},1,0,<<>>,Now),
    ?assertMatch([{command,20,_,0,<<>>,{10,10},_}],maps:get(civic,Opposition))
end).

voting_revalidates_location_tool_authority_and_deadline_test()->with_cache(fun()->
    Now=now_ms(),save(resident(1,Now)),save(resident(2,Now)),save(resident(99,Now)),R=court(Now),save(R),
    W=world([docket()]),P=player(2,[pen()]),
    Vote=fun(Voter)->yonder_civic_court:plan(W,Voter,2220,{item,allocate()},1,0,<<>>,Now) end,
    ?assertMatch({error,_},Vote(P#{x=>30.0})),
    ?assertMatch({error,_},Vote(P#{selected=>none})),
    ?assertMatch({error,_},Vote(player(2,[(pen())#{ink_ul=>0}]))),
    ?assertMatch({error,_},Vote(P#{id=>1})),
    ?assertMatch({error,_},Vote(P#{id=>99})),
    save(R#{closes=>Now}),?assertMatch({error,_},Vote(P)),
    save(R#{status=>passed}),?assertMatch({error,_},Vote(P)),
    ?assertMatch({error,_},yonder_civic_court:view(W,P#{x=>30.0},allocate()))
end).

gavel_is_a_standard_physical_recipe_test()->
    ?assertMatch(#{product:=gavel,tool:=crude_knife,material:=log,skill:=carpentry},yonder_catalogue:recipe(2170)),
    ?assert(yonder_catalogue:type_id(gavel)>yonder_catalogue:type_id(wooden_fishing_hook)),
    ?assertEqual(court_docket,yonder_catalogue:from_id(yonder_catalogue:type_id(court_docket))).
