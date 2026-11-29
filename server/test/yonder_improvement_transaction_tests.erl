-module(yonder_improvement_transaction_tests).
-include_lib("eunit/include/eunit.hrl").

%% Exercise the durable projection, not only the visible result. These plans
%% must consume material and change the same owned identity in one admission.
epoch()->4102444800000.
i(N,T,Q)->(yonder_item:new(yonder_identity:entity(item,N),T,Q))#{last_decay_ms=>epoch()}.
material()->(i(1,plank,80.0))#{weight=>10.0}.
p(Inv)->(yonder_player:new(<<"improver">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Inv,selected=>0,
    skills=>maps:from_list([{S,60.0}||S<-yonder_catalogue:skills()])}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
plan(W,P,T,Roll)->yonder_improvement:plan(W,P,T,epoch(),Roll).
out(Plan,Id)->[I]=[I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=Id],I.
inv(P,Id)->{ok,I}=yonder_player:item_by_id(P,Id),I.

inventory_consumption_and_quality_share_one_transaction_test()->
    Material=material(),Item=i(2,table,40.0),Id=maps:get(id,Item),
    P=p([Material,Item]),Actor=maps:get(entity_id,P),
    {ok,Plan}=plan(w([]),P,{inv,Id},{0.0,1.0,1}),After=maps:get(player,Plan),
    ?assert(maps:get(quality,inv(After,Id))>maps:get(quality,Item)),
    ?assert(yonder_item:body_weight(inv(After,maps:get(id,Material)))<yonder_item:body_weight(Material)),
    ?assertEqual(P,maps:get(before,Plan)),
    {ok,{mutate,_,Actor,_,_,_,Locks,Writes,_}}=request(Plan,rows(P,[])),
    ?assert(lists:keymember(Actor,1,Locks)),
    ?assert(lists:keymember(Id,1,Locks)),
    ?assert(lists:keymember(maps:get(id,Material),1,Locks)),
    ?assertEqual(Actor,maps:get(container_id,written(Id,Writes))),
    ?assertEqual(Actor,maps:get(container_id,written(maps:get(id,Material),Writes))),
    unique_writes(Writes).

ground_snapshot_rejects_changed_target_material_and_owner_test()->
    Material=material(),Old=at(i(2,table,40.0)),Id=maps:get(id,Old),
    Current=Old#{damage=>1},P=p([Material]),
    {ok,Plan}=plan((w([Current]))#{stored_items=>#{Id=>Old}},P,{item,Id},{0.0,1.0,1}),
    ?assertEqual([{Id,Old}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Id,Old}],maps:get(read_ground,Plan)),
    Next=out(Plan,Id),
    ?assertEqual(maps:with([id,tile_x,tile_y,ox,oy],Old),maps:with([id,tile_x,tile_y,ox,oy],Next)),
    Rows=rows(P,[Old]),?assertMatch({ok,_},request(Plan,Rows)),
    Changed=Rows#{Id=>(maps:get(Id,Rows))#{payload=>yonder_transfer_pg:item_payload(Old#{quality=>41.0})}},
    ?assertMatch({error,_},request(Plan,Changed)),
    MId=maps:get(id,Material),Consumed=Rows#{MId=>(maps:get(MId,Rows))#{payload=>yonder_transfer_pg:item_payload(Material#{weight=>1.0})}},
    ?assertMatch({error,_},request(Plan,Consumed)),
    Moved=Rows#{Id=>(maps:get(Id,Rows))#{container_id=>yonder_identity:entity(player,9)}},
    ?assertMatch({error,_},request(Plan,Moved)).

failed_undamaged_attempt_still_locks_ground_target_ownership_test()->
    Item=at(i(2,table,40.0)),Id=maps:get(id,Item),P=p([material()]),
    {ok,Plan}=plan(w([Item]),P,{item,Id},{1.0,1.0,1}),
    ?assertEqual(maps:get(quality,Item),maps:get(quality,out(Plan,Id))),
    ?assertEqual(yonder_item:damage(Item),yonder_item:damage(out(Plan,Id))),
    Rows=rows(P,[Item]),{ok,{mutate,_,_,_,_,_,Locks,_,_}}=request(Plan,Rows),
    ?assert(lists:keymember(Id,1,Locks)),
    OtherOwner=Rows#{Id=>(maps:get(Id,Rows))#{container_id=>yonder_identity:entity(player,9)}},
    ?assertMatch({error,_},request(Plan,OtherOwner)).

carried_container_child_keeps_its_owner_and_unrelated_contents_test()->
    Child=i(3,table,40.0),Other=i(4,rock,65.0),
    Chest=(i(2,chest,70.0))#{contents=>[Child,Other]},Cid=maps:get(id,Chest),Id=maps:get(id,Child),
    P=(p([material(),Chest]))#{open_container=>Cid},
    {ok,Plan}=plan(w([]),P,{contained,Id},{0.0,1.0,1}),
    Next=inv(maps:get(player,Plan),Cid),{ok,Improved}=yonder_item:content_by_id(Next,Id),
    ?assert(maps:get(quality,Improved)>40.0),
    ?assertEqual({ok,Other},yonder_item:content_by_id(Next,maps:get(id,Other))),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[])),
    ?assertEqual(Cid,maps:get(container_id,written(Id,Writes))),unique_writes(Writes),
    ?assertMatch({error,_},plan(w([]),maps:remove(open_container,P),{contained,Id},success)).

