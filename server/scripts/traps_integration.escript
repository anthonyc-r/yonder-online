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
 storage_cycle(Now),race(Now),animal_crossing(Now),
 io:format("PASS traps attachment carriage, atomic wounds, single charge, replay and reload~n").
storage_cycle(Now)->
 Trap=item(trap_thorn_lash),Basket=item(twig_basket),
 P0=(yonder_player:new(<<"setter">>,{10.0,10.0}))#{inventory=>[Trap,Basket],selected=>0},
 ok=fixture_pg:seed_player(P0),{ok,S}=fixture_pg:load_player(<<"setter">>),P=S#{id=>maps:get(entity_id,S)},
 {ok,Set}=yonder_trap:plan(world([]),P,1600,{inv,maps:get(id,Basket)},Now,fun fixture_pg:next_item_id/0,success),commit(Set),
 After=maps:get(player,Set),{ok,Fitted}=yonder_player:item_by_id(After,maps:get(id,Basket)),
 {ok,Drop}=yonder_transfer:drop(After,maps:get(id,Basket),{10,10,0.5,0.5}),commit(Drop),
 [{put,Ground}]=maps:get(ground,Drop),
 {ok,Reloaded}=fixture_pg:load_player(<<"setter">>),[]=maps:get(inventory,Reloaded),
 Taker=player(<<"taker">>),{ok,Take}=yonder_transfer:take_ground(world([Ground]),Taker,Ground),commit(Take),
 Carry=maps:get(player,Take),{ok,Carried}=yonder_player:item_by_id(Carry,maps:get(id,Basket)),
 true=yonder_trap:armed(yonder_trap:storage(Carried),Now),
 B=(yonder_economy:plan(Carry,Carry,[]))#{expansion=>true,read_ground=>[],now=>Now},
 Hit=yonder_trap:trigger(B,carried,Carried,fitted,Carried,yonder_trap:storage(Carried)),commit(Hit),
 {ok,Hurt}=fixture_pg:load_player(<<"taker">>),
 true=yonder_condition:total_damage(maps:get(condition,Hurt))>0,
 {ok,Spent}=yonder_player:item_by_id(Hurt,maps:get(id,Basket)),
 false=yonder_trap:armed(yonder_trap:storage(Spent),Now),
 true=maps:get(id,yonder_trap:storage(Fitted))=:=maps:get(id,yonder_trap:storage(Spent)),ok.
race(Now)->
 Trap=(item(trap_wooden_pit))#{tile_x=>12,tile_y=>10,ox=>0.5,oy=>0.5,fixed=>true,
  trap=>#{state=>armed,armed_at=>Now,expires=>Now+72*3600000,component_quality=>80.0}},
 ok=fixture_pg:save_ground_item(Trap),A=player(<<"victim_a">>),B=player(<<"victim_b">>),
 Make=fun(P)->Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},yonder_trap:trigger(Base,ground,Trap,self,Trap,Trap) end,
 AQ=project(Make(A)),BQ=project(Make(B)),{C,_}=get(fixture_pg),
 {ok,R,committed}=yonder_pg:execute(C,AQ),{ok,R,replayed}=yonder_pg:execute(C,AQ),{error,_}=yonder_pg:execute(C,BQ),
 {ok,AH}=fixture_pg:load_player(<<"victim_a">>),{ok,BH}=fixture_pg:load_player(<<"victim_b">>),
 true=yonder_condition:total_damage(maps:get(condition,AH))>0,
 0.0=yonder_condition:total_damage(maps:get(condition,BH)),
 {_,_,Items}=fixture_pg:load_world(),false=yonder_trap:armed(maps:get(maps:get(id,Trap),Items),Now),ok.
world(Is)->#{width=>512,height=>128,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
player(Name)->ok=fixture_pg:seed_player(yonder_player:new(Name,{10.0,10.0})),{ok,P}=fixture_pg:load_player(Name),P#{id=>maps:get(entity_id,P)}.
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

animal_crossing(Now)->
 {C,W}=get(fixture_pg),
 Trap=(item(trap_spring_spear))#{trap_edge=>{h,14,10},trap=>#{state=>armed,expires=>Now+100000,armed_at=>Now}},
 Door=(item(building_plan))#{tile_x=>14,tile_y=>10,ox=>0.5,oy=>0.5,fixed=>true,finished=>true,tiles=>[{14,10}],
  sections=>#{{h,14,10}=>#{type=>wooden_doorway,progress=>10,required=>10,fitted_trap=>Trap}}},
 ok=fixture_pg:save_ground_item(Door),
 Aid=fixture_pg:allocate(animal),Old=yonder_animal:new(Aid,guard,{14.5,9.8},Now,{W,Aid}),
 ok=epgsql:with_transaction(C,fun(_)->yonder_animal_pg:publish(C,W,yonder_pg:animal_apply(C,W,0,[{Aid,0,0}],[{put,yonder_animal_pg:row(Old)}])),ok end),
 {ok,Row}=yonder_pg:execute(C,{get_entity,W,Aid}),
 New=Old#{tile_y=>10,oy=>0.2},
 %% The unobserved guard path receives reference-only door payloads.
 View=world([yonder_lock:payload(Door)]),
 ok=epgsql:with_transaction(C,fun(_)->yonder_trap_pg:guard_move(C,W,Row,Old,New,View,Now) end,#{ensure_committed=>true,reraise=>true}),
 {ok,Stored}=yonder_pg:execute(C,{get_entity,W,Aid}),#{item:=Hurt}=binary_to_term(maps:get(payload,Stored),[safe]),
 true=maps:get(health,maps:get(animal,Hurt))<maps:get(health,maps:get(animal,Old)),
 true=maps:get(trap_slow_until,maps:get(animal,Hurt))>Now,
 {ok,Charge}=yonder_pg:execute(C,{get_entity,W,maps:get(id,Trap)}),#{item:=Spent}=binary_to_term(maps:get(payload,Charge),[safe]),
 false=yonder_trap:armed(Spent,Now),ok.
