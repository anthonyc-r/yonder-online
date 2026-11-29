%% Physical, single-charge traps. All mutations are economic plans; this module
%% never publishes an outcome or writes storage while validating an action.
-module(yonder_trap).
-export([types/0,spec/1,primitive/1,craft_chance/2,actions/3,label/1,plan/7,
         duration/4,armed/2,expire/2,damage/1,slow/3,speed/2,search_ms/2,
         entries/1,index/1,index_replace/3,near/3,crossing/5,replace/4,
         trigger/6,storage/1,eligible_storage/1,describe/4,render/1,
         claims/1,needs_job/1,released/1,body_part/2,concealed/3,public/1,attachment_render/1]).

types()->[trap_thorn_lash,trap_cord_snare,trap_tripline,trap_wooden_pit,
 trap_rock_deadfall,trap_door_rocks,trap_clatter_alarm,trap_swinging_log,
 trap_metal_pit,trap_jaw,trap_spring_spear,trap_spring_barb].
spec(T)->
 Rows=[{storage,60,12,3,1},{ground,60,3,6,1},{edge,60,6,3,1},
       {pit,150,20,4,1},{ground,120,24,3,1},{door,120,22,3,1},
       {edge,60,0,0,1},{ground,180,30,4,20},{pit,180,36,4,20},
       {ground,120,28,6,30},{door,240,40,3,40},{storage,90,26,3,30}],
 case lists:dropwhile(fun({K,_})->K=/=T end,lists:zip(types(),Rows)) of
  [{_,{Where,Seconds,Hit,Slow,Diff}}|_]->#{where=>Where,seconds=>Seconds,hit=>Hit,slow=>Slow,difficulty=>Diff,primitive=>Diff=:=1};
  []->#{} end.
