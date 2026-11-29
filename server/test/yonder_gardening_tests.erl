-module(yonder_gardening_tests).
-include_lib("eunit/include/eunit.hrl").
-define(H,3600000).
epoch()->4102444800000. % Stable future fixture: ordinary tool aging uses the wall clock.
genes()->maps:from_list([{K,{0,0}}||K<-[red,green,blue,size,resilience,bloom_quality]]).
item(Id,T)->(yonder_item:new(yonder_identity:entity(item,Id),T,80.0))#{last_decay_ms=>epoch()}.
p(Is,Skill)->P=(yonder_player:new(<<"gardener">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0},P#{skills=>(maps:get(skills,P))#{gardening=>float(Skill)}}.
pos(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
pot()->(pos(item(10,flower_pot)))#{soil=>true,garden=>yonder_gardening:new(daisy,genes(),50.0,epoch())}.
w(Is)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),walls=>#{},corners=>maps:from_list([{{X,Y},{10,grass,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),width=>40,height=>40,forage_until=>#{}}.
alloc()->yonder_identity:entity(item,900).
wet_world(Is)->W=w(Is),W#{corners=>maps:map(fun(_,{_,M,R})->{-10,M,R} end,maps:get(corners,W))}.
action(P,A,O,Time,Roll)->yonder_expansion:plan(w([O]),P,A,{item,maps:get(id,O)},Time,fun alloc/0,Roll).
updated(Plan)->[{put,I}]=maps:get(ground,Plan),I.
material(T,S)->yonder_gardening:material((item(2,T))#{weight=>0.3},T,#{species=>S,genes=>genes(),quality=>80.0,parents=>[]}).

lifecycle_boundaries_test()->G=maps:get(garden,pot()),
 ?assertEqual(seedling,yonder_gardening:state(G,epoch())),
 ?assertEqual(growing,yonder_gardening:state(G,epoch()+6*?H)),
 ?assertEqual(flowering,yonder_gardening:state(G,epoch()+24*?H)),
 ?assertEqual(100.0,yonder_gardening:health(G,epoch()+72*?H)),
 ?assertEqual(50.0,yonder_gardening:health(G,epoch()+120*?H)),
 ?assertEqual(dead,yonder_gardening:state(G,epoch()+168*?H)),
 ?assertEqual(0.0,yonder_gardening:health(G,epoch()+200*?H)).
resilience_test()->G=(maps:get(garden,pot()))#{genes=>(genes())#{resilience=>{1,1}}},
 ?assertEqual(100.0,yonder_gardening:health(G,epoch()+90*?H)),
 ?assertEqual(0.0,yonder_gardening:health(G,epoch()+186*?H)).
water_recovers_but_not_dead_test()->Can=(item(2,watering_can))#{water_uses=>10},P=p([Can],1),
 {ok,B}=action(P,903,pot(),epoch()+120*?H,success),N=updated(B),
 ?assertEqual(100.0,yonder_gardening:health(maps:get(garden,N),epoch()+120*?H)),
 ?assertMatch({error,_},action(P,903,pot(),epoch()+168*?H,success)),
 ?assertMatch({error,_},action(maps:get(player,B),903,N,epoch()+120*?H,success)).
care_satisfied_and_noop_test()->P=p([(item(2,watering_can))#{water_uses=>10}],1),
 ?assertMatch({error,_},action(P,903,pot(),epoch(),success)),
 ?assertMatch({error,_},action(p([item(2,metal_rake)],1),904,pot(),epoch(),success)),
 ?assertEqual(1.0,maps:get(gardening,maps:get(skills,P))).
fill_requires_active_water_container_and_water_test()->
 T={tile,10,10},Can=item(2,watering_can),P=p([Can],1),W=wet_world([]),
 ?assertEqual(0,yonder_expansion:group(901)),
 ?assertEqual({901,<<"Fill">>},lists:keyfind(901,1,yonder_expansion:actions(W,P,T))),
 ?assertNot(lists:keymember(901,1,yonder_expansion:actions(w([]),P,T))),
 ?assertMatch({error,_},yonder_expansion:plan(w([]),P,901,T,epoch(),fun alloc/0,success)),
 lists:foreach(fun(Invalid)->
  ?assertNot(lists:keymember(901,1,yonder_expansion:actions(W,Invalid,T))),
  ?assertMatch({error,_},yonder_expansion:plan(W,Invalid,901,T,epoch(),fun alloc/0,success))
 end,[p([],1),p([item(3,metal_rake),Can],1),p([item(3,chest)],1)]),
 lists:foreach(fun(Target)->
  ?assertNot(lists:keymember(901,1,yonder_expansion:actions(W,P,Target))),
  ?assertMatch({error,_},yonder_expansion:plan(W,P,901,Target,epoch(),fun alloc/0,success))
 end,[{tile,20,20},{inv,maps:get(id,Can)}]),
 lists:foreach(fun(Type)->
  {ok,B}=yonder_expansion:plan(W,p([item(2,Type)],1),901,{edge,h,10,10},epoch(),fun alloc/0,success),
  [Filled]=maps:get(inventory,maps:get(player,B)),[Water]=yonder_item:contents(Filled),
  ?assert(yonder_item:is_container(Filled)),
  ?assertEqual(water,maps:get(type,Water)),?assertEqual(100.0,maps:get(quality,Water)),
  ?assertEqual(yonder_water:capacity(Type),yonder_item:weight(Water)),
  ?assertEqual(yonder_item:body_weight(Filled)+yonder_water:capacity(Type),yonder_item:weight(Filled)),
  ?assertNot(lists:keymember(901,1,yonder_expansion:actions(W,maps:get(player,B),T))),
  ?assertMatch({error,_},yonder_expansion:plan(W,maps:get(player,B),901,T,epoch(),fun alloc/0,success)),
  ?assert(lists:keymember(6,1,yonder_context:actions(W,maps:get(player,B),{inv,maps:get(id,Filled)})))
 end,[watering_can,barrel]).

water_contents_consumption_and_refill_test()->
 P=p([item(2,watering_can)],1),
 {ok,Filled}=yonder_expansion:plan(wet_world([]),P,901,{tile,10,10},epoch(),fun alloc/0,success),
 [Full]=maps:get(inventory,maps:get(player,Filled)),[Water]=yonder_item:contents(Full),
 {ok,Watered}=action(maps:get(player,Filled),903,pot(),epoch()+24*?H,success),
 [Used]=maps:get(inventory,maps:get(player,Watered)),[Remaining]=yonder_item:contents(Used),
 ?assertEqual(maps:get(id,Water),maps:get(id,Remaining)),
 ?assertEqual(0.9,yonder_item:weight(Remaining)),
 ?assertMatch([{container,_,_},{spawn,_}],maps:get(events,Watered)),
 NoAlloc=fun()->error(unexpected_allocation) end,
 {ok,Refilled}=yonder_water:fill(Used,NoAlloc,epoch()+24*?H),
 ?assertEqual(1.0,yonder_water:volume(Refilled)),
 Empty=lists:foldl(fun(_,I)->{ok,N}=yonder_water:consume(I,0.1,NoAlloc,epoch()),N end,Full,lists:seq(1,10)),
 ?assertEqual([],yonder_item:contents(Empty)),
 ?assertMatch({error,_},yonder_water:consume(Empty,0.1,NoAlloc,epoch())),
 ?assert(yonder_water:can_fill(Empty)).

watering_can_storage_capacity_test()->
 Can=pos(item(10,watering_can)),Cid=maps:get(id,Can),W=w([Can]),
 lists:foreach(fun(Material)->
  ?assertMatch({error,_},yonder_container:store(W,p([Material],1),Cid,maps:get(id,Material),epoch()))
 end,[item(2,rock),(item(2,water))#{weight=>1.001}]),
 {ok,B}=yonder_container:store(W,p([(item(2,water))#{weight=>1.0}],1),Cid,maps:get(id,item(2,water)),epoch()),
 [{put,Full}]=maps:get(ground,B),?assertEqual(1.0,yonder_water:volume(Full)),
 ?assertMatch({error,_},yonder_container:store(w([Full]),p([item(3,water)],1),Cid,maps:get(id,item(3,water)),epoch())),
 Barrel=(item(4,barrel))#{contents=>[item(5,rock)]},
 ?assertNot(yonder_water:can_fill(Barrel)).

activate_contained_water_and_water_in_place_test()->
 Water=(item(20,water))#{weight=>0.2},Other=(item(21,water))#{weight=>0.5},
 Plant0=pot(),Plant=Plant0#{garden=>(maps:get(garden,Plant0))#{watered_at=>epoch()-24*?H}},
 lists:foreach(fun({Type,Where})->
  C=(pos(item(30,Type)))#{contents=>[Other,Water]},Cid=maps:get(id,C),Wid=maps:get(id,Water),
  {W,P0}=case Where of carried->{w([Plant]),p([C],1)};ground->{w([C,Plant]),p([],1)} end,
  P=P0#{open_container=>Cid},
  Acts=yonder_context:actions(W,P,{contained,Wid}),
  ExpectedActions=case Type of chest->[1,2];_->[1,2,1946] end,
  ?assertEqual(ExpectedActions,[A||{A,_}<-Acts]),
  {ok,Active}=yonder_water:activate(W,P,Wid),?assertEqual(none,maps:get(selected,Active)),
  ?assertEqual(ExpectedActions,[A||{A,_}<-yonder_context:actions(W,Active,{contained,Wid})]),
  ?assertEqual({water,{Cid,Wid}},yonder_water:selection(Active)),
  ?assert(lists:keymember(903,1,yonder_expansion:actions(W,Active,{item,maps:get(id,Plant)}))),
  {ok,B}=yonder_expansion:plan(W,Active,903,{item,maps:get(id,Plant)},epoch(),fun alloc/0,success),
  Next=maps:get(player,B),
  NewC=case Where of carried->{ok,Found}=yonder_player:item_by_id(Next,Cid),Found;
   ground->hd([I||{put,I}<-maps:get(ground,B),maps:get(id,I)=:=Cid]) end,
  ?assertEqual({ok,Other},yonder_item:content_by_id(NewC,maps:get(id,Other))),
  {ok,Left}=yonder_item:content_by_id(NewC,Wid),?assertEqual(0.1,yonder_item:weight(Left)),
  ?assertNot(lists:any(fun(I)->maps:get(type,I)=:=water end,maps:get(inventory,Next))),
  ?assertMatch({error,_},yonder_transfer:take_carried(P#{inventory=>[C]},Cid,Wid)),
  ?assertMatch({error,_},yonder_transfer:take_stored(W,P,C,Wid)),
  ?assertEqual(none,maps:get(selected_water,yonder_player:select(Active,255))),
  {ok,Inactive}=yonder_water:activate(W,Active,Wid),?assertEqual(none,maps:get(selected_water,Inactive)),
  Missing=W#{items=>#{}},
  case Where of ground->?assertMatch({error,_},yonder_water:activate(Missing,P,Wid));carried->ok end
 end,[{watering_can,carried},{barrel,carried},{chest,carried},{barrel,ground}]).

draining_water_deletes_contents_without_ground_drop_test()->
 Water=(item(20,water))#{weight=>0.5},Rock=item(21,rock),
 C=(pos(item(30,barrel)))#{contents=>[Water,Rock]},Cid=maps:get(id,C),Wid=maps:get(id,Water),
 lists:foreach(fun(Where)->
  {W,P0}=case Where of carried->{w([]),p([C],1)};ground->{w([C]),p([],1)} end,
  P=P0#{open_container=>Cid,selected=>none,selected_water=>{Cid,Wid}},
  {ok,B}=yonder_water:drain(W,P,{contained,Wid}),
  ?assertEqual(none,maps:get(selected_water,maps:get(player,B))),
  NewC=case Where of carried->[Only]=maps:get(inventory,maps:get(player,B)),Only;
   ground->[{put,Only}]=maps:get(ground,B),Only end,
  ?assertEqual([Rock],yonder_item:contents(NewC)),
  ?assertNot(lists:any(fun({put,I})->maps:get(type,I)=:=water;(_)->false end,maps:get(ground,B))),
  ?assertMatch({error,_},yonder_water:drain(W,P,{contained,maps:get(id,Rock)}))
 end,[carried,ground]),
 {ok,Loose}=yonder_water:drain(w([]),p([Water],1),{inv,Wid}),
 ?assertEqual([],maps:get(inventory,maps:get(player,Loose))),?assertEqual([],maps:get(ground,Loose)),
 ?assertMatch({error,_},yonder_transfer:take_ground(w([]),p([],1),pos(Water))).

selected_water_is_fenced_and_encoded_test()->
 C=(item(30,barrel))#{contents=>[(item(20,water))#{weight=>0.1}]},
 P=(p([C],1))#{selected=>none,selected_water=>{maps:get(id,C),yonder_identity:entity(item,20)}},
 Payload=yonder_transfer_pg:player_payload(P),
 ?assert(yonder_transfer_pg:player_matches(Payload,P)),
 ?assertNot(yonder_transfer_pg:player_matches(Payload,P#{selected_water=>none})),
 Plan=yonder_economy:plan(P,P,[]),
 ?assertEqual({error,revision_conflict},yonder_economy:apply_player(P#{selected_water=>none},Plan)),
 Encoded=yonder_proto:encode({inventory,P}),
 Size=byte_size(Encoded)-16,<<_:Size/binary,Cid:64/little,Wid:64/little>>=Encoded,
 ?assertEqual(maps:get(selected_water,P),{Cid,Wid}).
compost_unlock_and_split_materials_test()->
 ?assertMatch({error,_},action(p([item(2,compost)],9),905,pot(),epoch(),success)),
 ?assertMatch({ok,_},action(p([item(2,compost)],10),905,pot(),epoch(),success)),
 Empty=maps:without([garden,soil],pot()),
 P=p([(item(2,dirt))#{weight=>0.6},(item(3,dirt))#{weight=>0.6}],1),
 {ok,B}=action(P,902,Empty,epoch(),success),
 ?assert(maps:get(soil,updated(B))),
 ?assert(abs(lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,maps:get(player,B))])-0.2)<0.000001).
plant_and_old_action_test()->O=maps:remove(garden,pot()),P=p([material(garden_seed,daisy)],1),
 {ok,B}=action(P,912,O,epoch(),success),?assertEqual(daisy,maps:get(species,maps:get(garden,updated(B)))),
 ?assertMatch({error,_},action(P,912,updated(B),epoch(),success)),
 ?assertMatch({error,_},action(p([item(2,flower_seed)],1),507,O,epoch(),success)).
plant_menu_uses_active_material_test()->
 Field=(pos(item(10,tilled_field)))#{fixed=>true,slot=>{surface,{10,10}}},W=w([Field]),T={tile,10,10},
 lists:foreach(fun({Crop,N})->
  Type=list_to_existing_atom(atom_to_list(Crop)++"_seed"),
  P=p([item(2,Type),material(garden_seed,daisy)],80),
  Plant=[{A,L}||{A,L}<-yonder_expansion:actions(W,P,T),L=:= <<"Plant">>],
  ?assertEqual([{500+N,<<"Plant">>}],Plant),?assertEqual(0,yonder_expansion:group(500+N))
 end,lists:zip(lists:delete(flower,yonder_expansion:crops()),lists:seq(0,6))),
 lists:foreach(fun(Seed)->
  ?assertEqual([{912,<<"Plant">>}],[{A,L}||{A,L}<-yonder_expansion:actions(W,p([Seed,item(3,barley_seed)],80),T),L=:= <<"Plant">>])
 end,[item(2,flower_seed),material(garden_seed,daisy),material(garden_cutting,rose)]),
 lists:foreach(fun({S,A})->
  P=p([material(hedge_cutting,S),item(3,shovel),(item(4,dirt))#{weight=>1.0}],80),
  ?assertEqual([{A,<<"Plant">>}],[{Id,L}||{Id,L}<-yonder_expansion:actions(w([]),P,{edge,h,10,10}),L=:= <<"Plant">>]),
  {ok,B}=yonder_expansion:plan(w([]),P,A,{edge,h,10,10},epoch(),fun alloc/0,success),
  ?assertEqual(S,maps:get(species,maps:get(garden,updated(B)))),
  ?assertEqual([], [{Id,L}||{Id,L}<-yonder_expansion:actions(w([]),P#{selected=>1},{edge,h,10,10}),L=:= <<"Plant">>])
 end,[{box,930},{privet,931},{hedge_rose,932}]),
 lists:foreach(fun(A)->?assertEqual(0,yonder_expansion:group(A)) end,[912,922,924,930,931,932]).
unlock_and_rooting_test()->O=maps:remove(garden,pot()),
 ?assertMatch({error,_},action(p([material(garden_seed,orchid)],79),912,O,epoch(),success)),
 C=material(garden_cutting,rose),M=maps:get(plant_material,C),
 ?assertMatch({error,_},action(p([C#{plant_material=>M#{rooted_at=>epoch()+?H}}],80),912,O,epoch(),success)),
 ?assertMatch({ok,_},action(p([material(garden_seed,orchid)],80),912,O,epoch(),success)).
small_garden_seeds_and_failed_planting_test()->O=maps:remove(garden,pot()),
 lists:foreach(fun(Seed0)->
  Seed=Seed0#{weight=>0.008},P=p([Seed],1),
  {ok,Failed}=action(P,912,O,epoch(),fail),
  ?assertEqual([],maps:get(ground,Failed)),
  ?assertEqual([Seed],maps:get(inventory,maps:get(player,Failed))),
  {ok,Planted}=action(maps:get(player,Failed),912,O,epoch(),success),
  ?assertEqual([],maps:get(inventory,maps:get(player,Planted))),
  ?assert(maps:is_key(garden,updated(Planted)))
 end,[material(garden_seed,daisy),item(2,flower_seed)]).
harvest_preserves_parent_test()->{ok,B}=action(p([],20),906,pot(),epoch()+24*?H,success),N=updated(B),
 ?assertEqual(genes(),maps:get(genes,maps:get(garden,N))),
 ?assertEqual(epoch()+48*?H,maps:get(bloom_at,maps:get(garden,N))),
 ?assertMatch([{garden,theft,_,_}],maps:get(civic,B)),
 ?assertMatch({error,_},action(maps:get(player,B),906,N,epoch()+24*?H,success)).
cuttings_clone_and_failure_test()->P=p([item(2,metal_shears)],40),
 {ok,F}=action(P,908,pot(),epoch()+24*?H,fail),?assertEqual([],maps:get(ground,F)),
 {ok,B}=action(P,908,pot(),epoch()+24*?H,success),
 [C]=[I||I<-maps:get(inventory,maps:get(player,B)),maps:get(type,I)=:=garden_cutting],
 ?assertEqual(genes(),maps:get(genes,maps:get(plant_material,C))),
 ?assertEqual(epoch()+48*?H,maps:get(rooted_at,maps:get(plant_material,C))),
 ?assertMatch({error,_},action(P,908,updated(B),epoch()+25*?H,success)).
seed_cycle_test()->{ok,B}=action(p([],40),907,pot(),epoch()+24*?H,success),N=updated(B),
 ?assertMatch({error,_},action(p([],40),906,N,epoch()+48*?H,success)),
 ?assertMatch({error,_},action(p([],40),907,N,epoch()+48*?H,success)),
 {ok,C}=action(p([],40),907,N,epoch()+72*?H,success),
 ?assertEqual(none,maps:get(seed_batch,maps:get(garden,updated(C)))).
breeding_persists_genome_test()->Pol=material(garden_pollen,daisy),M=maps:get(plant_material,Pol),
 P=p([Pol#{plant_material=>M#{parent=>yonder_identity:entity(item,11)}}],40),
 {ok,B}=action(P,910,pot(),epoch()+24*?H,success),N=updated(B),
 Genes=maps:get(genes,maps:get(material,maps:get(seed_batch,maps:get(garden,N)))),
 Recovered=binary_to_term(term_to_binary(N)),
 ?assertEqual(Genes,maps:get(genes,maps:get(material,maps:get(seed_batch,maps:get(garden,yonder_gardening:evolve(Recovered,epoch()+72*?H)))))).
genetics_and_bounds_test()->A=yonder_garden_genetics:new(a),B=yonder_garden_genetics:new(b),
 ?assertEqual(yonder_garden_genetics:inherit(A,B,seed),yonder_garden_genetics:inherit(A,B,seed)),
 lists:foreach(fun(N)->G=yonder_garden_genetics:inherit(A,B,N),T=yonder_garden_genetics:traits(G),
 ?assert(maps:get(size,T)>=0.8 andalso maps:get(size,T)=<1.2),
 ?assert(maps:get(resilience,T)>=1 andalso maps:get(resilience,T)=<1.25),
 ?assert(abs(maps:get(bloom_quality,T))=<10),
 lists:foreach(fun({X,Y})->?assert(lists:member(X,[-1,0,1]) andalso lists:member(Y,[-1,0,1])) end,maps:values(G)) end,lists:seq(1,200)).
compatible_materials_test()->A=material(garden_seed,daisy),B=A#{id=>99},
 ?assert(yonder_item:can_combine(A,B)),
 M=maps:get(plant_material,B),?assertNot(yonder_item:can_combine(A,B#{plant_material=>M#{genes=>yonder_garden_genetics:new(other)}})),
 ?assertNot(yonder_item:can_combine(A,material(garden_seed,rose))).
hedge_establishment_and_neglect_test()->G=yonder_gardening:new(box,genes(),50.0,epoch()),
 I=(pos(item(10,box_hedge)))#{edge=>{h,10,10},fixed=>true,garden=>G,construction=>#{type=>box_hedge,progress=>0,required=>1,quality=>50.0,damage=>0}},
 ?assertEqual(#{},yonder_expansion:blocked_edges(#{10=>yonder_gardening:evolve(I,epoch()+47*?H)})),
 ?assert(maps:is_key({h,10,10},yonder_expansion:blocked_edges(#{10=>yonder_gardening:evolve(I,epoch()+48*?H)}))),
 N=yonder_gardening:evolve(I,epoch()+500*?H),?assertNot(maps:get(dead,maps:get(garden,N))),
 ?assert(maps:is_key({h,10,10},yonder_expansion:blocked_edges(#{10=>N}))).
clear_preserves_planter_test()->{ok,B}=action(p([],1),911,pot(),epoch()+200*?H,success),N=updated(B),
 ?assertEqual(flower_pot,maps:get(type,N)),?assertNot(maps:is_key(garden,N)),?assert(maps:get(soil,N)),
 {ok,Late}=action(p([],1),911,pot(),epoch()+200*24*?H,success),
 ?assertMatch({ok,#{type:=flower_pot}},yonder_item:settle(updated(Late),epoch()+200*24*?H)).
garden_gathering_action_retired_test()->T={tile,10,10},
 lists:foreach(fun(P)->
  ?assertNot(lists:keymember(900,1,yonder_expansion:actions(w([]),P,T))),
  ?assertMatch({error,_},yonder_expansion:plan(w([]),P,900,T,epoch(),fun alloc/0,success))
 end,[p([],1),p([item(2,metal_rake)],80)]).

grass_forage_includes_garden_material_test()->
 rand:seed(exsplus,{42,17,91}),
 Finds=[yonder_expansion:forage(grass,100.0)||_<-lists:seq(1,1000)],
 lists:foreach(fun(Type)->?assert(lists:member(Type,Finds)) end,[garden_seed,stick,rock,blackberry,wheat_seed,wax]),
 lists:foreach(fun(Face)->
  ?assertNot(lists:member(garden_seed,[yonder_expansion:forage(Face,100.0)||_<-lists:seq(1,1000)]))
 end,[rock,dirt,peat]).

foraged_garden_material_unlocks_and_planting_test()->
 lists:foreach(fun(Skill)->
  Items=[yonder_gardening:forage(yonder_identity:entity(item,N),Skill,35.0,epoch())||N<-lists:seq(1,200)],
  Species=lists:usort([maps:get(species,yonder_gardening:seed(I))||I<-Items]),
  ?assertEqual(lists:sort([S||S<-yonder_gardening:species(),yonder_gardening:level(S)=<Skill]),Species),
  lists:foreach(fun(I)->
   M=yonder_gardening:seed(I),S=maps:get(species,M),
   ?assertEqual(35.0,maps:get(quality,M)),?assertEqual(6,map_size(maps:get(genes,M))),
   ?assertEqual(I,binary_to_term(term_to_binary(I),[safe])),
   case yonder_gardening:woody(S) of
    true->?assertEqual(hedge_cutting,maps:get(type,I)),?assertEqual(0.3,yonder_item:weight(I));
    false->?assertEqual(garden_seed,maps:get(type,I)),?assertEqual(0.03,yonder_item:weight(I)),
     {ok,B}=action(p([I],Skill),912,maps:remove(garden,pot()),epoch(),success),
     ?assertEqual(maps:get(genes,M),maps:get(genes,maps:get(garden,updated(B))))
   end
  end,Items)
 end,[1,20,40,60,80]).
protocol_and_catalogue_test()->?assertEqual(74,yonder_proto:protocol_version()),?assertEqual(swimming,lists:last(yonder_catalogue:skills())),
 ?assertEqual(32,length(yonder_catalogue:skills())),?assertEqual(197,yonder_catalogue:type_id(ship_hold)),
 ?assertEqual(241,yonder_catalogue:type_id(hedge_cutting)),
 ?assertEqual(1.0,maps:get(gardening,maps:get(skills,yonder_player:new(<<"new">>,{0.0,0.0})))).

settle_storage_and_lifecycle_schedule_test()->
 {ok,Dead}=yonder_item:settle(pot(),epoch()+168*?H),
 ?assert(maps:get(dead,maps:get(garden,Dead))),
 Moved=(yonder_item:strip_world(Dead))#{tile_x=>20,tile_y=>20},
 {ok,StillDead}=yonder_item:settle(Moved,epoch()+169*?H),
 ?assert(maps:get(dead,maps:get(garden,StillDead))),
 ?assertEqual(epoch()+72*?H+1,yonder_gardening:next_due(pot(),epoch()+48*?H)),
 ?assertEqual(wilting,yonder_gardening:state(maps:get(garden,pot()),epoch()+72*?H+1)).
compost_and_arrangements_test()->
 Bin=pos(item(10,compost_bin)),Waste=(item(2,garden_waste))#{weight=>0.3},
 {ok,B}=action(p([Waste],10),914,Bin,epoch(),success),
 ?assertMatch({error,_},action(p([],10),915,updated(B),epoch()+24*?H-1,success)),
 {ok,C}=action(p([],10),915,updated(B),epoch()+24*?H,success),
 ?assertNot(maps:is_key(compost_due,updated(C))),
 Bench=pos(item(10,potting_bench)),Flower=material(cut_flower,rose),Fibre=(item(3,fibre))#{weight=>1.0},
 ?assertMatch({error,_},action(p([Flower],10),916,Bench,epoch(),fail)),
 {ok,Arr}=action(p([Flower,Fibre],10),916,Bench,epoch(),success),
 Bouquet=lists:last(maps:get(inventory,maps:get(player,Arr))),
 ?assertEqual(bouquet,maps:get(type,Bouquet)),?assertEqual(genes(),maps:get(genes,maps:get(floral,Bouquet))).
hedge_placement_roots_and_edges_test()->
 Cut=material(hedge_cutting,box),M=maps:get(plant_material,Cut),
 Dirt=(item(3,dirt))#{weight=>2.0},P=p([Cut,item(4,shovel),Dirt],20),
 {ok,B}=yonder_expansion:plan(w([]),P,930,{edge,h,10,10},epoch(),fun alloc/0,success),
 ?assertEqual({edge,{h,10,10}},maps:get(slot,updated(B))),
 ?assertMatch({error,_},yonder_expansion:plan(w([updated(B)]),P,930,{edge,h,10,10},epoch(),fun alloc/0,success)),
 Unrooted=p([Cut#{plant_material=>M#{rooted_at=>epoch()+?H}},item(4,shovel),Dirt],20),
 ?assertMatch({error,_},yonder_expansion:plan(w([]),Unrooted,930,{edge,h,10,10},epoch(),fun alloc/0,success)).

relocation_preserves_identity_and_clocks_test()->
 Garden=(pot())#{type=>flower_bed,fixed=>true,slot=>{surface,{10,10}}},
 P=p([item(2,shovel)],20),{ok,Lift}=action(P,923,Garden,epoch()+24*?H,success),
 P1=maps:get(player,Lift),[Plant]=[I||I<-maps:get(inventory,P1),maps:is_key(garden,I)],
 Id=maps:get(id,Garden),?assertEqual(Id,maps:get(id,Plant)),
 ?assertEqual(epoch(),maps:get(planted_at,maps:get(garden,Plant))),
 ?assertMatch({error,_},yonder_transfer:drop(P1,Id,{10,10,0.5,0.5})),
 P2=P1#{selected=>1},
 {ok,Replant}=yonder_expansion:plan(w([]),P2,924,{tile,11,10},epoch()+25*?H,fun alloc/0,success),
 N=updated(Replant),?assertEqual(Id,maps:get(id,N)),?assertEqual(11,maps:get(tile_x,N)),
 ?assertEqual(epoch(),maps:get(watered_at,maps:get(garden,N))),
 ?assertEqual(genes(),maps:get(genes,maps:get(garden,N))).
legacy_dead_flower_clear_test()->
 O=(pos(item(10,flower_pot)))#{soil=>true,crop=>flower,crop_damage=>100.0,planted_at=>epoch(),crop_at=>epoch()},
 {ok,B}=action(p([],1),911,O,epoch(),success),
 ?assertEqual(flower_pot,maps:get(type,updated(B))),?assertNot(maps:is_key(crop,updated(B))).

moss_mulch_extends_grace_without_stacking_test()->
 {ok,B}=action(p([(item(2,moss))#{weight=>0.4}],20),925,pot(),epoch(),success),
 O=updated(B),G=maps:get(garden,O),
 ?assertEqual(100.0,yonder_gardening:health(G,epoch()+90*?H)),
 ?assertEqual(75.0,yonder_gardening:health(G,epoch()+114*?H)),
 ?assertEqual(epoch()+90*?H+1,yonder_gardening:next_due(O,epoch()+48*?H)),
 ?assertMatch({error,_},action(maps:get(player,B),925,O,epoch(),success)).

habitat_plant_matter_compost_test()->
 lists:foreach(fun(T)->
  O=pos(item(10,compost_bin)),P=p([(item(2,T))#{weight=>0.3}],20),
  ?assert(lists:keymember(914,1,yonder_expansion:actions(w([O]),P,{item,maps:get(id,O)}))),
  {ok,B}=action(P,914,O,epoch(),success),
  ?assertEqual(epoch()+24*?H,maps:get(compost_due,updated(B)))
 end,[reeds,heather,leaf_mould,moss,culinary_herbs]).

flower_harvest_returns_parent_seed_test()->
 {ok,B}=action(p([],20),906,pot(),epoch()+24*?H,success),
 Inv=maps:get(inventory,maps:get(player,B)),
 [Seed]=[I||I<-Inv,maps:get(type,I)=:=garden_seed],
 [Flower]=[I||I<-Inv,maps:get(type,I)=:=cut_flower],
 ?assertEqual(genes(),maps:get(genes,maps:get(plant_material,Seed))),
 ?assertEqual(daisy,maps:get(species,maps:get(plant_material,Seed))),
 ?assert(yonder_item:weight(Seed)>=0.03),?assert(yonder_item:weight(Flower)>=0.15),
 Empty=maps:remove(garden,pot()),
 ?assertMatch({ok,_},action(p([Seed],20),912,Empty,epoch()+24*?H,success)).

botanical_examine_hides_all_growth_countdowns_test()->
 Parent=pot(),G=maps:get(garden,Parent),
 Items=[Parent,Parent#{garden=>G#{seed_batch=>#{due=>epoch()+72*?H}}},
        material(garden_seed,daisy),material(garden_cutting,rose),
        (material(garden_cutting,rose))#{plant_material=>(maps:get(plant_material,material(garden_cutting,rose)))#{rooted_at=>epoch()+?H}}],
 [begin Text=iolist_to_binary(yonder_gardening:describe(I,epoch()+24*?H)),
   [?assertEqual(nomatch,binary:match(Text,Word))||Word<-[<<"hours">>,<<"seconds">>,<<"First bloom in">>,<<"next flowers in">>,<<"ready in">>]]
 end||I<-Items].
