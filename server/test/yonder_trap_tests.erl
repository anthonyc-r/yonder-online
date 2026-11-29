-module(yonder_trap_tests).
-include_lib("eunit/include/eunit.hrl").
time_ms()->erlang:system_time(millisecond).
i(Id,T)->yonder_item:new(Id,T,80.0).
p(Is)->(yonder_player:new(<<"camper">>,{10.0,10.0}))#{id=>1,entity_id=>1,inventory=>Is,selected=>0}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
plan(W,P,A,T)->plan(W,P,A,T,success).
plan(W,P,A,T,Roll)->yonder_expansion:plan(W,P,A,T,time_ms(),fun()->100 end,Roll).
sel(P,Id)->{ok,N}=yonder_player:item_index(P,Id),P#{selected=>N}.
armed(T)->(at(i(50,T)))#{fixed=>true,trap=>#{state=>armed,expires=>time_ms()+100000,armed_at=>time_ms(),component_quality=>80.0}}.

roster_and_ids_test()->
 ?assertEqual(12,length(yonder_trap:types())),
 ?assertEqual(416,yonder_catalogue:type_id(trap_peg)),
 ?assertEqual(439,yonder_catalogue:type_id(trap_clue)),
 As=[A||#{action:=A}<-yonder_catalogue:recipes()],?assertEqual(length(As),length(lists:usort(As))),
 ?assert(lists:all(fun(A)->not lists:member(A,As) end,lists:seq(1600,1621))),
 ?assertEqual(74,yonder_proto:protocol_version()).

beginner_storage_and_carriage_test()->
 P=p([i(2,trap_thorn_lash),i(3,twig_basket),i(4,crafting_knife)]),
 {ok,Set}=plan(w([]),P,1600,{inv,3}),After=maps:get(player,Set),
 {ok,Basket}=yonder_player:item_by_id(After,3),Trap=yonder_trap:storage(Basket),
 ?assert(yonder_trap:armed(Trap,time_ms())),
 ?assert(maps:get(quality,Trap)>=7.0 andalso maps:get(quality,Trap)=<10.0),
 ?assertEqual([],yonder_item:contents(Basket)),?assertEqual(3,maps:get(close_trap_container,Set)),
 ?assertEqual(none,yonder_player:item_by_id(After,2)),
 {ok,Drop}=yonder_transfer:drop(After,3,{10,10,0.5,0.5}),[{put,Ground}]=maps:get(ground,Drop),
 ?assertEqual(Trap,yonder_trap:storage(Ground)),
 ?assertEqual(none,yonder_trap:crossing(w([Ground]),{10.0,10.5},{11.0,10.5},time_ms(),0)),
 Searcher=sel(After,4),{ok,Search}=plan(w([]),Searcher,1617,{inv,3}),
 ?assertEqual(maps:get(skills,Searcher),maps:get(skills,maps:get(player,Search))),
 Known=Searcher#{trap_known=>#{2=>true}},
 {ok,Disarmed}=plan(w([]),Known,1618,{inv,3}),
 {ok,Safe}=yonder_player:item_by_id(maps:get(player,Disarmed),3),?assertNot(yonder_trap:armed(yonder_trap:storage(Safe),time_ms())).

storage_trigger_wounds_and_spends_test()->
 Trap=maps:remove(fixed,armed(trap_thorn_lash)),Basket=(i(3,twig_basket))#{fitted_trap=>Trap},P=p([Basket]),
 Base=(yonder_economy:plan(P,P,[]))#{now=>time_ms()},
 Plan=yonder_trap:trigger(Base,carried,Basket,fitted,Basket,Trap),
 Next=maps:get(player,Plan),{ok,Spent}=yonder_player:item_by_id(Next,3),
 ?assertNot(yonder_trap:armed(yonder_trap:storage(Spent),time_ms())),
 ?assert(yonder_condition:total_damage(maps:get(condition,Next))>0),
 ?assertNot(yonder_condition:is_dead(maps:get(condition,Next))),
 ?assertEqual(0.6,yonder_trap:speed(maps:get(condition,Next),time_ms())).

pit_stages_and_rearm_cost_test()->
 P=p([i(2,metal_shovel),i(3,wooden_spikes),(i(4,fibre))#{weight=>1.0}]),
 {ok,Dig}=plan(w([]),P,1612,{tile,10,10}),[{put,Pit}]=maps:get(ground,Dig),
 ?assertEqual(dug,maps:get(state,maps:get(trap,Pit))),
 {ok,Fit}=plan(w([Pit]),sel(maps:get(player,Dig),3),1613,{item,100}),[{put,Fitted}]=maps:get(ground,Fit),
 ?assertEqual(fitted,maps:get(state,maps:get(trap,Fitted))),
 {ok,Arm}=plan(w([Fitted]),sel(maps:get(player,Fit),4),1615,{item,100}),[{put,Armed}]=maps:get(ground,Arm),
 ?assert(yonder_trap:armed(Armed,time_ms())),
 ?assertEqual(trap_wooden_pit,maps:get(type,Armed)),
 Spent=Armed#{trap=>(maps:get(trap,Armed))#{state=>spent}},
 ReArmer=(sel(maps:get(player,Arm),4))#{trap_known=>#{100=>true}},
 {error,Error}=plan(w([Spent]),ReArmer,1621,{item,100}),
 ?assertNotEqual(nomatch,binary:match(Error,<<"wooden spikes">>)).

failed_spike_fitting_preserves_mass_test()->
 Pit=(at(i(100,trap_pit_site)))#{fixed=>true,trap=>#{state=>dug}},
 lists:foreach(fun({Type,Action,Metal,Kg})->
  Other=i(2,Type),Spikes=(i(3,Type))#{material=>Metal,weight=>Kg,damage=>20},
  P=sel(p([Other,Spikes]),3),
  {ok,Failed}=plan(w([Pit]),P,Action,{item,100},fail),
  ?assertEqual([{put,Pit}],maps:get(ground,Failed)),
  {ok,After}=yonder_player:item_by_id(maps:get(player,Failed),3),
  ?assertEqual(Kg,yonder_item:weight(After)),?assertEqual(21,yonder_item:damage(After)),
  ?assertEqual({ok,Other},yonder_player:item_by_id(maps:get(player,Failed),2)),
  Short=sel(p([Other,Spikes#{weight=>Kg/2}]),3),
  ?assertMatch({error,_},plan(w([Pit]),Short,Action,{item,100},fail))
 end,[{wooden_spikes,1613,pine,1.0},{metal_spikes,1614,bronze,maps:get(density,yonder_metal:properties(bronze))}]).

failed_charge_preserves_attempted_materials_test()->
 Pit=(armed(trap_wooden_pit))#{trap=>#{state=>spent,component_quality=>80.0}},
 Materials=[(i(2,fibre))#{weight=>0.05},(i(3,fibre))#{weight=>0.1},(i(4,fibre))#{weight=>1.0},
            (i(5,wooden_spikes))#{weight=>1.0},(i(6,wooden_spikes))#{weight=>1.0}],
 P=(p(Materials))#{trap_known=>#{50=>true}},
 {ok,Failed}=plan(w([Pit]),P,1621,{item,50},fail),
 ?assertEqual([{put,Pit}],maps:get(ground,Failed)),
 lists:foreach(fun(Before)->
  Id=maps:get(id,Before),{ok,After}=yonder_player:item_by_id(maps:get(player,Failed),Id),
  ?assertEqual(yonder_item:weight(Before),yonder_item:weight(After)),
  ?assertEqual(case lists:member(Id,[2,3,5]) of true->1;false->0 end,yonder_item:damage(After))
 end,Materials),
 Missing=P#{inventory=>lists:sublist(Materials,3)},
 ?assertMatch({error,_},plan(w([Pit]),Missing,1621,{item,50},fail)).

failed_cover_uses_normal_material_breakage_test()->
 Pit=(armed(trap_wooden_pit))#{trap=>#{state=>fitted,component_quality=>80.0}},
 Fibre=(i(2,fibre))#{weight=>0.1,damage=>99},
 {ok,Failed}=plan(w([Pit]),p([Fibre]),1615,{item,50},fail),
 ?assertEqual([{put,Pit}],maps:get(ground,Failed)),
 ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Failed),2)).

swept_crossing_and_expiry_test()->
 T=armed(trap_wooden_pit),W=w([T]),
 ?assertMatch({50,self,_,_},yonder_trap:crossing(W,{9.0,10.5},{12.0,10.5},time_ms(),0)),
 ?assertEqual(none,yonder_trap:crossing(W,{9.0,10.9},{12.0,10.9},time_ms(),0)),
 ?assertEqual(none,yonder_trap:crossing(W,{9.0,10.5},{12.0,10.5},time_ms(),1)),
 Expired=yonder_trap:expire(T,time_ms()+100001),?assertNot(yonder_trap:armed(Expired,time_ms())),
 ?assertEqual(none,yonder_trap:crossing(w([Expired]),{9.0,10.5},{12.0,10.5},time_ms(),0)),
 Index=yonder_trap:index(maps:get(items,W)),?assertEqual(#{},yonder_trap:index_replace(Index,T,#{})).

door_both_directions_test()->
 T=(armed(trap_door_rocks))#{trap_edge=>{h,10,10}},
 Door=(at(i(30,building_plan)))#{tiles=>[{10,10}],sections=>#{{h,10,10}=>#{type=>wooden_door,progress=>10,required=>10,fitted_trap=>T}}},
 W=w([Door]),
 ?assertEqual(yonder_trap:claims(Door),yonder_trap:claims(yonder_lock:payload(Door))),
 ?assert(yonder_trap:needs_job(yonder_lock:payload(Door))),
 ?assertMatch({30,{section,{h,10,10}},_,_},yonder_trap:crossing(W,{10.5,9.9},{10.5,10.1},time_ms(),0)),
 ?assertMatch({30,_,_,_},yonder_trap:crossing(W,{10.5,10.1},{10.5,9.9},time_ms(),0)),
 ?assertEqual(none,yonder_trap:crossing(W,{10.5,9.9},{10.5,9.95},time_ms(),0)).

all_traps_bounded_damage_test()->
 lists:foreach(fun(T)->I=(armed(T))#{quality=>100.0,material=>steel},D=yonder_trap:damage(I),
  ?assert(D>=0),?assert(D=<60),?assertEqual(T,maps:get(type,I)),
  ?assertEqual(0.0,yonder_trap:damage(I#{damage=>100})) end,yonder_trap:types()).

slow_survives_save_but_not_death_test()->
 C=yonder_trap:slow(yonder_condition:new(),6,time_ms()),Until=maps:get(trap_slow_until,C),
 ?assertEqual(Until,maps:get(trap_slow_until,yonder_trap:slow(C,6,time_ms()+1000))),
 Saved=yonder_condition:from_store(yonder_condition:to_store(C)),?assertEqual(0.6,yonder_trap:speed(Saved,Until-1)),
 ?assertEqual(1.0,yonder_trap:speed(Saved,Until)),
 ?assertEqual(1.0,yonder_trap:speed(yonder_condition:respawn(Saved),time_ms())).

attachment_identity_and_safe_release_test()->
 T=armed(trap_thorn_lash),L=i(51,lock),I=(at(i(3,chest)))#{fitted_trap=>T,fitted_lock=>L},
 Payload=yonder_lock:payload(I),?assertNot(maps:is_key(fitted_trap,Payload)),
 ?assertEqual(T,yonder_trap:storage(yonder_lock:restore(Payload,yonder_lock:attachments(I)))),
 Released=yonder_lock:released(I,gone,time_ms(),[]),
 [Safe]=[R||R<-Released,maps:get(type,R)=:=trap_thorn_lash],?assertNot(yonder_trap:armed(Safe,time_ms())).

search_and_setup_timing_test()->
 P=p([]),?assertEqual(10000,yonder_trap:search_ms(none,P)),
 ?assertEqual(28000,yonder_trap:search_ms((armed(trap_jaw))#{quality=>100.0},P)),
 ?assertEqual(60000,yonder_trap:duration(w([]),P,1600,{inv,999})),
 Expert=P#{skills=>(maps:get(skills,P))#{hunting=>100.0}},?assertEqual(30000,yonder_trap:duration(w([]),Expert,1600,{inv,999})).

no_hidden_mechanics_in_public_records_test()->
 I=armed(trap_jaw),Public=yonder_trap:public(I),?assertEqual(trap_clue,maps:get(type,Public)),?assertEqual(1.0,maps:get(quality,Public)),
 Packet=yonder_proto:encode({item_spawned,I}),
 <<_:32,108:16/little,50:64/little,Type:16/little,_/binary>>=Packet,
 ?assertEqual(yonder_catalogue:type_id(trap_clue),Type).

spacing_claims_match_half_tile_grid_test()->
 A=armed(trap_cord_snare),B=A#{id=>51,tile_x=>11},
 Near=A#{id=>52,trap_edge=>{v,11,10}},
 Shared=fun(X,Y)->ordsets:intersection(ordsets:from_list(yonder_trap:claims(X)),ordsets:from_list(yonder_trap:claims(Y))) end,
 ?assertEqual([],Shared(A,B)),?assertNotEqual([],Shared(A,Near)),?assertNotEqual([],Shared(A,A)).

primitive_component_and_storage_crafting_test()->
 lists:foreach(fun(A)->
  P=p([i(1,crude_knife),(i(2,stick))#{weight=>2.0},(i(3,log))#{weight=>4.0}]),
  Target=case A of 1473->3;_->2 end,
  {ok,Made}=plan(w([]),P,A,{inv,Target}),
  {ok,Component}=yonder_player:item_by_id(maps:get(player,Made),100),
  ?assertEqual(1.0,maps:get(quality,Component)),
  ?assertEqual(maps:get(product,yonder_catalogue:recipe(A)),maps:get(type,Component))
 end,lists:seq(1470,1473)),
 P=p([i(1,wooden_barb),(i(2,fibre))#{weight=>1.0}]),
 {ok,Made}=plan(w([]),P,1480,{inv,2}),
 {ok,Mechanism}=yonder_player:item_by_id(maps:get(player,Made),100),
 ?assertEqual(trap_thorn_lash,maps:get(type,Mechanism)).

all_assembled_types_complete_and_keep_progress_test()->
 lists:foreach(fun({Type,N})->
  S=yonder_trap:spec(Type),Where=maps:get(where,S),
  case Where of pit->ok;_->
   Host=(at(i(30,building_plan)))#{fixed=>true,finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>#{type=>wooden_doorway,progress=>10,required=>10}}},
   Basket=at(i(31,twig_basket)),
   Target=case Where of storage->{item,31};ground->{tile,10,10};_->{edge,h,10,10} end,
   P=(p([i(2,Type),i(3,mallet)]))#{x=>10.5,y=>9.3},
   {ok,Set}=plan(w([Host,Basket]),P,1600+N,Target),[{put,First}]=maps:get(ground,Set),
   Work=sel(maps:get(player,Set),3),
   Count=case maps:get(seconds,S)>90 of true->ceil(maps:get(seconds,S)/30)-1;false->0 end,
   {Final,_}=lists:foldl(fun(_,{Root,Player})->
     %% Serialise each contribution to exercise restart-safe stage state.
     Restored=binary_to_term(term_to_binary(Root)),
     {ok,Next}=plan(w([Restored]),Player,1616,Target),[{put,Out}]=maps:get(ground,Next),{Out,maps:get(player,Next)}
    end,{First,Work},lists:seq(1,Count)),
   Trap=case Where of storage->yonder_trap:storage(Final);door->yonder_trap:storage(maps:get({h,10,10},maps:get(sections,Final)));_->Final end,
   ?assert(yonder_trap:armed(Trap,time_ms()))
  end
 end,lists:zip(yonder_trap:types(),lists:seq(0,11))).

occupied_placement_and_free_rearm_rejected_test()->
 P=p([i(2,trap_cord_snare)]),Occupant=#{id=>99,x=>10.5,y=>10.5},
 ?assertMatch({error,_},plan((w([]))#{players=>#{99=>Occupant}},P,1601,{tile,10,10})),
 Used=(i(2,trap_cord_snare))#{trap=>#{state=>spent,component_quality=>80.0}},
 ?assertMatch({error,_},plan(w([]),p([Used]),1601,{tile,10,10})).

closed_trap_rejects_direct_transfers_test()->
 Basket=(at(i(3,twig_basket)))#{fitted_trap=>armed(trap_thorn_lash),contents=>[i(4,rock)]},
 ?assertMatch({error,_},yonder_container:store(w([Basket]),p([i(5,rock)]),3,5,time_ms())).

fired_rattle_keeps_pottery_quality_test()->
 Now=time_ms(),R=(i(3,unfired_clay_rattle))#{quality=>42.0,loaded_at=>Now},
 Oven=(at(i(4,brick_oven)))#{lit=>true,fuel_ms=>120000,heat_tick=>Now,temperature=>800.0,contents=>[R]},
 Fired=yonder_expansion:evolve(Oven,Now+60001),[Out]=yonder_item:contents(Fired),
 ?assertEqual(clay_rattle,maps:get(type,Out)),?assertEqual(42.0,maps:get(quality,Out)).

metal_spike_variants_use_the_activated_stack_test()->
 lists:foreach(fun(Metal)->
  D=maps:get(density,yonder_metal:properties(Metal)),
  Pit=(at(i(100,trap_pit_site)))#{fixed=>true,trap=>#{state=>dug}},
  Other=(i(2,metal_spikes))#{quality=>1.0},Selected=(i(3,metal_spikes))#{material=>Metal,weight=>D},
  P=sel(p([Other,Selected]),3),{ok,Fit}=plan(w([Pit]),P,1614,{item,100}),
  [{put,Fitted}]=maps:get(ground,Fit),?assertEqual(Metal,yonder_item:material(Fitted)),
  ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Fit),3)),
  {ok,Unchanged}=yonder_player:item_by_id(maps:get(player,Fit),2),?assertEqual(Other,Unchanged)
 end,yonder_metal:metals()).