primitive(T)->maps:get(primitive,spec(T),false).
craft_chance(T,C)->case primitive(T) orelse lists:member(T,[trap_peg,wooden_barb,wooden_spikes,trap_support,clay_rattle,unfired_clay_rattle,metal_bell]) of true->max(75.0,C);false->C end.
label(A) when A>=1600,A=<1611->iolist_to_binary([<<"Set ">>,yonder:item_name(lists:nth(A-1599,types()))]);
label(1612)-><<"Dig trap pit">>;label(1613)-><<"Fit wooden spikes">>;label(1614)-><<"Fit metal spikes">>;
label(1615)-><<"Cover and arm">>;label(1616)-><<"Continue trap">>;label(1617)-><<"Search for traps">>;
label(1618)-><<"Disarm">>;label(1619)-><<"Break trigger">>;label(1620)-><<"Dismantle trap">>;label(1621)-><<"Rearm trap">>.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>none,quality=>1.0} end.
skill(P,S)->maps:get(S,maps:get(skills,P,#{}),1.0).
knife(I)->lists:member(maps:get(type,I),[crude_knife,crafting_knife]).
shovel(I)->lists:member(maps:get(type,I),[shovel,metal_shovel]).
eligible_storage(I)->lists:member(maps:get(type,I,none),[twig_basket,reed_basket,chest,cupboard,barrel,storage_crate,carved_chest]).
storage(I)->maps:get(fitted_trap,I,none).
armed(#{trap:=#{state:=armed,expires:=Until}}=I,Now)->Until>Now andalso yonder_item:damage(I)<100;
armed(_,_) -> false.
expire(#{trap:=#{state:=armed,expires:=Until}=T}=I,Now) when Until=<Now->I#{trap=>T#{state=>spent}};
expire(I,_)->I.
released(#{trap:=T}=I)->maps:without([fixed,trap_edge,trap_host,slot],I#{trap=>T#{state=>spent}});
released(I)->I.
needs_job(I)->maps:is_key(trap,I) orelse lists:any(fun(C)->maps:is_key(fitted_trap,C) orelse maps:is_key(fitted_trap_id,C) end,
 [I,maps:get(construction,I,#{})|maps:values(maps:get(sections,I,#{}))]).
search_ms(none,_)->10000;
search_ms(I,P)->round(max(5,min(30,10+(maps:get(quality,I,1)-skill(P,mind))/5))*1000).
speed(C,Now)->case maps:get(trap_slow_until,C,0)>Now of true->0.6;false->1.0 end.
slow(C,Seconds,Now)->case Seconds>0 andalso maps:get(trap_slow_until,C,0)=<Now of
 true->C#{trap_slow_until=>Now+Seconds*1000};false->C end.
damage(I)->
 S=spec(maps:get(type,I)),Material=yonder_item:material(I),
 Effect=case lists:member(Material,yonder_metal:metals()) of true->maps:get(effectiveness,yonder_metal:properties(Material),1.0);false->1.0 end,
 min(60.0,maps:get(hit,S,0)*(1+maps:get(quality,I,1)/200)*Effect*(1-yonder_item:damage(I)/100)).
body_part(I,Victim)->
 Parts=case maps:get(type,I) of trap_thorn_lash->[left_hand,right_hand];trap_spring_barb->[left_hand,right_hand];
 trap_door_rocks->[head,torso];trap_rock_deadfall->[head,torso];trap_swinging_log->[head,torso];trap_spring_spear->[torso];_->[left_leg,right_leg,left_foot,right_foot] end,
 lists:nth(1+erlang:phash2({maps:get(id,I),maps:get(armed_at,maps:get(trap,I,#{}),0),Victim},length(Parts)),Parts).

%% Index only trigger-bearing objects, keyed by tile. Host sections share their
%% durable root identity but retain distinct keys. No per-movement world scan.
entries(#{id:=Id}=I)->
 Self=case maps:is_key(trap,I) andalso maps:get(fixed,I,false) of true->[{Id,self,I,position(I)}];false->[] end,
 Sections=case maps:find(construction,I) of {ok,S}->[{construction,S}];error->maps:to_list(maps:get(sections,I,#{})) end,
 Self++[{Id,{section,K},T,edge_pos(case K of construction->maps:get(edge,I);_->K end)}||{K,S}<-Sections,T<-[section_trap(S)],is_map(T)];
entries(_)->[].
%% SQL projections see child references rather than restored attachments.
%% Keep their spacing/lifecycle claims without exposing an armed mechanism.
section_trap(S)->case storage(S) of none->case maps:find(fitted_trap_id,S) of
 {ok,Id}->#{id=>Id};error->none end;T->T end.
position(I)->case maps:find(trap_edge,I) of {ok,E}->edge_pos(E);error->{maps:get(tile_x,I,0)+maps:get(ox,I,0.5),maps:get(tile_y,I,0)+maps:get(oy,I,0.5)} end.
edge_pos({h,X,Y})->{X+0.5,Y*1.0};edge_pos({v,X,Y})->{X*1.0,Y+0.5}.
index(Items)->maps:fold(fun(_,I,A)->index_replace(A,#{},I) end,#{},Items).
index_replace(Index,Old,New)->
 Removed=lists:foldl(fun({Id,K,_,{X,Y}},A)->Cell={floor(X),floor(Y)},N=maps:remove({Id,K},maps:get(Cell,A,#{})),case map_size(N) of 0->maps:remove(Cell,A);_->A#{Cell=>N} end end,Index,entries(Old)),
 lists:foldl(fun({Id,K,_,{X,Y}},A)->Cell={floor(X),floor(Y)},A#{Cell=>(maps:get(Cell,A,#{}))#{{Id,K}=>true}} end,Removed,entries(New)).
near(W,{X,Y},Radius)->
 Index=case maps:find(trap_index,W) of {ok,V}->V;error->index(maps:get(items,W,#{})) end,
 Keys=lists:usort(lists:append([maps:keys(maps:get({Cx,Cy},Index,#{}))||Cx<-lists:seq(floor(X-Radius),floor(X+Radius)),Cy<-lists:seq(floor(Y-Radius),floor(Y+Radius))])),
 [E||{Id,K}<-Keys,R<-[maps:get(Id,maps:get(items,W,#{}),#{})],E={_,Key,_,_}<-entries(R),Key=:=K].
crossing(W,A={X0,Y0},B={X1,Y1},Now,Level)->
 case Level=:=0 of false->none;true->
 Candidates=near(W,{(X0+X1)/2,(Y0+Y1)/2},max(abs(X1-X0),abs(Y1-Y0))/2+1),
 Hits=[{segment_order(A,B,Pos),Id,K,T,Pos}||{Id,K,T,Pos}<-Candidates,armed(T,Now),crosses(T,Pos,A,B)],
 case lists:sort(Hits) of []->none;[{_,Id,K,T,Pos}|_]->{Id,K,T,Pos} end end.
segment_order({Ax,Ay},{Bx,By},{X,Y})->max(0.0,min(1.0,((X-Ax)*(Bx-Ax)+(Y-Ay)*(By-Ay))/max(0.0000001,(Bx-Ax)*(Bx-Ax)+(By-Ay)*(By-Ay)))).
crosses(T,Pos,{Ax,Ay}=A,{Bx,By}=B)->
 case maps:find(trap_edge,T) of
  {ok,{h,X,Y}}->(Ay<Y andalso By>=Y orelse Ay>Y andalso By=<Y) andalso between(Ax+(Bx-Ax)*(Y-Ay)/(By-Ay),X,X+1);
  {ok,{v,X,Y}}->(Ax<X andalso Bx>=X orelse Ax>X andalso Bx=<X) andalso between(Ay+(By-Ay)*(X-Ax)/(Bx-Ax),Y,Y+1);
  error->{X,Y}=Pos,U=segment_order(A,B,Pos),Dx=Ax+(Bx-Ax)*U-X,Dy=Ay+(By-Ay)*U-Y,
   R=radius(T),(Ax-X)*(Ax-X)+(Ay-Y)*(Ay-Y)>R*R andalso Dx*Dx+Dy*Dy=<R*R end.
between(V,A,B)->V>=A andalso V=<B.
radius(#{type:=trap_swinging_log})->0.375;radius(#{type:=trap_cord_snare})->0.15;radius(#{type:=trap_jaw})->0.125;radius(_)->0.1875.

%% Existing construction claims serialize nearby placement even when the
%% second setter's regional snapshot predates the first commit.
claims(I)->lists:usort(lists:append([begin {X,Y}=Pos,A={round(X*2),round(Y*2)},
 [iolist_to_binary(io_lib:format("trap:~p",[lists:sort([A,{element(1,A)+Dx,element(2,A)+Dy}])]))
  ||Dx<-lists:seq(-1,1),Dy<-lists:seq(-1,1)]
 end||{_,_,_,Pos}<-entries(I)])).

resolve(_W,P,{inv,Id})->case yonder_player:item_by_id(P,Id) of {ok,I}->{carried,I,fitted,I,storage(I)};_->fail(<<"No such item">>) end;
resolve(W,_P,{item,Id})->I=maps:get(Id,maps:get(items,W,#{}),#{}),ensure(maps:is_key(id,I),<<"No such item">>),
 case maps:is_key(trap,I) of true->{ground,I,self,I,I};false->{ground,I,fitted,I,storage(I)} end;
resolve(W,_P,{tile,X,Y})->case [I||{Id,self,_,_}<-near(W,{X+0.5,Y+0.5},0),I<-[maps:get(Id,maps:get(items,W))],maps:get(tile_x,I)=:=X,maps:get(tile_y,I)=:=Y] of
 [I|_]->{ground,I,self,I,I};[]->{site,#{},self,#{},none} end;
resolve(W,P,{Kind,Axis,X,Y}) when Kind=:=edge;Kind=:=wall->
 Edge={Axis,X,Y},
 case [I||{Id,self,_,_}<-near(W,edge_pos(Edge),0),I<-[maps:get(Id,maps:get(items,W))],maps:get(trap_edge,I,none)=:=Edge] of
 [I|_]->{ground,I,self,I,I};[]->try yonder_expansion:section(W,P,{Kind,Axis,X,Y}) of
 {Root,K,S}->{{section,K},Root,{section,K},S,storage(S)} catch throw:{expansion,_}->{site,#{},self,#{},none} end end;
resolve(_,_,_)->fail(<<"Choose ground, an edge, or a storage container">>).
known(P,I)->maps:is_key(maps:get(id,I),maps:get(trap_known,P,#{})).
searchable({tile,_,_},_)->true;searchable({K,_,_,_},_) when K=:=edge;K=:=wall->true;
searchable(_,I)->eligible_storage(I) orelse maps:is_key(trap,I).
actions(W,P,T)->try
 ensure(yonder_context:can_examine(W,P,T),<<"Too far away">>),
 {_,_,_,Host,Trap}=resolve(W,P,T),Tool=selected(P),Ty=maps:get(type,Tool),
 Search=case searchable(T,Host) of true->[1617];false->[] end,
 Set=case Trap of none->[1600+N||{K,N}<-lists:zip(types(),lists:seq(0,11)),Ty=:=K,setting_target(K,T,Host)];_->[] end,
 Dig=case {T,Trap,shovel(Tool)} of {{tile,_,_},none,true}->[1612];_->[] end,
 Work=case Trap of
  #{trap:=#{state:=dug}}->case Ty of wooden_spikes->[1613];metal_spikes->[1614];_->[] end;
  #{trap:=#{state:=fitted}}->case Ty of fibre->[1615];_->[] end;
  #{trap:=#{state:=building}}->case lists:member(Ty,[mallet,metal_hammer]) of true->[1616];false->[] end;
  I when is_map(I)->case known(P,I) of false->[];true->case armed(I,erlang:system_time(millisecond)) of
   true->case {knife(Tool),Ty} of {true,_}->[1618];{_,shaft}->[1619];_->[] end;
   false->case knife(Tool) of true->[1620];false->case Ty=:=charge_type(I) of true->[1621];false->[] end end end end;
  _->[] end,
 [{A,label(A)}||A<-Search++Set++Dig++Work]
 catch throw:{expansion,_}->[] end.
setting_target(K,T,Host)->case maps:get(where,spec(K)) of
 storage->eligible_storage(Host);
 ground->case T of {tile,_,_}->true;_->false end;
 edge->case T of {edge,_,_,_}->true;_->false end;
 door->lists:member(maps:get(type,Host,none),[wooden_door,wooden_doorway,stone_doorway,wattle_doorway]) andalso maps:get(progress,Host,0)>=maps:get(required,Host,10);
 pit->false end.
duration(W,P,A,T)->
 Trap=try element(5,resolve(W,P,T)) catch throw:{expansion,_}->none end,
 Seconds=case A of
 1617->search_ms(Trap,P)/1000;1618->30;1619->60;1620->30;1612->60;1613->30;1614->30;
 1615->case Trap of #{type:=trap_metal_pit}->90;_->60 end;
 1616->30;
 1621->maps:get(seconds,spec(maps:get(type,Trap,trap_thorn_lash)),60)/2;
 _->S=spec(lists:nth(A-1599,types())),case maps:get(seconds,S)>90 of true->30;false->maps:get(seconds,S) end end,
 Speed=case A of 1617->1;1619->1;1620->1;_->max(0.5,1-(skill(P,hunting)-1)/198) end,
 round(Seconds*1000*Speed*yonder_condition:stamina_duration_scale(P)).

plan(W,P,A,T,Now,Alloc,Roll)->try
 ensure(lists:keymember(A,1,actions(W,P,T)),<<"That trap action is not available">>),
 {Where,Root,Key,Host,I0}=resolve(W,P,T),I=case I0 of none->none;_->expire(I0,Now) end,
 Tool=selected(P),ensure(maps:get(type,Tool)=:=hand orelse live(Tool,Now),<<"The activated item has decayed">>),
 ensure(Root=:=#{} orelse live(Root,Now),<<"The target has decayed">>),
 B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
 Out=case A of
 1617->Text=case I of none-><<"You find no trap here.">>;_->description(I,Now) end,
  B#{trap_discovery=>I,trap_hint=>case maps:find(id,Root) of {ok,RootId}->RootId;error->0 end,text=>Text};
 1612->check_soil(W,T),check_site(W,P,T,none),New=at((yonder_item:new(Alloc(),trap_pit_site,skill(P,digging),1.0))#{fixed=>true,trap=>#{state=>dug}},T),
  put(B#{player=>train(yonder_expansion:wear(P,Tool),digging,Roll)},absent,New);
 _ when A>=1600,A=<1611->
  Kind=lists:nth(A-1599,types()),ensure(yonder_item:weight(Tool)+0.000001>=maps:get(trap_unit_kg,Tool,maps:get(weight,yonder_catalogue:item(Kind))),<<"The trap mechanism is incomplete">>),
  check_site(W,P,T,none),
  case setting_roll(P,Kind,maps:get(quality,Tool),Roll) of
   false->B#{player=>train(yonder_expansion:wear(P,Tool),hunting,Roll),text=><<"You fail to set the trap; its mechanism is worn.">>};
   true->{ok,_,P1}=yonder_player:take_id(P,maps:get(id,Tool)),S=spec(Kind),Long=maps:get(seconds,S)>90,
    Costs=case maps:is_key(trap,Tool) of true->charge(Tool);false->[] end,
    ComponentQuality=case Costs of []->yonder_craft:effective_ql(Tool);_->min(yonder_craft:effective_ql(Tool),cost_quality(P1,Costs)) end,
    New0=Tool#{trap=>#{state=>case Long of true->building;false->armed end,progress=>1,required=>ceil(maps:get(seconds,S)/30),component_quality=>ComponentQuality},last_decay_ms=>Now},
    New1=case Long of true->New0;false->arm(New0,P,Now,Roll) end,
    P2=consume(P1,Costs,1.0),
    New=case maps:get(where,S) of storage->New1;door->New1#{trap_edge=>target_edge(T)};_->at(New1#{fixed=>true},T) end,
    After=train(P2,hunting,Roll),Plan=case maps:get(where,S) of
     storage->replace(B#{player=>After,close_trap_container=>maps:get(id,Root)},Where,Root,Host#{fitted_trap=>New});
     door->replace(B#{player=>After},Where,Root,Host#{fitted_trap=>New});
     _->put(B#{player=>After},absent,New) end,
    Plan#{trap_discovery=>New}
   end;
 1613->fit_spikes(B,W,P,Where,Root,Host,I,Tool,trap_wooden_pit,Roll);
 1614->fit_spikes(B,W,P,Where,Root,Host,I,Tool,trap_metal_pit,Roll);
 1615->arm_existing(B,W,P,T,Where,Root,Key,Host,I,Now,Roll);
 1621->arm_existing(B,W,P,T,Where,Root,Key,Host,I,Now,Roll);
 1616->check_site(W,P,T,I),D=maps:get(trap,I),Success=setting_roll(P,maps:get(type,I),maps:get(quality,I),Roll),
  Next=case Success of false->I;true->N=D#{progress=>maps:get(progress,D)+1},case maps:get(progress,N)>=maps:get(required,N) of true->arm(I#{trap=>N},P,Now,Roll);false->I#{trap=>N} end end,
  change(B#{player=>train(yonder_expansion:wear(P,Tool),hunting,Roll)},Where,Root,Key,Host,Next);
 1618->Chance=yonder_craft:success_chance((skill(P,hunting)+yonder_craft:effective_ql(Tool))/2,maps:get(quality,I),100),
  P1=train(yonder_expansion:wear(P,Tool),hunting,Roll),
  case roll(Chance,Roll) of
   true->change(B#{player=>P1},Where,Root,Key,Host,spent(I));
   false->case Roll=/=validate andalso rand:uniform(4)=:=1 of
    true->trigger(B#{player=>P1},Where,Root,Key,Host,I);
    false->B#{player=>P1,text=><<"You fail to disarm the trap.">>} end end;
 1619->change(B#{player=>yonder_expansion:wear(P,Tool)},Where,Root,Key,Host,spent(I));
 1620->Recovered0=released(yonder_item:strip_world(I)),
  Recovered=case maps:get(type,I) of
   trap_wooden_pit->maps:remove(trap,Recovered0#{type=>wooden_spikes,weight=>1.0});
   trap_metal_pit->maps:remove(trap,Recovered0#{type=>metal_spikes,weight=>maps:get(density,yonder_metal:properties(yonder_item:material(I)))});_->Recovered0 end,
  P1=case maps:get(type,I) of trap_pit_site->P;_->yonder_player:add_item(P,Recovered) end,
  case Key of self->put(B#{player=>P1},Root,gone);_->replace(B#{player=>P1},Where,Root,maps:remove(fitted_trap,Host)) end
 end,
 AfterP=maps:get(player,Out),
 Final=case (A>=1600 andalso A=<1616) andalso Roll=/=validate of true->Out#{player=>yonder_mind:gain(AfterP)};false->Out end,
 FP=maps:get(player,Final),
 {ok,Final#{messages=>[{inventory,FP},{skills,FP},{player_condition,FP},{log,maps:get(text,Final,<<"Trap work complete.">>)}]++case maps:get(trap_hint,Final,0) of 0->[];Hint->[{trap_discovered,Hint}] end}}
 catch throw:{expansion,E}->{error,E} end.

fit_spikes(B,_W,P,Where,Root,Host,I,Tool,Kind,Roll)->
 Kg=case Kind of trap_metal_pit->maps:get(density,yonder_metal:properties(yonder_item:material(Tool)));_->1.0 end,
 ensure(yonder_item:weight(Tool)+0.000001>=Kg,yonder_craft:material_error(Tool,Kg,yonder_item:weight(Tool))),
 Success=setting_roll(P,Kind,maps:get(quality,Tool),Roll),
 Consumed=yonder_expansion:consume(P,maps:get(id,Tool),Kg),
 P1=case Success of true->Consumed;false->yonder_expansion:damage_attempted_materials(P,Consumed) end,
 Next=case Success of false->I;true->I#{type=>Kind,material=>yonder_item:material(Tool),trap=>(maps:get(trap,I))#{state=>fitted,component_quality=>yonder_craft:effective_ql(Tool)}} end,
 change(B#{player=>train(P1,hunting,Roll)},Where,Root,self,Host,Next).
charge_type(#{type:=T})->case lists:member(T,[trap_thorn_lash,trap_wooden_pit]) of true->fibre;false->rope end.
charge(I)->[{charge_type(I),0.1}]++case maps:get(type,I) of trap_thorn_lash->[{wooden_barb,0.2}];trap_wooden_pit->[{wooden_spikes,1.0}];trap_spring_spear->[{metal_barb,0.2}];_->[] end.
arm_existing(B,W,P,T,Where,Root,Key,Host,I,Now,Roll)->
 check_site(W,P,T,I),
 Costs=case maps:get(state,maps:get(trap,I)) of fitted->[{fibre,0.1}];_->charge(I) end,
 Consumed=consume(P,Costs,1.0),Success=setting_roll(P,maps:get(type,I),maps:get(component_quality,maps:get(trap,I),maps:get(quality,I)),Roll),
 P1=train(case Success of true->Consumed;false->yonder_expansion:damage_attempted_materials(P,Consumed) end,hunting,Roll),
 Cap=min(maps:get(component_quality,maps:get(trap,I),maps:get(quality,I)),cost_quality(P,Costs)),
 Next=case Success of true->arm(I#{trap=>(maps:get(trap,I))#{component_quality=>Cap}},P,Now,Roll);false->I end,
 Close=case eligible_storage(Host) of true->B#{close_trap_container=>maps:get(id,Root)};false->B end,
 change(Close#{player=>P1},Where,Root,Key,Host,Next).
consume(P,Costs,F)->lists:foldl(fun({T,Kg},A)->yonder_expansion:consume_type(A,T,Kg*F) end,P,Costs).
arm(I,P,Now,Roll)->
 D=maps:get(trap,I),Cap=maps:get(component_quality,D,maps:get(quality,I)),
 Q=case Roll of validate->min(skill(P,mind),Cap);_->yonder_craft:roll_quality(skill(P,mind),Cap) end,
 Hours=case primitive(maps:get(type,I)) of true->72;false->168 end,
 I#{quality=>Q,trap=>D#{state=>armed,armed_at=>Now,expires=>Now+Hours*3600000,setter=>maps:get(id,P,0)}}.
spent(I)->I#{trap=>(maps:get(trap,I))#{state=>spent},damage=>min(99,yonder_item:damage(I)+5)}.
setting_roll(P,K,Q,R)->roll(craft_chance(K,yonder_craft:success_chance(skill(P,hunting),maps:get(difficulty,spec(K),1),Q)),R).
roll(_,validate)->true;roll(_,success)->true;roll(_,fail)->false;roll(C,roll)->rand:uniform()*100=<C.
train(P,_,validate)->P;train(P,S,_)->Skills=maps:get(skills,P),P#{skills=>Skills#{S=>yonder_craft:tick_skill(skill(P,S))}}.

check_site(W,P,T,Existing)->
 case T of
  {inv,_}->ok;
  {item,Id}->case maps:get(Id,maps:get(items,W,#{}),#{}) of I when is_map(I)->case eligible_storage(I) of true->ok;false->check_position(W,P,position(I),Existing) end end;
  {tile,X,Y}->
   ensure(maps:get(mine_cell,P,0)=:=0,<<"Set traps on the surface">>),
   ensure(not yonder_map:swimming(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W)),<<"Choose dry ground">>),
   check_position(W,P,{X+0.5,Y+0.5},Existing);
  {_,Axis,X,Y}->check_position(W,P,edge_pos({Axis,X,Y}),Existing)
 end.
check_position(W,_P,{X,Y}=Pos,Existing)->
 Id=case Existing of #{id:=N}->N;_->none end,
 ensure(not lists:any(fun({_,_,Other,{Ox,Oy}})->maps:get(id,Other)=/=Id andalso (Ox-X)*(Ox-X)+(Oy-Y)*(Oy-Y)<1.0 end,near(W,Pos,1)),<<"Leave at least one tile between trap triggers">>),
 Players=case maps:find(trap_players,W) of {ok,F}->F(X,Y);error->maps:values(maps:get(players,W,#{})) end,
 Animals=[#{x=>Ax,y=>Ay}||I<-maps:values(maps:get(items,W,#{})),maps:is_key(animal,I),{Ax,Ay}<-[yonder_animal:position(I)]],
 ensure(not lists:any(fun(C)->maps:get(mine_cell,C,0)=:=0 andalso occupies(Pos,{maps:get(x,C),maps:get(y,C)}) end,Players++Animals),<<"Someone is standing in the trap footprint">>).
at(I,{tile,X,Y})->I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5};
at(I,{_,A,X,Y})->{Px,Py}=edge_pos({A,X,Y}),I#{tile_x=>floor(Px),tile_y=>floor(Py),ox=>Px-floor(Px),oy=>Py-floor(Py),trap_edge=>{A,X,Y}}.
target_edge({_,A,X,Y})->{A,X,Y}.
change(B,Where,Root,self,_Host,New)->replace(B,Where,Root,New);
change(B,Where,Root,_,Host,New)->replace(B,Where,Root,Host#{fitted_trap=>New}).
replace(B,{ship,_}=Where,Root,New)->yonder_water:update_source(maps:get(trap_world,B),B,Where,Root,New);
replace(B,carried,Root,New)->{ok,P}=yonder_player:replace_id(maps:get(player,B),maps:get(id,Root),New),B#{player=>P};
replace(B,{section,construction},Root,New)->put(B,Root,Root#{construction=>New});
replace(B,{section,{sections,E}},Root,New)->put(B,Root,Root#{sections=>(maps:get(sections,Root))#{E=>New}});
replace(B,{section,E},Root,New)->put(B,Root,Root#{sections=>(maps:get(sections,Root))#{E=>New}});
replace(B,ground,Root,New)->put(B,Root,New).
put(B,Old,New)->Id=case New of gone->maps:get(id,Old);_->maps:get(id,New) end,
 B#{expected_ground=>lists:keystore(Id,1,maps:get(expected_ground,B),{Id,Old}),
 ground=>lists:keystore(Id,2,maps:get(ground,B),case New of gone->{delete,Id};_->{put,New} end),
 events=>maps:get(events,B)++case New of gone->[{remove,Old}];_->[{spawn,New}] end}.
trigger(B,Where,Root,Key,Host,I)->
 P=maps:get(player,B),Now=maps:get(now,B,erlang:system_time(millisecond)),Part=body_part(I,maps:get(id,P)),
 {Hit,Armoured}=yonder_equipment:protection(P,Part,damage(I)),
 {_,C}=yonder_condition:apply_damage(maps:get(condition,Armoured),Part,Hit,#{type=>wound}),
 Slowed=slow(C,maps:get(slow,spec(maps:get(type,I))),Now),
 After=Armoured#{condition=>Slowed},
 Text=case maps:get(type,I) of trap_clatter_alarm-><<"A trap alarm clatters loudly!">>;_->iolist_to_binary(io_lib:format("A ~s triggers: ~0.1f damage.",[yonder:item_name(maps:get(type,I)),Hit])) end,
 (change(B#{player=>After},Where,Root,Key,Host,spent(I)))#{animal_wound=>Hit,wound_part=>Part,wound_type=>wound,trap_slow_until=>maps:get(trap_slow_until,Slowed,0),trap_triggered=>true,trap_alarm=>maps:get(type,I)=:=trap_clatter_alarm,text=>Text}.
live(I,Now)->case yonder_item:settle(I,Now) of {ok,_}->true;_->false end.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
description(I,Now)->State=case armed(I,Now) of true->armed;false->maps:get(state,maps:get(trap,expire(I,Now),#{}),spent) end,
 iolist_to_binary(io_lib:format("~s: ~s, laid quality ~0.1f. Anyone can trigger it.",[yonder:item_name(maps:get(type,I)),State,float(maps:get(quality,I,1))])).
describe(W,P,T,Now)->try case element(5,resolve(W,P,T)) of none-><<>>;I->case known(P,I) of true->description(I,Now);false-><<" There are unusual lashings or disturbed material here. Search for traps to inspect them.">> end end catch throw:{expansion,_}-><<>> end.
render(#{trap:=D}=I)->
 Type=maps:get(type,I),State=maps:get(state,D),Hidden=State=:=armed andalso lists:member(Type,[trap_cord_snare,trap_wooden_pit,trap_metal_pit,trap_jaw]),
 Visual=case Hidden of true->trap_clue;false->Type end,
 Scale=case State of building->max(0.2,maps:get(progress,D)/maps:get(required,D));dug->0.3;spent->0.35;_->1.0 end,
 Yaw=case maps:get(trap_edge,I,none) of {v,_,_}->math:pi()/2;_->0.0 end,
 [{Visual,0.0,0.02,0.0,1.0,Scale,1.0,Yaw,1.0,1.0,1.0}].

concealed(W,P,T)->try case element(5,resolve(W,P,T)) of none->false;I->not known(P,I) end catch throw:{expansion,_}->false end.
%% Public world records retain physical render parts, but no mechanism quality,
%% material, mass or exact type. Search sends private descriptive information.
public(#{trap:=#{state:=armed}}=I)->I#{type=>trap_clue,quality=>1.0,damage=>0,weight=>1.0,material=>none};
public(I)->I.

check_soil(W,{tile,X,Y})->ensure(lists:member(yonder_habitat:surface(W,X,Y),[grass,dirt,clay,forest_floor,wildflower_meadow,heather_moor,fertile_silt,mossy_ground,sand]),<<"Choose dry soil for a trap pit">>).
attachment_render(I)->
 Root=case storage(I) of T when is_map(T)->[{maps:get(type,T),0.0,0.4,0.0,0.6,0.6,0.6,0.0,1.0,1.0,1.0}];_->[] end,
 {X0,Y0}=position(I),
 Root++lists:append([[{Type,(X-X0)*4,2.1+Y,(Z-Y0)*4,ScaleX,ScaleY,ScaleZ,Yaw,R,G,B}||{Type,_,Y,_,ScaleX,ScaleY,ScaleZ,Yaw,R,G,B}<-render(T)]
  ||{_,{section,_},T,{X,Z}}<-entries(I)]).

occupies({X,Y},{Cx,Cy})->
 {Rx,Ry}=case {X==floor(X),Y==floor(Y)} of {true,_}->{0.15,0.5};{_,true}->{0.5,0.15};_->{0.375,0.375} end,
 abs(Cx-X)=<Rx andalso abs(Cy-Y)=<Ry.

cost_quality(P,Costs)->
 {Sum,Mass}=lists:foldl(fun({Type,Kg},{Total,Weight})->
  {Q,_}=lists:foldl(fun(I,{Value,Need})->Take=min(Need,yonder_item:weight(I)),{Value+Take*yonder_craft:effective_ql(I),Need-Take} end,{0.0,Kg},
   [I||I<-maps:get(inventory,P),maps:get(type,I)=:=Type]),{Total+Q,Weight+Kg} end,{0.0,0.0},Costs),
 Sum/max(0.000001,Mass).
