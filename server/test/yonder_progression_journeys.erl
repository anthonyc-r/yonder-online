-module(yonder_progression_journeys).
-export([run/1,run/2,report/1,write_report/2,journeys/0]).

%% This is a pure-plan gameplay fixture, not a live-server or UI playtest.
%% All products are made by production recipes with ordinary random rolls.
%% Only raw acquisition orchestration, reachable terrain and travel are fixtures.
journeys()->[basket,fishing_meal,wattle_home,iron_saw_crate].
run(Seed)->[run(J,Seed)||J<-journeys()].
run(J,Seed)->
    rand:seed(exsss,{Seed+1,Seed*3+7,Seed*11+19}),put(journey_id,100),
    P0=yonder_player:new(<<"progression-journey">>,{10.5,10.5}),
    Now=2000000000000,
    Inv=[I#{last_decay_ms=>Now}||I<-yonder_starter:inventory(fun alloc/0)],
    Caps=case J of basket->#{stick=>0.6,fibre=>0.1};fishing_meal->#{stick=>0.8};
        wattle_home->#{stick=>3.0,fibre=>0.3};iron_saw_crate->#{stick=>1.0} end,
    P=P0#{id=>1,entity_id=>1,inventory=>Inv,journey_now=>Now,journey_keep_raw=>Caps},
    S=carry(#{p=>P,w=>world(),steps=>[],seed=>Seed,journey=>J,heat_wait_ms=>0,heat_failures=>0,heat_successes=>0,heat_converted_kg=>#{},
        gathering=>#{},peak_carry_kg=>0.0,min_speed=>1.0,tool_wear=>#{},
        initial_skills=>maps:get(skills,P),initial_inventory_kg=>mass(P)}),
    try finish(journey(J,S))
    catch Class:Reason:Stack->error({journey_failed,J,Seed,Class,Reason,lists:sublist(Stack,8)}) end.

report(Seeds)->
    Runs=lists:append([run(N)||N<-Seeds]),
    #{schema_version=>1,seeds=>Seeds,method=>
        <<"Automated seeded production-plan fixture; not human playtesting or live server validation. Raw gathering uses production rule functions with modeled orchestration, fresh reachable patches and mature trees. Conditions and rest use production pacing rules. Travel, habitat search, UI/network delay, ambient weather, persistence commits and ordinary item age are not simulated. Time is modeled elapsed activity, not measured human completion time. Fixed virtual epoch makes heat trials reproducible.">>,
      runs=>Runs,summary=>[summarize(J,[R||R<-Runs,maps:get(journey,R)=:=J])||J<-journeys()]}.
write_report(Path,Seeds)->file:write_file(Path,json:encode(report(Seeds))).
summarize(J,Rs)->#{journey=>J,runs=>length(Rs),
    elapsed_ms=>distribution([maps:get(modeled_elapsed_ms,R)||R<-Rs]),
    attempts=>distribution([maps:get(attempts,R)||R<-Rs]),
    failures=>distribution([maps:get(failures,R)||R<-Rs]),
    gather_attempts=>distribution([maps:get(attempts,maps:get(gathering,R),0)||R<-Rs]),
    rest_ms=>distribution([maps:get(rest_ms,R)||R<-Rs]),
    peak_carry_kg=>distribution([maps:get(peak_carry_kg,R)||R<-Rs])}.
distribution(Vs)->S=lists:sort(Vs),N=length(S),#{min=>hd(S),median=>lists:nth((N+1) div 2,S),
    p90=>lists:nth(ceil(N*0.9),S),max=>lists:last(S),mean=>lists:sum(S)/N}.

journey(basket,S0)->
    S1=raw(raw(S0,stick,0.6),fibre,0.1),
    {S2,Basket}=craft(S1,1455),
    S3=raw(S2,rock,0.1),Rock=item(S3,rock),
    {ok,Plan}=yonder_container:store(w(S3),p(S3),id(Basket),id(Rock),now(S3)),
    S4=apply_plan(S3,Plan),{ok,Full}=yonder_player:item_by_id(p(S4),id(Basket)),
    true=lists:any(fun(I)->id(I)=:=id(Rock) end,yonder_item:contents(Full)),
    S4#{achievement=>#{type=>twig_basket,stored_type=>rock,stored_kg=>yonder_item:weight(Rock)}};
