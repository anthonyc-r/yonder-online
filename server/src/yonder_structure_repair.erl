-module(yonder_structure_repair).
-export([actions/3,plan/5,duration/1]).

%% A repair is one ordinary timed context action, using the building's primary
%% material, activated just like other physical construction interactions.
actions(W,P,T)->
    try
        Now=erlang:system_time(millisecond),{_,_,_,S}=resolve(W,P,T,Now),
        {Material,_,_}=material_spec(S),active_material(P,S,Material,Now),
        [{1425,<<"Repair">>}]
    catch throw:{expansion,_}->[] end.

duration(P)->
    Skill=max(1.0,min(100.0,maps:get(repair,maps:get(skills,P,#{}),1.0))),
    max(2000,round(8000/(1.0+(Skill-1.0)/50.0))).

plan(W,P,T,Now,Roll)->
    try
        {Old,_Settled,Key,S}=resolve(W,P,T,Now),
        {Material,Kg,Skill}=material_spec(S),
        {Used,MaterialQl}=use_material(P,S,Material,Kg,Now),
        After=case Roll of validate->Used;_->train(Used,lists:usort([repair,construction,Skill])) end,
        Q=maps:get(quality,S,1.0),
        Quality=max(1.0,min(100.0,Q+(MaterialQl-Q)*0.05)),
        Next=(maps:remove(decay_state,S))#{damage=>max(0,yonder_item:damage(S)-10),
            quality=>Quality,last_decay_ms=>Now},
        Base=(yonder_economy:plan(P,After,[]))#{expansion=>true,now=>Now},
        %% Only this section changes. Unrelated walls retain their own lazy
        %% decay/attachment lifecycle instead of collapsing during this repair.
        Plan=yonder_expansion:change_section(Base,Old,Key,Next),
        Id=maps:get(id,Old),Stored=maps:get(Id,maps:get(stored_items,W,#{}),Old),
        Final=maps:get(player,Plan),
        {ok,Plan#{expected_ground=>[{Id,Stored}],read_ground=>[{Id,Stored}],
            messages=>[{inventory,Final},{skills,Final},{log,<<"You repair the structure.">>}]}}
    catch throw:{expansion,E}->{error,E} end.

resolve(W,P,T,Now)->
    ensure(yonder_context:can_examine(W,P,T),<<"Move closer on the same floor">>),
    {Old,Key,_}=yonder_expansion:section(W,P,T),
    Settled=yonder_decay:structures(Old,Now),
    S=case Key of construction->maps:get(construction,Settled,#{});
        {Field,E}->maps:get(E,maps:get(Field,Settled,#{}),#{}) end,
    ensure(lists:keymember(maps:get(type,S,none),1,yonder_expansion:structure_specs())
        andalso maps:get(progress,S,0)>=maps:get(required,S,1),<<"Choose a completed structure">>),
    ensure(yonder_item:damage(Settled)<100 andalso yonder_item:damage(S)<100,<<"This structure has been destroyed">>),
    ensure(yonder_item:damage(S)>0,<<"This structure needs no repairs">>),
    ensure(yonder_lock:source_allowed(W,P,Settled) andalso yonder_lock:allowed(P,S),<<"You need a matching key">>),
    {Old,Settled,Key,S}.

material_spec(S)->
    {_,{Material,ContributionKg,_,_,_}}=lists:keyfind(maps:get(type,S),1,yonder_expansion:structure_specs()),
    %% A shaft is 0.2 kg, so either one shaft or part of a stick patches wattle.
    Kg=case Material of stick->0.2;metal->ContributionKg*maps:get(density,yonder_metal:properties(maps:get(material,S,iron)));
        _->min(ContributionKg,yonder_item:default_weight(Material)) end,
    Skill=case Material of brick->masonry;rock->masonry;slate_slab->masonry;metal->blacksmithing;
        reeds->construction;heather->construction;_->carpentry end,
    {Material,Kg,Skill}.

use_material(P,S,Material,Kg,Now)->
    Inventory=maps:get(inventory,P,[]),
    Active=active_material(P,S,Material,Now),
    Ordered=[Active|[I||I<-Inventory,maps:get(id,I)=/=maps:get(id,Active)]],
    Candidates=lists:filtermap(fun(I)->
        Type=maps:get(type,I),Matches=Type=:=Material orelse (Material=:=stick andalso Type=:=shaft),
        SameMetal=Material=/=metal orelse yonder_item:material(I)=:=maps:get(material,S,iron),
        case Matches andalso SameMetal andalso not yonder_item:is_container(I) of
            false->false;
            true->case yonder_item:advance(I,Now,carried) of
                {ok,#{type:=Type}=Live}->{true,Live};_->false end end
    end,Ordered),
    Available=lists:sum([yonder_item:weight(I)||I<-Candidates]),
    Name=case Material of stick-><<"stick or shaft">>;metal->#{type=>metal,material=>maps:get(material,S,iron)};_->Material end,
    ensure(Available+0.000001>=Kg,yonder_craft:material_error(Name,Kg,Available)),
    {After,_,Weighted}=lists:foldl(fun(I,{Player,Need,Q})->
        Take=min(Need,yonder_item:weight(I)),
        case Take>0.000001 of
            false->{Player,Need,Q};
            true->{ok,LivePlayer}=yonder_player:replace_id(Player,maps:get(id,I),I),
                {yonder_expansion:consume(LivePlayer,maps:get(id,I),Take),max(0.0,Need-Take),
                    Q+Take*yonder_craft:effective_ql(I)} end
    end,{P,Kg,0.0},Candidates),
    {After,Weighted/Kg}.

active_material(P,S,Material,Now)->
    Name=case Material of
        stick-><<"stick or shaft">>;
        metal->yonder_item:display_name(#{type=>metal,material=>maps:get(material,S,iron)});
        _->yonder:item_name(Material)
    end,
    Error= <<"Activate ",Name/binary," to repair this structure">>,
    I=case yonder_player:selected_item(P) of {ok,Selected}->Selected;_->throw({expansion,Error}) end,
    Type=maps:get(type,I),
    ensure((Type=:=Material orelse (Material=:=stick andalso Type=:=shaft))
        andalso (Material=/=metal orelse yonder_item:material(I)=:=maps:get(material,S,iron))
        andalso not yonder_item:is_container(I),Error),
    case yonder_item:advance(I,Now,carried) of
        {ok,#{type:=Type}=Live}->
            ensure(yonder_item:damage(Live)<100 andalso yonder_item:weight(Live)>0,Error),Live;
        _->throw({expansion,Error})
    end.

train(P,Skills)->lists:foldl(fun(S,Acc)->
    Known=maps:get(skills,Acc),Acc#{skills=>Known#{S=>yonder_craft:tick_skill(S,maps:get(S,Known,1.0))}}
end,P,Skills).
ensure(true,_)->ok;ensure(false,E)->throw({expansion,E}).
