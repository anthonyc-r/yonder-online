-module(yonder_pile_tests).
-include_lib("eunit/include/eunit.hrl").

epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>epoch()}.
id(I)->maps:get(id,I).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.2,oy=>0.8}.
items(N)->[at(i(J,rock))||J<-lists:seq(1,N)].
p(Is)->(yonder_player:new(<<"pile-test">>,{10.5,10.5}))#{
    id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{id(I),I}||I<-Is])}.
open(Is,P)->{ok,B,_}=yonder_pile:open(w(Is),P,{pile,id(hd(Is))}),B.

pile_begins_at_four_loose_roots_test()->
    lists:foreach(fun(N)->Is=items(N),
        ?assertMatch({error,_},yonder_pile:open(w(Is),p([]),{pile,id(hd(Is))})),
        ?assertEqual([],yonder_pile:actions(w(Is),p([]),{pile,id(hd(Is))}))
    end,[1,2,3]),
    Is=items(4),P=p([]),Target={pile,id(hd(Is))},
    {ok,B,Contents}=yonder_pile:open(w(lists:reverse(Is)),P,Target),
    ?assertEqual(Is,Contents),?assert(yonder_pile:is_id(maps:get(open_container,B))),
    ?assertNot(yonder_pile:is_id(id(hd(Is)))),
    ?assertEqual([1,6],[A||{A,_}<-yonder_pile:actions(w(Is),P,Target)]),
    ?assert(yonder_pile:can_examine(w(Is),P,Target)),
    ?assertNotEqual(nomatch,binary:match(yonder_pile:examine(w(Is),P,Target),<<"4 items">>)).

