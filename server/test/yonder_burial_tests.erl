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
