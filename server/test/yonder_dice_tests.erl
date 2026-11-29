-module(yonder_dice_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
p(Is)->(yonder_player:new(<<"roller">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none,
    locomotion=>#{z=>1.0}}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
plan(W,P,T,Now,Roll)->yonder_expansion:plan(W,P,1920,T,Now,
    fun()->error(unexpected_die_allocation) end,Roll).
carried(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.

validation_does_not_roll_and_action_is_exactly_one_second_test()->
    Die=i(2,carved_die),Id=maps:get(id,Die),P=p([Die]),
    rand:seed(exsplus,{21,34,55}),Seed=rand:export_seed(),
    {ok,Plan}=plan(w([]),P,{inv,Id},now_ms(),validate),
    ?assertEqual(Seed,rand:export_seed()),?assertEqual(P,maps:get(player,Plan)),
    ?assertEqual([],maps:get(messages,Plan)),?assertEqual([],maps:get(ground,Plan)),
    ?assertNot(maps:is_key(die_roll_event,Plan)),
    C=maps:get(condition,P),
    [?assertEqual(1000,yonder_context:duration_ms(1920,P#{condition=>C#{stamina=>S}}))||S<-[0.0,5.0,100.0]],
    ?assertEqual(0.0,yonder_condition:stamina_cost(1920)),
    ?assertEqual(0.0,yonder_condition:stamina_drain_rate(1920)),
    ?assertEqual(none,yonder_catalogue:recipe(1920)).

carried_roll_changes_only_persisted_result_and_shares_actor_text_test()->
    Now=now_ms(),Die=(i(2,carved_die))#{last_decay_ms=>Now},Id=maps:get(id,Die),P=p([Die]),
    {ok,Plan}=plan(w([]),P,{inv,Id},Now,roll),Out=carried(Plan,Id),
    #{value:=N,roller:=1,name:=<<"roller">>,at:=Now}=maps:get(die_roll,Out),
    ?assert(N>=1 andalso N=<6),
    ?assertEqual(maps:without([inventory],P),maps:without([inventory],maps:get(player,Plan))),
    ?assertEqual(Die,maps:remove(die_roll,Out)),
    [Text]=[T||{log,T}<-maps:get(messages,Plan)],
    ?assertEqual(iolist_to_binary(["roller rolls the die: ",integer_to_binary(N),"."]),Text),
    ?assertEqual(#{actor=>1,text=>Text,origin=>#{x=>10.5,y=>10.5,z=>1.0,mine_cell=>0,ship_id=>0}},
        maps:get(die_roll_event,Plan)),
    ?assertEqual([],maps:get(ground,Plan)),?assertEqual([],maps:get(events,Plan)),
    #{item:=Saved}=binary_to_term(yonder_transfer_pg:item_payload(Out),[safe]),
    ?assertEqual(maps:get(die_roll,Out),maps:get(die_roll,Saved)),
    ?assertNotEqual(nomatch,binary:match(iolist_to_binary(yonder_dice:describe(Saved)),<<"Last roll: roller rolled ">>)).

ground_roll_projects_one_identity_and_locks_stored_payload_test()->
    Now=now_ms(),Old=at((i(2,carved_die))#{last_decay_ms=>Now,damage=>4}),
    Id=maps:get(id,Old),Current=Old#{damage=>5},P=p([]),Actor=maps:get(entity_id,P),
    W=(w([Current]))#{stored_items=>#{Id=>Old}},
    {ok,Plan}=plan(W,P,{item,Id},Now,roll),
    ?assertEqual([{Id,Old}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Id,Old}],maps:get(read_ground,Plan)),
    [{put,Out}]=maps:get(ground,Plan),?assertEqual(Current,maps:remove(die_roll,Out)),
    Rows=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        Id=>row(Id,item,null,yonder_transfer_pg:item_payload(Old))},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows),
    ?assertEqual(lists:sort([Actor,Id]),lists:sort([K||{K,_,_}<-Locks])),
    [Saved]=[R||{put,#{id:=K}=R}<-Writes,K=:=Id],
    ?assertEqual(null,maps:get(container_id,Saved)),
    ?assert(yonder_transfer_pg:item_matches(maps:get(payload,Saved),Out)),
    Changed=Rows#{Id=>(maps:get(Id,Rows))#{payload=>yonder_transfer_pg:item_payload(Old#{weight=>2.0})}},
    ?assertMatch({error,_},request(Plan,Changed)).

surface_roll_uses_parent_transaction_and_forwards_only_result_event_test()->
    Now=now_ms(),Die=(i(3,carved_die))#{last_decay_ms=>Now},Cup=i(4,wooden_cup),
    Table=at((i(2,table))#{last_decay_ms=>Now,surface_items=>#{1=>Die,2=>Cup}}),
    Parent=maps:get(id,Table),Child=maps:get(id,Die),T={surface_item,Parent,1,Child},P=p([]),
    {ok,Plan}=plan(w([Table]),P,T,Now,roll),[{put,After}]=maps:get(ground,Plan),
    Props=maps:get(surface_items,After),Out=maps:get(1,Props),
    ?assertEqual(Parent,maps:get(id,After)),?assertEqual(Child,maps:get(id,Out)),
    ?assertEqual(Cup,maps:get(2,Props)),?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertEqual([{Parent,Table}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Parent,Table}],maps:get(read_ground,Plan)),
    [Text]=[B||{log,B}<-maps:get(messages,Plan)],
    ?assertEqual(Text,maps:get(text,maps:get(die_roll_event,Plan))),
    Actor=maps:get(entity_id,P),Rows=rows_tree(Table,null,
        #{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    [Saved]=[R||{put,#{id:=K}=R}<-Writes,K=:=Child],
    ?assertEqual(Parent,maps:get(container_id,Saved)),
    ?assert(yonder_transfer_pg:item_matches(maps:get(payload,Saved),Out)),
    ?assertEqual(length(Writes),length(lists:usort([maps:get(id,R)||{put,R}<-Writes]))),
    ?assertMatch({error,_},plan(w([Table]),P,{surface_item,Parent,1,Child+1},Now,roll)).

signature_pins_source_location_parent_rotation_and_previous_result_test()->
    Now=now_ms(),Die=(i(3,carved_die))#{last_decay_ms=>Now},Id=maps:get(id,Die),P=p([]),Ground=at(Die),
    {ok,Sig}=yonder_dice:signature(w([Ground]),P,{item,Id}),
    ?assertEqual({ok,Sig},yonder_dice:signature(w([Ground#{last_decay_ms=>Now+1}]),P,{item,Id})),
    ?assertNotEqual({ok,Sig},yonder_dice:signature(w([Ground#{ox=>0.6}]),P,{item,Id})),
    Rolled=Ground#{die_roll=>#{value=>1,roller=>2,name=><<"other">>,at=>Now}},
    ?assertNotEqual({ok,Sig},yonder_dice:signature(w([Rolled]),P,{item,Id})),
    ?assertMatch({error,_},yonder_dice:signature(w([]),p([Die]),{item,Id})),
    Table=at((i(2,table))#{surface_items=>#{1=>Die}}),Parent=maps:get(id,Table),T={surface_item,Parent,1,Id},
    {ok,Surface}=yonder_dice:signature(w([Table]),P,T),
    ?assertNotEqual({ok,Surface},yonder_dice:signature(w([Table#{yaw=>1.57079632679}]),P,T)),
    Other=Table#{surface_items=>#{1=>Die#{die_roll=>maps:get(die_roll,Rolled)}}},
    ?assertNotEqual({ok,Surface},yonder_dice:signature(w([Other]),P,T)).

missing_nested_damaged_far_locked_and_projected_deck_sources_are_rejected_test()->
    Now=now_ms(),Die=i(2,carved_die),Id=maps:get(id,Die),Ground=at(Die),
    [?assertMatch({error,_},plan(w([]),p([Bad]),{inv,Id},Now,roll))||Bad<-[Die#{damage=>100},Die#{type=>rock}]],
    ?assertMatch({error,_},plan(w([]),p([]),{inv,Id},Now,roll)),
    Box=(i(4,tackle_box))#{contents=>[Die]},
    ?assertMatch({error,_},plan(w([]),p([Box]),{inv,Id},Now,roll)),
    [?assertMatch({error,_},plan(w([Bad]),p([]),{item,Id},Now,roll))
        ||Bad<-[Ground#{tile_x=>30},Ground#{mine_cell=>42},Ground#{ship_id=>99}]],
    Lock=(i(5,lock))#{lock_id=>123},Key=(i(6,key))#{lock_id=>123},Locked=Ground#{fitted_lock=>Lock},
    ?assertEqual([{1920,<<"Roll die">>}],yonder_dice:actions(w([Locked]),p([Key]),{item,Id})),
    ?assertEqual([],yonder_dice:actions(w([Locked]),p([]),{item,Id})),
    ?assertMatch({error,<<"You need a matching key">>},plan(w([Locked]),p([]),{item,Id},Now,roll)),
    Table=at((i(7,carved_chest))#{fitted_lock=>Lock,surface_items=>#{0=>Die}}),
    ?assertMatch({error,_},yonder_dice:signature(w([Table]),p([]),{surface_item,maps:get(id,Table),0,Id})).

nearby_observers_are_bounded_deduplicated_and_on_the_same_level_test()->
    Event=#{actor=>1,origin=>#{x=>10.0,y=>10.0,z=>1.0,mine_cell=>0,ship_id=>0}},
    Near=#{id=>2,session=>self(),x=>12.0,y=>10.0,z=>3.0},
    ?assertEqual([self()],yonder_dice:recipient_sessions(Event,[Near,Near])),
    [?assertEqual([],yonder_dice:recipient_sessions(Event,[Bad]))||Bad<-[
        Near#{id=>1},Near#{session=>none},Near#{x=>12.001},Near#{z=>3.001},
        Near#{mine_cell=>1},Near#{ship_id=>1},Near#{leaving=>true},
        Near#{pending_death=>true},Near#{awaiting_respawn=>true},maps:remove(session,Near)]],
    ?assertEqual([],yonder_dice:recipient_sessions(Event,[Near#{x=>11.5,y=>11.5}])).

examine_result_is_bounded_and_invalid_payloads_fall_back_test()->
    Die=i(2,carved_die),Last=#{value=>6,roller=>1,name=><<"roller">>,at=>0},
    ?assertEqual(<<" Last roll: roller rolled 6 (1970-01-01 00:00:00 UTC).">>,
        iolist_to_binary(yonder_dice:describe(Die#{die_roll=>Last}))),
    Default=yonder_dice:describe(Die),
    [?assertEqual(Default,yonder_dice:describe(Die#{die_roll=>Bad}))||Bad<-[
        Last#{value=>0},Last#{value=>7},Last#{name=>binary:copy(<<"x">>,33)},
        Last#{name=><<>>},Last#{at=>-1},Last#{at=>253402300800000}]],
    Text=iolist_to_binary(yonder_dice:describe(Die#{die_roll=>Last#{name=><<"roll\ner">>}})),
    ?assertEqual(nomatch,binary:match(Text,<<"\n">>)),?assert(byte_size(Text)<120).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"dice">>,crypto:hash(sha256,<<"dice">>),Plan,Rows,#{}).
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
