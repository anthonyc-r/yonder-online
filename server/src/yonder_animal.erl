-module(yonder_animal).
-export([species/0,species_id/1,spec/1,cfg/1,new/5,genes/2,inherit/3,traits/1,modifier/2,food_multiplier/1,
         alive/1,adult/2,hostile/1,position/1,locate/2,advance/2,next_due/1,
         feed/3,food/2,ready/2,breed/5,inspect/3,damage/3,carcass/3,spawn_species/4]).

-define(HOUR,3600000).
species()->[rabbit,deer,horse,dog,wolf,bear,reindeer,camel,tapir].
species_id(guard)->6;
species_id(S)->N=length(lists:takewhile(fun(T)->T=/=S end,species())),case N>=6 of true->N+1;false->N end.
%% Sample unmet population shares so small new populations can include a
%% predator without first filling every more common species' target.
spawn_species(Target,Counts,Allowed,Seed)->
    Shares=[{max(0,maps:get(share,spec(S))),S}||S<-Allowed],Total=lists:sum([N||{N,_}<-Shares]),
    Weights=[{max(0,Target*N/max(1,Total)-proplists:get_value(species_id(S),Counts,0)),S}||{N,S}<-Shares,N>0],
    Sum=lists:sum([N||{N,_}<-Weights]),
    case Sum>0 of true->weighted_species(Weights,draw(Seed,spawn_species)*Sum);false->none end.
