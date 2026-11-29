-module(yonder_surface_container_tests).
-include_lib("eunit/include/eunit.hrl").
epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>epoch()}.
id(I)->maps:get(id,I).
p(Is)->(yonder_player:new(<<"table-service">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
host(C)->at((i(2,table))#{surface_items=>#{1=>C}}).
w(H)->#{width=>32,height=>32,items=>#{id(H)=>H}}.
target(H,C)->{surface_item,id(H),1,id(C)}.
open(H,C,P)->{ok,B,C}=yonder_surface_container:open(w(H),P,target(H,C),epoch()),B.
root(Plan)->[I]=[I||{put,I}<-maps:get(ground,Plan),maps:get(type,I)=:=table orelse maps:get(type,I)=:=storage_crate],I.
prop(H)->maps:get(1,maps:get(surface_items,H)).

only_two_dry_props_open_and_contained_rows_use_normal_actions_test()->
    lists:foreach(fun({Type,Food})->C=(i(3,Type))#{contents=>[Food]},H=host(C),P=p([]),T=target(H,C),
        ?assert(lists:keymember(6,1,yonder_surface:actions(w(H),P,T))),
        Bound=open(H,C,P),?assertEqual({id(H),1,id(C)},maps:get(open_surface,Bound)),
        ?assertEqual(id(C),maps:get(open_container,Bound)),
        ?assertEqual([1,5],[A||{A,_}<-yonder_context:actions(w(H),Bound,{contained,id(Food)})]),
        ?assertNotEqual(nomatch,binary:match(yonder_context:examine(w(H),Bound,{contained,id(Food)}),yonder_item:display_name(Food))),
        ?assertEqual([],yonder_context:actions(w(H),P,{contained,id(Food)}))
    end,[{reed_table_basket,i(4,bread)},{clay_salt_cellar,i(4,salt)}]),
    [begin C=i(3,T),H=host(C),?assertEqual([],yonder_surface_container:actions(w(H),p([]),target(H,C))) end
        ||T<-[wooden_cup,ceramic_mug,clay_jar,ceramic_vase,folded_napkin]],
    ?assertMatch({error,_},yonder_surface_container:open(#{},p([]),{item,3},epoch())).

store_and_take_commit_full_root_with_exact_ids_and_current_siblings_test()->
    Food=i(4,berry_bread),C=i(3,reed_table_basket),H=host(C),P=open(H,C,p([Food])),
    Cup=(i(5,ceramic_mug))#{contents=>[(i(6,water))#{weight=>0.2}]},
    Vase=(i(7,ceramic_vase))#{vase_flowers=>(i(8,bouquet))#{floral=>#{colour=>{0.2,0.4,0.8}}}},
    Current=H#{surface_items=>#{1=>C,2=>Cup,3=>Vase},yaw=>maps:get(yaw,H,0.0)},
    %% An explicitly added zero yaw is a pose change, so bind to this root.
    Bound=open(Current,C,P),{ok,Store}=yonder_surface_container:store(w(Current),Bound,id(C),id(Food),epoch()),
    Next=root(Store),?assertEqual([Food],yonder_item:contents(prop(Next))),
    ?assertEqual(Cup,maps:get(2,maps:get(surface_items,Next))),?assertEqual(Vase,maps:get(3,maps:get(surface_items,Next))),
    ?assertEqual([{id(Current),Current}],maps:get(expected_ground,Store)),
    ?assertEqual(maps:get(expected_ground,Store),maps:get(read_ground,Store)),?assertNot(maps:is_key(move,Store)),
    ?assertEqual([],maps:get(inventory,maps:get(player,Store))),
    {ok,Take}=yonder_surface_container:take(w(Next),maps:get(player,Store),id(C),id(Food),epoch()),
    ?assertEqual([Food],maps:get(inventory,maps:get(player,Take))),?assertEqual([],yonder_item:contents(prop(root(Take)))),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Take))),
    ?assertEqual(maps:get(condition,P),maps:get(condition,maps:get(player,Take))).

dry_filters_capacity_row_and_descendant_budgets_test()->
    lists:foreach(fun({Type,Good,Bad,Cap})->C=i(3,Type),H=host(C),P=open(H,C,p([Good,Bad])),
        ?assertMatch({ok,_},yonder_surface_container:store(w(H),P,id(C),id(Good),epoch())),
        ?assertMatch({error,_},yonder_surface_container:store(w(H),P,id(C),id(Bad),epoch())),
        Heavy=Good#{weight=>Cap+0.001},?assertMatch({error,_},yonder_surface_container:store(w(H),P#{inventory=>[Heavy]},id(C),id(Heavy),epoch())),
        Nested=Good#{contents=>[i(9,salt)]},?assertMatch({error,_},yonder_surface_container:store(w(H),P#{inventory=>[Nested]},id(C),id(Nested),epoch())),
        Full=C#{contents=>[(i(N,maps:get(type,Good)))#{weight=>0.001}||N<-lists:seq(10,69)]},FH=host(Full),
        ?assertMatch({error,_},yonder_surface_container:store(w(FH),open(FH,Full,P),id(C),id(Good),epoch()))
    end,[{reed_table_basket,i(4,bread),i(5,rock),3.0},{clay_salt_cellar,i(4,salt),i(5,bread),0.5}]),
    C=i(3,reed_table_basket),F=i(4,bread),H=at((i(2,storage_crate))#{contents=>[i(N,rock)||N<-lists:seq(10,56)],surface_items=>#{1=>C}}),
    P=open(H,C,p([F])),?assertMatch({error,<<"Clear some items from the furniture first">>},yonder_surface_container:store(w(H),P,id(C),id(F),epoch())),
    Room=H#{contents=>tl(yonder_item:contents(H))},?assertMatch({ok,_},yonder_surface_container:store(w(Room),P,id(C),id(F),epoch())).

binding_pins_host_pose_slot_identity_and_type_but_not_turn_or_contents_test()->
    F=i(4,bread),C=(i(3,reed_table_basket))#{contents=>[F]},H=host(C),P=open(H,C,p([])),
    [?assertEqual(none,yonder_surface_container:source(w(Bad),P,id(C)))||Bad<-[
        H#{ox=>0.6},H#{yaw=>1.0},H#{type=>rough_table},H#{surface_items=>#{2=>C}},
        H#{surface_items=>#{1=>C#{id=>id(i(9,reed_table_basket))}}},H#{surface_items=>#{1=>C#{type=>clay_salt_cellar}}}]],
    Changed=C#{surface_turn=>2,contents=>[F#{damage=>2}]},Current=H#{surface_items=>#{1=>Changed}},
    ?assertMatch({ok,_,Changed},yonder_surface_container:source(w(Current),P,id(C))),
    {ok,Plan}=yonder_surface_container:take(w(Current),P,id(C),id(F),epoch()),
    ?assertEqual([F#{damage=>2}],maps:get(inventory,maps:get(player,Plan))),
    ?assertEqual(2,maps:get(surface_turn,prop(root(Plan)))),
    Carried=P#{inventory=>[C]},?assertEqual(none,yonder_surface_container:source(#{items=>#{}},Carried,id(C))),
    ?assertMatch({error,_},yonder_surface_container:take(#{items=>#{}},Carried,id(C),id(F),epoch())).

locks_traps_range_floor_damage_ship_and_nested_states_reject_test()->
    C=(i(3,reed_table_basket))#{contents=>[i(4,bread)]},H=host(C),P=p([]),
    Lock=(i(5,lock))#{lock_id=>7},Key=(i(6,key))#{lock_id=>7},Trap=(i(7,trap_thorn_lash))#{trap=>#{state=>armed,expires=>epoch()+10000}},
    [begin ?assertMatch({error,_},yonder_surface_container:open(w(Bad),P,target(H,C),epoch())) end||Bad<-[
        H#{tile_x=>30},H#{mine_cell=>8},H#{ship_id=>7},H#{damage=>100},H#{fitted_lock=>Lock},H#{fitted_trap=>Trap},
        H#{surface_items=>#{1=>C#{fitted_lock=>Lock}}},H#{surface_items=>#{1=>C#{fitted_trap=>Trap}}},
        H#{surface_items=>#{1=>C#{ship_id=>9}}},H#{surface_items=>#{1=>C#{damage=>100}}},
        H#{surface_items=>#{1=>C#{contents=>[(i(4,bread))#{vase_flowers=>i(8,bouquet)}]}}}]],
    Locked=H#{fitted_lock=>Lock},B=open(Locked,C,p([Key])),
    ?assertEqual(none,yonder_surface_container:source(w(Locked),B#{inventory=>[]},id(C))),
    [?assertEqual(none,yonder_surface_container:source(w(Locked),Dead,id(C)))||Dead<-[
        B#{pending_death=>true},B#{awaiting_respawn=>true}]].

current_parent_settlement_preserves_live_siblings_and_releases_expired_hosts_test()->
    C=i(3,reed_table_basket),F=i(4,bread),Bloom=i(6,bouquet),Dead=(i(5,ceramic_vase))#{damage=>100,vase_flowers=>Bloom},
    H=(host(C))#{surface_items=>#{1=>C,2=>Dead}},P=open(H,C,p([F])),
    {ok,Plan}=yonder_surface_container:store(w(H),P,id(C),id(F),epoch()),
    ?assertEqual([F],yonder_item:contents(prop(root(Plan)))),?assertNot(maps:is_key(2,maps:get(surface_items,root(Plan)))),
    [Released]=[I||{put,#{type:=bouquet}=I}<-maps:get(ground,Plan)],?assertEqual(id(Bloom),id(Released)),
    ?assertEqual(2,length(maps:get(ground,Plan))).

open_binding_is_never_persisted_and_death_clears_it_test()->
    C=i(3,clay_salt_cellar),H=host(C),P=open(H,C,p([])),
    Stored=binary_to_term(yonder_transfer_pg:player_snapshot_payload(P),[safe]),
    ?assertNot(maps:is_key(open_surface,Stored)),?assertNot(maps:is_key(open_surface_pose,Stored)),
    ?assertNot(maps:is_key(open_surface,yonder_surface_container:clear(P))),
    {_,After,_}=yonder_death:plan(P,id(i(9,corpse)),{10,10,0.5,0.5},{10.5,10.5},epoch(),100),
    ?assertNot(maps:is_key(open_surface,After)),?assertNot(maps:is_key(open_surface_pose,After)),?assertEqual(none,maps:get(open_container,After)).

atomic_projection_moves_only_existing_row_and_fences_whole_parent_test()->
    F=i(4,bread),C=i(3,reed_table_basket),H=host(C),P=open(H,C,p([F])),Actor=maps:get(entity_id,P),
    {ok,Plan}=yonder_surface_container:store(w(H),P,id(C),id(F),epoch()),
    Rows=tree(H,null,tree(F,Actor,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))})),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),Next=apply_writes(Writes,Rows),
    ?assertEqual(id(C),maps:get(container_id,maps:get(id(F),Next))),?assertEqual(id(H),maps:get(container_id,maps:get(id(C),Next))),
    {ok,Take}=yonder_surface_container:take(w(root(Plan)),maps:get(player,Plan),id(C),id(F),epoch()),
    {ok,{mutate,_,_,_,_,_,_,Taken,_}}=request(Take,Next),Recovered=apply_writes(Taken,Next),
    ?assertEqual(Actor,maps:get(container_id,maps:get(id(F),Recovered))),
    Bad=Rows#{id(C)=>(maps:get(id(C),Rows))#{payload=>yonder_transfer_pg:item_payload(C#{contents=>[i(8,bread)]})}},
    ?assertMatch({error,_},request(Plan,Bad)),
    Old=H#{damage=>1},W=(w(H))#{stored_items=>#{id(H)=>Old}},
    {ok,Stored}=yonder_surface_container:store(W,P,id(C),id(F),epoch()),?assertEqual([{id(H),Old}],maps:get(expected_ground,Stored)).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
tree(I,Parent,Rows)->Id=id(I),lists:foldl(fun(C,A)->tree(C,Id,A) end,Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"table-service">>,crypto:hash(sha256,<<"table-service">>),Plan,Rows,#{}).
apply_writes(Writes,Rows)->lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R};({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes).
