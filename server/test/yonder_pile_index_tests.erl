-module(yonder_pile_index_tests).
-include_lib("eunit/include/eunit.hrl").

item(Id)->(yonder_item:new(Id,rock,80.0))#{tile_x=>10,tile_y=>10,ox=>0.2,oy=>0.8,last_decay_ms=>4102444800000}.
items(N)->maps:from_list([{Id,item(Id)}||Id<-lists:seq(1,N)]).
scene(Index)->yonder_pile_index:chunk(Index,{0,0}).

large_pile_has_one_summary_and_opens_real_items_test()->
    Items=items(1000),Index=yonder_pile_index:new(Items),
    ?assertMatch(#{1:=#{pile_count:=1000}},scene(Index)),
    ?assertEqual(1,map_size(scene(Index))),
    Summary=maps:get(1,scene(Index)),
    ?assertNot(maps:is_key(contents,Summary)),
    ?assertEqual(0.05,maps:get(weight,Summary)),
    P=yonder_player:new(<<"index-test">>,{10.5,10.5}),
    W=#{width=>32,height=>32,items=>Items,pile_index=>Index},
    ?assertEqual([{1,<<"Examine">>},{6,<<"Open">>}],yonder_pile:actions(W,P,{pile,1})),
    {ok,Bound,Contents}=yonder_pile:open(W,P,{pile,1}),
    ?assertEqual([item(N)||N<-lists:seq(1,1000)],Contents),
    ?assert(yonder_pile:in_range(W,Bound,maps:get(open_container,Bound))),
    ?assertNot(yonder_pile:in_range(W,Bound#{x=>30.0},maps:get(open_container,Bound))).

formation_breakup_and_anchor_deltas_test()->
    Three=yonder_pile_index:new(items(3)),Fourth=item(4),
    Four=yonder_pile_index:replace(Three,#{},Fourth),
    {Removed,[Summary]}=yonder_pile_index:changes(Three,Four,[],[Fourth]),
    ?assertEqual([2,3],lists:sort([maps:get(id,I)||I<-Removed])),
    ?assertMatch(#{id:=1,pile_count:=4},Summary),
    Back=yonder_pile_index:replace(Four,Fourth,#{}),
    {[],Loose}=yonder_pile_index:changes(Four,Back,[Fourth],[]),
    ?assertEqual([item(N)||N<-lists:seq(1,3)],Loose),
    ?assertEqual(scene(Three),scene(Back)),
    Five=yonder_pile_index:replace(Four,#{},item(5)),
    Taken=yonder_pile_index:replace(Five,item(1),#{}),
    {[#{id:=1}],[#{id:=2,pile_count:=4}]}=yonder_pile_index:changes(Five,Taken,[item(1)],[]),
    ?assertEqual([2],maps:keys(scene(Taken))).

hidden_changes_do_not_publish_contents_test()->
    Before=yonder_pile_index:new(items(20)),Old=item(9),New=Old#{quality=>22.0,damage=>18},
    After=yonder_pile_index:replace(Before,Old,New),
    ?assertEqual({[],[]},yonder_pile_index:changes(Before,After,[Old],[New])),
    K=yonder_pile:key(Old),
    ?assert(yonder_pile_index:version(Before,K)=/=yonder_pile_index:version(After,K)),
    ?assertEqual(New,lists:nth(9,yonder_pile_index:members(After,K))),
    Other=(item(30))#{tile_x=>11},Unrelated=yonder_pile_index:replace(After,#{},Other),
    ?assertEqual(yonder_pile_index:version(After,K),yonder_pile_index:version(Unrelated,K)).

movement_layers_eligibility_and_empty_cleanup_test()->
    Base=yonder_pile_index:new(items(4)),Old=item(4),
    lists:foreach(fun(New)->
        Next=yonder_pile_index:replace(Base,Old,New),
        ?assertEqual(3,yonder_pile_index:count(Next,yonder_pile:key(item(1)))),
        ?assertEqual(4,lists:sum([map_size(C)||C<-maps:values(maps:get(chunks,Next))])),
        ?assertEqual(scene(Base),scene(yonder_pile_index:replace(Next,New,Old)))
    end,[Old#{tile_x=>33},Old#{mine_cell=>88,floor_z=> -8.2},Old#{floor_z=>0.02},
         Old#{fixed=>true},Old#{type=>table}]),
    Empty=lists:foldl(fun(Id,A)->yonder_pile_index:replace(A,item(Id),#{}) end,Base,lists:seq(1,4)),
    ?assertEqual(#{},maps:get(chunks,Empty)),?assertEqual(#{},maps:get(groups,Empty)).

explicit_membership_survives_index_rebuild_and_expires_when_moved_test()->
    Base=items(4),K=yonder_pile:key(item(1)),
    Loose=(item(5))#{type=>chair},Stored=Loose#{pile_key=>K},
    Before=yonder_pile_index:new(Base#{5=>Loose}),
    ?assertEqual(2,map_size(scene(Before))),
    After=yonder_pile_index:replace(Before,Loose,Stored),
    ?assertMatch(#{1:=#{pile_count:=5}},scene(After)),
    ?assertEqual(1,map_size(scene(After))),
    ?assertEqual([item(N)||N<-lists:seq(1,4)]++[Stored],yonder_pile_index:members(After,K)),
    Rebuilt=yonder_pile_index:new(Base#{5=>Stored}),
    ?assertEqual(scene(After),scene(Rebuilt)),
    ?assertEqual(yonder_pile_index:members(After,K),yonder_pile_index:members(Rebuilt,K)),
    Moved=Stored#{tile_x=>11},
    ?assertNot(yonder_pile:eligible(Moved)),
    Next=yonder_pile_index:replace(After,Stored,Moved),
    ?assertEqual(4,yonder_pile_index:count(Next,K)),
    ?assertEqual(0,yonder_pile_index:count(Next,yonder_pile:key(Moved))),
    ?assertEqual(Moved,maps:get(5,scene(Next))).

summary_wire_roundtrip_test()->
    Index=yonder_pile_index:new(items(1000)),[Summary]=maps:values(scene(Index)),
    Wire=yonder_proto:encode({item_spawned,Summary}),
    ?assertMatch(<<_:32/little,108:16/little,_:31/binary,_:17/binary,8192:16/little,1000:32/little>>,Wire),
    Chunk=#{x=>0,y=>0,tw=>1,th=>1,corners=>lists:duplicate(4,{10,dirt}),walls=>[],items=>[Summary],trees=>[]},
    {ok,[{chunk_data,Decoded}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({chunk_data,Chunk})),
    ?assertEqual([Summary],maps:get(items,Decoded)),
    {ok,[{object_page,7,0,1,Page}],<<>>}=yonder_proto:decode_frames(
        yonder_proto:encode({object_page,7,0,1,maps:without([tw,th,corners],Chunk)})),
    ?assertEqual([Summary],maps:get(items,Page)),
    Full=yonder_proto:encode({object_page,7,0,1,#{x=>0,y=>0,walls=>[],items=>maps:values(items(64)),trees=>[]}}),
    Compact=yonder_proto:encode({object_page,7,0,1,#{x=>0,y=>0,walls=>[],items=>[Summary],trees=>[]}}),
    ?assert(byte_size(Compact)*20<byte_size(Full)).
