-module(yonder_garden_actions).
-export([actions/3,plan/7,label/1,duration/1,chance/3,offence/1,foreign/2]).
-define(HOUR,3600000).
label(900)-><<"Gather garden seeds / cuttings">>;label(901)-><<"Refill watering can">>;
label(902)-><<"Add garden soil">>;label(903)-><<"Water plant">>;label(904)-><<"Weed garden">>;
label(905)-><<"Fertilise with compost">>;label(906)-><<"Pick flowers">>;label(907)-><<"Grow / collect seeds">>;
label(908)-><<"Take cutting">>;label(909)-><<"Collect pollen">>;label(910)-><<"Hand-pollinate">>;
label(911)-><<"Clear plant">>;label(912)-><<"Plant selected seeds / cutting">>;label(913)-><<"Prepare flower bed">>;
label(914)-><<"Start compost batch">>;label(915)-><<"Collect compost">>;
label(916)-><<"Arrange bouquet">>;label(917)-><<"Make wreath">>;label(918)-><<"Press flower display">>;
label(919)-><<"Trim current shape">>;label(921)-><<"Take hedge cutting">>;label(922)-><<"Plant topiary shrub">>;
label(923)-><<"Lift plant for relocation">>;label(924)-><<"Replant lifted garden">>;
label(930)-><<"Plant box hedge">>;label(931)-><<"Plant privet hedge">>;label(932)-><<"Plant rose hedge">>;
label(940)-><<"Shape sphere">>;label(941)-><<"Shape spiral">>;label(942)-><<"Shape hare">>;label(943)-><<"Shape peacock">>;
label(_)-><<"Garden">>.
duration(A) when A>=908,A=<910;A>=916,A=<918;A>=940,A=<943;A=:=921->30000;
duration(_)->15000.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{id=>none,type=>hand,quality=>1.0} end.
skill(P)->maps:get(gardening,maps:get(skills,P,#{}),1.0).
minimum(A) when A=:=905;A=:=913;A=:=914;A=:=915;A=:=916;A=:=917->10;
minimum(A) when A=:=908;A=:=921;A=:=922;A=:=930;A=:=940->20;
minimum(A) when A=:=909;A=:=910;A=:=918;A=:=931;A=:=941->40;
minimum(A) when A=:=932;A=:=942->60;minimum(943)->80;minimum(_)->1.
offence(A) when A=:=906;A=:=908;A=:=909;A=:=915;A=:=921;A=:=923->theft;
offence(A) when A=:=907;A=:=910;A=:=911;A=:=912;A=:=922;A=:=924;A>=930,A=<932;A>=940,A=<943->destruction;
offence(_)->none.
object(W,{item,Id})->maps:get(Id,maps:get(items,W,#{}),#{});
object(W,{K,Axis,X,Y}) when K=:=edge;K=:=wall->
 first([I||I<-maps:values(maps:get(items,W,#{})),maps:get(edge,I,none)=:={Axis,X,Y}]);
object(W,{tile,X,Y})->first([I||I<-maps:values(maps:get(items,W,#{})),maps:get(slot,I,none)=:={surface,{X,Y}}]);
object(_,_) -> #{}.
first([I|_])->I;first([])->#{}.
actions(W,P,T)->
 case yonder_context:can_examine(W,P,T) andalso maps:get(mine_cell,P,0)=:=0 of
 false->[];true->I=selected(P),O=object(W,T),Now=erlang:system_time(millisecond),
 [{A,menu(P,A,menu_object(O,T),Now)}||A<-candidates(T,I,O),skill(P)>=required(A,I),tool_ok(A,I)] end.
candidates({tile,_,_},I,O)->relocation(I)++[900,901,913,922]++case maps:get(type,O,none) of flower_bed->[912];tilled_field->[912];_->[] end++
 case maps:is_key(garden,O) of true->plant_actions(O);false->[] end;
candidates({K,_,_,_},I,O) when K=:=edge;K=:=wall->relocation(I)++case maps:is_key(garden,O) of true->plant_actions(O);false->[930,931,932] end;
candidates({item,_},_I,O)->
 (case yonder_gardening:planter(maps:get(type,O,none)) of true->[902,912];false->[] end)++
 (case maps:is_key(garden,O) of true->plant_actions(O);false->case maps:get(crop,O,none) of flower->[911];_->[] end end)++
 (case maps:get(type,O,none) of compost_bin->[914,915];potting_bench->[916,917,918];_->[] end);
candidates(_,_,_)->[].
plant_actions(#{garden:=G}=O)->case maps:get(dead,G,false) of
 true->[911];false->[903,904,905,911]++case maps:get(fixed,O,false) of true->[923];false->[] end++case yonder_gardening:woody(maps:get(species,G)) of
 false->[906,907,908,909,910];true->[919,921]++case maps:is_key(edge,O) of true->[];false->[940,941,942,943] end end end.
relocation(#{garden_relocation:=_})->[924];relocation(_)->[].
required(912,I)->case yonder_gardening:seed(I) of #{species:=S}->yonder_gardening:level(S);_->1 end;
required(A,_)->minimum(A).
tool_ok(A,I)->T=maps:get(type,I),case A of
 923->lists:member(T,[shovel,metal_shovel]);924->maps:is_key(garden_relocation,I);
 901->T=:=watering_can;903->T=:=watering_can;904->T=:=metal_rake;905->T=:=compost;
 908->lists:member(T,[crafting_knife,metal_shears]);921->T=:=metal_shears;
 910->T=:=garden_pollen;912->lists:member(T,[flower_seed,garden_seed,garden_cutting]);
 913->lists:member(T,[shovel,metal_shovel]);922->lists:member(T,[shovel,metal_shovel]);
 C when C>=930,C=<932->lists:member(T,[shovel,metal_shovel]);
 C when C>=940,C=<943->T=:=metal_shears;919->T=:=metal_shears;
 C when C>=916,C=<918->T=:=cut_flower;
 914->lists:member(T,[garden_waste,cut_flower,flower]);_->true end.
menu_object(O,T) when map_size(O)=:=0->case T of
 {tile,X,Y}->#{tile_x=>X,tile_y=>Y};{K,_,X,Y} when K=:=edge;K=:=wall->#{tile_x=>X,tile_y=>Y};_->O end;
menu_object(O,_)->O.
menu(P,A,O,_Now)->
 Crime=case offence(A)=/=none andalso foreign(P,O) of true->case A=:=907 andalso maps:get(seed_batch,maps:get(garden,O,#{}),none)=/=none of true-><<" [theft]">>;false->case offence(A) of theft-><<" [theft]">>;_-><<" [destruction]">> end end;false-><<>> end,
 iolist_to_binary(io_lib:format("~s~s  ~B%  (~Bs)",[label(A),Crime,round(chance(P,A,O)),yonder_context:duration_ms(A,P) div 1000])).
foreign(P,#{tile_x:=X,tile_y:=Y})->
 Me=yonder_civic_service:get(person,maps:get(entity_id,P,maps:get(id,P,0))),
 Member=case Me of none->0;_->maps:get(parent,Me,0) end,
 lists:any(fun(S)->not maps:get(dissolved,S,false) andalso yonder_civic:inside(S,X,Y) andalso maps:get(id,S)=/=Member end,yonder_civic_service:near(settlement,{X,Y},0));
foreign(_,_) -> false.
chance(P,A,O)->
 Advanced=lists:member(A,[908,910,916,917,918,921,940,941,942,943]) orelse
 (A=:=912 andalso case yonder_gardening:seed(selected(P)) of #{species:=S}->yonder_gardening:level(S)>=20;_->false end),
 case Advanced of false->100.0;true->
 Diff=case A of 912->yonder_gardening:level(maps:get(species,yonder_gardening:seed(selected(P))));_->minimum(A) end,
 Power=(skill(P)+yonder_craft:effective_ql(selected(P)))/2,
 yonder_craft:success_chance(Power,Diff,maps:get(quality,case A>=916 andalso A=<918 of true->selected(P);false->O end,100.0)) end.
plan(W,P,A,T,Now,Alloc,Roll)->
 try
 ensure(maps:get(mine_cell,P,0)=:=0,<<"Garden on the surface">>),
 ensure(yonder_context:can_examine(W,P,T),<<"Too far away">>),
 ensure(skill(P)>=minimum(A),<<"Your Gardening level is too low">>),I=selected(P),
 ensure(tool_ok(A,I),<<"Activate the appropriate gardening tool or material">>),
 ensure(lists:member(A,candidates(T,I,object(W,T))),<<"That garden action is unavailable">>),
 ensure(fresh(I,Now),<<"The selected item has decayed">>),
 Old=object(W,T),O=yonder_gardening:evolve(Old,Now),
 ensure(map_size(O)=:=0 orelse fresh(O,Now),<<"The garden object has decayed">>),
 Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>case map_size(Old) of 0->[];_->[{maps:get(id,Old),Old}] end,now=>Now},
 Plan=work(W,P,A,T,I,Old,O,Now,Alloc,Roll,Base),
 Next=maps:get(player,Plan),
 {ok,Plan#{messages=>[{inventory,Next},{skills,Next},{log,maps:get(text,Plan,<<"Gardening complete.">>)}]}}
 catch throw:{garden,E}->{error,E};throw:{expansion,E}->{error,E} end.
fresh(#{id:=none},_)->true;
fresh(I,Now)->case yonder_item:settle(I,Now) of {ok,N}->maps:get(type,N)=:=maps:get(type,I);_->false end.
ensure(true,_)->ok;ensure(false,E)->throw({garden,E}).
train(P,validate)->P;train(P,_)->Ss=maps:get(skills,P),P#{skills=>Ss#{gardening=>yonder_craft:tick_skill(skill(P))}}.
attempt(P,A,O,Roll)->Chance=chance(P,A,O),Success=case Roll of validate->true;success->true;fail->false;roll->rand:uniform()*100=<Chance end,
 {train(P,Roll),Success}.
wear(P,I)->case lists:member(maps:get(type,I),[crafting_knife,metal_shears,metal_rake,shovel,metal_shovel]) of true->yonder_expansion:wear(P,I);false->P end.
consume(P,I,Kg)->ensure(yonder_item:weight(I)+0.000001>=Kg,<<"Not enough material">>),
 Left=yonder_item:weight(I)-Kg,case Left<yonder_item:min_weight(I) of
 true->{ok,_,N}=yonder_player:take_id(P,maps:get(id,I)),N;
 false->{ok,N}=yonder_player:replace_id(P,maps:get(id,I),I#{weight=>Left}),N end.
replace(P,I)->{ok,N}=yonder_player:replace_id(P,maps:get(id,I),I),N.
put(B,Old,New)->Id=case New of gone->maps:get(id,Old);_->maps:get(id,New) end,
 B#{expected_ground=>lists:keystore(Id,1,maps:get(expected_ground,B),{Id,case map_size(Old) of 0->absent;_->Old end}),
 ground=>lists:keystore(Id,2,maps:get(ground,B),case New of gone->{delete,Id};_->{put,New} end),
 events=>maps:get(events,B)++case New of gone->[{remove,Old}];_->[{spawn,New}] end}.
legal(B,A,O)->case {offence(A),O} of {none,_}->B;{K,#{id:=Id,tile_x:=X,tile_y:=Y}}->B#{civic=>[{garden,K,Id,{X,Y}}|maps:get(civic,B,[])]};_->B end.
change(B,P,Old,O,G,A)->legal(put(B#{player=>P},Old,O#{garden=>G}),A,O).
new(Alloc,T,Q,Now)->(yonder_item:new(Alloc(),T,Q))#{last_decay_ms=>Now}.
locate(I,{X,Y})->I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
soil(P,Kg,Now)->consume_type(P,dirt,Kg,Now).
consume_type(P,T,Kg,Now)->
 Items=[C||C<-maps:get(inventory,P),maps:get(type,C)=:=T,fresh(C,Now)],
 ensure(lists:sum([yonder_item:weight(C)||C<-Items])+0.000001>=Kg,<<"Not enough usable gardening material">>),
 {Next,_}=lists:foldl(fun(C,{Acc,Left})->case Left>0.000001 of
 true->Take=min(Left,yonder_item:weight(C)),{consume(Acc,C,Take),Left-Take};false->{Acc,Left} end end,{P,Kg},Items),Next.
plant(O)->case maps:find(garden,O) of {ok,G}->G;_->throw({garden,<<"No garden plant here">>}) end.
living(O,Now)->G=plant(O),ensure(yonder_gardening:woody(maps:get(species,G)) orelse yonder_gardening:health(G,Now)>0,<<"Clear the dead plant before replanting">>),G.
mature(G,Now)->ensure(Now>=maps:get(planted_at,G)+yonder_gardening:growth(maps:get(species,G)),<<"The plant is still growing">>).
mat(G,O)->(maps:with([species,genes,quality,parents],G))#{parent=>maps:get(id,O)}.
reward(B,P,Type,M,Q,Kg,Alloc,Now)->N=yonder_gardening:material((new(Alloc,Type,Q,Now))#{weight=>Kg},Type,M),B#{player=>yonder_player:add_item(P,N)}.
quality(P,G,Now)->Traits=yonder_garden_genetics:traits(maps:get(genes,G)),
 Care=case Now-maps:get(tended_at,G)=<24*?HOUR of true->5;false->0 end+case maps:get(compost_until,G,0)>Now of true->5;false->0 end,
 max(1.0,min(100.0,(skill(P)+maps:get(quality,G))/2+maps:get(bloom_quality,Traits)+Care-(100-yonder_gardening:health(G,Now))*0.5)).
work(W,P,900,{tile,X,Y},_,_,_,Now,Alloc,Roll,B)->
 ensure(yonder_map:face_material(maps:get(corners,W),X,Y)=:=grass,<<"Gather on grass">>),
 Old=maps:get({X,Y},maps:get(forage_until,W,#{}),none),ensure(Old=:=none orelse Old=<Now,<<"This ground has already been searched">>),
 Eligible=[S||S<-yonder_gardening:species(),skill(P)>=yonder_gardening:level(S)],
 Seed={maps:get(entity_id,P,0),X,Y,Now},S=lists:nth(1+trunc(yonder_garden_genetics:draw(Seed,species)*length(Eligible)),Eligible),
 M=#{species=>S,genes=>yonder_garden_genetics:new(Seed),quality=>skill(P),parents=>[]},
 Type=case yonder_gardening:woody(S) of true->hedge_cutting;false->garden_seed end,
 N=reward(B,train(P,Roll),Type,M,skill(P),case Type of hedge_cutting->0.3;_->0.03 end,Alloc,Now),
 N#{expansion=>false,cooldowns=>[{{X,Y},Old,Now+max(1,yonder_context:exhaust_ms())}]};
work(W,P,901,T,I,_,_,_,_,_,B)->
 ensure(maps:get(water_uses,I,0)<10,<<"The watering can is full">>),
 ensure(yonder_context:drink_tile(W,P,T)=/=error,<<"Refill at reachable water">>),B#{player=>replace(P,I#{water_uses=>10})};
work(_,P,902,_,_,Old,O,Now,_,_,B)->
 ensure(yonder_gardening:planter(maps:get(type,O,none)),<<"Choose a planter">>),
 ensure(not maps:get(soil,O,false) andalso not maps:is_key(garden,O) andalso not maps:is_key(crop,O),<<"Already filled or planted">>),
 put(B#{player=>soil(P,1.0,Now)},Old,O#{soil=>true});
work(_,P,912,_,I,Old,O,Now,_,Roll,B)->
 ensure(lists:member(maps:get(type,I),[garden_seed,garden_cutting,flower_seed]),<<"Activate seeds or a rooted cutting">>),
 ensure(yonder_gardening:planter(maps:get(type,O,none)) orelse maps:get(type,O,none)=:=tilled_field,<<"Use a prepared flower bed or planter">>),
 ensure(maps:get(soil,O,false) orelse lists:member(maps:get(type,O),[flower_bed,tilled_field]),<<"Add soil first">>),
 ensure(not maps:is_key(garden,O) andalso not maps:is_key(crop,O),<<"Already planted">>),M=yonder_gardening:seed(I),S=maps:get(species,M),
 ensure(not yonder_gardening:woody(S) andalso skill(P)>=yonder_gardening:level(S),<<"This species needs a higher Gardening level">>),
 ensure(Now>=maps:get(rooted_at,M,0),<<"This cutting has not rooted yet">>),
 Kg=case maps:get(type,I) of garden_cutting->0.05;_->0.01 end,
 _=consume(P,I,Kg),{P1,Success}=attempt(P,912,O,Roll),case Success of false->B#{player=>P1,text=><<"Planting failed; planting material was preserved.">>};true->
 G=(yonder_gardening:new(S,maps:get(genes,M),maps:get(quality,I),Now))#{parents=>maps:get(parents,M,[])},
 Type=case maps:get(type,O) of tilled_field->flower_bed;Other->Other end,
 change(B,consume(P1,I,Kg),Old,O#{type=>Type},G,912) end;
work(W,P,913,{tile,X,Y},I,Old,_,Now,Alloc,Roll,B)->
 empty_ground(W,{X,Y},Old),N=(locate(new(Alloc,flower_bed,skill(P),Now),{X,Y}))#{soil=>true,fixed=>true,slot=>{surface,{X,Y}}},
 legal(put(B#{player=>train(wear(P,I),Roll)},#{},N),912,N);
work(W,P,A,T,I,Old,_,Now,Alloc,Roll,B) when A=:=922;A>=930,A=<932->
 {XY,Edge,S}=case {A,T} of
 {922,{tile,X,Y}}->empty_ground(W,{X,Y},Old),{{X,Y},none,box};
 {H,{K,Axis,X,Y}} when H>=930,H=<932,K=:=edge;H>=930,H=<932,K=:=wall->
 E={Axis,X,Y},ensure(yonder_map:edge_valid(E,maps:get(width,W),maps:get(height,W)),<<"Invalid edge">>),
 ensure(hedge_slope(W,E),<<"This edge is too steep or underwater">>),ensure(map_size(Old)=:=0 andalso not maps:is_key(E,maps:get(walls,W,#{})) andalso not maps:is_key(E,maps:get(expansion_walls,W,#{})),<<"The edge is occupied">>),
 ensure(not lists:any(fun(O)->maps:is_key(E,maps:get(sections,O,#{})) end,maps:values(maps:get(items,W,#{}))),<<"A building reserves this edge">>),
 {{min(X,maps:get(width,W)-1),min(Y,maps:get(height,W)-1)},E,lists:nth(A-929,[box,privet,hedge_rose])};
 _->throw({garden,<<"Choose a tile edge for a hedge">>}) end,
 dry(W,XY),Cut=first([C||C<-maps:get(inventory,P),maps:get(type,C)=:=hedge_cutting,maps:get(species,maps:get(plant_material,C,#{}),none)=:=S,fresh(C,Now)]),
 ensure(map_size(Cut)>0,<<"Bring matching hedge cuttings">>),M=yonder_gardening:seed(Cut),ensure(Now>=maps:get(rooted_at,M,0),<<"This cutting has not rooted yet">>),
 P1=soil(consume(P,Cut,0.1),1.0,Now),Type=case S of box->box_hedge;privet->privet_hedge;hedge_rose->rose_hedge end,
 G=(yonder_gardening:new(S,maps:get(genes,M),maps:get(quality,Cut),Now))#{parents=>maps:get(parents,M,[]),shape=>case Edge of none->sphere;_->natural end},
 N=(locate(new(Alloc,case Edge of none->sphere_topiary;_->Type end,maps:get(quality,Cut),Now),XY))#{garden=>G,fixed=>true},
 Obj=case Edge of none->N#{slot=>{surface,XY}};_->N#{edge=>Edge,slot=>{edge,Edge},construction=>#{type=>Type,progress=>0,required=>1,quality=>maps:get(quality,Cut),damage=>0,last_decay_ms=>Now}} end,
 legal(put(B#{player=>train(wear(P1,I),Roll)},#{},Obj),A,Obj);
work(_,P,923,_,I,Old,O,_Now,_,Roll,B)->
 _=plant(O),ensure(maps:get(fixed,O,false),<<"Pick up movable pots normally">>),
 Kind=case maps:is_key(edge,O) of true->edge;false->surface end,
 Lifted=(maps:without([fixed,slot,edge],yonder_item:strip_world(O)))#{garden_relocation=>Kind},
 legal(put(B#{player=>yonder_player:add_item(train(wear(P,I),Roll),Lifted)},Old,gone),923,O);
work(W,P,924,T,I,Old,_,Now,_,Roll,B)->
 Tool=first([C||C<-maps:get(inventory,P),lists:member(maps:get(type,C),[shovel,metal_shovel]),fresh(C,Now)]),
 ensure(map_size(Tool)>0,<<"Bring a shovel to replant this garden">>),
 {XY,Edge}=case {maps:get(garden_relocation,I),T} of
 {surface,{tile,X,Y}}->empty_ground(W,{X,Y},Old),{{X,Y},none};
 {edge,{K,Axis,X,Y}} when K=:=edge;K=:=wall->E={Axis,X,Y},
 ensure(yonder_map:edge_valid(E,maps:get(width,W),maps:get(height,W)),<<"Invalid edge">>),
 ensure(hedge_slope(W,E),<<"This edge is too steep or underwater">>),
 ensure(map_size(Old)=:=0 andalso not maps:is_key(E,maps:get(walls,W,#{})) andalso
 not lists:any(fun(O)->maps:is_key(E,maps:get(sections,O,#{})) end,maps:values(maps:get(items,W,#{}))),<<"This edge is occupied">>),
 {{min(X,maps:get(width,W)-1),min(Y,maps:get(height,W)-1)},E};
 _->throw({garden,<<"Replant hedges on edges and beds or topiary on tiles">>}) end,
 {ok,_,P1}=yonder_player:take_id(P,maps:get(id,I)),
 N=(locate(maps:remove(garden_relocation,I),XY))#{fixed=>true},
 Replanted=case Edge of none->N#{slot=>{surface,XY}};_->N#{edge=>Edge,slot=>{edge,Edge}} end,
 legal(put(B#{player=>train(wear(P1,Tool),Roll)},#{},yonder_gardening:evolve(Replanted,Now)),924,Replanted);
work(_,P,914,_,I,Old,O,Now,_,Roll,B)->
 ensure(maps:get(type,O,none)=:=compost_bin andalso not maps:is_key(compost_due,O),<<"Use an empty compost bin">>),
 put(B#{player=>train(consume(P,I,0.3),Roll)},Old,O#{compost_due=>Now+24*?HOUR,compost_quality=>maps:get(quality,I)});
work(_,P,915,_,_,Old,O,Now,Alloc,Roll,B)->
 ensure(maps:get(type,O,none)=:=compost_bin andalso maps:is_key(compost_due,O) andalso Now>=maps:get(compost_due,O),<<"Compost is not ready">>),
 N=(new(Alloc,compost,maps:get(compost_quality,O),Now))#{weight=>1.0},
 legal(put(B#{player=>yonder_player:add_item(train(P,Roll),N)},Old,maps:without([compost_due,compost_quality],O)),915,O);
work(_,P,A,_,I,Old,O,Now,Alloc,Roll,B) when A>=916,A=<918->
 ensure(maps:get(type,O,none)=:=potting_bench,<<"Use a potting bench">>),_=consume(P,I,0.15),
 _=case A of 918->consume_type(P,plank,0.2,Now);_->consume_type(P,fibre,0.01,Now) end,
 {P1,S}=attempt(P,A,I,Roll),case S of false->B#{player=>P1,text=><<"The arrangement failed; flowers were preserved.">>};true->
 Type=lists:nth(A-915,[bouquet,wreath,pressed_flower_frame]),M=maps:get(plant_material,I),
 P2=consume(P1,I,0.15),P3=case A of 918->consume_type(P2,plank,0.2,Now);_->consume_type(P2,fibre,0.01,Now) end,
 N=(new(Alloc,Type,(skill(P)+maps:get(quality,I))/2,Now))#{floral=>#{colour=>yonder_garden_genetics:colour(maps:get(genes,M)),species=>maps:get(species,M),genes=>maps:get(genes,M)}},
 %% Lock the workstation so a concurrent pickup cannot complete work at a vanished bench.
 (put(B,Old,O))#{player=>yonder_player:add_item(P3,N)} end;
work(_,P,911,_,_,Old,O,Now,Alloc,Roll,B)->
 ensure(maps:is_key(garden,O) orelse maps:get(crop,O,none)=:=flower,<<"No ornamental plant here">>),N=yonder_player:add_item(train(P,Roll),(new(Alloc,garden_waste,1.0,Now))#{weight=>0.1}),
 case yonder_gardening:planter(maps:get(type,O)) orelse maps:get(crop,O,none)=:=flower of
 true->Empty=maps:without([garden,crop,planted_at,crop_at,crop_damage,seed_quality],O),
 Type=case maps:get(type,O) of flower_crop->flower_bed;Other->Other end,
 %% Resume ordinary container decay from clearing, not from before planting.
 legal(put(B#{player=>N},Old,Empty#{type=>Type,soil=>true,last_decay_ms=>Now}),911,O);
 false->legal(put(B#{player=>N},Old,gone),911,O) end;
work(_,P,A,_,I,Old,O,Now,Alloc,Roll,B)->
 G=living(O,Now),S=maps:get(species,G),Woody=yonder_gardening:woody(S),
 case A of
 903->ensure(maps:get(water_uses,I,0)>0,<<"Refill the watering can">>),ensure(Now-maps:get(watered_at,G)>=24*?HOUR,<<"This plant does not need water yet">>),
 change(B,train(replace(P,I#{water_uses=>maps:get(water_uses,I)-1}),Roll),Old,O,G#{watered_at=>Now},A);
 904->ensure(Now-maps:get(tended_at,G)>=24*?HOUR,<<"The garden is already weeded">>),
 N=yonder_player:add_item(train(wear(P,I),Roll),(new(Alloc,garden_waste,1.0,Now))#{weight=>0.1}),change(B,N,Old,O,G#{tended_at=>Now},A);
 905->ensure(maps:get(compost_until,G,0)=<Now,<<"This plant is already fertilised">>),change(B,train(consume(P,I,0.1),Roll),Old,O,G#{compost_until=>Now+72*?HOUR},A);
 906->ensure(not Woody andalso yonder_gardening:bloom_ready(G,Now),<<"No flowers ready to pick">>),
 Q=quality(P,G,Now),N=reward(B,train(P,Roll),cut_flower,mat(G,O),Q,0.05*max(3,trunc(skill(P)/20)),Alloc,Now),
 change(N,maps:get(player,N),Old,O,G#{bloom_at=>Now+24*?HOUR},A);
 907->ensure(not Woody,<<"Use hedge cuttings">>),case maps:get(seed_batch,G,none) of
 none->ensure(yonder_gardening:bloom_ready(G,Now),<<"Wait for flowering">>),Batch=#{due=>Now+48*?HOUR,material=>mat(G,O)},
 change(B,train(P,Roll),Old,O,G#{seed_batch=>Batch,bloom_at=>Now+48*?HOUR},A);
 #{due:=D,material:=M}->ensure(Now>=D,<<"Seeds are still developing">>),N=reward(B,train(P,Roll),garden_seed,M,quality(P,G,Now),0.03,Alloc,Now),
 change(N,maps:get(player,N),Old,O,G#{seed_batch=>none,bloom_at=>Now+24*?HOUR},906) end;
 C when C=:=908;C=:=921->ensure((C=:=921)=:=Woody,<<"Choose the matching cutting action">>),mature(G,Now),ensure(Now>=maps:get(cutting_at,G),<<"Wait 48 hours between cuttings">>),
 {P0,OK}=attempt(P,A,O,Roll),P1=wear(P0,I),case OK of false->B#{player=>P1,text=><<"The cutting failed; the parent is unharmed.">>};true->
 M=(mat(G,O))#{parents=>[maps:get(id,O)],rooted_at=>Now+24*?HOUR},Type=case Woody of true->hedge_cutting;false->garden_cutting end,
 N=reward(B,P1,Type,M,quality(P,G,Now),case Woody of true->0.1;false->0.05 end,Alloc,Now),change(N,maps:get(player,N),Old,O,G#{cutting_at=>Now+48*?HOUR},A) end;
 909->ensure(not Woody andalso yonder_gardening:bloom_ready(G,Now),<<"Collect pollen from a flowering plant">>),ensure(Now>=maps:get(pollen_at,G),<<"Pollen replenishes in 24 hours">>),
 N=reward(B,train(P,Roll),garden_pollen,mat(G,O),quality(P,G,Now),0.01,Alloc,Now),change(N,maps:get(player,N),Old,O,G#{pollen_at=>Now+24*?HOUR},A);
 910->ensure(not Woody andalso yonder_gardening:bloom_ready(G,Now),<<"Pollinate a flowering plant">>),M=maps:get(plant_material,I),
 ensure(maps:get(species,M)=:=S andalso maps:get(parent,M,0)=/=maps:get(id,O),<<"Use pollen from another plant of the same species">>),_=consume(P,I,0.01),
 {P1,OK}=attempt(P,A,O,Roll),case OK of false->B#{player=>P1,text=><<"Pollination failed; both plant and pollen remain.">>};true->
 Genes=yonder_garden_genetics:inherit(maps:get(genes,G),maps:get(genes,M),{maps:get(id,O),maps:get(id,I),Now}),
 Child=#{species=>S,genes=>Genes,quality=>quality(P,G,Now),parents=>[maps:get(id,O),maps:get(parent,M)]},
 change(B,consume(P1,I,0.01),Old,O,G#{seed_batch=>#{due=>Now+48*?HOUR,material=>Child},bloom_at=>Now+48*?HOUR},A) end;
 919->ensure(Woody,<<"Trim a hedge or topiary">>),ensure(Now-maps:get(trimmed_at,G)>=72*?HOUR,<<"The shape is already tidy">>),
 N=yonder_player:add_item(train(wear(P,I),Roll),(new(Alloc,garden_waste,skill(P),Now))#{weight=>0.2}),change(B,N,Old,O,G#{trimmed_at=>Now},A);
 C when C>=940,C=<943->ensure(Woody andalso not maps:is_key(edge,O),<<"Shape a freestanding topiary shrub">>),mature(G,Now),Shape=lists:nth(A-939,[sphere,spiral,hare,peacock]),
 ensure(Shape=/=maps:get(shape,G),<<"This is already the current shape">>),{P0,OK}=attempt(P,A,O,Roll),P1=wear(P0,I),
 case OK of false->B#{player=>P1,text=><<"Shaping failed; the previous shape is preserved.">>};true->change(B,P1,Old,O#{type=>yonder_gardening:shape(Shape)},G#{shape=>Shape,trimmed_at=>Now},A) end;
 _->throw({garden,<<"Unknown gardening action">>}) end.
dry(W,{X,Y})->ensure(yonder_map:tile_in_map(X,Y,maps:get(width,W),maps:get(height,W)) andalso yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W))>=0,<<"Choose dry ground inside the map">>).
empty_ground(W,XY,Old)->dry(W,XY),ensure(map_size(Old)=:=0,<<"This surface is occupied">>),
 {X,Y}=XY,ensure(lists:member(yonder_map:face_material(maps:get(corners,W),X,Y),[grass,dirt]),<<"Use grass or dirt">>),
 ensure(not lists:any(fun(I)->lists:member(XY,maps:get(tiles,I,[])) end,maps:values(maps:get(items,W,#{}))),<<"A building occupies this tile">>).

hedge_slope(W,{Axis,X,Y})->
 {X2,Y2}=case Axis of h->{X+1,Y};v->{X,Y+1} end,
 Corners=maps:get(corners,W),Width=maps:get(width,W),Height=maps:get(height,W),
 H1=yonder_map:height_at(Corners,float(X),float(Y),Width,Height),
 H2=yonder_map:height_at(Corners,float(X2),float(Y2),Width,Height),
 min(H1,H2)>=0 andalso abs(H1-H2)=<1.0.