journey(fishing_meal,S0)->
    {S1,_}=craft(S0,2142),{S2,_}=craft(S1,20),{S3,_}=craft(S2,2020),
    P=p(S3),Fisher=P#{x=>3.1,y=>4.5},S4=S3#{p=>Fisher},
    S5=fish_action(S4,751,{tile,2,4}),
    S6=fish_action(select_type(S5,fishing_rod),750,{tile,4,4}),
    Fish=hd([I||I<-maps:get(inventory,p(S6)),yonder_fishing:raw(maps:get(type,I))]),
    S7=S6#{p=>(p(S6))#{x=>10.5,y=>10.5}},
    {S8,Fire}=craft(S7,2021),S9=raw(S8,log,1.0),
    S10=fuel(S9,id(Fire),1.0),S11=light(S10,id(Fire)),
    S12=store(S11,id(Fire),id(Fish)),
    S13=heat_until(S12,id(Fire),fun(F)->lists:any(fun(I)->maps:get(type,I)=:=cooked_fish end,yonder_item:contents(F)) end,180),
    S14=take_stored(S13,id(Fire),id(Fish)),
    Cooked=item(S14,cooked_fish),
    S14#{achievement=>#{type=>cooked_fish,kg=>yonder_item:weight(Cooked),quality=>maps:get(quality,Cooked)}};
journey(wattle_home,S0)->
    S1=make_mallet(S0),S2=train_construction(S1,0),
    S3=select_type(S2,mallet),S4=step(S3,410,{tile,10,10}),S5=step(S4,413,{tile,10,10}),
    S6=lists:foldl(fun({A,E},Acc)->build_section(Acc,A,E) end,S5,
        [{1462,{edge,h,10,10}},{1462,{edge,h,10,11}},{1462,{edge,v,10,10}},{1464,{edge,v,11,10}}]),
    S7=build_section(S6,1465,{tile,10,10}),
    B=ground_type(S7,building_plan),Ss=maps:values(maps:get(sections,B)),Rs=maps:values(maps:get(roofs,B)),
    true=length(Ss)=:=4 andalso length(Rs)=:=1,
    true=lists:all(fun(X)->maps:get(progress,X)>=maps:get(required,X) end,Ss++Rs),
    S7#{achievement=>#{type=>roofed_wattle_home,wall_sections=>4,roof_sections=>1,
        construction=>maps:get(construction,maps:get(skills,p(S7)))}};
journey(iron_saw_crate,S0)->
    S1=make_mallet(S0),{S2,Fire}=craft(S1,2021),
    S3=fuel(raw(S2,log,2.0),id(Fire),2.0),
    %% Keep the remaining log on the ground before gathering ore batches.
    S4=drop_type(S3,log),
    S5=lists:foldl(fun(_,Acc)->N=combine_type(raw(Acc,iron_ore,20.0),iron_ore),
        lists:foldl(fun(I,A)->store(A,id(Fire),id(I)) end,N,items(N,iron_ore)) end,S4,lists:seq(1,7)),
    S6=light(S5,id(Fire)),
    S7=heat_until(S6,id(Fire),fun(F)->lists:all(fun(I)->maps:get(type,I)=:=metal end,yonder_item:contents(F)) end,30),
    S8=lists:foldl(fun(I,A)->take_stored(A,id(Fire),id(I)) end,S7,yonder_item:contents(ground(S7,id(Fire)))),
    {S9,_}=forge(S8,262,id(Fire)),
    {S10,_}=forge(S9,263,id(Fire)),
    {S11,_}=forge(S10,286,id(Fire)),
    {S12,_}=craft(S11,21),{S13,_}=craft(S12,287),
    S14=take_ground_type(S13,log),
    S15=lists:foldl(fun(_,A)->{B,_}=craft(A,258),B end,S14,lists:seq(1,4)),
    {S16,Crate}=craft(S15,1708),
    S17=raw(S16,rock,0.1),Rock=item(S17,rock),
    {ok,Plan}=yonder_container:store(w(S17),p(S17),id(Crate),id(Rock),now(S17)),
    S18=apply_plan(S17,Plan),
    S18#{achievement=>#{type=>storage_crate,capacity_kg=>yonder_homestead:storage_capacity(storage_crate),
        kg=>yonder_item:body_weight(Crate),made_iron_saw=>true,stored_find=>rock}}.

