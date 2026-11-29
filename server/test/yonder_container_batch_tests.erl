-module(yonder_container_batch_tests).
-include_lib("eunit/include/eunit.hrl").

epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,70.0))#{last_decay_ms=>epoch()}.
id(I)->maps:get(id,I).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
p(Is)->(yonder_player:new(<<"batch">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{id(I),I}||I<-Is])}.
root(Plan,Id)->hd([I||{put,I}<-maps:get(ground,Plan),id(I)=:=Id]).
inv(Plan)->maps:get(inventory,maps:get(player,Plan)).

store_and_take_selection_in_one_plan_test()->
    C=at(i(1,chest)),A=i(2,rock),B=(i(3,stick))#{damage=>7,identity=>#{name=><<"Twig">>}},
    P=(p([A,B]))#{selected=>0,open_container=>id(C)},
    {ok,Store}=yonder_container_batch:plan(w([C]),P,0,id(C),[id(B),id(A)],epoch()),
    Loaded=root(Store,id(C)),
    ?assertEqual([B,A],yonder_item:contents(Loaded)),?assertEqual([],inv(Store)),
    ?assertEqual(none,maps:get(selected,maps:get(player,Store))),
    ?assertEqual([{id(C),C}],maps:get(expected_ground,Store)),
    ?assertEqual(1,length(maps:get(ground,Store))),
    ?assertEqual(1,length([E||{container,_,_}=E<-maps:get(events,Store)])),
    ?assertEqual(1,length([M||{inventory,_}=M<-maps:get(messages,Store)])),
    {ok,Take}=yonder_container_batch:plan(w([Loaded]),maps:get(player,Store),id(C),0,[id(B),id(A)],epoch()),
    ?assertEqual([B,A],inv(Take)),?assertEqual([],yonder_item:contents(root(Take,id(C)))),
    ?assertEqual([{id(C),Loaded}],maps:get(expected_ground,Take)),
    ?assertEqual(P,maps:get(before,Store)).

