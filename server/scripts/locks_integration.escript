#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 C=maps:from_list([{{X,Y},{case X=<16 of true->0;false->-100 end,dirt,-110}}||X<-lists:seq(0,512),Y<-lists:seq(0,128)]),
 File=filename:join(Directory,"vessels.ymap"),ok=yonder_map:save(File,#{width=>512,height=>128,spawn=>{15.95,32.0,0.0},corners=>C}),
 ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),
 check(Now),trade_and_death(Now),nested_decay(Now),
 io:format("PASS locks paired output, attachment reparenting, replay, concurrent picking, reload, decay and key access~n").
check(Now)->
 Metal=yonder_metal:stamp(item(metal,1.0),1000.0,Now),Anvil=item(small_anvil,1.0),Chest=item(chest,20.0),
 P0=(yonder_player:new(<<"locksmith">>,{10.5,10.5}))#{inventory=>[Metal,Anvil,Chest],selected=>0},
 ok=fixture_pg:seed_player(P0),{ok,Saved}=fixture_pg:load_player(<<"locksmith">>),
 P=Saved#{id=>maps:get(entity_id,Saved)},W=#{width=>128,height=>128,items=>#{},walls=>#{}},
 {ok,Forge}=yonder_expansion:plan(W,P,1240,{inv,maps:get(id,Anvil)},Now,fun fixture_pg:next_item_id/0,success),commit(Forge),
 Forged=maps:get(player,Forge),[L]=[I||I<-maps:get(inventory,Forged),maps:get(type,I)=:=lock],
 [K]=[I||I<-maps:get(inventory,Forged),maps:get(type,I)=:=key],Ref=maps:get(id,L),Ref=maps:get(lock_id,K),
 {ok,R1}=fixture_pg:load_player(<<"locksmith">>),true=yonder_lock:has_key(R1,L),
 Selected=select(Forged,Ref),commit((yonder_economy:plan(Forged,Selected,[]))#{expansion=>true}),
 Cid=maps:get(id,Chest),
 {ok,Fit}=yonder_lock:plan(W,Selected,1250,{inv,Cid},Now,fun fixture_pg:next_item_id/0,success),commit(Fit),
 {ok,R2}=fixture_pg:load_player(<<"locksmith">>),{ok,Locked}=yonder_player:item_by_id(R2,Cid),
 L=yonder_lock:lock(Locked),[]=yonder_item:contents(Locked),
 {C,World}=get(fixture_pg),{ok,#{container_id:=Cid}}=yonder_pg:execute(C,{get_entity,World,Ref}),
 After=maps:get(player,Fit),
 {ok,Drop}=yonder_transfer:drop(After,Cid,{10,10,0.5,0.5}),commit(Drop),
 [{put,Ground}]=maps:get(ground,Drop),
 {_,_,Loaded}=fixture_pg:load_world(),L=yonder_lock:lock(maps:get(Cid,Loaded)),
 %% Two distinct players finish picking the same lock. Only one commit wins.
 Thief=thief(<<"picker1">>),Rival=thief(<<"picker2">>),WG=W#{items=>#{Cid=>Ground}},
 {ok,Pick}=yonder_lock:plan(WG,Thief,1252,{item,Cid},Now,fun fixture_pg:next_item_id/0,success),
 {ok,Race}=yonder_lock:plan(WG,Rival,1252,{item,Cid},Now,fun fixture_pg:next_item_id/0,success),
 Q=project(Pick),RQ=project(Race),{ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),{error,_}=yonder_pg:execute(C,RQ),
 {ok,Recovered}=fixture_pg:load_player(<<"picker1">>),{ok,L}=yonder_player:item_by_id(Recovered,Ref),false=yonder_lock:has_key(Recovered,L),
 {ok,#{container_id:=PickerId}}=yonder_pg:execute(C,{get_entity,World,Ref}),PickerId=maps:get(entity_id,Recovered),
 %% Refit without a key, then destroy the host: the original lock spills.
 [{put,Unlocked}]=maps:get(ground,Pick),Picked=maps:get(player,Pick),Again=select(Picked,Ref),
 commit((yonder_economy:plan(Picked,Again,[]))#{expansion=>true}),
 {ok,Refit}=yonder_lock:plan(W#{items=>#{Cid=>Unlocked}},Again,1250,{item,Cid},Now,fun fixture_pg:next_item_id/0,success),commit(Refit),
 [{put,Relocked}]=maps:get(ground,Refit),
 Rows=rows([Relocked]),{ok,DQ}=yonder_burial_pg:ground_decay(World,1,uuid(),crypto:hash(sha256,<<"decay">>),{Relocked,gone},Rows),
 {ok,_,committed}=yonder_pg:execute(C,DQ),{ok,#{container_id:=null}}=yonder_pg:execute(C,{get_entity,World,Ref}),
 {_,_,Spilled}=fixture_pg:load_world(),true=yonder_lock:has_key(R1,maps:get(Ref,Spilled)),
 %% Exercise production worker loading, including non-container door attachments.
 DoorId=fixture_pg:next_item_id(),Lock2=item(lock,0.5),
 Building=(item(building_plan,20.0))#{id=>DoorId,tile_x=>12,tile_y=>12,sections=>#{{h,12,12}=>#{type=>wooden_door,progress=>10,required=>10,fitted_lock=>Lock2}}},
 ok=fixture_pg:save_ground_item(Building),
 {ok,Objects}=yonder_pg_load:objects(C,World,1,0,0),
 [BuildingLoaded]=[I||{item,I}<-maps:get(surface,Objects),maps:get(id,I)=:=DoorId],
 [Lock2]=yonder_lock:attachments(BuildingLoaded),ok.
trade_and_death(Now)->
 L=item(lock,0.5),Chest=(item(chest,20.0))#{fitted_lock=>L,contents=>[item(rock,0.2)]},
 PA=(yonder_player:new(<<"donor">>,{255.75,10.5}))#{inventory=>[Chest]},
 PB=yonder_player:new(<<"recipient">>,{256.25,10.5}),
 ok=fixture_pg:seed_player(PA),ok=fixture_pg:seed_player(PB),
 {ok,A0}=fixture_pg:load_player(<<"donor">>),{ok,B0}=fixture_pg:load_player(<<"recipient">>),
 A=A0#{id=>maps:get(entity_id,A0)},B=B0#{id=>maps:get(entity_id,B0)},Cid=maps:get(id,Chest),Lid=maps:get(id,L),
 T=#{sides=>#{maps:get(id,A)=>#{offer=>[{Cid,Chest,0}]},maps:get(id,B)=>#{offer=>[]}}},
 {AN,BN}=yonder_trade:exchange(A,B,T,fun fixture_pg:next_item_id/0),
 Plan=(yonder_economy:plan(A,AN,[]))#{trade_exchange=>yonder_economy:plan(B,BN,[]),trade_id=>9},
 {C,W}=get(fixture_pg),{ok,AR}=yonder_pg:execute(C,{get_entity,W,maps:get(id,A)}),{ok,BR}=yonder_pg:execute(C,{get_entity,W,maps:get(id,B)}),
 Rows=(rows([Chest]))#{maps:get(id,A)=>AR,maps:get(id,B)=>BR},
 {ok,Q}=yonder_trade_pg:request(W,1,uuid(),crypto:hash(sha256,<<"trade">>),Plan,Rows,#{}),
 {ok,R,committed}=yonder_pg:execute(C,Q),{ok,R,replayed}=yonder_pg:execute(C,Q),
 {ok,#{container_id:=Cid,region_x:=1}}=yonder_pg:execute(C,{get_entity,W,Lid}),
 {ok,Loaded}=fixture_pg:load_player(<<"recipient">>),{ok,Locked}=yonder_player:item_by_id(Loaded,Cid),L=yonder_lock:lock(Locked),
 CorpseId=fixture_pg:next_item_id(),
 {Death,_,_}=yonder_death:plan(BN#{condition=>yonder_condition:new()},CorpseId,{256,10,0.25,0.5},{256.25,10.5},Now,erlang:monotonic_time(microsecond)),
 {ok,BRow}=yonder_pg:execute(C,{get_entity,W,maps:get(id,B)}),
 DRows=(rows([Locked]))#{maps:get(id,B)=>BRow,CorpseId=>absent},
 {ok,DQ}=yonder_death_pg:request(W,1,uuid(),crypto:hash(sha256,<<"death">>),Death,DRows),
 {ok,DR,committed}=yonder_pg:execute(C,DQ),{ok,DR,replayed}=yonder_pg:execute(C,DQ),
 {ok,#{container_id:=Cid}}=yonder_pg:execute(C,{get_entity,W,Lid}),
 {ok,Objects}=yonder_pg_load:objects(C,W,1,8,0),
 [Corpse]=[I||{item,I}<-maps:get(surface,Objects),maps:get(id,I)=:=CorpseId],
 [Stored]=yonder_item:contents(Corpse),L=yonder_lock:lock(Stored),
 false=yonder_lock:allowed(B,Stored),ok.
nested_decay(Now)->
 L=item(lock,0.5),Lid=maps:get(id,L),
 Chest=(item(chest,20.0))#{damage=>99,last_decay_ms=>Now-86400000,fitted_lock=>L,contents=>[item(rock,0.2)]},
 Corpse=(item(corpse,20.0))#{tile_x=>15,tile_y=>15,contents=>[Chest]},
 ok=fixture_pg:save_ground_item(Corpse),{ok,After}=yonder_item:advance(Corpse,Now,[]),
 {C,W}=get(fixture_pg),{ok,Q}=yonder_burial_pg:ground_decay(W,1,uuid(),crypto:hash(sha256,<<"nested-decay">>),{Corpse,After},rows([Corpse])),
 {ok,R,committed}=yonder_pg:execute(C,Q),{ok,R,replayed}=yonder_pg:execute(C,Q),
 Cid=maps:get(id,Corpse),{ok,#{container_id:=Cid}}=yonder_pg:execute(C,{get_entity,W,Lid}),
 {ok,Objects}=yonder_pg_load:objects(C,W,1,0,0),
 [Reloaded]=[I||{item,I}<-maps:get(surface,Objects),maps:get(id,I)=:=Cid],
 [lock,rock]=lists:sort([maps:get(type,I)||I<-yonder_item:contents(Reloaded)]),ok.
select(P,Id)->{ok,Index}=yonder_player:item_index(P,Id),P#{selected=>Index}.
thief(Name)->
 P0=yonder_player:new(Name,{10.5,10.5}),P=P0#{inventory=>[item(lockpicks,0.05)],selected=>0,skills=>(maps:get(skills,P0))#{lockpicking=>100.0}},
 ok=fixture_pg:seed_player(P),{ok,S}=fixture_pg:load_player(Name),S#{id=>maps:get(entity_id,S)}.
item(T,Kg)->yonder_item:new(fixture_pg:next_item_id(),T,90.0,float(Kg)).
commit(Plan)->{C,_}=get(fixture_pg),Q=project(Plan),
 {ok,R,committed}=yonder_pg:execute(C,Q),{ok,R,replayed}=yonder_pg:execute(C,Q),ok.
project(Plan) ->
 {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(entity_id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
 Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan)]++[I||{_,I}<-maps:get(read_ground,Plan,[])],
 Rows=(rows(Is))#{A=>PR},
 {ok,Q}=yonder_expansion_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Rows,#{}),Q.
rows(Is) ->
 {C,W}=get(fixture_pg),Ids=lists:usort(lists:append([ids(I)||I<-Is])),
 maps:from_list([{Id,case yonder_pg:execute(C,{get_entity,W,Id}) of {ok,R}->R;not_found->absent end}||Id<-Ids]).
ids(I)->[maps:get(id,I)|lists:append([ids(C)||C<-yonder_lock:children(I)])].
uuid()-><<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).