weighted_species([{Weight,S}|_],Roll) when Roll<Weight->S;
weighted_species([{_,S}],_)->S;
weighted_species([{Weight,_}|Rest],Roll)->weighted_species(Rest,Roll-Weight).
cfg(K)->
    Value=maps:get(K,application:get_env(yonder,animals,#{}),default(K)),
    {Low,High}=case K of
        mutation->{0,1};trait_effect->{0,0.9};ai_budget->{1,64};jobs_budget->{1,32};spawn_budget->{0,8};habitat_budget->{1,8};
        ai_ms->{50,5000};jobs_ms->{50,60000};retire_ms->{0,86400000};
        density->{0,10000};active_radius_m->{100,256};spawn_safety_m->{100,256};
        predator_spawn_safety_m->{100,1000};_->{1,315360000000} end,
    case is_number(Value) andalso Value>=Low andalso Value=<High of
        true->case K of mutation->Value;trait_effect->Value;density->Value;active_radius_m->Value;
            spawn_safety_m->Value;predator_spawn_safety_m->Value;_->round(Value) end;
        false->error({invalid_animal_config,K,Value}) end.
default(feeding_action_ms)->5000;
default(weapon_action_ms)->5000;
default(wander_ms)->8000;
default(threat_ms)->15000;
default(spawn_interval_ms)->60000;
default(mutation)->0.01;
default(trait_effect)->0.2;
default(fullness_ms)->72*?HOUR;
default(starvation_ms)->24*?HOUR;
default(feed_ms)->24*?HOUR;
default(feed_interval_ms)->120000;
default(ai_ms)->250;
default(ai_budget)->64;
default(active_radius_m)->128.0;
default(jobs_ms)->1000;
default(jobs_budget)->16;
default(habitat_budget)->4;
default(density)->80.0;
default(spawn_budget)->2;
default(spawn_safety_m)->128.0;
default(predator_spawn_safety_m)->200.0;
default(retire_ms)->60000;
default(attack_ms)->2000.
spec(guard)->#{combat_skill=>70.0,health=>200.0,speed=>5.5,attack=>24.0,pregnancy_ms=>86400000,
    maturity_ms=>3600000,lifespan_ms=>315360000000,taming_feeds=>1000000,share=>0,weight=>80.0};
spec(S)->
    {Hp,Speed,Hit,Preg,Mature,Days,Feeds,Share,Kg}=case S of
        reindeer->{100,6,12,12,24,240,5,25,100};
        camel->{180,5,15,16,32,300,7,25,400};
        tapir->{140,4,12,12,24,240,5,25,180};
        rabbit->{15,5,2,2,4,90,3,30,5};
        deer->{70,6,10,12,24,180,5,25,60};
        horse->{120,7,18,24,48,365,5,15,350};
        dog->{80,5,14,6,12,180,3,15,25};
        wolf->{110,6,18,6,12,180,8,10,45};
        bear->{350,5,35,24,48,365,12,5,250}
    end,
    Skill=case S of rabbit->5.0;deer->25.0;horse->40.0;dog->35.0;wolf->50.0;bear->95.0;reindeer->25.0;camel->40.0;tapir->30.0 end,
    Base=#{combat_skill=>Skill,health=>float(Hp),speed=>float(Speed),attack=>float(Hit),pregnancy_ms=>Preg*?HOUR,
        maturity_ms=>Mature*?HOUR,lifespan_ms=>Days*24*?HOUR,taming_feeds=>Feeds,share=>Share,weight=>float(Kg)},
    maps:merge(Base,maps:get(S,application:get_env(yonder,animal_species,#{}),#{})).
loci()->[health,speed,attack,food,taming,fertility,lifespan].
% Independent deterministic draws: no process RNG or iteration-order dependency.
draw(Seed,Key)-><<N:32,_/binary>>=crypto:hash(sha256,term_to_binary({Seed,Key},[deterministic])),N/4294967296.
allele(R) when R<0.25-> -1;allele(R) when R<0.75->0;allele(_)->1.
genes(Seed,Tag)->maps:from_list([{K,{allele(draw(Seed,{Tag,K,1})),allele(draw(Seed,{Tag,K,2}))}}||K<-loci()]).
inherit(A,B,Seed)->maps:from_list([{K,{passed(maps:get(K,A),Seed,{K,1}),passed(maps:get(K,B),Seed,{K,2})}}||K<-loci()]).
passed(Pair,Seed,Key)->
    V=element(1+trunc(draw(Seed,{Key,pick})*2),Pair),
    case draw(Seed,{Key,mutate})<cfg(mutation) of
        false->V;
        true->Alternatives=lists:delete(V,[-1,0,1]),lists:nth(1+trunc(draw(Seed,{Key,new})*2),Alternatives)
    end.
traits(#{animal:=A})->traits(A);
traits(#{genes:=G})->[{K,V}||K<-loci(),{V,V1}<-[maps:get(K,G)],V=:=V1,V=/=0].
modifier(#{type:=guard,animal:=A},K) when K=:=attack;K=:=health->maps:get(defence_scale,A,1.0)*modifier(A,K);
modifier(A,K)->1.0+cfg(trait_effect)*proplists:get_value(K,traits(A),0).
food_multiplier(I)->1.0/(2.0-modifier(I,food)).
new(Id,S,{X,Y},Now,Seed)->
    Sp=spec(S),G=genes(Seed,founder),
    A=#{version=>1,genes=>G,sex=>case draw(Seed,sex)<0.5 of true->female;false->male end,
        born_at=>Now-maps:get(maturity_ms,Sp),owner=>0,name=><<>>,parents=>{0,0},command=>stay,
        fed_until=>Now+cfg(fullness_ms),last_at=>Now,breeding_until=>0,pregnancy=>none,
        taming=>#{},feed_at=>0,attack_at=>0,grazing=>false,feeder=>0},
    I=locate((yonder_item:new(Id,S,50.0,maps:get(weight,Sp)))#{animal=>A,fixed=>true,last_decay_ms=>Now}, {X,Y}),
    I#{animal=>A#{fed_until=>Now+round(cfg(fullness_ms)*food_multiplier(A)),health=>maps:get(health,Sp)*modifier(A,health)}}.
alive(#{animal:=#{health:=H}})->H>0;alive(_)->false.
adult(#{type:=S,animal:=A},Now)->Now>=maps:get(born_at,A)+maps:get(maturity_ms,spec(S)).
hostile(#{type:=guard})->true;
hostile(#{type:=S,animal:=A})->(S=:=wolf orelse S=:=bear) andalso maps:get(owner,A)=:=0;
hostile(_)->false.
position(I)->{maps:get(tile_x,I)+maps:get(ox,I,0.5),maps:get(tile_y,I)+maps:get(oy,I,0.5)}.
locate(I,{X,Y})->I#{tile_x=>floor(X),tile_y=>floor(Y),ox=>X-floor(X),oy=>Y-floor(Y)}.
death_at(#{animal:=#{health:=H,last_at:=At}}) when H=<0->At;
death_at(#{type:=S,animal:=A}=I)->
    Age=maps:get(born_at,A)+round(maps:get(lifespan_ms,spec(S))*modifier(I,lifespan)),
    Hp=maps:get(health,A),Max=maps:get(health,spec(S))*modifier(I,health),
    Supply=yonder_grazing:supply(I),
    Starve=case Supply>=1.0 of true->Age;
        false->max(maps:get(last_at,A),maps:get(fed_until,A))+round(cfg(starvation_ms)*Hp/Max/(1-Supply)) end,
    min(Age,Starve).
% Settle only meaningful changes. Births use their original scheduled time.
advance(#{type:=guard,animal:=A}=I,Now)->{I#{animal=>A#{last_at=>max(Now,maps:get(last_at,A))}},[]};
advance(#{animal:=A}=I,Now0)->
    Now=max(Now0,maps:get(last_at,A)),End=min(Now,death_at(I)),
    Death=death_at(I),
    Children=case maps:get(pregnancy,A) of
        #{due:=Due,child:=Child} when Due=<End,Due<Death->
            CA=maps:get(animal,Child),
            Inherited=maps:merge(CA,maps:with([grazing_percent],A)),
            [locate(Child#{animal=>Inherited#{grazing=>maps:get(grazing,A,false),feeder=>maps:get(feeder,A,0)}},position(I))];_->[] end,
    A1=case Children of []->A;_->A#{pregnancy=>none} end,
    Max=maps:get(health,spec(maps:get(type,I)))*modifier(I,health),
    Loss=max(0,End-max(maps:get(last_at,A),maps:get(fed_until,A)))*Max/cfg(starvation_ms)*(1-yonder_grazing:supply(I)),
    Health=case Now>=death_at(I) of true->0.0;false->max(0.0,maps:get(health,A)-Loss) end,
    {I#{animal=>A1#{last_at=>End,health=>Health}},Children}.
next_due(#{type:=guard})->9223372036854775807;
next_due(#{animal:=A}=I)->
    Birth=case maps:get(pregnancy,A) of none->death_at(I);#{due:=D}->D end,
    Food=case yonder_grazing:supply(I)>=1.0 of true->death_at(I);false->maps:get(fed_until,A) end,
    % Once food is exhausted, only death needs a scheduled wake.
    Mature=maps:get(born_at,A)+maps:get(maturity_ms,spec(maps:get(type,I))),
    lists:min([death_at(I),Birth]++[T||T<-[Food,Mature],T>maps:get(last_at,A)]).
food(guard,_)->false;
food(S,T)->case lists:member(S,[wolf,bear,dog]) of
    true->lists:member(T,[raw_meat,cooked_meat]);
    false->lists:member(T,[blackberry,wheat,barley,carrot,onion,potato]) end.
feed(#{animal:=A}=I,Now,Amount)->
    Rate=food_multiplier(I),Until=min(Now+round(cfg(fullness_ms)*Rate),max(Now,maps:get(fed_until,A))+round(Amount*cfg(feed_ms)*Rate)),
    I#{animal=>A#{fed_until=>Until}}.
ready(#{animal:=A}=I,Now)->alive(I) andalso adult(I,Now) andalso maps:get(owner,A)>0
    andalso maps:get(pregnancy,A)=:=none andalso maps:get(breeding_until,A)=<Now
    andalso (yonder_grazing:supply(I)>=1.0 orelse maps:get(fed_until,A)-Now>=cfg(feed_ms)).
breed(M,F,Id,Now,Seed)->
    MA=maps:get(animal,M),FA=maps:get(animal,F),
    case maps:get(ship_id,M,0)=:=0 andalso maps:get(ship_id,F,0)=:=0 andalso ready(M,Now) andalso ready(F,Now) andalso maps:get(type,M)=:=maps:get(type,F)
        andalso maps:get(owner,MA)=:=maps:get(owner,FA) andalso maps:get(sex,MA)=:=male andalso maps:get(sex,FA)=:=female of
        false->{error,<<"Parents must be fed, ready, same-species adults of opposite sex belonging to you">>};
        true->
            Duration=round(maps:get(pregnancy_ms,spec(maps:get(type,F)))/modifier(F,fertility)),Due=Now+Duration,
            Base=new(Id,maps:get(type,F),position(F),Due,Seed),
            Genes=inherit(maps:get(genes,MA),maps:get(genes,FA),Seed),
            CA=(maps:get(animal,Base))#{genes=>Genes,born_at=>Due,owner=>maps:get(owner,FA),parents=>{maps:get(id,M),maps:get(id,F)}},
            Child=Base#{animal=>CA#{fed_until=>Due+round(cfg(fullness_ms)*food_multiplier(CA)),health=>maps:get(health,spec(maps:get(type,F)))*modifier(CA,health)}},
            {ok,M#{animal=>MA#{breeding_until=>Now+Duration}},
                F#{animal=>FA#{pregnancy=>#{due=>Due,child=>Child},breeding_until=>Due+Duration}}}
    end.
damage(#{animal:=A}=I,Amount,Now)->I#{animal=>A#{health=>max(0.0,maps:get(health,A)-Amount),last_at=>Now}}.
carcass(#{type:=guard}=I,Id,Now)->locate((yonder_item:new(Id,guard_corpse,50.0))#{last_decay_ms=>Now},position(I));
carcass(I,Id,Now)->
    S=maps:get(type,I),T=case S of rabbit->rabbit_carcass;deer->deer_carcass;wolf->wolf_carcass;
        bear->bear_carcass;dog->dog_carcass;horse->horse_carcass;reindeer->reindeer_carcass;camel->camel_carcass;tapir->tapir_carcass end,
    locate((yonder_item:new(Id,T,maps:get(quality,I),maps:get(weight,I)))#{last_decay_ms=>Now},position(I)).
% Knowledge is filtered on the server before any inspection text is sent.
inspect(#{type:=guard,animal:=A},_,_)->iolist_to_binary(io_lib:format("Settlement guard\nHealth: ~.1f\nGuards enforce local peace and hunt outlaws.",[maps:get(health,A)]));
inspect(#{animal:=A}=I,Now,Skill)->
    Basic=io_lib:format("~s ~s\nOwner: ~B | Sex: ~s | Life stage: ~s",[
        maps:get(name,A),maps:get(type,I),maps:get(owner,A),maps:get(sex,A),
        case adult(I,Now) of true->"adult";false->"young" end]),
    Care=case Skill>=10 of false->[];true->
        Max=maps:get(health,spec(maps:get(type,I)))*modifier(I,health),
        Health=case maps:get(health,A) of H when H=<0->"dead";H when H<Max/2->"poor";H when H<Max->"wounded";_->"healthy" end,
        Food=case maps:get(grazing,A,false) of true->"grazing";false->
            case maps:get(fed_until,A)-Now of F when F=<0->"starving";F when F<86400000->"hungry";_->"fed" end end,
        io_lib:format("\nHealth: ~s | Feeding: ~s",[Health,Food]) end,
    Breeding=case Skill>=20 of false->[];true->
        io_lib:format("\nBreeding: ~s | Pregnancy: ~s",[
            case ready(I,Now) of true->"ready";false->"not ready" end,
            case maps:get(pregnancy,A) of none->"none";_->"pregnant" end]) end,
    Exact=case Skill>=30 of false->[];true->
        Preg=case maps:get(pregnancy,A) of none->[];#{due:=D}->
            io_lib:format("\nBirth in: ~B minutes",[max(0,D-Now) div 60000]) end,
        [io_lib:format("\nAge: ~B hours | Health: ~.1f | Food endurance: ~B hours",[
            max(0,Now-maps:get(born_at,A)) div ?HOUR,maps:get(health,A),max(0,maps:get(fed_until,A)-Now) div ?HOUR]),Preg] end,
    Parents=case Skill>=40 of false->[];true->
        {Father,Mother}=maps:get(parents,A),io_lib:format("\nParents: ~B / ~B",[Father,Mother]) end,
    Traits=case Skill>=50 of false->[];true->
        Ts=case traits(I) of []->"None expressed";Expressed->lists:join(", ",[
            io_lib:format("~s ~s~B%",[trait_name(K),case trait_sign(K,V) of 1->"+";_->"-" end,round(cfg(trait_effect)*100)])||{K,V}<-Expressed]) end,
        ["\nTraits: ",Ts] end,
    Hint=case Skill of
        S when S<10->"Health and hunger unlock at Animal Husbandry 10.";
        S when S<20->"Breeding status unlocks at Animal Husbandry 20.";
        S when S<30->"Exact ages and timers unlock at Animal Husbandry 30.";
        S when S<40->"Parentage unlocks at Animal Husbandry 40.";
        S when S<50->"Expressed traits unlock at Animal Husbandry 50.";
        _->[] end,
    iolist_to_binary([Basic,Care,Breeding,Exact,Parents,Traits,case Hint of []->[];_->["\n",Hint] end]).

trait_name(food)->"food consumption";
trait_name(taming)->"taming difficulty";
trait_name(K)->atom_to_list(K).
trait_sign(K,V) when K=:=food;K=:=taming-> -V;
trait_sign(_,V)->V.