direct_external_to_closed_carried_container_test()->
    A=i(3,stick),B=i(4,rock),C=at((i(1,chest))#{contents=>[A,B]}),Bag=i(2,chest),
    P=(p([Bag]))#{open_container=>id(C)},
    {ok,Plan}=yonder_container_batch:plan(w([C]),P,id(C),id(Bag),[id(A),id(B)],epoch()),
    [Loaded]=inv(Plan),?assertEqual([A,B],yonder_item:contents(Loaded)),
    ?assertEqual([],yonder_item:contents(root(Plan,id(C)))),
    ?assertEqual(2,length(maps:get(moves,Plan))),
    ?assertEqual([{id(C),C}],maps:get(expected_ground,Plan)).

selection_rejected_atomically_on_missing_item_or_capacity_test()->
    C=at((i(1,chest))#{contents=>[i(N,stick)||N<-lists:seq(10,68)]}),
    A=i(2,rock),B=i(3,rock),P=(p([A,B]))#{open_container=>id(C)},
    ?assertEqual({error,<<"Containers hold at most 60 items">>},
        yonder_container_batch:plan(w([C]),P,0,id(C),[id(A),id(B)],epoch())),
    ?assertEqual({error,<<"No such inventory item">>},
        yonder_container_batch:plan(w([C]),P,0,id(C),[id(A),999],epoch())),
    ?assertEqual([A,B],maps:get(inventory,P)),
    ?assertEqual(59,length(yonder_item:contents(C))),
    ?assertMatch({error,_},yonder_container_batch:plan(w([C]),P,0,id(C),[id(A),id(A)],epoch())),
    ?assertMatch({error,_},yonder_container_batch:plan(w([C]),P,id(C),id(C),[id(A)],epoch())).

permission_reach_lock_and_fluid_rules_test()->
    A=i(2,rock),C=at((i(1,chest))#{contents=>[A]}),P=p([]),
    ?assertMatch({error,_},yonder_container_batch:plan(w([C]),P,id(C),0,[id(A)],epoch())),
    Open=P#{open_container=>id(C)},
    ?assertEqual({error,<<"Too far away">>},
        yonder_container_batch:plan(w([C]),Open#{x=>30.0},id(C),0,[id(A)],epoch())),
    Locked=C#{fitted_lock=>(i(5,lock))#{lock_id=>7}},
    ?assertEqual({error,<<"You need a matching key">>},
        yonder_container_batch:plan(w([Locked]),Open,id(C),0,[id(A)],epoch())),
    Water=i(3,water),Wet=C#{contents=>[A,Water]},
    ?assertEqual({error,<<"Water must stay in a container">>},
        yonder_container_batch:plan(w([Wet]),Open,id(C),0,[id(A),id(Water)],epoch())),
    ?assertMatch({error,_},yonder_container_batch:plan(w([C]),p([A]),0,id(C),[id(A)],epoch())),
    Bag=i(4,chest),?assertMatch({ok,_},yonder_container_batch:plan(w([]),p([Bag,A]),0,id(Bag),[id(A)],epoch())).

full_sixty_selection_is_one_bounded_transaction_test()->
    Items=[i(N,stick)||N<-lists:seq(10,69)],C=at(i(1,chest)),P=(p(Items))#{open_container=>id(C)},
    {ok,Plan}=yonder_container_batch:plan(w([C]),P,0,id(C),[id(I)||I<-Items],epoch()),
    Rows=rows(P,[C]),{ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows),
    ?assertEqual(62,length(Locks)),?assertEqual(62,length(Writes)),
    ?assertEqual(62,length(lists:usort([Id||{Id,_,_}<-Locks]))),
    ?assert(lists:all(fun(I)->[R]=[R||{put,#{id:=Id}=R}<-Writes,Id=:=id(I)],
        maps:get(container_id,R)=:=id(C) end,Items)),
    ?assertNot(lists:any(fun({delete,_})->true;(_)->false end,Writes)),
    ?assertMatch({error,_},yonder_container_batch:plan(w([C]),P,0,id(C),lists:seq(1,61),epoch())).

projection_moves_directly_between_containers_and_preserves_theft_test()->
    A=i(3,silver_coin),B=i(4,rock),C=at((i(1,chest))#{contents=>[A,B],beneficiary=>456}),Bag=i(2,chest),
    P=(p([Bag]))#{open_container=>id(C)},
    {ok,Plan}=yonder_container_batch:plan(w([C]),P,id(C),id(Bag),[id(A),id(B)],epoch()),
    {ok,Q={mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,rows(P,[C])),
    ?assertEqual(5,length(Locks)),?assertEqual(5,length(Writes)),
    [Moved]=[R||{put,#{id:=Id}=R}<-Writes,Id=:=id(A)],
    ?assertEqual(id(Bag),maps:get(container_id,Moved)),
    {ok,{mutate,_,_,_,_,_,_,Decorated,_}}=yonder_civic_actions:decorate({ok,Q},Plan),
    [{civic,Effects}]=[E||{civic,_}=E<-Decorated],
    ?assert(lists:member({take,id(A),{10,10},456},Effects)),
    ?assert(lists:member({take,id(B),{10,10},456},Effects)),
    Stale=rows(P,[C#{contents=>[A]}]),?assertMatch({error,_},request(Plan,Stale)).

pile_batch_removes_anchor_then_remaining_members_test()->
    Is=[at(i(N,rock))||N<-lists:seq(1,4)],W0=w(Is),
    W=W0#{pile_index=>yonder_pile_index:new(maps:get(items,W0)),
        items_by_chunk=>#{{0,0}=>maps:from_list([{id(I),true}||I<-Is])}},
    {ok,P,_}=yonder_pile:open(W,p([]),{pile,id(hd(Is))}),Cid=maps:get(open_container,P),
    %% A cached pile index must not restore members removed by earlier steps.
    {ok,Plan}=yonder_container_batch:plan(W,P,Cid,0,[id(I)||I<-Is],epoch()),
    ?assertEqual([yonder_item:strip_world(I)||I<-Is],inv(Plan)),
    ?assertEqual(4,length(maps:get(ground,Plan))),
    ?assertEqual(4,length(maps:get(expected_ground,Plan))),
    ?assertMatch({ok,_},request(Plan,rows(P,Is))).

pile_batch_accepts_finished_items_and_preserves_loaded_container_children_test()->
    Is=[at(i(N,rock))||N<-lists:seq(1,4)],
    Objects=[i(10,metal_hammer),i(11,chair),(i(12,chest))#{contents=>[i(13,shaft)]}],
    W0=w(Is),W=W0#{pile_index=>yonder_pile_index:new(maps:get(items,W0))},
    {ok,P,_}=yonder_pile:open(W,p(Objects),{pile,id(hd(Is))}),Cid=maps:get(open_container,P),
    {ok,Plan}=yonder_container_batch:plan(W,P,0,Cid,[id(I)||I<-Objects],epoch()),
    ?assertEqual([],inv(Plan)),
    Placed=[I||{put,I}<-maps:get(ground,Plan)],
    ?assertEqual([id(I)||I<-Objects],[id(I)||I<-Placed]),
    [?assert(yonder_pile:eligible(I))||I<-Placed],
    ?assertEqual([i(13,shaft)],yonder_item:contents(root(Plan,id(i(12,chest))))),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,Is)),
    [?assertEqual(null,maps:get(container_id,R))||{put,#{id:=Id}=R}<-Writes,
        lists:member(Id,[id(I)||I<-Objects])],
    NewItems=maps:merge(maps:get(items,W),maps:from_list([{id(I),I}||I<-Placed])),
    Updated=W#{items=>NewItems,pile_index=>yonder_pile_index:new(NewItems)},
    {ok,Take}=yonder_container_batch:plan(Updated,maps:get(player,Plan),Cid,0,[id(I)||I<-Objects],epoch()),
    ?assertEqual(Objects,[maps:remove(decay_resume_ms,I)||I<-inv(Take)]).

displayed_container_batch_preserves_original_host_precondition_test()->
    A=i(4,bread),B=i(5,bread),C=i(3,reed_table_basket),
    H=at((i(2,table))#{surface_items=>#{1=>C}}),W=w([H]),
    {ok,P,_}=yonder_surface_container:open(W,p([A,B]),{surface_item,id(H),1,id(C)},epoch()),
    {ok,Plan}=yonder_container_batch:plan(W,P,0,id(C),[id(A),id(B)],epoch()),
    ?assertEqual([{id(H),H}],maps:get(expected_ground,Plan)),
    ?assertEqual([{id(H),H}],maps:get(read_ground,Plan)),
    Loaded=maps:get(1,maps:get(surface_items,root(Plan,id(H)))),
    ?assertEqual([A,B],yonder_item:contents(Loaded)),
    ?assertMatch({ok,_},request(Plan,rows(P,[H]))),
    Full=(root(Plan,id(H)))#{beneficiary=>456},
    {ok,Take}=yonder_container_batch:plan(w([Full]),maps:get(player,Plan),id(C),0,[id(A),id(B)],epoch()),
    {ok,Q}=request(Take,rows(maps:get(player,Plan),[Full])),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=yonder_civic_actions:decorate({ok,Q},Take),
    [{civic,Effects}]=[E||{civic,_}=E<-Writes],
    ?assert(lists:member({take,id(A),{10,10},456},Effects)),
    ?assert(lists:member({take,id(B),{10,10},456},Effects)).

ship_hold_batch_preserves_stored_root_and_capacity_test()->
    Sid=id(i(1,rowboat)),Hid=id(i(2,ship_hold)),
    Base=yonder_vessel:new(Sid,rowboat,{42.0,42.0},0.0,epoch()),V=maps:get(vessel,Base),
    Hold=(i(2,ship_hold))#{contents=>[],fixed=>true,hold_capacity=>20,ship_id=>Sid},
    Stored=Base#{vessel=>V#{launched=>true,remaining=>[],holds=>[Hid]},contents=>[Hold]},
    Live=Stored#{vessel=>(maps:get(vessel,Stored))#{x=>42.25}},
    A=i(3,rock),B=i(4,stick),P=(p([A,B]))#{open_container=>Hid},
    W=(w([Live]))#{stored_items=>#{Sid=>Stored}},
    {ok,Load}=yonder_container_batch:plan(W,P,0,Hid,[id(A),id(B)],epoch()),
    Loaded=root(Load,Sid),{ok,LoadedHold}=yonder_item:content_by_id(Loaded,Hid),
    ?assertEqual([id(A),id(B)],[id(I)||I<-yonder_item:contents(LoadedHold)]),
    ?assertEqual([{Sid,Stored}],maps:get(expected_ground,Load)),
    ?assertEqual(42.25,maps:get(x,maps:get(vessel,Loaded))),
    ?assertEqual(yonder_item:weight(A)+yonder_item:weight(B),yonder_vessel:cargo_weight(Loaded)),
    ?assert(maps:get(vessel_action,Load)),
    ?assertMatch({ok,_},request(Load,rows(P,[Stored]))),
    Stale=Stored#{damage=>1},?assertMatch({error,_},request(Load,rows(P,[Stale]))),
    {ok,Take}=yonder_container_batch:plan(w([Loaded]),maps:get(player,Load),Hid,0,[id(A),id(B)],epoch()),
    ?assertEqual([id(A),id(B)],[id(I)||I<-inv(Take)]),
    ?assertEqual(0.0,yonder_vessel:cargo_weight(root(Take,Sid))),
    ?assertEqual([{Sid,Loaded}],maps:get(expected_ground,Take)),
    ?assertMatch({ok,_},request(Take,rows(maps:get(player,Load),[Loaded]))),
    Full=Stored#{contents=>[Hold#{hold_capacity=>1}]},
    ?assertEqual({error,<<"This hold is full">>},
        yonder_container_batch:plan(w([Full]),P,0,Hid,[id(A),id(B)],epoch())),
    Locked=Live#{fitted_lock=>(i(5,lock))#{lock_id=>7}},
    ?assertMatch({error,_},yonder_container_batch:plan(w([Locked]),P,0,Hid,[id(A)],epoch())),
    ?assertMatch({error,_},yonder_container_batch:plan(w([Loaded]),P#{x=>30.0},Hid,0,[id(A)],epoch())).

ship_deck_batch_takes_only_loose_items_test()->
    Sid=id(i(1,rowboat)),Base=yonder_vessel:new(Sid,rowboat,{42.0,42.0},0.0,epoch()),
    V=maps:get(vessel,Base),Pose=#{x=>0.0,y=>0.0,z=>1.0,slot=>0},
    Items=[(i(N,rock))#{ship_id=>Sid,ship_local=>Pose}||N<-[3,4]],
    Hold=(i(2,ship_hold))#{contents=>[],fixed=>true,hold_capacity=>20,ship_id=>Sid},
    Ship=yonder_vessel_cargo:refresh(Base#{vessel=>V#{launched=>true,remaining=>[],
        holds=>[id(Hold)],loose=>maps:from_list([{id(I),Pose}||I<-Items])},contents=>[Hold|Items]}),
    P=(p([]))#{open_container=>Sid},
    {ok,Plan}=yonder_container_batch:plan(w([Ship]),P,Sid,0,[id(I)||I<-Items],epoch()),
    ?assertEqual([id(I)||I<-Items],[id(I)||I<-inv(Plan)]),
    ?assert(lists:all(fun(I)->not maps:is_key(ship_id,I) andalso not maps:is_key(ship_local,I) end,inv(Plan))),
    Next=root(Plan,Sid),?assertEqual([Hold],yonder_item:contents(Next)),
    ?assertEqual(#{},maps:get(loose,maps:get(vessel,Next))),
    ?assertEqual(0.0,yonder_vessel:cargo_weight(Next)),
    ?assertMatch({ok,_},request(Plan,rows(P,[Ship]))),
    ?assertEqual({error,<<"Use Unload animal for an occupied animal berth">>},
        yonder_container_batch:plan(w([Ship]),P,Sid,0,[id(hd(Items)),id(Hold)],epoch())).

sixty_item_ship_hold_to_carried_container_includes_civic_effects_test()->
    Sid=id(i(1,rowboat)),Hid=id(i(2,ship_hold)),
    Items=[i(N,stick)||N<-lists:seq(10,69)],Bag=i(3,chest),
    Base=yonder_vessel:new(Sid,rowboat,{42.0,42.0},0.0,epoch()),V=maps:get(vessel,Base),
    Hold=(i(2,ship_hold))#{contents=>Items,fixed=>true,hold_capacity=>60,ship_id=>Sid},
    Ship=Base#{vessel=>V#{launched=>true,remaining=>[],holds=>[Hid]},contents=>[Hold],beneficiary=>456},
    P=(p([Bag]))#{open_container=>Hid},
    {ok,Plan}=yonder_container_batch:plan(w([Ship]),P,Hid,id(Bag),[id(I)||I<-Items],epoch()),
    {ok,Q={mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,rows(P,[Ship])),
    ?assertEqual(64,length(Locks)),?assertEqual(64,length(Writes)),
    {ok,Decorated}=yonder_civic_actions:decorate({ok,Q},Plan),
    ?assert(yonder_pg:valid_request(Decorated)),
    ?assert(erlang:external_size(Decorated)=<131072),
    Changes=element(8,Decorated),?assertEqual(65,length(Changes)),
    [{civic,Effects}]=[E||{civic,_}=E<-Changes],
    ?assertEqual(61,length(Effects)),
    ?assertEqual(lists:sort([id(I)||I<-Items]),lists:sort([Id||{take,Id,{10,10},456}<-Effects])),
    [Loaded]=inv(Plan),?assertEqual([id(I)||I<-Items],[id(I)||I<-yonder_item:contents(Loaded)]),
    %% The metadata allowance cannot admit an extra physical row or lock.
    ?assertNot(yonder_pg:valid_request(setelement(7,Decorated,[{999,1,1}|Locks]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Decorated,[{delete,999}|Changes]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Q,[{delete,999}|Writes]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Decorated,[{civic,[]}|Changes]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Q,[{civic,[]},{civic,[]}]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Q,[{civic,not_a_list}]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Q,[{civic,[],unexpected}]))),
    ?assertNot(yonder_pg:valid_request(setelement(8,Q,[{civic,lists:duplicate(65,{activity})}]))),
    ?assert(yonder_pg:valid_request(setelement(8,Q,Writes++[{civic,lists:duplicate(64,{activity})}]))).

batch_protocol_roundtrip_and_malformed_limits_test()->
    Msg={container_transfer,0,55,lists:seq(1,60)},
    ?assert(yonder_proto:durable_command(Msg)),
    ?assertMatch({ok,[{command,_,_,Msg}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Msg))),
    lists:foreach(fun(Body)->?assertEqual({error,bad_msg},yonder_proto:decode_frames(frame(Body))) end,[
        <<26:16/little,0:64/little,1:64/little,0:16/little>>,
        <<26:16/little,0:64/little,1:64/little,61:16/little,(<< <<N:64/little>>||N<-lists:seq(1,61)>>)/binary>>,
        <<26:16/little,0:64/little,1:64/little,2:16/little,3:64/little>>,
        <<26:16/little,0:64/little,1:64/little,2:16/little,3:64/little,3:64/little>>,
        <<26:16/little,1:64/little,1:64/little,1:16/little,3:64/little>>,
        <<26:16/little,0:64/little,1:64/little,1:16/little,0:64/little>>]).

frame(B)-><<(byte_size(B)):32/little,B/binary>>.
rows(P,Ground)->Actor=maps:get(entity_id,P),
    Base=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))},
    lists:foldl(fun(I,Acc)->tree(I,null,Acc) end,
        lists:foldl(fun(I,Acc)->tree(I,Actor,Acc) end,Base,maps:get(inventory,P)),Ground).
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
tree(I,Parent,Rows)->Id=id(I),lists:foldl(fun(C,A)->tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_economy_pg:request(<<"world">>,1,<<"batch">>,crypto:hash(sha256,<<"batch">>),Plan,Rows,#{}).