tile_and_layer_membership_test()->
    Base=items(3),Anchor=hd(Base),
    Other=[(at(i(4,rock)))#{tile_x=>11},(at(i(5,rock)))#{mine_cell=>9},
        (at(i(6,rock)))#{floor_z=>1.0},(at(i(7,rock)))#{ship_id=>3}],
    ?assertEqual(Base,yonder_pile:members(w(Base++Other),yonder_pile:key(Anchor))),
    ?assertMatch({error,_},yonder_pile:open(w(Base++Other),p([]),{pile,id(Anchor)})),
    Fourth=(at(i(8,rock)))#{floor_z=>0.00000001},
    ?assertMatch({ok,_,[_,_,_,_]},yonder_pile:open(w(Base++Other++[Fourth]),p([]),{pile,id(Anchor)})),
    Underground=[I#{mine_cell=>9,floor_z=> -8.0}||I<-items(4)],
    ?assertMatch({error,_},yonder_pile:open(w(Underground),p([]),{pile,id(hd(Underground))})),
    ?assertMatch({ok,_,_},yonder_pile:open(w(Underground),(p([]))#{mine_cell=>9,floor_z=> -8.2},{pile,id(hd(Underground))})).

open_view_survives_anchor_removal_and_below_threshold_test()->
    Is=items(4),P=open(Is,p([])),Cid=maps:get(open_container,P),
    ?assertEqual({ok,tl(Is)},yonder_pile:source(w(tl(Is)),P,Cid)),
    Last=lists:last(Is),?assertEqual({ok,[Last]},yonder_pile:source(w([Last]),P,Cid)),
    {ok,Take}=yonder_pile:take(w([Last]),P,Cid,id(Last)),
    ?assertEqual([yonder_item:strip_world(Last)],maps:get(inventory,maps:get(player,Take))),
    ?assertEqual([{id(Last),Last}],maps:get(expected_ground,Take)),
    ?assertEqual({move,id(Last),ground,player},maps:get(move,Take)),
    ?assertEqual(none,yonder_pile:source(w([]),P,Cid)),
    ?assertMatch({error,_},yonder_pile:take(w(tl(Is)),P,Cid,id(hd(Is)))),
    Moved=(hd(Is))#{tile_x=>11},
    ?assertEqual({ok,tl(Is)},yonder_pile:source(w([Moved|tl(Is)]),P,Cid)),
    ?assertEqual(none,yonder_pile:source(w(Is),yonder_pile:clear(P),Cid)),
    ?assertEqual(none,yonder_pile:source(w(Is),P,Cid+1)).

eligibility_keeps_placed_objects_and_live_world_behaviour_visible_test()->
    Rock=at(i(1,rock)),
    Bad=[Rock#{fixed=>true},Rock#{vessel=>#{}},Rock#{animal=>#{}},Rock#{mining=>#{}},
        Rock#{crop=>#{}},Rock#{garden=>#{}},Rock#{edge=>{h,10,10}},Rock#{sections=>#{}},
        Rock#{construction=>#{}},Rock#{tiles=>[{10,10}]},Rock#{slot=>{surface,{10,10}}},Rock#{ship_local=>#{}},Rock#{ship_id=>2},
        Rock#{trap_edge=>{h,10,10}},Rock#{damage=>100},i(1,rock),
        (at(i(1,trap_jaw)))#{trap=>#{state=>armed}},(at(i(1,candle)))#{lit=>true},
        at(i(1,water)),at(i(1,felled_tree)),at(i(1,mine_section)),at(i(1,building_plan)),
        (at(i(1,table)))#{surface_items=>#{0=>i(2,bread)}},
        (at(i(1,campfire)))#{lit=>true},(at(i(1,furnace)))#{temperature=>21.0}],
    [?assertNot(yonder_pile:eligible(I))||I<-Bad],
    ?assert(yonder_pile:eligible(Rock)),?assertNot(yonder_pile:eligible(at(i(1,campfire)))),
    ?assertNot(yonder_pile:eligible((at(i(1,trap_jaw)))#{trap=>#{state=>spent}})),
    ?assertNot(yonder_pile:eligible((at(i(1,table)))#{surface_items=>#{}})),
    ?assertNot(yonder_pile:eligible((at(i(1,chest)))#{contents=>[i(2,rock)]})).

resource_round_trip_keeps_identity_metadata_and_condition_test()->
    Box=(i(90,plank))#{identity=>#{name=><<"Seasoned timber">>},damage=>12},
    Is=items(4),P0=open(Is,p([Box])),Cid=maps:get(open_container,P0),
    {ok,Drop}=yonder_pile:store(w(Is),P0,Cid,id(Box),epoch()),
    [{put,Placed}]=maps:get(ground,Drop),
    ?assertEqual(Box,yonder_item:strip_world(Placed)),
    ?assertEqual({10,10,0.5,0.5},{maps:get(tile_x,Placed),maps:get(tile_y,Placed),maps:get(ox,Placed),maps:get(oy,Placed)}),
    ?assertEqual({move,id(Box),player,ground},maps:get(move,Drop)),
    ?assertEqual([{id(Box),absent}],maps:get(expected_ground,Drop)),
    ?assertEqual([],maps:get(inventory,maps:get(player,Drop))),
    {ok,Take}=yonder_pile:take(w(Is++[Placed]),maps:get(player,Drop),Cid,id(Box)),
    ?assertEqual([Box],maps:get(inventory,maps:get(player,Take))).

decorations_do_not_create_or_join_resource_piles_test()->
    Decorations=[at(i(100+N,T))||{N,T}<-lists:zip(lists:seq(1,12),
        [table,rough_table,trestle_table,chair,candle,ceramic_vase,stone_owl,wooden_cup,
         chest,carved_hare,bouquet,flower])],
    Three=items(3),Four=items(4),K=yonder_pile:key(hd(Three)),
    ?assertEqual(Three,yonder_pile:members(w(Three++Decorations),K)),
    ?assertMatch({error,_},yonder_pile:open(w(Three++Decorations),p([]),{pile,id(hd(Three))})),
    W=w(Four++Decorations),P=open(Four,p([])),Cid=maps:get(open_container,P),
    ?assertEqual({ok,Four},yonder_pile:source(W,P,Cid)),
    lists:foreach(fun(I)->
        ?assertNot(yonder_pile:eligible(I)),
        ?assertMatch({error,_},yonder_pile:open(W,P,{pile,id(I)})),
        ?assertMatch({error,_},yonder_pile:take(W,P,Cid,id(I))),
        Carried=yonder_item:strip_world(I),
        {ok,Drop}=yonder_pile:store(w(Four),P#{inventory=>[Carried]},Cid,id(I),epoch()),
        [{put,Placed}]=maps:get(ground,Drop),
        ?assert(yonder_pile:eligible(Placed)),
        ?assertEqual(Carried,yonder_item:strip_world(Placed)),
        ?assertEqual({ok,Four++[Placed]},yonder_pile:source(w(Four++[Placed]),maps:get(player,Drop),Cid)),
        {ok,Take}=yonder_pile:take(w(Four++[Placed]),maps:get(player,Drop),Cid,id(I)),
        TakenPlayer=maps:get(player,Take),
        ?assertEqual([Carried],maps:get(inventory,TakenPlayer)),
        {ok,Redrop}=yonder_transfer:drop(TakenPlayer,id(I),{10,10,0.5,0.5},epoch()),
        [{put,Loose}]=maps:get(ground,Redrop),
        ?assertNot(yonder_pile:eligible(Loose)),
        ?assertEqual(Four,yonder_pile:members(w(Four++[Loose]),K))
    end,Decorations).

manual_pile_deposits_include_tools_clothing_documents_and_loaded_containers_test()->
    Objects=[i(90,metal_hammer),i(91,clothing_torso),i(92,book),
        (i(93,chest))#{contents=>[i(100,rock)],identity=>#{name=><<"Supplies">>}},
        (i(94,candle))#{lit=>true},(i(95,campfire))#{temperature=>90.0}],
    Is=items(4),P=open(Is,p(Objects)),Cid=maps:get(open_container,P),
    {Final,World}=lists:foldl(fun(I,{Player,World0})->
        {ok,Drop}=yonder_pile:store(World0,Player,Cid,id(I),epoch()),
        [{put,Placed}]=maps:get(ground,Drop),
        ?assert(yonder_pile:eligible(Placed)),
        ?assertEqual(I,maps:remove(decay_resume_ms,yonder_item:strip_world(Placed))),
        {maps:get(player,Drop),World0#{items=>(maps:get(items,World0))#{id(I)=>Placed}}}
    end,{P,w(Is)},Objects),
    ?assertEqual([],maps:get(inventory,Final)),
    {ok,Contents}=yonder_pile:source(World,Final,Cid),
    ?assertEqual([id(I)||I<-Is++Objects],[id(I)||I<-Contents]),
    lists:foreach(fun(I)->
        {ok,Take}=yonder_pile:take(World,Final,Cid,id(I)),
        [Taken]=maps:get(inventory,maps:get(player,Take)),
        ?assertEqual(I,maps:remove(decay_resume_ms,Taken))
    end,Objects).

bulk_resources_opt_in_and_unknown_types_stay_visible_test()->
    [?assert(yonder_pile:eligible(at(i(1,T))))||T<-[stick,shaft,log,plank,rock,sand,clay,
        iron_ore,metal,small_nail,fibre,wheat,wheat_seed,paper_pulp,scrap,leather_sheet]],
    [?assertNot(yonder_pile:eligible(at(i(1,T))))||T<-[crude_knife,metal_hammer,loom,
        fountain_pen,book,trade_contract,clothing_torso,oar,cut_flower,standing_mirror]],
    ?assertNot(yonder_pile:eligible((at(i(1,rock)))#{type=>future_decoration})).

store_uses_bound_tile_height_and_explicit_drag_identity_test()->
    Is=[I#{tile_x=>11,mine_cell=>9,floor_z=> -8.4321}||I<-items(4)],
    Chosen=i(90,stick),Other=i(91,rock),
    P0=(p([Other,Chosen]))#{selected=>0,mine_cell=>9,floor_z=> -8.2},
    P=open(Is,P0),Cid=maps:get(open_container,P),
    {ok,Drop}=yonder_pile:store(w(Is),P,Cid,id(Chosen),epoch()),
    [{put,Placed}]=maps:get(ground,Drop),
    ?assertEqual(Chosen,yonder_item:strip_world(Placed)),
    ?assertEqual(11,maps:get(tile_x,Placed)),?assertEqual(9,maps:get(mine_cell,Placed)),
    ?assertEqual(-8.4321,maps:get(floor_z,Placed)),
    ?assertEqual([Other],maps:get(inventory,maps:get(player,Drop))),
    ?assertEqual(P,maps:get(before,Drop)),
    ?assertEqual(-8.2,maps:get(floor_z,maps:get(player,Drop))).

range_life_ship_identity_and_membership_revalidate_test()->
    Is=items(4),I=i(90,stick),P=open(Is,p([I])),Cid=maps:get(open_container,P),
    Invalid=[P#{x=>30.0},P#{mine_cell=>9},P#{ship_id=>1},P#{pending_death=>true},P#{awaiting_respawn=>true}],
    lists:foreach(fun(Bad)->
        ?assertEqual(none,yonder_pile:source(w(Is),Bad,Cid)),
        ?assertMatch({error,_},yonder_pile:store(w(Is),Bad,Cid,id(I),epoch())),
        ?assertMatch({error,_},yonder_pile:take(w(Is),Bad,Cid,id(hd(Is))))
    end,Invalid),
    ?assertMatch({error,_},yonder_pile:store(w(Is),P,Cid,id(I)+1,epoch())),
    ?assertMatch({error,_},yonder_pile:take(w(Is++[(at(I))#{tile_x=>11}]),P,Cid,id(I))),
    Conflict=P#{inventory=>[yonder_item:strip_world(hd(Is))]},
    ?assertEqual({error,<<"Item identity conflict">>},yonder_pile:store(w(Is),Conflict,Cid,id(hd(Is)),epoch())),
    ?assertEqual({error,<<"Item identity conflict">>},yonder_pile:take(w(Is),Conflict,Cid,id(hd(Is)))),
    Water=i(92,water),?assertMatch({error,_},yonder_pile:store(w(Is),P#{inventory=>[Water]},Cid,id(Water),epoch())),
    Lifted=I#{garden_relocation=>#{}},
    ?assertEqual({error,<<"Use Replant lifted garden on a tile or edge">>},yonder_pile:store(w(Is),P#{inventory=>[Lifted]},Cid,id(I),epoch())).

large_piles_do_not_inherit_normal_container_sixty_row_limit_test()->
    Is=items(80),I=i(90,stick),P=open(Is,p([I])),Cid=maps:get(open_container,P),
    ?assertEqual({ok,Is},yonder_pile:source(w(Is),P,Cid)),
    {ok,Drop}=yonder_pile:store(w(Is),P,Cid,id(I),epoch()),
    [{put,Placed}]=maps:get(ground,Drop),
    ?assertMatch({ok,#{move:={move,_,ground,player}}},yonder_pile:take(w(Is++[Placed]),maps:get(player,Drop),Cid,id(Placed))).

view_state_is_ephemeral_and_other_container_bindings_clear_test()->
    Is=items(4),P=open(Is,(p([]))#{open_surface=>{1,2,3},open_surface_pose=>old}),
    ?assertNot(maps:is_key(open_surface,P)),?assertNot(maps:is_key(open_surface_pose,P)),
    Stored=binary_to_term(yonder_transfer_pg:player_snapshot_payload(P),[safe]),
    ?assertNot(maps:is_key(open_pile,Stored)),?assertNot(maps:is_key(open_container,Stored)).

membership_uses_authoritative_chunk_index_and_ignores_stale_entries_test()->
    Is=items(4),W=(w(Is))#{items_by_chunk=>#{{0,0}=>maps:from_list([{id(I),true}||I<-Is]++[{999,true}])}},
    ?assertEqual(Is,yonder_pile:members(W,yonder_pile:key(hd(Is)))),
    ?assertEqual([],yonder_pile:members(W#{items_by_chunk=>#{}},yonder_pile:key(hd(Is)))),
    ?assertEqual([],yonder_pile:members(W,none)).

transfers_persist_real_roots_without_a_synthetic_container_row_test()->
    Is=items(4),Box=i(90,chair),
    P=open(Is,p([Box])),Cid=maps:get(open_container,P),Actor=maps:get(entity_id,P),
    Rows=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        id(Box)=>row(id(Box),item,Actor,yonder_transfer_pg:item_payload(Box))},
    {ok,Drop}=yonder_pile:store(w(Is),P,Cid,id(Box),epoch()),
    {ok,{mutate,_,_,_,_,_,Expected,Writes,_}}=request(Drop,Rows),
    ?assertEqual(lists:sort([Actor,id(Box)]),lists:sort([Id||{Id,_,_}<-Expected])),
    ?assertEqual(lists:sort([Actor,id(Box)]),lists:sort([maps:get(id,R)||{put,R}<-Writes])),
    Updated=lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R} end,Rows,Writes),
    ?assertEqual(null,maps:get(container_id,maps:get(id(Box),Updated))),
    #{item:=Persisted}=binary_to_term(maps:get(payload,maps:get(id(Box),Updated)),[safe]),
    ?assertEqual(yonder_pile:key(hd(Is)),maps:get(pile_key,Persisted)),
    ?assertNot(maps:is_key(Cid,Updated)),
    [{put,Placed}]=maps:get(ground,Drop),
    {ok,Take}=yonder_pile:take(w(Is++[Placed]),maps:get(player,Drop),Cid,id(Box)),
    {ok,{mutate,_,_,_,_,_,_,TakenWrites,_}}=request(Take,Updated),
    [TakenRow]=[R||{put,#{id:=Id}=R}<-TakenWrites,Id=:=id(Box)],
    ?assertEqual(Actor,maps:get(container_id,TakenRow)),
    #{item:=TakenPayload}=binary_to_term(maps:get(payload,TakenRow),[safe]),
    ?assertNot(maps:is_key(pile_key,TakenPayload)).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_transfer_pg:request(<<"world">>,1,<<"pile-transfer">>,
    crypto:hash(sha256,<<"pile-transfer">>),Plan,Rows).

ground_pile_flag_survives_spawn_and_snapshot_framing_test()->
    Loose=at(i(1,stick)),Named=Loose#{identity=>#{name=><<"Trail marker">>}},
    Fixed=(at(i(2,rock)))#{fixed=>true},
    lists:foreach(fun({Item,Expected})->
        <<_:32/little,108:16/little,_Ground:31/binary,_Location:17/binary,Count:16/little,_/binary>>=
            yonder_proto:encode({item_spawned,Item}),
        ?assertEqual(Expected,Count band 16#c000)
    end,[{Loose,16#4000},{Named,16#c000},{Fixed,0},
         {at(i(3,table)),0},{at(i(4,ceramic_vase)),0},{at(i(5,chest)),0}]),
    Chunk=#{x=>0,y=>0,tw=>1,th=>1,corners=>lists:duplicate(4,{10,dirt}),walls=>[],items=>[Named,Fixed],trees=>[]},
    {ok,[{chunk_data,Decoded}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({chunk_data,Chunk})),
    [First,Second]=maps:get(items,Decoded),
    ?assertEqual([id(Loose),id(Fixed)],[id(First),id(Second)]),
    ?assertEqual(yonder_item:display_name(Named),maps:get(display_name,First)),
    {ok,[{object_page,7,0,1,Page}],<<>>}=yonder_proto:decode_frames(
        yonder_proto:encode({object_page,7,0,1,maps:without([tw,th,corners],Chunk)})),
    ?assertEqual(maps:get(items,Decoded),maps:get(items,Page)).

pile_target_and_virtual_container_wire_roundtrip_test()->
    Is=items(80),P=open(Is,p([])),Cid=maps:get(open_container,P),Id=id(hd(Is)),Target={14,0,0,0,Id},
    ?assertEqual({pile,Id},yonder_context:decode_target(Target)),
    Query={context_query,123,Target},
    ?assertEqual({ok,[Query],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Query))),
    lists:foreach(fun(Command)->
        ?assert(yonder_proto:durable_command(Command)),
        Envelope={command,<<9:128>>,77,Command},
        ?assertEqual({ok,[Envelope],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Envelope)))
    end,[{context_act,6,Target},{container_command,1,Cid,Id},{container_command,2,Cid,Id}]),
    Close={container_command,0,Cid,0},
    ?assertNot(yonder_proto:durable_command(Close)),
    ?assertEqual({ok,[Close],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Close))),
    {ok,[{container,Cid,<<"Pile of items">>,Contents}],<<>>}=yonder_proto:decode_frames(
        yonder_proto:encode({container,Cid,<<"Pile of items">>,Is})),
    ?assertEqual([id(I)||I<-Is],[id(I)||I<-Contents]).
