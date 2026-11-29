-module(yonder_drop_tests).
-include_lib("eunit/include/eunit.hrl").

ten_soil_stacks_one_transaction_test()->
    Items=[item(N,dirt,20.0)||N<-lists:seq(1,10)],P=player(Items),
    {ok,Plan}=plan(P,ids(Items)),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertEqual([{{10,10},{80,grass,20},{90,dirt,20}}],maps:get(terrain,Plan)),
    ?assertEqual([],maps:get(ground,Plan)),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,rows(P)),
    ?assertEqual(11,length(Locks)),
    ?assertEqual(10,length([Id||{delete,Id}<-Writes])),
    ?assertEqual(1,length([T||{terrain,_,_,_,_}=T<-Writes])),
    ?assertEqual(1,length([R||{put,#{kind:=player}=R}<-Writes])),
    ?assertEqual(1,length([M||{inventory,_}=M<-maps:get(messages,Plan)])),
    %% A stale identity rejects the combined projection before any writes.
    First=hd(ids(Items)),OldRows=rows(P),Row=maps:get(First,OldRows),
    Bad=Row#{container_id=>null},
    ?assertMatch({error,_},request(Plan,OldRows#{First=>Bad})).

mixed_drops_preserve_leftovers_and_identity_test()->
    Soil=item(1,dirt,45.0),Rock=item(2,rock,2.0),Sand=item(3,sand,20.0),P=player([Soil,Rock,Sand]),
    {ok,Plan}=plan(P,ids([Soil,Rock,Sand])),
    [Left]=maps:get(inventory,maps:get(player,Plan)),
    ?assertEqual(Soil#{weight=>5.0},Left),
    ?assertEqual([{{10,10},{80,grass,20},{83,sand,20}}],maps:get(terrain,Plan)),
    [{put,Dropped}]=maps:get(ground,Plan),
    ?assertEqual(maps:get(id,Rock),maps:get(id,Dropped)),
    ?assertEqual(2.0,yonder_item:weight(Dropped)),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P)),
    ?assertEqual(1,length([T||{terrain,_,_,_,_}=T<-Writes])),
    ?assertEqual(1,length([R||{put,#{kind:=item,container_id:=null}=R}<-Writes])).

batch_validation_is_all_or_nothing_test()->
    Items=[item(1,rock,1.0),item(2,dirt,20.0)],P=player(Items),[A,B]=ids(Items),
    [?assertMatch({error,_},plan(P,Ids))||Ids<-[[],[A,A],[A,999],lists:seq(1,61)]],
    Bad=P#{inventory=>[hd(Items),(lists:nth(2,Items))#{garden_relocation=>#{}}]},
    ?assertMatch({error,_},plan(Bad,[A,B])),
    ?assertEqual(Items,maps:get(inventory,P)).

pile_keeps_whole_resources_without_changing_terrain_test()->
    Items=[item(1,dirt,45.0),item(2,sand,20.0),item(3,peat,60.0),item(4,rock,2.0)],P=player(Items),
    {ok,Plan}=pile(P,ids(Items)),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertEqual([],maps:get(terrain,Plan)),
    Ground=[I||{put,I}<-maps:get(ground,Plan)],
    ?assertEqual(lists:sort(ids(Items)),lists:sort(ids(Ground))),
    [begin D=hd([I||I<-Ground,maps:get(id,I)=:=maps:get(id,Old)]),
        ?assertEqual(yonder_item:weight(Old),yonder_item:weight(D)),
        ?assertEqual(maps:get(quality,Old),maps:get(quality,D)),
        ?assertEqual({10,10},{maps:get(tile_x,D),maps:get(tile_y,D)}) end||Old<-Items],
    %% The existing pile view can open all dropped resources without a new owner.
    W=(world())#{items=>maps:from_list([{maps:get(id,I),I}||I<-Ground])},
    ?assertEqual(4,length(yonder_pile:members(W,yonder_pile:key(hd(Ground))))),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P)),
    ?assertEqual([], [T||{terrain,_,_,_,_}=T<-Writes]),
    ?assertEqual(4,length([R||{put,#{kind:=item,container_id:=null}=R}<-Writes])),
    First=hd(ids(Items)),OldRows=rows(P),Row=maps:get(First,OldRows),
    ?assertMatch({error,_},request(Plan,OldRows#{First=>Row#{container_id=>null}})).

pile_validation_is_all_or_nothing_test()->
    Items=[item(1,dirt,20.0),item(2,sand,20.0)],P=player(Items),[A,B]=ids(Items),
    [?assertMatch({error,_},pile(P,Ids))||Ids<-[[],[A,A],[A,999],lists:seq(1,61)]],
    Bad=P#{inventory=>[hd(Items),(lists:nth(2,Items))#{garden_relocation=>#{}}]},
    ?assertMatch({error,_},pile(Bad,[A,B])).

pile_action_only_offered_for_land_fill_resources_test()->
    [begin I=item(1,Type,20.0),P=player([I]),Actions=yonder_context:actions(world(),P,{inv,maps:get(id,I)}),
        ?assertEqual(yonder_map:fillable(Type),lists:member({31,<<"Drop as pile">>},Actions)),
        ?assert(lists:keymember(2,1,Actions))
    end||Type<-[dirt,sand,peat,rock,clay,log]],
    ?assertEqual(0,yonder_context:duration_ms(31)).

height_cap_and_small_piles_follow_single_drop_rules_test()->
    Items=[item(1,dirt,5.0),item(2,dirt,20.0)],P=player(Items),
    W=(world())#{corners=>#{{10,10}=>{100000,dirt,20}}},
    {ok,Plan}=yonder_drop:plan(W,P,ids(Items),{10,10,0.1,0.1},2000,fun()->error(unexpected_allocation) end),
    ?assertEqual([],maps:get(terrain,Plan)),?assertEqual(2,length(maps:get(ground,Plan))),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))).

batch_wire_is_one_durable_command_test()->
    Ids=ids([item(N,dirt,20.0)||N<-lists:seq(1,10)]),Cmd= <<0:128>>,
    Wire=yonder_proto:encode_client({command,Cmd,7,{drop_items,Ids}}),
    ?assertEqual({ok,[{command,Cmd,7,{drop_items,Ids}}],<<>>},yonder_proto:decode_frames(Wire)),
    [?assertEqual({error,bad_msg},yonder_proto:decode_frames(<<(byte_size(B)+2):32/little,6:16/little,B/binary>>))
        ||B<-[<<0:16/little>>,<<61:16/little,0:3904>>,<<2:16/little,1:64/little>>]].

pile_wire_is_one_durable_command_test()->
    Ids=ids([item(N,dirt,20.0)||N<-lists:seq(1,60)]),Cmd= <<0:128>>,
    Wire=yonder_proto:encode_client({command,Cmd,7,{drop_pile,Ids}}),
    ?assertEqual({ok,[{command,Cmd,7,{drop_pile,Ids}}],<<>>},yonder_proto:decode_frames(Wire)),
    [?assertEqual({error,bad_msg},yonder_proto:decode_frames(<<(byte_size(B)+2):32/little,28:16/little,B/binary>>))
        ||B<-[<<0:16/little>>,<<61:16/little,0:3904>>,<<2:16/little,1:64/little>>]].

item(N,T,Kg)->(yonder_item:new(yonder_identity:entity(item,N),T,50.0,Kg))#{last_decay_ms=>1000}.
ids(Items)->[maps:get(id,I)||I<-Items].
player(Items)->(yonder_player:new(<<"dropper">>,{10.1,10.1}))#{entity_id=>yonder_identity:entity(player,1),id=>1,inventory=>Items,selected=>0}.
world()->#{width=>32,height=>32,items=>#{},corners=>#{{10,10}=>{80,grass,20}}}.
plan(P,Ids)->yonder_drop:plan(world(),P,Ids,{10,10,0.1,0.1},2000,fun()->error(unexpected_allocation) end).
pile(P,Ids)->yonder_drop:plan(world(),P,Ids,{10,10,0.1,0.1},2000,fun()->error(unexpected_allocation) end,pile).
rows(P)->A=maps:get(entity_id,P),maps:from_list([{A,row(A,player,null,yonder_transfer_pg:player_payload(P))}|
    [{maps:get(id,I),row(maps:get(id,I),item,A,yonder_transfer_pg:item_payload(I))}||I<-maps:get(inventory,P)]]).
row(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,revision=>1,
    owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false}.
request(Plan,Rows)->
    C=#{width=>33,height=>33,snapshot=>binary:copy(<<80:32/little-signed,0,20:32/little-signed>>,33*33),overlays=>[],revision=>1},
    yonder_economy_pg:request(<<"world">>,1,<<"operation">>,crypto:hash(sha256,<<"drop">>),Plan,Rows,
        #{width=>32,height=>32,chunks=>#{{0,0}=>C}}).
