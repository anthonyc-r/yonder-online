-module(yonder_lock).
-export([actions/3,label/1,plan/7,target_lock/3,allowed/2,has_key/2,lock/1,
         children/1,attachments/1,map_attachments/2,has_children/1,payload/1,restore/2,age/3,
         released/2,released/4,door_locks/1,denied_edges/2,blocked_edges/2,describe/1,source_allowed/3,required_skill/1,chance/2]).

%% Fitted locks are owned item identities, never accessible container contents.
lock(I) -> case maps:get(fitted_lock,I,none) of
    #{type:=lock}=L -> case yonder_item:damage(L)<100 of true->L;false->none end;
    _->none end.
has_key(P,L) -> maps:is_key(maps:get(lock_id,L,maps:get(id,L,none)),key_ids(P)).
key_ids(P)->
    Keys=[I||I<-maps:get(inventory,P,[]),maps:get(type,I)=:=key,maps:get(lock_id,I,none)=/=none],
    case Keys of []->#{};_->
        Now=erlang:system_time(millisecond),Claims=carried,
        maps:from_keys([maps:get(lock_id,I)||I<-Keys,live(I,Now,Claims)],true) end.

allowed(P,I) -> case lock(I) of none->true;L->has_key(P,L) end.
source_allowed(W,P,I) ->
    allowed(P,I) andalso case maps:get(ship_id,I,0) of
        0->true;
        Id->case maps:get(Id,maps:get(items,W,#{}),none) of none->false;Ship->allowed(P,Ship) end
    end.
required_skill(L)->max(1,ceil(maps:get(quality,L)/2)).
chance(P,L)->
    {ok,Pick}=yonder_player:selected_item(P),
    Power=(maps:get(lockpicking,maps:get(skills,P),1.0)+yonder_craft:effective_ql(Pick))/2,
    yonder_craft:success_chance(Power,maps:get(quality,L),100.0).
label(1250)-><<"Lock">>;
label(1251)-><<"Remove lock">>;
label(1252)-><<"Pick lock">>.
eligible(#{vessel:=V})->maps:get(launched,V,false);
eligible(#{type:=T}=I) when T=:=wooden_door;T=:=wooden_gate;T=:=metal_gate ->
    maps:get(progress,I,0)>=maps:get(required,I,10);
eligible(#{type:=T})->lists:member(T,[chest,cupboard,carved_chest,handcart]);
eligible(_)->false.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>none} end.
resolve(W,P,T)->
    ensure(yonder_context:can_examine(W,P,T),<<"Too far away">>),
    case T of
        {inv,Id}->case yonder_player:item_by_id(P,Id) of {ok,I}->{carried,I,I};_->fail(<<"No such item">>) end;
        {item,Id}->I=maps:get(Id,maps:get(items,W)),case maps:find(construction,I) of
            {ok,S}->{{section,construction},I,S};error->{ground,I,I} end;
        {contained,Id}->case yonder_vessel_cargo:find(W,Id) of
            {ok,{Ship,I}}->
                ensure(yonder_vessel_actions:in_reach(P,Ship),<<"Too far from the ship">>),
                ensure(allowed(P,Ship),<<"You need a matching boat key">>),
                {{ship,Ship},I,I};
            _->fail(<<"Choose a reachable object">>) end;
        _->{Root,Key,S}=yonder_expansion:section(W,P,T),{{section,Key},Root,S}
    end.
target_lock(W,P,T)->try {_,_,I}=resolve(W,P,T),case lock(I) of none->none;L->maps:get(id,L) end
    catch throw:{expansion,_}->none end.
actions(W,P,T)->try
    {_,_,I}=resolve(W,P,T),ensure(eligible(I),<<"That cannot be locked">>),
    case lock(I) of
        none->case selected(P) of #{type:=lock}->[{1250,label(1250)}];_->[] end;
        L->Remove=case has_key(P,L) of true->[{1251,label(1251)}];false->[] end,
            Pick=case selected(P) of #{type:=lockpicks}->[{1252,iolist_to_binary(io_lib:format("Pick lock  ~B%  (skill ~B required)",[round(chance(P,L)),required_skill(L)]))}];_->[] end,
            Remove++Pick
    end
    catch throw:{expansion,_}->[] end.
plan(W,P,A,T,Now,_Alloc,Roll)->try
    {Where,Root,I}=resolve(W,P,T),ensure(eligible(I),<<"That cannot be locked">>),
    Tool=selected(P),
    ensure(A=:=1251 orelse live(Tool,Now,carried),<<"The activated item has decayed">>),
    Claims=case Where of carried->carried;_->yonder_decay:claims(Root) end,
    ensure(live(Root,Now,Claims),<<"The target has decayed">>),
    case lock(I) of none->ok;Existing->ensure(live(Existing,Now,Claims),<<"The lock has decayed">>) end,
    B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[]},
    {After,N,Text}=case {A,lock(I)} of
        {1250,none}->ensure(maps:get(type,Tool)=:=lock,<<"Activate a lock first">>),
            ensure(maps:get(id,Tool)=/=maps:get(id,Root),<<"Choose a different target">>),
            {ok,_,P1}=yonder_player:take_id(P,maps:get(id,Tool)),
            {P1,I#{fitted_lock=>yonder_item:strip_world(yonder_item:pause_decay(Tool,Now))},<<"You fit the lock.">>};
        {1251,L} when is_map(L)->ensure(has_key(P,L),<<"You need a matching key">>),
            {yonder_player:add_item(P,L),maps:remove(fitted_lock,I),<<"You remove the lock.">>};
        {1252,L} when is_map(L)->
            ensure(maps:get(type,Tool)=:=lockpicks,<<"Activate lockpicks first">>),
            Skills=maps:get(skills,P),Skill=maps:get(lockpicking,Skills,1.0),
            ensure(Skill>=required_skill(L),iolist_to_binary(io_lib:format("Requires Lockpicking ~B",[required_skill(L)]))),
            Success=case Roll of validate->true;success->true;fail->false;roll->rand:uniform()*100=<chance(P,L) end,
            P1=case Roll of validate->P;_->yonder_expansion:wear(P#{skills=>Skills#{lockpicking=>yonder_craft:tick_skill(Skill)}},Tool) end,
            case Success of
                true->{yonder_player:add_item(P1,L),maps:remove(fitted_lock,I),<<"You pick and recover the lock. No key is recovered.">>};
                false->{P1,I,<<"You fail to pick the lock.">>} end;
        _->fail(<<"The lock has changed">>) end,
    Plan=case Where of
        {section,Key}->yonder_expansion:change_section(B#{player=>After},Root,Key,N);
        _->yonder_water:update_source(W,B#{player=>After},Where,Root,N)
    end,
    P2=maps:get(player,Plan),
    Expected=[{Id,maps:get(Id,maps:get(stored_items,W,#{}),Old)}||{Id,Old}<-maps:get(expected_ground,Plan)],
    {ok,Plan#{expected_ground=>Expected,read_ground=>Expected,now=>Now,messages=>[{inventory,P2},{skills,P2},{log,Text}]}}
    catch throw:{expansion,E}->{error,E} end.

%% The root row stores attachment references. Children have their own rows;
%% section attachments belong to the building's root, since sections lack IDs.
attachments(I)->maps:values(maps:get(horse_tack,I,#{}))++yonder_surface:items(I)++direct(I)++direct(maps:get(construction,I,#{}))++
    lists:append([direct(S)||S<-maps:values(maps:get(sections,I,#{}))]).
direct(I)->[L||K<-[fitted_lock,fitted_trap,vase_flowers],L<-[maps:get(K,I,none)],is_map(L)].
children(I)->yonder_item:contents(I)++attachments(I).
has_children(I)->yonder_item:is_container(I) orelse attachments(I)=/=[] orelse
    maps:is_key(horse_tack_ids,I) orelse
    maps:is_key(surface_item_ids,I) orelse maps:is_key(vase_flowers_id,I) orelse
    maps:is_key(fitted_trap_id,I) orelse maps:is_key(fitted_lock_id,I) orelse maps:is_key(fitted_trap_id,maps:get(construction,I,#{})) orelse maps:is_key(fitted_lock_id,maps:get(construction,I,#{})) orelse
    lists:any(fun(S)->maps:is_key(fitted_lock_id,S) orelse maps:is_key(fitted_trap_id,S) end,maps:values(maps:get(sections,I,#{}))).
map_attachments(F,I)->N=map_parts(fun(S)->lists:foldl(fun(K,A)->case maps:find(K,A) of {ok,L}->A#{K=>F(L)};error->A end end,S,[fitted_lock,fitted_trap,vase_flowers]) end,I),
    T=case maps:find(horse_tack,N) of {ok,Tack}->N#{horse_tack=>maps:map(fun(_,C)->F(C) end,Tack)};error->N end,
    case maps:find(surface_items,T) of {ok,Cs}->T#{surface_items=>maps:map(fun(_,C)->F(C) end,Cs)};error->T end.
map_parts(F,I)->
    A=F(I),B=case maps:find(construction,A) of {ok,S}->A#{construction=>F(S)};error->A end,
    case maps:find(sections,B) of {ok,Ss}->B#{sections=>maps:map(fun(_,S)->F(S) end,Ss)};error->B end.
payload(I)->N0=map_parts(fun(S)->lists:foldl(fun({K,Ref},A)->case maps:take(K,A) of
    {L,R}->R#{Ref=>maps:get(id,L)};error->A end end,S,[{fitted_lock,fitted_lock_id},{fitted_trap,fitted_trap_id},{vase_flowers,vase_flowers_id}]) end,I),
    N=case maps:take(horse_tack,N0) of {Tack,Rest}->Rest#{horse_tack_ids=>maps:map(fun(_,C)->maps:get(id,C) end,Tack)};error->N0 end,
    case maps:take(surface_items,N) of {Cs,R}->
        Refs=R#{surface_item_ids=>maps:map(fun(_,C)->maps:get(id,C) end,Cs)},
        case yonder_surface:light_deadline(I) of 0->maps:remove(surface_light_until,Refs);Due->Refs#{surface_light_until=>Due} end;
        error->N end.
restore(I,Children)->
    Index=maps:from_list([{maps:get(id,C),C}||C<-Children]),
    N0=map_parts(fun(S)->lists:foldl(fun({K,Ref},A)->case maps:take(Ref,A) of
        {Id,R}->R#{K=>maps:get(Id,Index)};error->A end end,S,[{fitted_lock,fitted_lock_id},{fitted_trap,fitted_trap_id},{vase_flowers,vase_flowers_id}]) end,I),
    N1=case maps:take(horse_tack_ids,N0) of {TackRefs,Rest}->Rest#{horse_tack=>maps:map(fun(_,Id)->maps:get(Id,Index) end,TackRefs)};error->N0 end,
    N=maps:remove(surface_light_until,case maps:take(surface_item_ids,N1) of {Refs,R}->R#{surface_items=>maps:map(fun(_,Id)->maps:get(Id,Index) end,Refs)};error->N1 end),
    Attached=maps:from_keys([maps:get(id,L)||L<-attachments(N)],true),
    Cs=[C||C<-Children,not maps:is_key(maps:get(id,C),Attached)],
    case yonder_item:is_container(N) orelse Cs=/=[] of true->N#{contents=>Cs};false->N end.
age(I,Now,Claims)->yonder_surface:age(map_parts(fun(S)->lists:foldl(fun(K,A)->case maps:find(K,A) of
    {ok,L}->case yonder_item:advance(L,Now,Claims) of
        {ok,N}->A#{K=>N};_->maps:remove(K,A) end;
    error->A end end,S,[fitted_lock,fitted_trap,vase_flowers]) end,I),Now,Claims).
released(Old,New)->
    Now=case New of gone->erlang:system_time(millisecond);_->maps:get(last_decay_ms,New,erlang:system_time(millisecond)) end,
    released(Old,New,Now,yonder_decay:claims(Old)).
released(Old,New,Now,Claims)->
    Kept=case New of gone->[];_->[maps:get(id,L)||L<-attachments(New)] end,
    SurfaceIds=[maps:get(id,C)||C<-yonder_surface:items(Old)],
    [yonder_trap:released(Live)||L<-attachments(Old),not lists:member(maps:get(id,L),Kept),
        not lists:member(maps:get(id,L),SurfaceIds),
        {ok,Live}<-[yonder_item:advance(L,Now,Claims)]]++yonder_surface:released(Old,New,Now,Claims).
blocked_edges(Items,P)->denied_edges(door_locks(Items),P).
denied_edges(Doors,_) when map_size(Doors)=:=0->#{};
denied_edges(Doors,P)->Keys=key_ids(P),maps:map(fun(_,_) -> true end,maps:filter(fun(_,L)->not maps:is_key(maps:get(lock_id,L,maps:get(id,L)),Keys) end,Doors)).
door_locks(Items) when is_map(Items)->maps:fold(fun(_,I,Acc)->
    Parts=case maps:find(edge,I) of {ok,E}->[{E,maps:get(construction,I,#{})}];error->maps:to_list(maps:get(sections,I,#{})) end,
    lists:foldl(fun({E,S},A)->case lock(S) of none->A;L->A#{E=>L} end end,Acc,Parts)
    end,#{},Items);
door_locks(_)->#{}.

describe(I)->case lock(I) of none->[];L->io_lib:format(" Locked (lock quality ~.1f; Lockpicking ~B required).",[float(maps:get(quality,L)),required_skill(L)]) end.
live(#{type:=hand},_,_)->true;
live(I,Now,Claims)->case yonder_item:advance(I,Now,Claims) of {ok,_}->true;_->false end.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