ground_container_child_and_surface_prop_are_written_under_root_test()->
    lists:foreach(fun(Where)->
        Child=i(3,wooden_cup,40.0),Id=maps:get(id,Child),
        Resource=(i(1,stick,80.0))#{weight=>10.0},
        {Root,P,T}=case Where of
            contained->C=at((i(2,chest,70.0))#{contents=>[Child]}),
                {C,(p([Resource]))#{open_container=>maps:get(id,C)},{contained,Id}};
            surface->C=at((i(2,table,70.0))#{surface_items=>#{0=>Child}}),
                {C,p([Resource]),{surface_item,maps:get(id,C),0,Id}}
        end,
        Rid=maps:get(id,Root),{ok,Plan}=plan(w([Root]),P,T,{0.0,1.0,1}),
        ?assertEqual([Rid],[maps:get(id,I)||{put,I}<-maps:get(ground,Plan)]),
        {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[Root])),
        ?assertEqual(Rid,maps:get(container_id,written(Id,Writes))),unique_writes(Writes),
        Rows=rows(P,[Root]),Stolen=Rows#{Id=>(maps:get(Id,Rows))#{container_id=>yonder_identity:entity(player,9)}},
        ?assertMatch({error,_},request(Plan,Stolen)),
        ?assertMatch({error,_},plan(w([Root]),P#{x=>30.0},T,success))
    end,[contained,surface]).

stale_signature_cannot_follow_changed_material_or_target_test()->
    Material=material(),Item=i(2,table,40.0),Id=maps:get(id,Item),
    P=p([Material,Item]),T={inv,Id},
    {ok,Sig}=yonder_improvement:signature(w([]),P,T),
    ?assertEqual(ok,yonder_improvement:validate_signature(w([]),P,T,Sig)),
    {ok,Changed}=yonder_player:replace_id(P,Id,Item#{quality=>41.0}),
    ?assertMatch({error,_},yonder_improvement:validate_signature(w([]),Changed,T,Sig)),
    Replacement=(i(5,plank,80.0))#{weight=>10.0},
    ?assertMatch({error,_},yonder_improvement:validate_signature(w([]),p([Replacement,Item]),T,Sig)),
    ?assertMatch({error,_},plan(w([]),p([Material#{quality=>40.0},Item]),T,success)).

destroyed_surface_container_spills_water_once_without_resurrection_test()->
    Water=(i(4,water,60.0))#{weight=>0.25},
    Cup=(i(3,wooden_cup,40.0))#{damage=>98,contents=>[Water]},
    Table=at((i(2,table,70.0))#{surface_items=>#{0=>Cup}}),
    Rid=maps:get(id,Table),Cid=maps:get(id,Cup),Wid=maps:get(id,Water),
    P=p([(i(1,stick,80.0))#{weight=>1.0}]),
    {ok,Plan}=plan(w([Table]),P,{surface_item,Rid,0,Cid},{1.0,0.0,3}),
    Changed=out(Plan,Rid),?assertNot(yonder_surface:occupied(Changed)),
    ?assertEqual([],yonder_item:contents(Changed)),
    ?assertEqual([Rid,Wid],lists:sort([maps:get(id,I)||{put,I}<-maps:get(ground,Plan)])),
    ?assertEqual(250000,yonder_fluids:volume(out(Plan,Wid))),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[Table])),
    ?assert(lists:member({delete,Cid},Writes)),
    ?assertEqual(null,maps:get(container_id,written(Wid,Writes))),unique_writes(Writes).

destroyed_ground_container_does_not_revive_already_decayed_contents_test()->
    OldWater=(i(3,water,60.0))#{weight=>0.25,last_decay_ms=>epoch()-2*yonder_item:decay_ms(water)},
    Chest=at((i(2,chest,40.0))#{damage=>98,contents=>[OldWater]}),
    Cid=maps:get(id,Chest),Wid=maps:get(id,OldWater),P=p([material()]),
    {ok,Plan}=plan(w([Chest]),P,{item,Cid},{1.0,0.0,3}),
    ?assert(lists:member({delete,Cid},maps:get(ground,Plan))),
    ?assertEqual([], [I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=Wid]),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[Chest])),
    ?assert(lists:member({delete,Wid},Writes)),unique_writes(Writes).

destroyed_inventory_container_reparents_contents_in_same_transaction_test()->
    Water=(i(3,water,60.0))#{weight=>0.25},
    Chest=(i(2,chest,40.0))#{damage=>98,contents=>[Water]},
    Cid=maps:get(id,Chest),Wid=maps:get(id,Water),P=p([material(),Chest]),
    {ok,Plan}=plan(w([]),P,{inv,Cid},{1.0,0.0,3}),After=maps:get(player,Plan),
    ?assertEqual(none,yonder_player:item_by_id(After,Cid)),
    ?assertEqual(250000,yonder_fluids:volume(inv(After,Wid))),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[])),
    ?assert(lists:member({delete,Cid},Writes)),
    ?assertEqual(maps:get(entity_id,P),maps:get(container_id,written(Wid,Writes))),unique_writes(Writes).

open_surface_container_child_keeps_both_levels_of_ownership_test()->
    Child=i(4,carved_die,40.0),Cid=maps:get(id,Child),
    Basket=(i(3,reed_table_basket,70.0))#{contents=>[Child]},Bid=maps:get(id,Basket),
    Table=at((i(2,table,70.0))#{surface_items=>#{0=>Basket}}),Tid=maps:get(id,Table),
    P0=p([(i(1,stick,80.0))#{weight=>1.0}]),W=w([Table]),
    {ok,P,_}=yonder_surface_container:open(W,P0,{surface_item,Tid,0,Bid},epoch()),
    {ok,Plan}=plan(W,P,{contained,Cid},{0.0,1.0,1}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[Table])),
    ?assertEqual(Bid,maps:get(container_id,written(Cid,Writes))),
    ?assertEqual(Tid,maps:get(container_id,written(Bid,Writes))),unique_writes(Writes),
    Moved=Table#{yaw=>1.0},
    ?assertMatch({error,_},plan(w([Moved]),P,{contained,Cid},success)).

deck_target_keeps_ship_ownership_and_destruction_clears_loose_slot_test()->
    {P,Ship,Child}=deck(),Sid=maps:get(id,Ship),Cid=maps:get(id,Child),T={deck_item,Sid,Cid},
    {ok,Plan}=plan(w([Ship]),P,T,{0.0,1.0,1}),Next=out(Plan,Sid),
    {ok,Improved}=yonder_item:content_by_id(Next,Cid),
    ?assert(maps:get(quality,Improved)>maps:get(quality,Child)),
    ?assertEqual(maps:get(ship_local,Child),maps:get(ship_local,Improved)),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,rows(P,[Ship])),
    ?assertEqual(Sid,maps:get(container_id,written(Cid,Writes))),unique_writes(Writes),
    Fragile=Ship#{contents=>[Child#{damage=>98}]},
    {ok,Broken}=plan(w([Fragile]),P,T,{1.0,0.0,3}),BrokenShip=out(Broken,Sid),
    ?assertEqual(none,yonder_item:content_by_id(BrokenShip,Cid)),
    ?assertNot(maps:is_key(Cid,maps:get(loose,maps:get(vessel,BrokenShip)))),
    ?assertEqual(0,yonder_vessel:cargo_weight(BrokenShip)).

ship_container_ancestor_must_be_live_even_when_other_cargo_gets_the_tick_test()->
    {P0,Ship0,_}=deck(),Sid=maps:get(id,Ship0),
    Child=i(5,wooden_cup,40.0),Cid=maps:get(id,Child),
    Chest=(i(4,chest,50.0))#{contents=>[Child],last_decay_ms=>epoch()-2*yonder_item:decay_ms(chest)},
    %% At this timestamp ordinary vessel aging visits child zero only.
    ?assertEqual(0,(epoch() div 1000) rem 2),
    Ship=Ship0#{contents=>[i(3,rock,50.0),Chest]},
    P=P0#{inventory=>[(i(1,stick,80.0))#{weight=>1.0}],open_container=>maps:get(id,Chest)},
    ?assertMatch({error,_},plan(w([Ship]),P,{contained,Cid},success)),
    ?assertEqual(Sid,maps:get(id,Ship)).

deck()->
    Sid=yonder_identity:entity(item,2),
    Hull=yonder_vessel:new(Sid,caravel,{42.0,42.0},0.0,epoch()),V=maps:get(vessel,Hull),
    {ok,Z}=yonder_vessel:deck_height(Hull,1.0,0.0),
    Local=#{x=>1.0,y=>0.0,z=>Z,slot=>0,rowing=>false},
    Child=(i(3,table,40.0))#{ship_id=>Sid,ship_local=>Local},Cid=maps:get(id,Child),
    Ship=yonder_vessel_cargo:refresh(Hull#{contents=>[Child],
        vessel=>V#{launched=>true,remaining=>[],passengers=>#{1=>Local},loose=>#{Cid=>Local}}}),
    P=(p([material()]))#{ship_id=>Sid,ship_local=>Local,x=>10.75,y=>10.5},
    {P,Ship,Child}.

rows(P,Ground)->
    Actor=maps:get(entity_id,P),Base=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))},
    Inventory=lists:foldl(fun(I,A)->rows_tree(I,Actor,A) end,Base,maps:get(inventory,P)),
    lists:foldl(fun(I,A)->rows_tree(I,null,A) end,Inventory,Ground).
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"improve">>,crypto:hash(sha256,<<"improve">>),Plan,Rows,#{}).
written(Id,Writes)->[R]=[R||{put,#{id:=N}=R}<-Writes,N=:=Id],R.
unique_writes(Writes)->Ids=[case X of {put,R}->maps:get(id,R);{delete,Id}->Id end||X<-Writes],
    ?assertEqual(length(Ids),length(lists:usort(Ids))).