make_mallet(S)->{A,_}=craft(S,260),{B,_}=craft(A,21),{C,_}=craft(B,261),C.
train_construction(S,N)->
    case maps:get(construction,maps:get(skills,p(S)))>=5.0 of
        true->S;
        false when N<8->P=p(S),X=8+(N rem 3),Y=8+(N div 3),
            A=build_section(S#{p=>P#{x=>X+0.5,y=>Y+0.5}},1460,{edge,h,X,Y}),
            train_construction(A#{p=>(p(A))#{x=>10.5,y=>10.5}},N+1);
        false->error(construction_training_did_not_unlock_home)
    end.
build_section(S,A,T)->build_section(S,A,T,0).
build_section(_,_,_,N) when N>200->error(construction_attempt_limit);
build_section(S,A,T,N)->
    case section(S,T) of
        #{progress:=Done,required:=Need} when Done>=Need->S;
        Old->S0=select_type(raw(raw(S,stick,0.6),fibre,0.05),mallet),
            Act=case Old of none->A;#{type:=boundary_frame}->A;_->414 end,
            build_section(step(S0,Act,T),A,T,N+1)
    end.
section(S,{tile,_,_}=T)->try {_,_,R}=yonder_expansion:section(w(S),p(S),T),R catch _:_ ->none end;
section(S,T)->try {_,_,R}=yonder_expansion:section(w(S),p(S),T),R catch _:_ ->none end.

craft(S,A)->craft(S,A,0).
craft(_,A,N) when N>500->error({craft_attempt_limit,A});
craft(S,A,N)->
    R=recipe(A),Product=maps:get(product,R),S0=prepare(S,R),
    Before=[id(I)||I<-all_items(S0)],
    S1=case A<256 of true->legacy(S0,R);false->
        Tool=recipe_tool(S0,R),Target=target(S0,R,id(Tool)),
        step(select(S0,id(Tool)),A,{inv,id(Target)}) end,
    New=[I||I<-all_items(S1),not lists:member(id(I),Before),yonder_item:intended_type(I)=:=Product],
    case New of []->craft(S1,A,N+1);[I|_]->case maps:get(type,I) of
        unfinished_craft->finish_project(S1,id(I));_->{S1,I} end end.
prepare(S,R)->
    Base=case maps:find(staged,R) of
        {ok,#{bundles:=Bs}}->sum_materials(lists:append(Bs));
        error->sum_materials([{maps:get(material,R),maps:get(consume_kg,R)}]++maps:get(extra,R,[])++
            case maps:find(tool_kg,R) of {ok,K}->[{maps:get(tool,R),K}];_->[] end)
    end,
    Prepared=lists:foldl(fun({T,K},A)->case raw_type(T) of true->raw(A,T,K);false->A end end,S,maps:to_list(Base)),
    case R of #{action:=2021}->two_sticks(Prepared);_->Prepared end.
two_sticks(S)->case length([I||I<-items(S,stick),yonder_item:weight(I)>=0.2])>=2 of
    true->S;false->two_sticks(raw(S,stick,lists:sum([yonder_item:weight(I)||I<-items(S,stick)])+0.3)) end.
legacy(S,R)->
    T=maps:get(material,R),S0=raw_stack(S,T,maps:get(consume_kg,R)),Tool=tool(S0,maps:get(tool,R)),
    Material=hd([I||I<-items(S0,T),yonder_item:weight(I)+0.000001>=maps:get(consume_kg,R)]),
    Active=select(S0,id(Tool)),{Timed,Timing}=pace(Active,maps:get(action,R),default),
    Before=p(Timed),Result=yonder_craft:try_craft(Before,maps:get(action,R),id(Material),roll),
    {After,Failed}=case Result of
        {ok,success,P1,Out,_}->I=(yonder_item:new(alloc(),maps:get(type,Out),maps:get(quality,Out),maps:get(weight,Out),maps:get(material,Out)))#{last_decay_ms=>now(Timed)},
            {ok,_,P2}=yonder_player:apply_wear_id(yonder_player:add_item(P1,I),id(Tool),maps:get(tool_wear,R)),{P2,false};
        {ok,fail,P1,_}->{ok,_,P2}=yonder_player:apply_wear_id(P1,id(Tool),maps:get(tool_wear,R)),{P2,true};
        E->error({legacy_recipe,maps:get(action,R),E}) end,
    record(Timed#{p=>After},Before,maps:get(action,R),Failed,Timing).
finish_project(S,Id)->
    {ok,I}=yonder_player:item_by_id(p(S),Id),
    case maps:get(type,I) of unfinished_craft->
        Project=maps:get(craft_project,I),[[{T,_}|_]|_]=maps:get(bundles,Project),
        Active=item(S,T),S0=select(S,id(Active)),
        {Timed,Timing}=pace(S0,2160,yonder_craft_project:duration(w(S0),p(S0),{inv,Id})),
        Before=p(Timed),{ok,Plan}=yonder_craft_project:plan(w(Timed),Before,{inv,Id},now(Timed),fun alloc/0,roll),
        S1=record(apply_plan(Timed,Plan),Before,2160,failed(Plan),Timing),finish_project(S1,Id);
        _->{S,I}
    end.

forge(S,A,Fire)->forge(S,A,Fire,0).
forge(_,A,_,N) when N>500->error({forge_attempt_limit,A});
forge(S,A,Fire,N)->
    R=recipe(A),S0=combine_metals(S,A),
    Tool=tool(S0,metal),Target=target(S0,R,id(Tool)),
    HotIds=case A of 262->[id(Tool),id(Target)];_->[id(Tool)] end,
    {_,Forecast}=yonder_progression_pacing:advance(p(S0),A,default),
    S1=ensure_hot(S0,Fire,HotIds,maps:get(ms,Forecast)+maps:get(rest_ms,Forecast,0)),
    {ok,Tool1}=yonder_player:item_by_id(p(S1),id(Tool)),
    {ok,Target1}=yonder_player:item_by_id(p(S1),id(Target)),
    Before=[id(I)||I<-all_items(S1)],S2=step(select(S1,id(Tool1)),A,{inv,id(Target1)}),
    case [I||I<-all_items(S2),not lists:member(id(I),Before),maps:get(type,I)=:=maps:get(product,R)] of
        [Out|_]->{S2,Out};_->forge(S2,A,Fire,N+1)
    end.
combine_metals(S,262)->S;
combine_metals(S,_)->combine_type(S,metal).
ensure_hot(S,Fire,Ids,Duration)->
    case lists:all(fun(Id)->{ok,I}=yonder_player:item_by_id(p(S),Id),yonder_metal:working(I,now(S)+Duration) end,Ids) of
        true->S;
        false->S0=ensure_fuel(S,Fire,120000),
            S1=lists:foldl(fun(Id,A)->store(A,Fire,Id) end,S0,Ids),
            S2=heat_until(S1,Fire,fun(F)->maps:get(temperature,F,20)>=900 end,30),
            S3=wait_heat(S2,Fire,30000),
            lists:foldl(fun(Id,A)->take_stored(A,Fire,Id) end,S3,Ids)
    end.

step(S,A,T)->
    {Timed,Timing}=pace(S,A,default),Before=p(Timed),
    case yonder_expansion:plan(w(Timed),Before,A,T,now(Timed),fun alloc/0,roll) of
        {ok,Plan}->Applied=apply_plan(Timed,Plan),
            Failure=case A=:=414 orelse (A>=1460 andalso A=<1465) of
                true->progress(section(Applied,T))=:=progress(section(Timed,T));false->failed(Plan) end,
            record(Applied,Before,A,Failure,Timing);
        E->error({action_failed,A,T,E,inventory_summary(Before)})
    end.
fish_action(S,A,T)->
    {Timed,Timing}=pace(S,A,default),Before=p(Timed),
    {ok,Plan}=yonder_fishing:plan(w(Timed),Before,A,T,now(Timed),fun alloc/0),
    record(apply_plan(Timed,Plan),Before,A,false,Timing).
pace(S,A,Override)->{P,T}=yonder_progression_pacing:advance(p(S),A,Override),{S#{p=>P},T}.
failed(Plan)->binary:match(maps:get(text,Plan,<<>>),<<"failed">>)=/=nomatch.
progress(none)->0;progress(I)->maps:get(progress,I,0).
record(S,Before,A,Failed,Timing)->
    Step=#{action=>A,failed=>Failed,ms=>maps:get(ms,Timing),rest_ms=>maps:get(rest_ms,Timing,0),
        materials_used=>positive_difference(inventory_mass(Before),inventory_mass(p(S)))},
    carry(S#{steps=>[Step|maps:get(steps,S)],tool_wear=>wear_delta(Before,p(S),maps:get(tool_wear,S))}).
apply_plan(S,Plan0)->
    Plan=yonder_mind:complete(Plan0),W=w(S),
    %% Production constructors read the system clock. Inject this fixture's
    %% clock only for newly allocated identities, without changing outcomes.
    Known=[id(I)||I<-all_items(S)],Stamp=fun(I)->case lists:member(id(I),Known) of
        true->I;false->I#{last_decay_ms=>now(S)} end end,
    Items=lists:foldl(fun({put,I},Acc)->Acc#{id(I)=>Stamp(I)};({delete,Id},Acc)->maps:remove(Id,Acc) end,maps:get(items,W),maps:get(ground,Plan,[])),
    P=maps:get(player,Plan),After=P#{inventory=>[Stamp(I)||I<-maps:get(inventory,P)]},
    carry(account_heat(S,S#{p=>After,w=>W#{items=>Items}})).

raw(S,T,K)->
    {P,Next,M}=case T of iron_ore->yonder_progression_mining:acquire(p(S),K,get(journey_id));
        _->yonder_progression_acquisition:acquire(p(S),T,K,get(journey_id)) end,put(journey_id,Next),
    carry(S#{p=>P,gathering=>merge_metrics(maps:get(gathering,S),M)}).
raw_stack(S,T,K)->
    case [I||I<-items(S,T),yonder_item:weight(I)+0.000001>=K] of
        [_|_]->S;[]->raw_stack(raw(S,T,lists:sum([yonder_item:weight(I)||I<-items(S,T)])+max(K,0.3)),T,K)
    end.
raw_type(T)->lists:member(T,[stick,rock,fibre,log,iron_ore,reeds]).
store(S,Cid,Id)->{ok,Plan}=yonder_container:store(w(S),p(S),Cid,Id,now(S)),apply_plan(S,Plan).
take_stored(S,Cid,Id)->{ok,Plan}=yonder_transfer:take_stored(w(S),p(S),ground(S,Cid),Id),apply_plan(S,Plan).
drop_type(S,T)->lists:foldl(fun(I,A)->{ok,Plan}=yonder_transfer:drop(p(A),id(I),{10,10,0.5,0.5},now(A)),apply_plan(A,Plan) end,S,items(S,T)).
take_ground_type(S,T)->lists:foldl(fun(I,A)->{ok,Plan}=yonder_transfer:take_ground(w(A),p(A),I),apply_plan(A,Plan) end,S,[I||I<-maps:values(maps:get(items,w(S))),maps:get(type,I)=:=T]).
fuel(S,Fire,Kg) when Kg=<0.000001->S;
fuel(S,Fire,Kg)->
    S0=case items(S,log) of []->raw(take_ground_type(S,log),log,min(1.0,Kg));_->S end,
    I=item(S0,log),Take=min(1.0,yonder_item:weight(I)),
    fuel(step(select(S0,id(I)),402,{item,Fire}),Fire,Kg-Take).
light(S,Fire)->step(select_type(S,fire_drill),403,{item,Fire}).
ensure_fuel(S,Fire,Ms)->
    F=yonder_expansion:evolve(ground(S,Fire),now(S)),S0=put_ground(S,F),
    S1=case maps:get(fuel_ms,F,0)>=Ms of true->S0;false->fuel(S0,Fire,ceil((Ms-maps:get(fuel_ms,F,0))/600000)) end,
    case maps:get(lit,ground(S1,Fire),false) of true->S1;false->light(S1,Fire) end.
heat_until(_,_,_,0)->error(heat_attempt_limit);
heat_until(S,Fire,Done,N)->case Done(ground(S,Fire)) of
    true->S;
    false->S0=ensure_fuel(S,Fire,120000),heat_until(wait_heat(S0,Fire,60000),Fire,Done,N-1)
end.
wait_heat(S,Fire,Ms)->
    {P,_}=yonder_progression_pacing:wait(p(S),Ms),
    Old=ground(S,Fire),F=yonder_expansion:evolve(Old,maps:get(journey_now,P)),
    S0=put_ground(S#{p=>P,heat_wait_ms=>maps:get(heat_wait_ms,S)+Ms},F),carry(S0).
put_ground(S,I)->W=w(S),account_heat(S,S#{w=>W#{items=>(maps:get(items,W))#{id(I)=>I}}}).

%% Observe identities across every world/plan transition, including passive
%% settlement during refuelling, loading or taking. A successful heat trial
%% removes batch_attempt, so cursor differences cannot count earlier failed
%% trials in that same settlement. Food trial damage is exactly one per failed
%% roll; these fixture foods do not combust and ordinary age is not advanced.
account_heat(Before,After)->
    Old=flatten_items(all_items(Before)),New=maps:from_list([{id(I),I}||I<-flatten_items(all_items(After))]),
    {Failures,Successes,Converted}=lists:foldl(fun(I,{Fs,Ss,Kgs})->
        T=maps:get(type,I),Food=yonder_fishing:raw(T) orelse lists:member(T,[raw_fish,raw_meat,mushroom,shellfish,dough]),
        case (Food orelse T=:=iron_ore) andalso maps:is_key(batch_seed,I) andalso maps:is_key(id(I),New) of
            false->{Fs,Ss,Kgs};
            true->N=maps:get(id(I),New),Changed=maps:get(type,N)=/=T,
                Failed=case Food of true->round(max(0.0,damage(N)-damage(I)));false->0 end,
                {Fs+Failed,Ss+case Changed of true->1;false->0 end,
                 case Changed of true->Kgs#{T=>maps:get(T,Kgs,0.0)+yonder_item:weight(I)};false->Kgs end}
        end
    end,{0,0,maps:get(heat_converted_kg,After)},Old),
    After#{heat_failures=>maps:get(heat_failures,After)+Failures,
        heat_successes=>maps:get(heat_successes,After)+Successes,heat_converted_kg=>Converted}.
flatten_items(Is)->lists:append([[I|flatten_items(yonder_item:contents(I))]||I<-Is]).

combine_type(S,T)->case items(S,T) of
    [Keep,Add|_]->{ok,Combined0}=yonder_item:combine(Keep,Add),
        Combined=Combined0#{temperature=>yonder_metal:merge(Keep,Add,now(S)),heat_at=>now(S)},
        {ok,_,P0}=yonder_player:take_id(p(S),id(Add)),{ok,P1}=yonder_player:replace_id(P0,id(Keep),Combined),
        combine_type(S#{p=>yonder_mind:gain(P1)},T);
    _->S
end.
target(S,R,Exclude)->
    T=maps:get(material,R),Need=case maps:get(forge,R,false) of true->0;false->maps:get(consume_kg,R) end,
    Candidates=[I||I<-items(S,T),id(I)=/=Exclude,(yonder_item:weight(I)+0.000001>=Need orelse maps:is_key(staged,R))],
    case Candidates of [I|_]->I;[]->error({missing_target,maps:get(action,R),T,Need,inventory_summary(p(S))}) end.
tool(S,crude_knife)->item(S,crafting_knife);
tool(S,T)->item(S,T).
recipe_tool(S,R)->case maps:find(tool_kg,R) of
    {ok,Kg}->hd([I||I<-items(S,maps:get(tool,R)),yonder_item:weight(I)+0.000001>=Kg]);
    _->tool(S,maps:get(tool,R)) end.
item(S,T)->case items(S,T) of [I|_]->I;[]->error({missing_item,T,inventory_summary(p(S))}) end.
items(S,T)->[I||I<-maps:get(inventory,p(S)),maps:get(type,I)=:=T].
select_type(S,T)->select(S,id(tool(S,T))).
select(S,Id)->{ok,Index}=yonder_player:item_index(p(S),Id),S#{p=>yonder_player:select(p(S),Index)}.
recipe(A) when A<256->yonder_craft:recipe_by_action(A);recipe(A)->yonder_catalogue:recipe(A).
ground(S,Id)->maps:get(Id,maps:get(items,w(S))).
ground_type(S,T)->hd([I||I<-maps:values(maps:get(items,w(S))),maps:get(type,I)=:=T]).
all_items(S)->maps:get(inventory,p(S))++maps:values(maps:get(items,w(S))).
p(S)->maps:get(p,S). w(S)->maps:get(w,S). now(S)->maps:get(journey_now,p(S)). id(I)->maps:get(id,I).
alloc()->N=get(journey_id),put(journey_id,N+1),N.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
inventory_summary(P)->[{maps:get(type,I),yonder_item:weight(I)}||I<-maps:get(inventory,P)].
inventory_mass(P)->sum_materials(inventory_summary(P)).
sum_materials(Is)->lists:foldl(fun({T,K},A)->A#{T=>maps:get(T,A,0.0)+K} end,#{},Is).
positive_difference(A,B)->maps:filter(fun(_,V)->V>0.000001 end,maps:map(fun(K,V)->max(0.0,V-maps:get(K,B,0.0)) end,A)).
carry(S)->P=yonder_strength:refresh(p(S)),B=yonder_strength:load(P),
    S#{p=>P,peak_carry_kg=>max(maps:get(peak_carry_kg,S),maps:get(kg,B)),min_speed=>min(maps:get(min_speed,S),maps:get(speed,B))}.
wear_delta(Before,After,Acc)->lists:foldl(fun(I,A)->
    case lists:member(maps:get(type,I),[metal_axe,metal_pickaxe,metal_shovel,crafting_knife,mallet,metal_saw,small_anvil,large_anvil,fishing_rod]) of
        false->A;true->case yonder_player:item_by_id(After,id(I)) of
            {ok,N}->T=maps:get(type,I),D=max(0.0,damage(N)-damage(I)),A#{T=>maps:get(T,A,0.0)+D};_->A end
    end end,Acc,maps:get(inventory,Before)).
damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->float(yonder_item:damage(I)) end.
merge_metrics(A,B)->maps:fold(fun(K,V,Acc)->Old=maps:get(K,Acc,case is_map(V) of true->#{};false->0 end),
    Acc#{K=>case K of peak_carry_kg->max(Old,V);min_speed->min(maps:get(K,Acc,1.0),V);min_stamina->min(maps:get(K,Acc,100.0),V);_->
        case is_map(V) of true->merge_metrics(Old,V);false->Old+V end end} end,A,B).
finish(S)->
    Steps=lists:reverse(maps:get(steps,S)),G=maps:get(gathering,S),
    ActionMs=lists:sum([maps:get(ms,I)||I<-Steps]),Rest=maps:get(rest_ms,G,0)+lists:sum([maps:get(rest_ms,I)||I<-Steps]),
    Elapsed=ActionMs+maps:get(ms,G,0)+Rest+maps:get(heat_wait_ms,S),
    Elapsed=now(S)-2000000000000,
    #{journey=>maps:get(journey,S),seed=>maps:get(seed,S),achievement=>maps:get(achievement,S),
      attempts=>length(Steps),action_failures=>length([I||#{failed:=true}=I<-Steps]),
      heat_failures=>maps:get(heat_failures,S),heat_successes=>maps:get(heat_successes,S),
      heat_converted_kg=>maps:get(heat_converted_kg,S),
      failures=>length([I||#{failed:=true}=I<-Steps])+maps:get(heat_failures,S),steps=>Steps,
      action_ms=>ActionMs,heat_wait_ms=>maps:get(heat_wait_ms,S),rest_ms=>Rest,
      modeled_elapsed_ms=>Elapsed,virtual_elapsed_ms=>now(S)-2000000000000,
      gathering=>G,initial_inventory_kg=>maps:get(initial_inventory_kg,S),
      peak_carry_kg=>max(maps:get(peak_carry_kg,S),maps:get(peak_carry_kg,G,0.0)),
      min_speed=>min(maps:get(min_speed,S),maps:get(min_speed,G,1.0)),
      carrying_limits=>tuple_to_list(yonder_strength:limits(p(S))),
      end_skills=>maps:get(skills,p(S)),end_condition=>maps:with([stamina,hunger,thirst,malnutrition],maps:get(condition,p(S))),
      crafting_tool_wear=>maps:get(tool_wear,S),end_inventory=>inventory_summary_json(p(S))}.
inventory_summary_json(P)->[#{type=>maps:get(type,I),kg=>yonder_item:weight(I),quality=>maps:get(quality,I),damage=>damage(I)}||I<-maps:get(inventory,P)].
world()->
    C=maps:from_list([{{X,Y},{case X>=4 andalso X=<6 andalso Y>=3 andalso Y=<6 of true-> -20;false->10 end,dirt,-30}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    #{width=>32,height=>32,corners=>C#{habitat_pages=>#{{0,0}=>binary:copy(<<85>>,256)}},
      items=>#{},walls=>#{},forage_until=>#{},expansion_walls=>#{}}.
