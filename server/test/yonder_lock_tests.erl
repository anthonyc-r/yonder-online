-module(yonder_lock_tests).
-include_lib("eunit/include/eunit.hrl").
i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
p(Is)->(yonder_player:new(<<"locks">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
world(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
ground(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
key(L)->(i(2,key))#{lock_id=>maps:get(lock_id,L)}.
level(P,S,N)->P#{skills=>(maps:get(skills,P))#{S=>N}}.
alloc()->yonder_identity:entity(item,1000+erlang:unique_integer([positive])).
plan(W,P,A,T,Roll)->yonder_expansion:plan(W,P,A,T,erlang:system_time(millisecond),fun alloc/0,Roll).
output(Plan,T)->hd([I||I<-maps:get(inventory,maps:get(player,Plan)),maps:get(type,I)=:=T]).

forged_pair_and_copy_test()->
    Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp((i(1,metal))#{weight=>1.0},1000.0,Now),Anvil=i(3,small_anvil),
    P=level(p([Metal,Anvil]),blacksmithing,70.0),
    {ok,Craft}=plan(world([]),P,1240,{inv,maps:get(id,Anvil)},success),
    Lock=output(Craft,lock),Key=output(Craft,key),
    ?assertNotEqual(maps:get(id,Lock),maps:get(id,Key)),
    ?assertEqual(maps:get(id,Lock),maps:get(lock_id,Key)),
    ?assertEqual(0.5,yonder_item:weight(Lock)),?assertEqual(0.05,yonder_item:weight(Key)),
    ?assert(yonder_lock:has_key(maps:get(player,Craft),Lock)),
    Clay=(i(4,clay))#{weight=>0.2},Molder=level(p([Key,Clay]),pottery,60.0),
    {ok,Molding}=plan(world([]),Molder,1242,{inv,maps:get(id,Clay)},success),Mold=output(Molding,key_mold),
    ?assertEqual(Key,output(Molding,key)),?assertEqual(maps:get(lock_id,Key),maps:get(lock_id,Mold)),
    Caster=level(p([Metal,Mold]),blacksmithing,60.0),
    {ok,Casting}=plan(world([]),Caster,1243,{inv,maps:get(id,Mold)},success),
    Duplicate=output(Casting,key),WornMold=output(Casting,key_mold),
    ?assert(exact_damage(WornMold)>0 andalso exact_damage(WornMold)<1),?assertNotEqual(maps:get(id,Key),maps:get(id,Duplicate)),
    ?assert(yonder_lock:has_key(p([Duplicate]),Lock)),
    {ok,Failed}=plan(world([]),Caster,1243,{inv,maps:get(id,Mold)},fail),
    ?assert(exact_damage(output(Failed,key_mold))>0 andalso exact_damage(output(Failed,key_mold))<1),
    ?assertEqual([], [I||I<-maps:get(inventory,maps:get(player,Failed)),maps:get(type,I)=:=key]),
    ?assertEqual(1.0,yonder_item:weight(output(Failed,metal))),
    ?assertEqual(1,yonder_item:damage(output(Failed,metal))),
    ?assertMatch({error,_},plan(world([]),Caster#{inventory=>[maps:remove(temperature,Metal),Mold]},1243,{inv,maps:get(id,Mold)},success)).

all_metals_and_station_test()->
    Now=erlang:system_time(millisecond),
    lists:foreach(fun(M)->
        Density=maps:get(density,yonder_metal:properties(M)),
        Metal=yonder_metal:stamp((i(1,metal))#{material=>M,weight=>2.0},1600.0,Now),Anvil=i(3,large_anvil),
        {ok,Plan}=plan(world([]),p([Metal,Anvil]),1240,{inv,maps:get(id,Anvil)},success),
        L=output(Plan,lock),K=output(Plan,key),
        ?assert(abs(yonder_item:weight(L)+yonder_item:weight(K)-0.55*Density)<0.000001),
        ?assertEqual(M,yonder_item:material(K)),
        ?assert(exact_damage(output(Plan,large_anvil))>0 andalso exact_damage(output(Plan,large_anvil))<1)
    end,yonder_metal:metals()).

fit_access_recover_test()->
    L=(i(1,lock))#{damage=>7},K=key(L),C=ground((i(3,chest))#{contents=>[i(4,rock)]}),Id=maps:get(id,C),
    P=p([L]),{ok,Fit}=plan(world([C]),P,1250,{item,Id},success),
    [{put,Locked}]=maps:get(ground,Fit),Empty=maps:get(player,Fit),
    ?assertEqual(maps:remove(last_decay_ms,L),maps:remove(last_decay_ms,yonder_lock:lock(Locked))),?assertNot(yonder_lock:allowed(Empty,Locked)),
    ?assertNot(yonder_lock:allowed(p([(i(20,key))#{lock_id=>999}]),Locked)),
    ?assertNot(yonder_lock:allowed(p([(i(20,chest))#{contents=>[K]}]),Locked)),
    ?assert(yonder_lock:allowed(p([K]),Locked)),
    ?assertEqual(yonder_item:contents(C),yonder_item:contents(Locked)),
    ?assertMatch({error,_},yonder_transfer:take_stored(world([Locked]),Empty,Locked,maps:get(id,i(4,rock)))),
    ?assertMatch({error,_},yonder_container:store(world([Locked]),p([i(5,rock)]),Id,maps:get(id,i(5,rock)),1000)),
    ?assertMatch({ok,_},yonder_transfer:take_ground(world([Locked]),Empty,Locked)),
    ?assertMatch({error,_},plan(world([Locked]),p([i(6,lock)]),1250,{item,Id},success)),
    {ok,Removed}=plan(world([Locked]),p([K]),1251,{item,Id},success),
    ?assertEqual(maps:remove(last_decay_ms,L),maps:remove(last_decay_ms,output(Removed,lock))),[{put,Unlocked}]=maps:get(ground,Removed),
    ?assertEqual(none,yonder_lock:lock(Unlocked)),
    ?assertEqual(0,yonder_context:duration_ms(1250,P)),?assertEqual(0,yonder_context:duration_ms(1251,P)).

carried_and_invalid_targets_test()->
    L=i(1,lock),C=i(3,cupboard),P=p([L,C]),
    {ok,Fit}=plan(world([]),P,1250,{inv,maps:get(id,C)},success),
    ?assertEqual(maps:remove(last_decay_ms,L),maps:remove(last_decay_ms,yonder_lock:lock(output(Fit,cupboard)))),
    lists:foreach(fun(T)->Target=ground(i(3,T)),
        ?assertEqual([],yonder_lock:actions(world([Target]),P,{item,maps:get(id,Target)})),
        ?assertMatch({error,_},plan(world([Target]),P,1250,{item,maps:get(id,Target)},success))
    end,[barrel,bookcase,shelf,campfire,furnace,brick_oven,wooden_doorway,ship_hold]),
    ?assertEqual([],yonder_lock:actions(world([]),P,{inv,999})).

pick_floor_fail_success_test()->
    L=i(1,lock),Pick=i(4,lockpicks),C=ground((i(3,chest))#{fitted_lock=>L}),Id=maps:get(id,C),
    Beginner=level(p([Pick]),lockpicking,39.9),
    ?assertEqual(40,yonder_lock:required_skill(L)),
    ?assertMatch({error,_},plan(world([C]),Beginner,1252,{item,Id},success)),
    P=level(Beginner,lockpicking,40.0),
    ?assert(yonder_lock:chance(P,L)>yonder_lock:chance(P,L#{quality=>100.0})),
    {ok,Fail}=plan(world([C]),P,1252,{item,Id},fail),
    ?assert(exact_damage(output(Fail,lockpicks))>0 andalso exact_damage(output(Fail,lockpicks))<1),
    ?assert(maps:get(lockpicking,maps:get(skills,maps:get(player,Fail)))>40.0),
    [{put,Same}]=maps:get(ground,Fail),?assertEqual(C,Same),
    {ok,Success}=plan(world([C]),P,1252,{item,Id},success),
    ?assertEqual(maps:remove(last_decay_ms,L),maps:remove(last_decay_ms,output(Success,lock))),?assertNot(yonder_lock:has_key(maps:get(player,Success),L)),
    ?assert(exact_damage(output(Success,lockpicks))>0 andalso exact_damage(output(Success,lockpicks))<1),
    [{put,Open}]=maps:get(ground,Success),?assertEqual(none,yonder_lock:lock(Open)).

open_door_collision_test()->
    L=i(1,lock),S=#{type=>wooden_door,progress=>10,required=>10,quality=>60.0,damage=>0,open=>true,fitted_lock=>L},
    B=ground((i(3,building_plan))#{finished=>true,sections=>#{{v,11,10}=>S},tiles=>[{10,10}],roofs=>#{}}),
    W=world([B]),NoKey=p([]),Keyed=p([key(L)]),Items=maps:get(items,W),
    ?assertEqual(#{},yonder_expansion:blocked_edges(Items)),
    Blocked=yonder_lock:blocked_edges(Items,NoKey),?assert(maps:is_key({v,11,10},Blocked)),
    ?assertEqual(#{},yonder_lock:blocked_edges(Items,Keyed)),
    {X,_}=yonder_collision:move(Blocked,{10.8,10.5},{11.2,10.5}),?assert(X<11),
    {Back,_}=yonder_collision:move(Blocked,{11.2,10.5},{10.8,10.5}),?assert(Back>11),
    ?assertMatch({error,_},plan(W,NoKey,415,{edge,v,11,10},success)),
    ?assertMatch({ok,_},plan(W,Keyed,415,{edge,v,11,10},success)),
    {ok,Removed}=plan(W,Keyed,1251,{edge,v,11,10},success),
    ?assertEqual(maps:remove(last_decay_ms,L),maps:remove(last_decay_ms,output(Removed,lock))).

payload_identity_decay_test()->
    Now=erlang:system_time(millisecond),L=(i(1,lock))#{last_decay_ms=>Now},
    S=#{type=>wooden_door,progress=>10,required=>10,quality=>60.0,fitted_lock=>L},
    B=ground((i(3,building_plan))#{sections=>#{{h,10,10}=>S}}),
    #{item:=Saved}=binary_to_term(yonder_transfer_pg:item_payload(B),[safe]),
    ?assertNot(maps:is_key(fitted_lock,maps:get({h,10,10},maps:get(sections,Saved)))),
    ?assert(yonder_lock:has_children(Saved)),
    ?assertEqual(B,yonder_lock:restore(Saved#{id=>maps:get(id,B)},[L])),
    ?assertEqual([L],yonder_lock:children(B)),
    {ok,Aged}=yonder_item:advance(B,Now+1,[]),?assertEqual(1,length(yonder_lock:attachments(Aged))),
    Dead=L#{damage=>100},?assertEqual(none,yonder_lock:lock(#{fitted_lock=>Dead})),
    C=(i(4,chest))#{fitted_lock=>L},?assertEqual(20.5,yonder_item:weight(C)),
    lists:foreach(fun(T)->?assertNot(yonder_item:combinable(T)) end,[lock,key,key_mold,lockpicks]),
    ?assertEqual(1.0,maps:get(lockpicking,maps:get(skills,p([])))).

boat_access_test()->
    L=i(1,lock),Base=yonder_vessel:new(maps:get(id,i(3,rowboat)),rowboat,{42.0,42.0},0.0,erlang:system_time(millisecond)),
    V=maps:get(vessel,Base),Hold=(i(4,ship_hold))#{fixed=>true,ship_id=>maps:get(id,Base),hold_capacity=>60,contents=>[i(5,rock)]},
    Ship=Base#{fitted_lock=>L,contents=>[Hold],vessel=>V#{launched=>true,remaining=>[],holds=>[maps:get(id,Hold)]}},W=world([Ship]),
    Run=fun(P,A,I)->yonder_vessel_actions:plan(W#{items=>#{maps:get(id,I)=>I}},P,A,{item,maps:get(id,I)},1000,fun alloc/0,success) end,
    {ok,Board}=Run(p([]),810,Ship),[{put,Boarded}]=maps:get(ground,Board),
    ?assertEqual(0,maps:get(helm,maps:get(vessel,Boarded))),
    ?assertMatch({error,_},Run(maps:get(player,Board),812,Boarded)),
    ?assertMatch({error,_},Run(p([]),820,Ship)),
    ?assertMatch({ok,_},Run(p([key(L)]),820,Ship)),
    ?assertMatch({error,_},yonder_vessel_cargo:take(W,p([]),maps:get(id,Hold),maps:get(id,i(5,rock)))),
    {ok,KeyBoard}=Run(p([key(L)]),810,Ship),[{put,Piloted}]=maps:get(ground,KeyBoard),
    ?assertEqual(1,maps:get(helm,maps:get(vessel,Piloted))).

bounded_overlay_test()->
    Edges=[{v,N,10}||N<-lists:seq(1,2050)],
    <<Len1:32/little,157:16/little,1,1024:16/little,_:5120/binary,
      Len2:32/little,157:16/little,0,1024:16/little,_:5120/binary,
      Len3:32/little,157:16/little,0,2:16/little,_:10/binary>>=yonder_proto:encode({lock_edges,Edges}),
    ?assertEqual({5125,5125,15},{Len1,Len2,Len3}),
    ?assertEqual(<<5:32/little,157:16/little,1,0:16/little>>,yonder_proto:encode({lock_edges,[]})).

host_destruction_and_expired_keys_test()->
    Now=erlang:system_time(millisecond),L=i(1,lock),Key=key(L),
    Expired=Key#{last_decay_ms=>Now-30*86400000},
    ?assert(yonder_lock:has_key(p([Expired]),L)),
    ?assertNot(yonder_lock:has_key(p([Expired#{damage=>100}]),L)),
    Door=#{type=>wooden_door,progress=>10,required=>10,quality=>80.0,damage=>99,last_decay_ms=>Now-86400000,fitted_lock=>L},
    B=ground((i(3,building_plan))#{finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>Door},roofs=>#{}}),
    {ok,Decayed}=yonder_item:advance(B,Now,[]),
    ?assertEqual([],yonder_lock:attachments(Decayed)),
    ?assertMatch([#{id:=_}],yonder_lock:released(B,Decayed)),
    ?assertEqual(maps:get(id,L),maps:get(id,hd(yonder_lock:released(B,Decayed)))),
    {ok,Destroyed}=plan(world([B]),p([i(4,metal_hammer)]),400,{edge,h,10,10},success),
    ?assert(lists:any(fun({put,I})->maps:get(id,I)=:=maps:get(id,L);(_)->false end,maps:get(ground,Destroyed))),
    ExpiredLock=L#{last_decay_ms=>Now-30*86400000},
    ?assertEqual([],yonder_lock:released(#{fitted_lock=>ExpiredLock},gone)).

nested_host_decay_test()->
    Now=erlang:system_time(millisecond),L=i(1,lock),
    Chest=(i(3,chest))#{damage=>99,last_decay_ms=>Now-86400000,fitted_lock=>L,contents=>[i(4,rock)]},
    Corpse=(i(5,corpse))#{contents=>[Chest]},
    {ok,After}=yonder_item:advance(Corpse,Now,[]),
    Cs=yonder_item:contents(After),
    ?assertEqual(1,length([C||C<-Cs,maps:get(id,C)=:=maps:get(id,L)])),
    ?assertEqual([lock,rock],lists:sort([maps:get(type,C)||C<-Cs])).

deck_container_lock_test()->
    BoatLock=i(1,lock),ChestLock=i(6,lock),Pick=i(7,lockpicks),
    Base=yonder_vessel:new(maps:get(id,i(3,rowboat)),rowboat,{42.0,42.0},0.0,erlang:system_time(millisecond)),
    V=maps:get(vessel,Base),Chest=(i(4,chest))#{fitted_lock=>ChestLock,ship_id=>maps:get(id,Base),contents=>[i(5,rock)]},
    Ship=Base#{fitted_lock=>BoatLock,contents=>[Chest],vessel=>V#{launched=>true,remaining=>[]}},W=world([Ship]),
    Key=key(BoatLock),P=level(p([Pick,Key]),lockpicking,100.0),Cid=maps:get(id,Chest),
    ?assertEqual(none,yonder_water:source(W,P,Cid)),
    ?assertMatch({error,_},yonder_vessel_cargo:take(W,P,Cid,maps:get(id,i(5,rock)))),
    ?assertMatch({ok,_},plan(W,P,1252,{contained,Cid},success)),
    ?assertMatch({error,_},plan(W,p([Pick]),1252,{contained,Cid},success)).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
