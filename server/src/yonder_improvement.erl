-module(yonder_improvement).
-export([actions/3,describe/3,signature/3,validate_signature/4,plan/5,rates/3]).

-define(ACTION,2161).
-define(EPS,0.000001).

actions(W,P,T)->case signature(W,P,T) of {ok,_}->[{?ACTION,<<"Improve">>}];_->[] end.

describe(W,P,T)->try
    Ref=yonder_improvement_target:resolve(W,P,T,erlang:system_time(millisecond)),
    I=maps:get(item,Ref),complete(I),yonder_improvement_material:describe(I)
    catch throw:{expansion,_}-><<>>;
        %% Some read-only presentation callers supply no terrain/player pose.
        %% Keep their original examination usable; action admission still uses
        %% the full authoritative view and does not catch missing state.
        error:{badkey,Key} when Key=:=width;Key=:=height;Key=:=x;Key=:=y-><<>> end.

signature(W,P,T)->try
    {Ref,MaterialRef,Spec}=ready(W,P,T,erlang:system_time(millisecond)),
    {ok,{yonder_improvement_target:signature(Ref),
        yonder_water:selection(P),yonder_improvement_target:signature(MaterialRef),Spec}}
    catch throw:{expansion,E}->{error,E} end.
validate_signature(W,P,T,Expected)->case signature(W,P,T) of
    {ok,Expected}->ok;
    {ok,_}->{error,<<"The item or activated improvement material changed">>};
    Error->Error end.

