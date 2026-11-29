-module(yonder_vase_tests).
-include_lib("eunit/include/eunit.hrl").

epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>epoch()}.
id(I)->maps:get(id,I).
flower(N)->(i(N,bouquet))#{damage=>12,decay_state=>{12,12.375},
    floral=>#{colour=>{0.25,0.65,0.9},species=>rose,genes=>yonder_garden_genetics:new(vase_test)},label=><<"Garden bouquet">>}.
p(Is)->(yonder_player:new(<<"florist">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(I)->#{width=>32,height=>32,items=>#{id(I)=>I}}.
act(I,P,A,T,Now)->yonder_expansion:plan(w(I),P,A,T,Now,fun()->error(unexpected_allocation) end,success).
ground(Plan,Id)->[N]=[I||{put,I}<-maps:get(ground,Plan),id(I)=:=Id],N.
carried(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.
close(A,B)->?assert(abs(A-B)<0.000001).

ground_place_and_remove_keep_actual_identity_mass_age_and_no_rewards_test()->
    F=flower(3),V=at(i(2,ceramic_vase)),P=p([F]),T={item,id(V)},
    ?assert(lists:keymember(1949,1,yonder_expansion:actions(w(V),P,T))),
    [?assertEqual(1000,yonder_context:duration_ms(A,P))||A<-[1949,1950]],
    [?assertEqual(0.0,yonder_condition:stamina_cost(A))||A<-[1949,1950]],
    {ok,Place}=act(V,P,1949,T,epoch()),Full=ground(Place,id(V)),
    ?assertEqual(F,maps:get(vase_flowers,Full)),?assertEqual([],maps:get(inventory,maps:get(player,Place))),
    ?assertEqual(yonder_item:weight(V)+yonder_item:weight(F),yonder_item:weight(Full)),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Place))),
    ?assertEqual(maps:get(condition,P),maps:get(condition,maps:get(player,Place))),
    ?assertNot(yonder_item:is_container(Full)),?assertEqual([],yonder_item:contents(Full)),
    ?assert(lists:keymember(1950,1,yonder_expansion:actions(w(Full),p([]),T))),
    ?assertMatch({error,_},act(Full,p([flower(4)]),1949,T,epoch())),
    {ok,Remove}=act(Full,p([]),1950,T,epoch()),?assertEqual(F,carried(Remove,id(F))),
    ?assertEqual(V,ground(Remove,id(V))),?assertEqual(1,length(maps:get(ground,Remove))),
    ?assertNot(lists:keymember(1950,1,yonder_expansion:actions(w(V),p([]),T))).

