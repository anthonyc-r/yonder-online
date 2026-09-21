-module(yonder_gardening).
-export([species/0,level/1,growth/1,woody/1,planter/1,new/4,evolve/2,state/2,health/2,next_due/2,
         bloom_ready/2,describe/2,render/2,material/3,compatible/2,garden/1,seed/1,shape/1,forage/4]).
-define(HOUR,3600000).
species()->[wildflower,daisy,marigold,lavender,tulip,poppy,sunflower,bluebell,rose,lily,orchid,box,privet,hedge_rose].
level(S) when S=:=wildflower;S=:=daisy;S=:=marigold->1;
level(S) when S=:=lavender;S=:=tulip;S=:=poppy->10;
level(S) when S=:=sunflower;S=:=bluebell;S=:=box->20;
level(S) when S=:=rose;S=:=privet->40;
level(S) when S=:=lily;S=:=hedge_rose->60;
level(orchid)->80.
growth(S)->case level(S)<20 of true->24*?HOUR;false->48*?HOUR end.
woody(S)->lists:member(S,[box,privet,hedge_rose]).
planter(T)->lists:member(T,[flower_pot,wooden_planter,stone_urn,raised_planter,basket_planter,flower_bed]).
garden(I)->maps:is_key(garden,I).
new(S,Genes,Q,Now)->#{version=>1,species=>S,genes=>Genes,planted_at=>Now,watered_at=>Now,
 tended_at=>Now,compost_until=>0,bloom_at=>Now+growth(S),cutting_at=>Now,pollen_at=>Now,
 quality=>Q,parents=>[],shape=>natural,trimmed_at=>Now,seed_batch=>none,dead=>false}.