plan(W,P,T,Now,Roll)->try
    {Ref,MaterialRef,Spec}=ready(W,P,T,Now),Material=maps:get(item,MaterialRef),
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now,read_ground=>[]},
    case Roll of
        validate->{ok,Base};
        _->I=maps:get(item,Ref),Skill=maps:get(skill,Spec),Skills=maps:get(skills,P,#{}),
            S=maps:get(Skill,Skills,1.0),Q=maps:get(quality,I,1.0),
            Rates=rates(Q,S,yonder_craft:effective_ql(Material)),
            {Success,Damage}=outcome(Rates,Roll),
            Gain=case Success of true->maps:get(gain,Rates);false->0.0 end,
            Debited=yonder_improvement_target:consume(W,Base,MaterialRef,maps:get(kg,Spec),Now),
            CurrentRef=yonder_improvement_target:rebase(W,Debited,Ref,Now),
            Next=(yonder_item:add_damage(maps:get(item,CurrentRef),Damage))#{quality=>Q+Gain,
                improvement_revision=>maps:get(improvement_revision,I,0)+1},
            Used=maps:get(player,Debited),
            Trained=Used#{skills=>Skills#{Skill=>yonder_craft:tick_skill(Skill,S)}},
            Plan=yonder_improvement_target:put(W,Debited#{player=>Trained},CurrentRef,Next,Now),
            Changed=maps:get(player,Plan),Final=Changed#{equipment=>yonder_equipment:normalize(Changed)},
            Text=result_text(Success,I,Damage),
            {ok,Plan#{player=>Final,messages=>[{inventory,Final},{skills,Final},{log,Text}],text=>Text}}
    end
    catch throw:{expansion,E}->{error,E} end.

ready(W,P,T,Now)->
    Ref=yonder_improvement_target:resolve(W,P,T,Now),I=maps:get(item,Ref),complete(I),
    Spec=yonder_improvement_material:spec(I),
    ensure(Spec=/=none,<<"This item cannot be improved">>),
    MaterialRef=case yonder_water:selection(P) of
        {water,{Cid,Id}}->
            ensure(yonder_water:selected(W,P)=/=none,<<"The activated water is no longer available in a reachable container">>),
            yonder_improvement_target:resolve(W,P,{water_material,Cid,Id},Now);
        _->case yonder_player:selected_item(P) of
            {ok,Active}->yonder_improvement_target:resolve(W,P,{inv,maps:get(id,Active)},Now);
            _->fail(iolist_to_binary([<<"Activate the improvement material first.">>,yonder_improvement_material:describe(I)])) end
    end,
    M=maps:get(item,MaterialRef),
    ensure(maps:get(id,M)=/=maps:get(id,I,none) andalso maps:get(id,M)=/=maps:get(id,maps:get(old,Ref)),
        <<"Use a different item as the improvement material">>),
    ensure(yonder_lock:children(M)=:=[] andalso maps:get(ink_ul,M,0)=:=0,
        <<"Empty the improvement material first">>),
    ensure(matches(M,Spec),iolist_to_binary([<<"Wrong improvement material.">>,yonder_improvement_material:describe(I)])),
    ensure(yonder_craft:effective_ql(M)>maps:get(quality,I,1.0),
        <<"The improvement material must have higher effective quality than the item">>),
    ensure(not maps:get(hot,Spec) orelse yonder_metal:working(M,Now),<<"Heat the matching metal until it is workably hot">>),
    Need=maps:get(kg,Spec),Have=yonder_item:body_weight(M),
    ensure(Have+?EPS>=Need,yonder_craft:material_error(M,Need,Have)),
    {Ref,MaterialRef,Spec}.

complete(I)->
    ensure(maps:get(type,I,none)=/=unfinished_craft andalso maps:get(type,I,none)=/=boundary_frame,
        <<"Finish constructing the item before improving it">>),
    ensure(maps:get(progress,I,1)>=maps:get(required,I,1),<<"Finish constructing the item before improving it">>),
    case maps:find(construction,I) of
        {ok,C} when is_map(C)->ensure(maps:get(progress,C,1)>=maps:get(required,C,1),<<"Finish constructing the item before improving it">>);
        _->ok end,
    case maps:find(vessel,I) of {ok,V}->ensure(maps:get(launched,V,false),<<"Finish the ship before improving it">>);_->ok end,
    ensure(yonder_civic_actions:project_complete(I),<<"Finish constructing the facility before improving it">>),
    ensure(maps:get(type,I,none)=/=well orelse yonder_well:complete(I),<<"Finish constructing the well before improving it">>),
    ensure(maps:get(quality,I,1.0)<100.0,<<"This item already has maximum quality">>).

matches(I,#{type:=Type,material:=Material})->
    maps:get(type,I)=:=Type andalso (Material=:=any orelse yonder_item:material(I)=:=Material).

%% Chances are fractions. A better material always helps the gain, but never
%% bypasses the sharp skill penalty above the worker's governing craft level.
rates(Q,Skill,MaterialQ)->
    S=max(1.0,min(100.0,Skill)),Gap=max(0.0,Q-S),
    Success=max(0.05,min(0.98,0.85-0.10*Gap+0.006*max(0.0,S-Q))),
    Damage=case Q=<S of true->0.02+0.03*math:exp((Q-S)/5.0);false->min(0.95,0.05+0.075*Gap) end,
    Base=(0.1+min(4.0,max(0.0,MaterialQ-Q)*0.1))*(0.5+S/100.0),
    Gain=max(0.0,min(min(MaterialQ-Q,100.0-Q),Base/math:pow(1.0+Gap/2.0,2))),
    #{success_chance=>Success,damage_chance=>Damage,gain=>Gain}.

outcome(R,roll)->outcome(R,{rand:uniform(),rand:uniform(),rand:uniform(3)});
outcome(_,success)->{true,0};
outcome(_,fail)->{false,2};
outcome(R,{SuccessRoll,DamageRoll,Amount}) when Amount>=1,Amount=<3,is_integer(Amount)->
    {SuccessRoll=<maps:get(success_chance,R),case DamageRoll=<maps:get(damage_chance,R) of true->Amount;false->0 end}.

result_text(Success,Item,Damage)->
    Main=case Success of
        true-><<"You improve the ",(yonder_item:display_name(Item))/binary,".">>;
        false-><<"You failed to improve ",(yonder_item:display_name(Item))/binary,".">> end,
    iolist_to_binary([Main,case Damage of 0-><<>>;_->io_lib:format(" The item takes ~B damage.",[Damage]) end]).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