only_one_childless_bouquet_and_placed_ceramic_vase_are_accepted_test()->
    V=at(i(2,ceramic_vase)),T={item,id(V)},F=flower(3),
    [?assertMatch({error,_},act(V,p([Bad]),1949,T,epoch()))||Bad<-[i(3,cut_flower),i(3,wreath),F#{damage=>100},
        F#{contents=>[i(4,rock)]},F#{vase_flowers=>flower(4)},F#{fitted_lock=>i(4,lock)}]],
    ?assertMatch({error,_},act(V,(p([F]))#{selected=>none},1949,T,epoch())),
    ?assertMatch({error,_},act(V,(p([F]))#{selected_water=>{1,2}},1949,T,epoch())),
    ?assertMatch({error,_},act(V,p([F]),1949,{inv,id(V)},epoch())),
    ?assertMatch({error,_},act(V#{type=>clay_jar},p([F]),1949,T,epoch())),
    ?assertMatch({error,_},act(V#{contents=>[i(4,rock)]},p([F]),1949,T,epoch())),
    ?assertMatch({error,_},act(V#{vase_flowers=>F},p([F]),1950,T,epoch())).

source_signature_rejects_movement_selection_and_replaced_flowers_test()->
    V=at(i(2,ceramic_vase)),F=flower(3),P=p([F,flower(4)]),T={item,id(V)},
    {ok,S}=yonder_vase:start(w(V),P,1949,T),
    [?assertMatch({error,_},yonder_vase:plan(w(Bad),P,1949,T,S,epoch()))||Bad<-[V#{ox=>0.6},V#{yaw=>1.0},V#{type=>wooden_cup}]],
    ?assertMatch({error,_},yonder_vase:plan(w(V),P#{selected=>1},1949,T,S,epoch())),
    Full=V#{vase_flowers=>F},{ok,RemoveSig}=yonder_vase:start(w(Full),p([]),1950,T),
    ?assertMatch({error,_},yonder_vase:plan(w(V#{vase_flowers=>flower(4)}),p([]),1950,T,RemoveSig,epoch())),
    ?assertMatch({error,_},yonder_vase:plan(w(V),p([]),1950,T,RemoveSig,epoch())),
    %% Current condition is authoritative without resetting age or pinning it.
    Aged=F#{damage=>13,decay_state=>{13,13.5}},
    {ok,Remove}=yonder_vase:plan(w(V#{vase_flowers=>Aged}),p([]),1950,T,RemoveSig,epoch()),
    ?assertEqual(Aged,carried(Remove,id(F))).

surface_budget_and_current_siblings_are_preserved_test()->
    V=i(3,ceramic_vase),F=flower(4),Table=at((i(2,storage_crate))#{surface_items=>#{0=>V},contents=>[i(N,rock)||N<-lists:seq(20,66)]}),
    T={surface_item,id(Table),0,id(V)},?assertMatch({error,<<"Clear some items from the furniture first">>},act(Table,p([F]),1949,T,epoch())),
    Room=Table#{contents=>tl(yonder_item:contents(Table))},{ok,Plan}=act(Room,p([F]),1949,T,epoch()),
    Full=ground(Plan,id(Room)),?assertEqual(yonder_item:contents(Room),yonder_item:contents(Full)),
    ?assertEqual(F,maps:get(vase_flowers,maps:get(0,maps:get(surface_items,Full)))),
    Host=at((i(2,table))#{surface_items=>#{0=>V}}),{ok,S}=yonder_vase:start(w(Host),p([F]),1949,T),
    Cup=(i(5,wooden_cup))#{contents=>[(i(6,water))#{weight=>0.2}]},
    Current=Host#{surface_items=>#{0=>V,1=>Cup}},
    {ok,Latest}=yonder_vase:plan(w(Current),p([F]),1949,T,S,epoch()),
    ?assertEqual(Cup,maps:get(1,maps:get(surface_items,ground(Latest,id(Host))))),
    [?assertMatch({error,_},yonder_vase:plan(w(Bad),p([F]),1949,T,S,epoch()))||Bad<-[
        Host#{yaw=>1.0},Host#{surface_items=>#{0=>V#{surface_turn=>1}}},
        Host#{surface_items=>#{0=>yonder_furniture:turn(V,1)}},
        Host#{surface_items=>#{0=>i(7,ceramic_vase)}},Host#{surface_items=>#{1=>V}}]].

access_floor_traps_locks_and_ship_sources_reject_test()->
    V=at(i(2,ceramic_vase)),F=flower(3),T={item,id(V)},
    Lock=(i(4,lock))#{lock_id=>7},Key=(i(5,key))#{lock_id=>7},
    Trap=(i(6,trap_thorn_lash))#{trap=>#{state=>armed,expires=>epoch()+60000}},
    [?assertMatch({error,_},act(Bad,p([F]),1949,T,epoch()))||Bad<-[
        V#{fitted_lock=>Lock},V#{fitted_trap=>Trap},V#{mine_cell=>2},V#{tile_x=>30},V#{ship_id=>8},V#{damage=>100}]],
    ?assertMatch({ok,_},act(V#{fitted_lock=>Lock},p([F,Key]),1949,T,epoch())),
    Host=at((i(7,table))#{surface_items=>#{0=>yonder_item:strip_world(V)}}),ST={surface_item,id(Host),0,id(V)},
    [?assertMatch({error,_},act(Bad,p([F]),1949,ST,epoch()))||Bad<-[Host#{fitted_lock=>Lock},Host#{fitted_trap=>Trap},Host#{ship_id=>9}]],
    ?assertMatch({error,_},act(V,(p([F]))#{x=>30.0},1949,T,epoch())).

filled_vase_is_the_only_new_composite_surface_prop_test()->
    F=flower(3),V=(i(2,ceramic_vase))#{vase_flowers=>F},Host=at(i(4,table)),
    ?assert(yonder_vase:displayable(V)),
    {ok,Placed}=act(Host,p([V]),1940,{item,id(Host)},epoch()),Full=ground(Placed,id(Host)),
    [{Slot,_}]=maps:to_list(maps:get(surface_items,Full)),T={surface_item,id(Full),Slot,id(V)},
    {ok,Turn}=act(Full,p([]),1943,T,epoch()),Turned=ground(Turn,id(Host)),
    {ok,Take}=act(Turned,p([]),1941,T,epoch()),Taken=carried(Take,id(V)),
    ?assertEqual(F,maps:get(vase_flowers,Taken)),?assertEqual(math:pi()/4,maps:get(yaw,Taken)),
    [?assertMatch({error,_},act(Host,p([Bad]),1940,{item,id(Host)},epoch()))||Bad<-[
        V#{fitted_lock=>i(5,lock)},V#{fitted_trap=>i(5,trap_thorn_lash)},V#{vase_flowers=>F#{contents=>[i(5,rock)]}}]],
    ?assertNot(yonder_vase:displayable((i(2,wooden_cup))#{vase_flowers=>F})).

all_local_and_parent_turns_keep_two_parts_tint_height_and_vase_pick_test()->
    F=flower(3),V=(i(2,ceramic_vase))#{vase_flowers=>F},
    [{ceramic_vase,0.0,0.0,0.0,1.0,1.0,1.0,0.0,1.0,1.0,1.0},
     {bouquet,0.0,0.6,0.0,0.9,0.9,0.9,0.0,0.25,0.65,0.9}]=yonder_expansion:render(V,epoch()),
    lists:foreach(fun({ParentTurn,LocalTurn})->A=ParentTurn*math:pi()/2,
        I=at((i(4,table))#{yaw=>A,surface_items=>#{0=>V#{surface_turn=>LocalTurn}}}),
        [{Base,0,Vid,0},{Bloom,0,Vid,0}]=yonder_surface:render_entries(I,epoch()),?assertEqual(id(V),Vid),
        ?assertEqual(ceramic_vase,element(1,Base)),?assertEqual(bouquet,element(1,Bloom)),
        [begin close(A+LocalTurn*math:pi()/2,element(8,Part)),close(0.0,element(2,Part)),close(0.0,element(4,Part)) end||Part<-[Base,Bloom]],
        close(0.728028,element(3,Base)),close(1.328028,element(3,Bloom)),
        ?assertEqual({1.0,1.0,1.0},{element(9,Base),element(10,Base),element(11,Base)}),
        ?assertEqual({0.25,0.65,0.9},{element(9,Bloom),element(10,Bloom),element(11,Bloom)}),
        <<_:32/little,108:16/little,_Ground:31/binary,_Location:17/binary,3:16/little,_Parent:48/binary,Parts/binary>>=yonder_proto:encode({item_spawned,I}),
        {459,0,Vid,0,Rest}=wire_part(Parts),{229,0,Vid,0,<<>>}=wire_part(Rest)
    end,[{A,B}||A<-lists:seq(0,3),B<-lists:seq(0,3)]).

ordinary_surface_prop_descriptors_remain_unchanged_test()->
    lists:foreach(fun(Type)->C=i(2,Type),[{T,0.0,0.0,0.0,SX,SY,SZ,Yaw,R,G,B}]=yonder_expansion:render(C,epoch()),
        I=at((i(3,table))#{yaw=>math:pi()/2,surface_items=>#{1=>C#{surface_turn=>1}}}),
        [{Part,1,_,0}]=yonder_surface:render_entries(I,epoch()),
        ?assertEqual(T,element(1,Part)),close(-0.232,element(2,Part)),close(0.728028,element(3,Part)),close(0.462,element(4,Part)),
        ?assertEqual({SX,SY,SZ,R,G,B},{element(5,Part),element(6,Part),element(7,Part),element(9,Part),element(10,Part),element(11,Part)}),
        close(Yaw+math:pi(),element(8,Part))
    end,[wooden_cup,wooden_spoon,carved_die,reed_table_basket,clay_salt_cellar,folded_napkin,berry_bread,model_rowboat]).

attachment_registry_roundtrip_ages_once_and_spills_once_test()->
    F=flower(3),V=(i(2,ceramic_vase))#{vase_flowers=>F},Payload=yonder_lock:payload(V),
    ?assertNot(maps:is_key(vase_flowers,Payload)),?assertEqual(id(F),maps:get(vase_flowers_id,Payload)),
    ?assert(yonder_lock:has_children(Payload)),?assertEqual([F],yonder_lock:children(V)),
    ?assertEqual(V,yonder_lock:restore(Payload,[F])),
    {ok,Aged}=yonder_item:advance(V,epoch()+10000,[]),{ok,AgedFlower}=yonder_item:advance(F,epoch()+10000,[]),
    ?assertEqual(AgedFlower,maps:get(vase_flowers,Aged)),
    DeadFlower=V#{vase_flowers=>F#{damage=>100}},
    {ok,Empty}=yonder_item:advance(DeadFlower,epoch(),[]),?assertNot(maps:is_key(vase_flowers,Empty)),
    ?assertEqual([],yonder_lock:released(DeadFlower,Empty,epoch(),[])),
    DeadVase=V#{damage=>100},?assertEqual(gone,yonder_item:advance(DeadVase,epoch(),[])),
    ?assertEqual([F],yonder_lock:released(DeadVase,gone,epoch(),[])),
    Host=(i(4,table))#{damage=>100,surface_items=>#{0=>V}},
    ?assertEqual([V],yonder_lock:released(Host,gone,epoch(),[])),
    Both=Host#{surface_items=>#{0=>DeadVase}},?assertEqual([F],yonder_lock:released(Both,gone,epoch(),[])),
    {scrap,Scrap}=yonder_item:advance((i(5,unknown))#{damage=>100,vase_flowers=>F,vase_flowers_id=>id(F)},epoch(),[]),
    ?assertNot(maps:is_key(vase_flowers,Scrap)),?assertNot(maps:is_key(vase_flowers_id,Scrap)).

atomic_projection_preserves_nested_flower_and_recovery_ownership_test()->
    F=flower(3),V=i(2,ceramic_vase),Old=at((i(4,table))#{surface_items=>#{0=>V}}),Current=Old#{damage=>3},
    P=p([F]),Actor=maps:get(entity_id,P),T={surface_item,id(Old),0,id(V)},
    W=(w(Current))#{stored_items=>#{id(Old)=>Old}},
    {ok,Place}=yonder_vase:plan(W,P,1949,T,epoch()),?assertEqual([{id(Old),Old}],maps:get(expected_ground,Place)),
    Rows=rows_tree(F,Actor,rows_tree(Old,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))})),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Place,Rows),Next=apply_writes(Writes,Rows),
    ?assertEqual(id(V),maps:get(container_id,maps:get(id(F),Next))),
    Restored=restore(id(Old),Next),?assertEqual(ground(Place,id(Old)),Restored),
    {ok,Remove}=act(Restored,maps:get(player,Place),1950,T,epoch()),
    {ok,{mutate,_,_,_,_,_,_,Removed,_}}=request(Remove,Next),Recovered=apply_writes(Removed,Next),
    ?assertEqual(Actor,maps:get(container_id,maps:get(id(F),Recovered))),?assertEqual(F,carried(Remove,id(F))),
    ?assertEqual(1,length(maps:get(ground,Remove))),
    Stale=Rows#{id(V)=>(maps:get(id(V),Rows))#{payload=>yonder_transfer_pg:item_payload(V#{surface_turn=>1})}},
    ?assertMatch({error,_},request(Place,Stale)).

wire_part(<<Type:16/little,_Floats:40/binary,12,Slot:16/little,0:16,0,Child:64/little,Light:32/little,Rest/binary>>)->{Type,Slot,Child,Light,Rest}.
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"vase">>,crypto:hash(sha256,<<"vase">>),Plan,Rows,#{}).
rows_tree(I,Parent,Rows)->Id=id(I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
apply_writes(Writes,Rows)->lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R};({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes).
restore(Id,Rows)->R=maps:get(Id,Rows),#{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),
    Cs=[restore(Cid,Rows)||{Cid,CR}<-maps:to_list(Rows),maps:get(container_id,CR)=:=Id],
    yonder_lock:restore(Body#{id=>Id},yonder_transfer_pg:ordered_contents(maps:get(payload,R),Cs)).
