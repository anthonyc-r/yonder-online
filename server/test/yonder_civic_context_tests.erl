-module(yonder_civic_context_tests).
-include_lib("eunit/include/eunit.hrl").

with_records(F)->
    ets:new(yonder_civic_cache,[named_table,set]),ets:new(yonder_civic_index,[named_table,bag]),
    ets:insert(yonder_civic_cache,{ready,true}),
    put(yonder_store_pg,#{rows=>#{},allocations=>#{}}),
    put({yonder_store_pg,ids,item},lists:seq(1000,1200)),
    try F() after ets:delete(yonder_civic_cache),ets:delete(yonder_civic_index),erase(yonder_store_pg),erase({yonder_store_pg,ids,item}) end.
save(R)->K=maps:get(kind,R),Id=maps:get(id,R),ets:insert(yonder_civic_cache,{{K,Id},R}),
    ets:insert(yonder_civic_index,[{{kind,K},Id},{{parent,K,maps:get(parent,R,0)},Id}]),
    case maps:is_key(x,R) of true->ets:insert(yonder_civic_index,{{cell,K,0,0},Id});false->ok end,R.
i(Id,T)->yonder_item:new(Id,T,80.0).
at(I)->I#{fixed=>true,tile_x=>11,tile_y=>10,ox=>0.5,oy=>0.5,contents=>[]}.
world(Is)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),walls=>#{},
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),width=>40,height=>40}.
p(Is)->(yonder_player:new(<<"civic player">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
person(Id,Sid)->save((yonder_civic:person(Id,0))#{parent=>Sid,name=>integer_to_binary(Id)}).
settlement(Id,Leader,Kid)->save(#{kind=>settlement,id=>Id,parent=>Kid,x=>11,y=>10,radius=>5,
    name=><<"Settlement">>,leader=>Leader,marker=>Id,outlaw=>false,guard_slots=>#{},guard_service=>true,guard_kingdom=>Kid}).
kingdom()->save(#{kind=>kingdom,id=>50,parent=>0,name=><<"Kingdom">>,leader=>1,capital=>10,tax=>5,created=>0}).
token()->(at(i(10,settlement_marker)))#{civic=>#{settlement=>10}}.
coins(Id,N,Fund)->(i(Id,silver_coin))#{coins=>N,weight=>N*0.01,fund=>Fund,kingdom=>50,beneficiary=>-1}.
command(Plan)->hd(maps:get(civic,Plan)).
mutate(W,P,A,T,Arg,Aux,Text)->yonder_civic_context:plan(W,P,A,T,Arg,Aux,Text,100000).

membership_is_anchored_and_cannot_be_remote_test()->with_records(fun()->
    person(1,0),settlement(10,2,0),I=token(),W=world([I]),P=p([]),
    ?assert(lists:keymember(2205,1,yonder_civic_context:actions(W,P,{item,10}))),
    {ok,Plan}=mutate(W,P,2205,{item,10},999,0,<<>>),
    ?assertMatch({command,5,10,0,_,{11,10},#{anchor:=#{kind:=token,id:=10,settlement:=10}}},command(Plan)),
    ?assertMatch({error,_},mutate(W,P#{x=>30.0},2205,{item,10},0,0,<<>>)),
    ?assertMatch({error,_},mutate(W,P,2205,{inv,10},0,0,<<>>)),
    ?assertMatch({error,_},mutate(W,P#{mine_cell=>1},2205,{item,10},0,0,<<>>))
end).

bound_writ_never_grants_authority_test()->with_records(fun()->
    person(1,20),settlement(10,2,50),settlement(20,1,0),kingdom(),
    Writ=(i(3,settlement_writ))#{civic=>#{settlement=>10}},P=p([Writ]),W=world([token()]),
    ?assertMatch({error,_},mutate(W,P,2209,{item,10},0,0,<<>>)),
    ?assertMatch({error,_},mutate(W,P,2229,{item,10},1,0,<<>>)),
    ?assertMatch({error,_},mutate(W,P,2207,{inv,3},0,0,<<>>)),
    ?assertMatch({error,_},mutate(W,P,2208,{player,2},0,0,<<>>))
end).

applications_use_clicked_settlement_and_offline_people_test()->with_records(fun()->
    person(1,10),settlement(10,1,0),Applicant=(yonder_civic:person(2,0))#{name=><<"Offline applicant">>,applications=>[10]},save(Applicant),
    save((yonder_civic:person(3,0))#{name=><<"Other applicant">>,applications=>[20]}),
    W=world([token()]),P=p([]),{civic_state,_,Rows}=yonder_civic_context:view(W,P,2235,{item,10}),
    ?assertEqual([2],[element(2,R)||R<-Rows]),?assertEqual(<<"Offline applicant">>,element(8,hd(Rows))),
    {ok,Plan}=mutate(W,P,2206,{item,10},2,0,<<>>),?assertMatch({command,6,2,0,_,_,_},command(Plan)),
    ?assertMatch({error,_},mutate(W,P,2206,{item,10},3,0,<<>>))
end).

founding_uses_clicked_tile_test()->with_records(fun()->
    person(1,0),P=p([i(3,settlement_writ)]),W=world([]),
    {ok,Plan}=mutate(W,P,2201,{tile,11,10},10,0,<<"At the clicked tile">>),
    [{put,Token}]=maps:get(ground,Plan),?assertEqual(11,maps:get(tile_x,Token)),
    ?assertMatch({command,1,3,10,_,{11,10},#{anchor:=#{kind:=tile,x:=11,y:=10}}},command(Plan)),
    ?assertMatch({error,_},mutate(W,P,2201,{tile,30,30},10,0,<<"Far">>))
end).

mint_requires_activated_legal_metal_and_uses_duration_test()->with_records(fun()->
    person(1,10),settlement(10,1,0),save(#{kind=>mint,id=>12,parent=>10,owner=>1}),
    Mint=at(i(12,mint)),Metal=(i(3,metal))#{material=>gold,weight=>0.10},P=p([Metal]),W=world([Mint]),
    ?assert(yonder_civic_context:duration(2213,P)>0),
    {ok,Plan}=mutate(W,P,2213,{item,12},5,0,<<"silver">>),
    ?assertMatch({command,13,12,5,<<"gold">>,_,_},command(Plan)),
    ?assert(lists:any(fun(C)->maps:get(type,C)=:=gold_coin andalso maps:get(coins,C)=:=5 end,maps:get(inventory,maps:get(player,Plan)))),
    ?assertMatch({error,_},mutate(W,p([Metal#{material=>iron}]),2213,{item,12},5,0,<<>>)),
    ?assertMatch({error,_},mutate(W,P#{selected=>none},2213,{item,12},5,0,<<>>))
end).

grant_leaves_remainder_and_recipient_coins_at_market_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),settlement(20,2,50),kingdom(),
    save(#{kind=>market,id=>12,parent=>10,owner=>1}),
    Stall=(at(i(12,market_stall)))#{civic=>#{listings=>#{}},contents=>[coins(3,20,treasury)]},
    {ok,Plan}=mutate(world([Stall]),p([]),2218,{item,12},20,7,<<>>),
    [{put,After}]=maps:get(ground,Plan),Cs=yonder_item:contents(After),
    ?assertEqual(13,lists:sum([maps:get(coins,C)||C<-Cs,maps:get(fund,C)=:=treasury])),
    ?assertEqual(7,lists:sum([maps:get(coins,C)||C<-Cs,maps:get(fund,C)=:=normal,maps:get(beneficiary,C)=:=2])),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertMatch({error,_},mutate(world([Stall]),p([]),2218,{item,12},20,21,<<>>))
end).

guard_payment_goes_into_token_and_can_be_collected_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),kingdom(),
    P=p([coins(3,10,normal)]),I=token(),
    {ok,Plan}=mutate(world([I]),P,2230,{item,10},2,3,<<>>),
    ?assertMatch({command,30,10,2,_,_,#{settlement:=10,days:=3,anchor:=#{kind:=token}}},command(Plan)),
    [{put,Paid}]=maps:get(ground,Plan),[Payment]=yonder_item:contents(Paid),
    ?assertEqual(3,maps:get(coins,Payment)),?assertEqual(treasury,maps:get(fund,Payment)),
    {ok,Collected}=mutate(world([Paid]),p([]),2217,{item,10},0,0,<<>>),
    ?assertMatch({command,17,10,_,_,_,#{guard_treasury:=true}},command(Collected)),
    ?assertEqual(3,lists:sum([yonder_civic_actions:coins(C)||C<-maps:get(inventory,maps:get(player,Collected))]))
end).

banner_is_a_physical_child_and_swaps_without_identity_loss_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),kingdom(),
    Old=i(4,banner),Banner=(i(3,banner))#{dye=>3,identity=>#{name=><<"Red heron">>}},
    I=(token())#{civic=>#{settlement=>10,installed_banner=>4},contents=>[Old]},
    {ok,Plan}=mutate(world([I]),p([Banner]),2228,{item,10},16#123456,0,<<"Client forgery">>),
    [{put,After}]=maps:get(ground,Plan),?assertMatch({ok,#{id:=3}},yonder_item:content_by_id(After,3)),
    ?assertEqual(3,maps:get(installed_banner,maps:get(civic,After))),
    BannerPayload=yonder_transfer_pg:item_payload(After),#{item:=TokenBody}=binary_to_term(BannerPayload,[safe]),
    ?assert(yonder_lock:has_children(TokenBody)),
    ?assertEqual(After,yonder_lock:restore(TokenBody#{id=>maps:get(id,After)},yonder_transfer_pg:ordered_contents(BannerPayload,yonder_lock:children(After)))),
    ?assertMatch({ok,#{id:=4}},yonder_player:item_by_id(maps:get(player,Plan),4)),
    ?assertMatch({command,28,50,_,<<"Red heron">>,_,#{banner_item:=3}},command(Plan))
end).

paper_announcement_defers_canonical_text_to_transaction_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),kingdom(),
    Paper=(i(3,paper))#{document=>#{characters=>18,revision=>4,pages=>1}},W=world([token()]),P=p([Paper]),
    {ok,Plan}=mutate(W,P,2227,{item,10},0,0,<<>>),
    ?assertMatch({command,27,50,0,<<>>,_,#{announcement_document:=3,announcement_revision:=4,announcement_characters:=18}},command(Plan)),
    ?assertMatch({error,_},mutate(W,P,2227,{item,10},0,0,<<"forged paper text">>))
end).

repair_is_timed_and_missing_ingredient_is_named_test()->with_records(fun()->
    person(1,0),save(#{kind=>market,id=>12,parent=>0,owner=>1}),
    I=(at(i(12,market_stall)))#{damage=>15},P=p([(i(4,brick))#{weight=>10.0}]),W=world([I]),
    ?assert(yonder_civic_context:duration(2222,P)>0),
    {error,Message}=mutate(W,P,2222,{item,12},0,0,<<>>),
    ?assertNotEqual(nomatch,binary:match(Message,<<"brick">>)),
    ?assertNotEqual(nomatch,binary:match(Message,<<"20.000 kg">>)),
    Complete=p([(i(4,brick))#{weight=>20.0},(i(5,mortar))#{weight=>2.0},i(3,mallet)]),
    ?assert(lists:keymember(2222,1,yonder_civic_context:actions(W,Complete,{item,12}))),
    lists:foreach(fun(Invalid)->
        ?assertNot(lists:keymember(2222,1,yonder_civic_context:actions(W,Invalid,{item,12}))),
        ?assertMatch({error,<<"Activate brick to repair this structure">>},mutate(W,Invalid,2222,{item,12},0,0,<<>>)),
        ?assertMatch({error,<<"Activate brick to repair this structure">>},yonder_civic_actions:plan(W,Invalid,22,12,0,<<>>,0))
    end,[Complete#{selected=>none},Complete#{selected=>1},Complete#{selected=>2}]),
    {ok,Plan}=mutate(W,Complete,2222,{item,12},0,0,<<>>),
    [{put,Fixed}]=maps:get(ground,Plan),?assertEqual(0,yonder_item:damage(Fixed)),
    ?assertEqual([i(3,mallet)],maps:get(inventory,maps:get(player,Plan)))
end).

market_read_is_scoped_and_requires_reach_test()->with_records(fun()->
    person(1,10),settlement(10,1,0),
    save(#{kind=>market,id=>12,parent=>10,owner=>1,name=><<"First stall">>}),
    save(#{kind=>market,id=>13,parent=>10,owner=>1,name=><<"Other stall">>}),
    First=(at(i(12,market_stall)))#{civic=>#{listings=>#{3=>#{price=>7,seller=>2}}},contents=>[i(3,plank)]},
    Other=(at(i(13,market_stall)))#{civic=>#{listings=>#{4=>#{price=>8,seller=>2}}},contents=>[i(4,brick)]},
    W=world([First,Other]),P=p([]),{civic_state,_,Rows}=yonder_civic_context:view(W,P,2236,{item,12}),
    ?assertEqual([3],[element(2,R)||R<-Rows,element(1,R)=:=9]),
    ?assertMatch({error,_},yonder_civic_context:view(W,P#{x=>30.0},2236,{item,12}))
end).

clicked_charter_precedes_actors_own_settlement_test()->with_records(fun()->
    person(1,20),settlement(10,2,0),settlement(20,1,0),
    {civic_state,_,Rows}=yonder_civic_context:view(world([token()]),p([]),2200,{item,10}),
    Settlements=[element(2,R)||R<-Rows,element(1,R)=:=1],
    ?assertEqual(10,hd(Settlements)),?assert(lists:member(20,Settlements))
end).

unbound_writ_never_reads_a_nearby_settlement_charter_test()->with_records(fun()->
    person(1,0),settlement(10,2,0),W=world([token()]),P=p([i(3,settlement_writ)]),
    {civic_state,Summary,Rows}=yonder_civic_context:view(W,P,2200,{inv,3}),
    ?assertNotEqual(nomatch,binary:match(Summary,<<"unbound">>)),?assertEqual([],Rows),
    {civic_state,_,Personal}=yonder_civic_context:view(W,P,2200,{player,1}),
    ?assertEqual([],[R||R<-Personal,element(1,R)=:=1])
end).

seller_reclaims_listing_without_spending_or_tax_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),kingdom(),save(#{kind=>market,id=>12,parent=>10,owner=>1}),
    Stall=(at(i(12,market_stall)))#{civic=>#{listings=>#{3=>#{price=>700,seller=>1}},tax_remainder=>15},contents=>[(i(3,plank))#{beneficiary=>1}]},
    {ok,Plan}=mutate(world([Stall]),p([]),2215,{item,12},3,0,<<>>),
    ?assertMatch({command,15,12,3,_,_,#{revoke_listing:=true,listing_seller:=1}},command(Plan)),
    [{put,After}]=maps:get(ground,Plan),?assertEqual([],yonder_item:contents(After)),
    ?assertEqual(#{},maps:get(listings,maps:get(civic,After))),?assertEqual(15,maps:get(tax_remainder,maps:get(civic,After))),
    ?assertMatch({ok,#{id:=3}},yonder_player:item_by_id(maps:get(player,Plan),3))
end).

banner_can_be_taken_and_clears_its_display_reference_test()->with_records(fun()->
    Banner=i(3,banner),I=(token())#{civic=>#{settlement=>10,installed_banner=>3},contents=>[Banner]},
    ?assert(lists:keymember(banner,1,yonder_expansion:render(I,100000))),
    {ok,Plan}=yonder_transfer:take_stored(world([I]),p([]),I,3),
    ?assertEqual({ok,Banner},yonder_player:item_by_id(maps:get(player,Plan),3)),
    [{put,Empty}]=maps:get(ground,Plan),?assertEqual([],yonder_item:contents(Empty)),
    ?assertNot(maps:is_key(installed_banner,maps:get(civic,Empty))),
    ?assertNot(lists:keymember(banner,1,yonder_expansion:render(Empty,100000))),
    ?assert(lists:member({spawn,Empty},maps:get(events,Plan))),
    ?assertEqual({move,3,{container,10},player},maps:get(move,Plan))
end).

official_collection_preserves_foreign_treasury_and_token_upkeep_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),kingdom(),
    Foreign=(coins(4,7,treasury))#{kingdom=>60},Upkeep=coins(5,3,normal),
    I=(token())#{contents=>[coins(3,9,treasury),Foreign,Upkeep]},
    {ok,Plan}=mutate(world([I]),p([]),2217,{item,10},0,0,<<>>),
    [{put,After}]=maps:get(ground,Plan),?assertEqual([4,5],[maps:get(id,C)||C<-yonder_item:contents(After)]),
    ?assertEqual([3],[maps:get(id,C)||C<-maps:get(inventory,maps:get(player,Plan))]),
    %% Unlawful physical taking remains possible and is charged by the civic
    %% theft effect when the transfer commits; collection is a separate path.
    {ok,Theft}=yonder_transfer:take_stored(world([I]),p([]),I,4),
    {ok,Taken}=yonder_player:item_by_id(maps:get(player,Theft),4),?assertEqual(normal,maps:get(fund,Taken))
end).

designated_refuge_has_recruitment_action_test()->with_records(fun()->
    person(1,10),S=settlement(10,1,50),kingdom(),save(S#{guard_post=>#{id=>12,x=>11,y=>10,radius=>16}}),
    save(#{kind=>refuge,id=>12,parent=>10,x=>11,y=>10,radius=>16}),Fort=at(i(12,watchtower)),W=world([Fort]),P=p([]),
    ?assert(lists:keymember(2240,1,yonder_civic_context:actions(W,P,{item,12}))),
    {ok,Plan}=mutate(W,P,2229,{item,12},0,0,<<>>),
    ?assertMatch({command,29,10,0,_,_,#{anchor:=#{kind:=refuge,id:=12,settlement:=10}}},command(Plan)),
    save(S#{guard_service=>false,guard_post=>#{id=>12,x=>11,y=>10,radius=>16}}),
    ?assert(lists:keymember(2229,1,yonder_civic_context:actions(W,P,{item,12})))
end).

refuge_funds_project_as_children_and_survive_payload_reload_test()->with_records(fun()->
    Actor=yonder_identity:entity(player,1),FortId=yonder_identity:entity(item,12),CoinId=yonder_identity:entity(item,3),NewCoinId=yonder_identity:entity(item,1000),
    put({yonder_store_pg,ids,item},[yonder_identity:entity(item,N)||N<-lists:seq(1000,1200)]),
    person(Actor,10),S=settlement(10,Actor,50),save(S#{guard_post=>#{id=>FortId,x=>11,y=>10,radius=>16}}),
    save(#{kind=>refuge,id=>FortId,parent=>10,x=>11,y=>10,radius=>16}),
    Fort=at(i(FortId,watchtower)),Coin=coins(CoinId,10,normal),P=(p([Coin]))#{id=>Actor,entity_id=>Actor},
    {ok,Plan}=mutate(world([Fort]),P,2230,{item,FortId},2,3,<<>>),[{put,Paid}]=maps:get(ground,Plan),
    ?assert(yonder_item:is_container(Paid)),
    Rows=#{Actor=>stored_row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
      FortId=>stored_row(FortId,item,null,yonder_transfer_pg:item_payload(Fort)),
      CoinId=>stored_row(CoinId,item,Actor,yonder_transfer_pg:item_payload(Coin)),NewCoinId=>absent},
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=yonder_expansion_pg:request(<<"world">>,1,<<"fund-post">>,crypto:hash(sha256,<<"fund-post">>),Plan,Rows,#{}),
    [SavedFort]=[R||{put,R}<-Writes,maps:get(id,R)=:=FortId],
    [SavedCoin]=[R||{put,R}<-Writes,maps:get(container_id,R,null)=:=FortId],?assertEqual(NewCoinId,maps:get(id,SavedCoin)),
    Payload=maps:get(payload,SavedFort),#{item:=FortBody,contents_order:=Order}=binary_to_term(Payload,[safe]),
    ?assertEqual([NewCoinId],Order),?assert(yonder_lock:has_children(FortBody)),
    #{item:=CoinBody}=binary_to_term(maps:get(payload,SavedCoin),[safe]),
    Reloaded=yonder_lock:restore(FortBody#{id=>FortId},yonder_transfer_pg:ordered_contents(Payload,[CoinBody#{id=>NewCoinId}])),
    ?assertEqual(Paid,Reloaded),?assertMatch([#{coins:=3,fund:=treasury,kingdom:=50}],yonder_item:contents(Reloaded))
end).
stored_row(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false}.

context_responses_are_bounded_for_large_civic_rosters_test()->with_records(fun()->
    person(1,10),settlement(10,1,50),kingdom(),
    [save((yonder_civic:person(N,0))#{name=><<"Applicant">>,applications=>[10]})||N<-lists:seq(100,399)],
    {civic_state,ApplicationsHint,Applicants}=yonder_civic_context:view(world([token()]),p([]),2235,{item,10}),
    ?assertEqual(256,length(Applicants)),?assertNotEqual(nomatch,binary:match(ApplicationsHint,<<"first 256">>)),
    [settlement(N,2,50)||N<-lists:seq(1000,1259)],
    save(#{kind=>market,id=>12,parent=>10,owner=>1,name=><<"Stall">>}),
    Stall=(at(i(12,market_stall)))#{civic=>#{listings=>#{3=>#{price=>1,seller=>1}}},contents=>[i(3,plank)]},
    {civic_state,_,Recipients}=yonder_civic_context:view(world([Stall]),p([]),2200,{item,12}),
    ?assertEqual(256,length(Recipients)),?assert(lists:all(fun(R)->element(1,R)=:=1 end,Recipients)),
    Table=at(i(13,table)),{civic_state,_,CourtOptions}=yonder_civic_context:view(world([Table]),p([]),2200,{item,13}),
    ?assert(length(CourtOptions)=<256)
end).

remote_bound_charter_includes_its_kingdom_once_test()->with_records(fun()->
    person(1,20),settlement(20,1,0),S=settlement(10,2,50),save(S#{x=>1000,y=>1000}),
    K=kingdom(),save(K#{announcement=><<"Remote capital notice">>}),
    Writ=(i(3,settlement_writ))#{civic=>#{settlement=>10}},
    {civic_state,_,Rows}=yonder_civic_context:view(world([]),p([Writ]),2200,{inv,3}),
    [KingdomRow]=[R||R<-Rows,element(1,R)=:=3],?assertEqual(50,element(2,KingdomRow)),
    ?assertNotEqual(nomatch,binary:match(element(9,KingdomRow),<<"Remote capital notice">>)),
    ?assertEqual(10,element(2,hd(Rows)))
end).

unrelated_open_courts_cannot_crowd_scoped_charter_or_subjects_test()->with_records(fun()->
    Me=person(1,10),save(Me#{alignment=>-5,history=>[#{at=>10000,offence=>theft,points=>5}]}),
    person(2,10),settlement(10,1,50),settlement(20,3,0),kingdom(),
    [save(#{kind=>court,id=>N,parent=>99,name=><<"Unrelated case">>,status=>open})||N<-lists:seq(1000,1200)],
    Table=at(i(13,table)),W=world([token(),Table]),P=p([]),
    {civic_state,_,Charter}=yonder_civic_context:view(W,P,2200,{item,10}),
    [Self]=[R||R<-Charter,element(1,R)=:=4,element(2,R)=:=1],
    ?assertNotEqual(nomatch,binary:match(element(9,Self),<<"theft">>)),
    ?assert(lists:any(fun(R)->element(1,R)=:=1 andalso element(2,R)=:=20 end,Charter)),
    ?assert(lists:any(fun(R)->element(1,R)=:=3 andalso element(2,R)=:=50 end,Charter)),
    {civic_state,_,Subjects}=yonder_civic_context:view(W,P,2200,{item,13}),
    ?assert(lists:any(fun(R)->element(1,R)=:=4 andalso element(2,R)=:=2 end,Subjects)),
    ?assert(lists:any(fun(R)->element(1,R)=:=1 andalso element(2,R)=:=10 end,Subjects)),
    ?assert(lists:all(fun(R)->element(1,R)=/=5 end,Subjects)),
    {civic_state,_,Territory}=yonder_civic_context:view(W,P,2200,{tile,11,10}),
    ?assertEqual([10,20],lists:sort([element(2,R)||R<-Territory,element(1,R)=:=1]))
end).