seed(#{type:=flower_seed}=I)->#{species=>wildflower,genes=>yonder_garden_genetics:new(maps:get(id,I)),quality=>maps:get(quality,I)};
seed(#{plant_material:=M})->M;seed(_)->none.
material(I,Type,M)->I#{type=>Type,plant_material=>M,label=>iolist_to_binary([atom_to_binary(maps:get(species,M),utf8)," ",binary:replace(atom_to_binary(Type,utf8),<<"garden_">>,<<>>)])}.
forage(Id,Skill,Q,Now)->
 Eligible=[S||S<-species(),max(1.0,Skill)>=level(S)],Seed={Id,Now},
 S=lists:nth(1+trunc(yonder_garden_genetics:draw(Seed,species)*length(Eligible)),Eligible),
 M=#{species=>S,genes=>yonder_garden_genetics:new(Seed),quality=>Q,parents=>[]},
 Type=case woody(S) of true->hedge_cutting;false->garden_seed end,
 Kg=case Type of hedge_cutting->0.3;_->0.03 end,
 material((yonder_item:new(Id,Type,Q,Kg))#{last_decay_ms=>Now},Type,M).
health(G,Now)->T=yonder_garden_genetics:traits(maps:get(genes,G)),Grace=72*?HOUR*maps:get(resilience,T),
 case maps:get(dead,G,false) of true->0.0;false->max(0.0,100.0-100*max(0,Now-maps:get(watered_at,G)-Grace)/(96*?HOUR)) end.
state(G,Now)->case {woody(maps:get(species,G)),health(G,Now),Now-maps:get(planted_at,G)} of
 {false,H,_} when H=<0->dead;{false,H,_} when H<100->wilting;{_,_,Age} when Age<6*?HOUR->seedling;
 _->case Now<maps:get(planted_at,G)+growth(maps:get(species,G)) of true->growing;false->
 case woody(maps:get(species,G)) andalso Now-maps:get(trimmed_at,G)>=72*?HOUR of true->overgrown;false->case bloom_ready(G,Now) orelse maps:get(seed_batch,G,none)=/=none of true->flowering;false->growing end end end end.
bloom_ready(G,Now)->not maps:get(dead,G,false) andalso health(G,Now)>0 andalso Now>=maps:get(bloom_at,G) andalso maps:get(seed_batch,G,none)=:=none.
evolve(#{garden:=G}=I,Now)->
 Dead=not woody(maps:get(species,G)) andalso (maps:get(dead,G,false) orelse health(G,Now)=<0),
 N=I#{garden=>G#{dead=>Dead,visual_state=>state(G,Now)}},
 case {maps:find(construction,I),woody(maps:get(species,G))} of
 {{ok,S},true}->N#{construction=>S#{progress=>case Now>=maps:get(planted_at,G)+growth(maps:get(species,G)) of true->1;false->0 end}};
 _->N end;
evolve(I,_)->I.
next_due(#{garden:=G},Now)->T=yonder_garden_genetics:traits(maps:get(genes,G)),Grace=round(72*?HOUR*maps:get(resilience,T)),
 Times=[maps:get(planted_at,G)+6*?HOUR,maps:get(planted_at,G)+growth(maps:get(species,G)),
 maps:get(watered_at,G)+Grace+1,maps:get(watered_at,G)+Grace+96*?HOUR,maps:get(bloom_at,G)]++case woody(maps:get(species,G)) of true->[maps:get(trimmed_at,G)+72*?HOUR];false->[] end++
 case maps:get(seed_batch,G,none) of #{due:=D}->[D];_->[] end,future(Times,Now);
next_due(#{compost_due:=D},Now)->future([D],Now);next_due(_,_) -> 0.
future(Times,Now)->case [T||T<-Times,T>Now] of []->0;Ts->lists:min(Ts) end.
compatible(A,B)->maps:get(plant_material,A,none)=:=maps:get(plant_material,B,none) andalso maps:get(floral,A,none)=:=maps:get(floral,B,none) andalso not garden(A) andalso not garden(B).
shape(natural)->box_hedge;shape(sphere)->sphere_topiary;shape(spiral)->spiral_topiary;shape(hare)->hare_topiary;shape(peacock)->peacock_topiary.
flower(wildflower)->daisy;flower(S)->S.
part(T,X,Y,Z,S,R,G,B)->{T,X,Y,Z,S,S,S,0.0,R,G,B}.
render(#{garden:=G}=I,Now)->
 S=maps:get(species,G),State=state(G,Now),Traits=yonder_garden_genetics:traits(maps:get(genes,G)),Scale=maps:get(size,Traits),
 {R,Gr,B}=yonder_garden_genetics:colour(maps:get(genes,G)),Type=maps:get(type,I),
 case maps:find(edge,I) of
 {ok,{Axis,X,Y}}->Yaw=case Axis of h->0.0;v->1.570796327 end,
 Height=case Now<maps:get(planted_at,G)+growth(S) of true->0.3;false->1.0 end,
 [{Type,(X+case Axis of h->0.5;v->0 end-(maps:get(tile_x,I)+0.5))*4,0.0,
 (Y+case Axis of v->0.5;h->0 end-(maps:get(tile_y,I)+0.5))*4,1.0,Height,1.0,Yaw,case S of hedge_rose->R;_->1.0 end,case State of overgrown->0.75;_->case S of hedge_rose->Gr;_->1.0 end end,case State of overgrown->0.6;_->case S of hedge_rose->B;_->1.0 end end}];
 error->Base=case planter(Type) andalso Type=/=flower_bed of true->[part(Type,0.0,0.0,0.0,1.0,1.0,1.0,1.0)];false->[] end,
 Model=case {woody(S),State} of {true,_}->shape(maps:get(shape,G));{_,dead}->dead_plant;{_,seedling}->seedling_plug;_->flower(S) end,
 Growth=case State of growing->0.55;seedling->0.65;overgrown->1.08;_->1.0 end,
 H=case Type of flower_pot->0.36;wooden_planter->0.45;stone_urn->0.8;raised_planter->0.7;basket_planter->0.4;_->0.05 end,
 {Cr,Cg,Cb}=case State of dead->{0.65,0.4,0.2};wilting->{R*0.7,Gr*0.7,B*0.7};_->{R,Gr,B} end,
 Points=case Type of flower_bed->[{-0.7,-0.7},{0.7,-0.7},{0.0,0.0},{-0.7,0.7},{0.7,0.7}];_->[{0.0,0.0}] end,
 Base++[part(Model,X,H,Z,Scale*Growth,Cr,Cg,Cb)||{X,Z}<-Points] end;
render(#{plant_material:=M,type:=T},_)->
 Model=case T of garden_seed->flower_seed;garden_pollen->flower_seed;cut_flower->flower(maps:get(species,M));_->seedling_plug end,
 {R,G,B}=yonder_garden_genetics:colour(maps:get(genes,M)),[part(Model,0.0,0.0,0.0,0.6,R,G,B)];
render(#{floral:=F,type:=T},_)->{R,G,B}=maps:get(colour,F),[part(T,0.0,0.0,0.0,1.0,R,G,B)];render(_,_) -> [].
describe(#{garden:=G},Now)->T=yonder_garden_genetics:traits(maps:get(genes,G)),
 io_lib:format(" Garden: ~s (~s). Health ~B%. First bloom in ~B hours; next flowers in ~B hours. Size ~B%, resilience ~B%, inherited bloom bonus ~B. Colour: ~s. Parents: ~p. Water needed in ~B hours; weed daily for quality. ~s ~s",
 [maps:get(species,G),state(G,Now),round(health(G,Now)),max(0,ceil((maps:get(planted_at,G)+growth(maps:get(species,G))-Now)/?HOUR)),max(0,ceil((maps:get(bloom_at,G)-Now)/?HOUR)),
 round(100*maps:get(size,T)),round(100*maps:get(resilience,T)),round(maps:get(bloom_quality,T)),colour_name(maps:get(genes,G)),maps:get(parents,G,[]),max(0,ceil((maps:get(watered_at,G)+72*?HOUR*maps:get(resilience,T)-Now)/?HOUR)),
 case {woody(maps:get(species,G)),state(G,Now),bloom_ready(G,Now)} of
 {true,_,_}->"Woody plant: trim or take cuttings.";{_,dead,_}->"No harvest: clear this dead plant.";{_,_,true}->"Flowers ready to pick.";_->"No flowers available yet." end,
 case maps:get(seed_batch,G,none) of #{due:=D}->io_lib:format("Seeds ready in ~B hours.",[max(0,ceil((D-Now)/?HOUR))]);_->"" end]);
describe(#{plant_material:=M},Now)->T=yonder_garden_genetics:traits(maps:get(genes,M)),
 io_lib:format(" ~s. ~s flowers; size ~B%, resilience ~B%, inherited bloom bonus ~B. Parents: ~p. Roots ready in ~B hours.",
 [maps:get(species,M),colour_name(maps:get(genes,M)),round(100*maps:get(size,T)),round(100*maps:get(resilience,T)),round(maps:get(bloom_quality,T)),
 maps:get(parents,M,[]),max(0,ceil((maps:get(rooted_at,M,0)-Now)/?HOUR))]);
describe(#{compost_due:=D},Now)->io_lib:format(" Compost ready in ~B hours.",[max(0,ceil((D-Now)/?HOUR))]);describe(_,_) -> [].

colour_name(Genes)->{R,G,B}=yonder_garden_genetics:colour(Genes),
 case {R-G,R-B,G-B} of
 {RG,RB,GB} when abs(RG)<0.1,abs(RB)<0.1,abs(GB)<0.1->"ivory";
 {RG,_,GB} when RG>0.15,GB< -0.15->"violet";
 {_,RB,GB} when RB>0.15,GB>0.15->"golden";
 {RG,RB,_} when RG>0.1,RB>0.1->"rose";
 {_,RB,GB} when RB< -0.1,GB< -0.1->"blue";
 _->"soft green" end.
