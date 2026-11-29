%% Unobserved guard travel already runs inside the fenced civic transaction.
%% Resolve only nearby attachment references and atomically spend one charge
%% with the moving animal's damage, slow and possible carcass.
-module(yonder_trap_pg).
-export([guard_move/7]).

guard_move(C,W,Row,Old,New,View,Now)->
    Items=maps:map(fun(_,I)->hydrate(C,W,I) end,maps:get(items,View)),
    V=View#{items=>Items,trap_index=>yonder_trap:index(Items)},
    case yonder_trap:crossing(V,yonder_animal:position(Old),yonder_animal:position(New),Now,0) of
        none->yonder_civic_guard_pg:save_item(C,W,Row,New);
        {RootId,Key,Trap,_}->
            Root=maps:get(RootId,Items),
            Spent=Trap#{trap=>(maps:get(trap,Trap))#{state=>spent},damage=>min(99,yonder_item:damage(Trap)+5)},
            Root1=case Key of self->Spent;
                {section,construction}->Root#{construction=>(maps:get(construction,Root))#{fitted_trap=>Spent}};
                {section,E}->Ss=maps:get(sections,Root),Root#{sections=>Ss#{E=>(maps:get(E,Ss))#{fitted_trap=>Spent}}} end,
            Hurt=yonder_animal:damage(New,yonder_trap:damage(Trap),Now),
            Next=Hurt#{animal=>yonder_trap:slow(maps:get(animal,Hurt),maps:get(slow,yonder_trap:spec(maps:get(type,Trap))),Now)},
            Victims=case yonder_animal:alive(Next) of true->[{Old,Next}];false->
                {ok,_,[{Serial}]}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence')",[]),
                [{Old,gone},{absent,yonder_animal:carcass(Next,yonder_identity:entity(item,Serial),Now)}] end,
            Attached=case Key of self->[];_->[{Trap,Spent}] end,
            apply_pairs(C,W,[{Root,Root1}|Attached++Victims])
    end.

hydrate(C,W,I)->
    Parts=[I,maps:get(construction,I,#{})|maps:values(maps:get(sections,I,#{}))],
    Ids=lists:usort([Id||S<-Parts,K<-[fitted_lock_id,fitted_trap_id],Id<-[maps:get(K,S,0)],Id>0]),
    case Ids of []->I;_->
        Children=[begin {ok,#{deleted:=false,payload:=B}}=yonder_pg:execute(C,{get_entity,W,Id}),
            #{item:=Body}=binary_to_term(B,[safe]),Body#{id=>Id} end||Id<-Ids],
        yonder_lock:restore(I,Children)
    end.

apply_pairs(C,W,Pairs)->
    Rows=maps:from_list([begin Id=maps:get(id,O),{ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),
        true=yonder_transfer_pg:item_matches(maps:get(payload,R),O),{Id,R} end||{O,_}<-Pairs,is_map(O)]),
    %% Civic work must not wait for an inventory action that needs its lock.
    [case epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE NOWAIT",[W,Id]) of
        {ok,_,_}->ok;_->throw(revision_conflict) end||Id<-lists:sort(maps:keys(Rows))],
    Expected=[case O of absent->{maps:get(id,N),0,0};_->yonder_animal_pg:lock(maps:get(maps:get(id,O),Rows)) end||{O,N}<-Pairs],
    Changes=[case N of gone->{delete,maps:get(id,O)};_->
        Base=case O of absent->yonder_animal_pg:row(N);_->
            R=maps:get(maps:get(id,O),Rows),case maps:get(container_id,R,null) of
                null->R0=yonder_animal_pg:row(N),R0#{owner_epoch=>maps:get(owner_epoch,R)+case {maps:get(region_x,R),maps:get(region_y,R)}=:={maps:get(region_x,R0),maps:get(region_y,R0)} of true->0;false->1 end};
                _->R#{payload=>yonder_transfer_pg:item_payload(N)} end end,
        {put,Base} end||{O,N}<-Pairs],
    Changed=yonder_pg:animal_apply(C,W,0,Expected,Changes),
    _=yonder_animal_pg:publish(C,W,Changed),ok.
