-module(yonder_burial_tests).
-include_lib("eunit/include/eunit.hrl").

cold_contents_move_and_changed_subtree_budget_test() ->
    A = yonder_identity:entity(player,1), C = yonder_identity:entity(item,2),
    Child = (yonder_item:new(yonder_identity:entity(item,3),rock,40.0))#{last_decay_ms=>1000},
    Old = (yonder_item:make_corpse(C,<<"owner">>,[Child],1000))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    P = (yonder_player:new(<<"digger">>,{10.5,10.5}))#{entity_id=>A},
    Rows = #{A=>row(A,player,yonder_transfer_pg:player_payload(P)),C=>row(C,item,yonder_transfer_pg:item_payload(Old))},
    Plan = yonder_economy:bury(P,P,Old,Old),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}} = request(Plan,Rows),
    ?assertEqual(2,length(Locks)), ?assertEqual(2,length(Writes)),
    [CR] = [R || {put,#{kind:=item}=R}<-Writes],
    ?assert(maps:get(buried,CR)),
    Changed = Plan#{bury=>[Old#{contents=>[]}]},
    ?assertEqual({error,{cache_miss,maps:get(id,Child)}},request(Changed,Rows)),
    Huge = [Child#{id=>yonder_identity:entity(item,N)} || N<-lists:seq(10,80)],
    Big = Old#{contents=>Huge},
    ?assertEqual({error,operation_budget},request(yonder_economy:bury(P,P,Big,Big#{contents=>[]}),Rows)),
    ?assert(yonder_pg:valid_request({buried_page,<<"world">>,0,0,0,256})),
    ?assertNot(yonder_pg:valid_request({buried_page,<<"world">>,0,0,0,257})).
request(Plan,Rows) -> yonder_economy_pg:request(<<"world">>,1,<<"op">>,crypto:hash(sha256,<<"bury">>),Plan,Rows,#{}).
row(Id,K,Payload) -> #{id=>Id,kind=>K,container_id=>null,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.

unearth_with_terrain_write_test() ->
    A=yonder_identity:entity(player,1), C=yonder_identity:entity(item,2),
    Old=(yonder_item:make_corpse(C,<<"owner">>,[],1000))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    P=(yonder_player:new(<<"digger">>,{10.5,10.5}))#{entity_id=>A},
    Base=yonder_economy:terrain(yonder_economy:plan(P,P,[]),{10,10},{80,grass,20},{79,dirt,20}),
    {ok,Plan}=yonder_economy:unearth(Base,Old,1000,0),
    Rows=#{A=>row(A,player,yonder_transfer_pg:player_payload(P)),
        C=>(row(C,item,yonder_transfer_pg:item_payload(Old)))#{buried=>true}},
    Chunk=#{width=>33,height=>33,snapshot=>binary:copy(<<80:32/little-signed,0,20:32/little-signed>>,33*33),overlays=>[],revision=>1},
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=yonder_economy_pg:request(
        <<"world">>,1,<<"op">>,crypto:hash(sha256,<<"dig">>),Plan,Rows,
        #{width=>32,height=>32,chunks=>#{{0,0}=>Chunk}}),
    ?assertMatch([{terrain,0,0,1,[_]}],[T || {terrain,_,_,_,_}=T<-Writes]),
    [Corpse]=[R || {put,#{kind:=item}=R}<-Writes], ?assertNot(maps:get(buried,Corpse)).

decayed_basket_spills_settled_survivors_test() ->
    [decayed_basket_spills_settled_survivors(Cell,Z) || {Cell,Z}<-[{0,0.0},{99,-8.4321}]].

decayed_basket_spills_settled_survivors(Cell,Z) ->
    Start=1000,Now=Start+121*3600000,
    BasketId=yonder_identity:entity(item,1),FoodId=yonder_identity:entity(item,2),
    Food=(yonder_item:new(FoodId,blackberry,50.0))#{last_decay_ms=>Start},
    Rocks=[(yonder_item:new(yonder_identity:entity(item,N),rock,50.0))#{last_decay_ms=>Start}
        || N<-lists:seq(3,6)],
    Basket=(yonder_item:new(BasketId,twig_basket,10.0))#{last_decay_ms=>Start,
        tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,mine_cell=>Cell,floor_z=>Z,
        contents=>[Food|Rocks]},
    ?assertEqual(gone,yonder_item:settle(Basket,Now)),
    Spilled=yonder_burial_pg:decay_spills(Basket,gone,Now),
    RockIds=[maps:get(id,I) || I<-Rocks],
    %% The expired lowest-ID child must never become a visible pile anchor.
    ?assertEqual(RockIds,[maps:get(id,I) || I<-Spilled]),
    [?assert(yonder_item:damage(I)>0) || I<-Spilled],
    [?assertEqual(Now,yonder_item:last_decay_ms(I)) || I<-Spilled],
    [?assertEqual({10,10,Cell,Z},{maps:get(tile_x,I),maps:get(tile_y,I),
        maps:get(mine_cell,I),maps:get(floor_z,I)}) || I<-Spilled],
    [?assertEqual({ok,I},yonder_item:settle(I,Now)) || I<-Spilled],
    Rows=maps:from_list([{maps:get(id,I),(row(maps:get(id,I),item,
        yonder_transfer_pg:item_payload(I)))#{container_id=>BasketId}} || I<-[Food|Rocks]]),
    AllRows=Rows#{BasketId=>row(BasketId,item,yonder_transfer_pg:item_payload(Basket))},
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=yonder_burial_pg:ground_decay(
        <<"world">>,1,<<"decay">>,crypto:hash(sha256,<<"decay">>),{Basket,gone},AllRows,Spilled),
    ?assertEqual(lists:sort([BasketId,FoodId]),lists:sort([Id || {delete,Id}<-Writes])),
    Persisted=[R || {put,R}<-Writes],
    ?assertEqual(RockIds,lists:sort([maps:get(id,R) || R<-Persisted])),
    [?assertEqual(null,maps:get(container_id,R)) || R<-Persisted],
    Reloaded=[begin #{item:=I}=binary_to_term(maps:get(payload,R),[safe]),
        I#{id=>maps:get(id,R)} end || R<-Persisted],
    ?assertEqual(lists:sort(Spilled),lists:sort(Reloaded)),
    Items=maps:from_list([{maps:get(id,I),I} || I<-Reloaded]),
    W=#{width=>32,height=>32,items=>Items,pile_index=>yonder_pile_index:new(Items)},
    P=(yonder_player:new(<<"collector">>,{10.5,10.5}))#{mine_cell=>Cell,floor_z=>Z},
    {ok,_,Opened}=yonder_pile:open(W,P,{pile,hd(RockIds)}),
    ?assertEqual(RockIds,[maps:get(id,I) || I<-Opened]).

destroyed_host_spill_resumes_nested_contents_and_attachments_test() ->
    Start=1000,Resume=Start+30*86400000,Now=Resume+3600000,
    Item=fun(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,50.0))#{last_decay_ms=>Start} end,
    Food=Item(3,blackberry),Rock=Item(4,rock),InnerLock=Item(5,lock),OuterLock=Item(6,lock),
    Inner=(Item(2,chest))#{damage=>100,contents=>[Food,Rock],fitted_lock=>InnerLock},
    Old=(yonder_item:pause_decay((Item(1,chest))#{damage=>100,contents=>[Inner],
        fitted_lock=>OuterLock},Resume))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    ?assertEqual(gone,yonder_item:settle(Old,Now)),
    Spilled=yonder_burial_pg:decay_spills(Old,gone,Now),
    %% Thirty days carried must not expire food or locks when both hosts die.
    Expected=[maps:get(id,I) || I<-[Food,Rock,InnerLock,OuterLock]],
    ?assertEqual(Expected,lists:sort([maps:get(id,I) || I<-Spilled])),
    [?assertEqual(Now,yonder_item:last_decay_ms(I)) || I<-Spilled],
    [LiveFood]=[I || I<-Spilled,maps:get(id,I)=:=maps:get(id,Food)],
    {ok,ExpectedFood}=yonder_item:advance(Food#{last_decay_ms=>Resume},Now,[]),
    ?assertEqual(ExpectedFood,yonder_item:strip_world(LiveFood)),
    [?assert(yonder_item:damage(I)<100) || I<-Spilled],
    [?assertEqual({ok,I},yonder_item:settle(I,Now)) || I<-Spilled].
