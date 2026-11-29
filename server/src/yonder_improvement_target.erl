-module(yonder_improvement_target).
-export([resolve/4,put/5,signature/1,consume/5,rebase/4]).

%% A target is always edited through its owning root. This keeps items in
%% containers, on furniture and on ships in the same transaction as supplies.
resolve(W,P,T,Now)->
    {Where,Old,Path}=locate(W,P,T,Now),
    access(W,P,Old,Now),
    Claims=case Where of carried->carried;ground->yonder_decay:claims(Old) end,
    Original=get(Old,Path),
    {Root,Current}=case structural(Path) of
        true->{Old,get(yonder_decay:structures(Old,Now),Path)};
        false->settle_path(W,P,live(Old,Now,Claims),Path,Now,Claims)
    end,
    ensure(maps:get(type,Original)=:=maps:get(type,Current),<<"That item has changed or decayed">>),
    access(W,P,Current,Now),
    #{where=>Where,old=>Old,root=>Root,path=>Path,item=>Current,claims=>Claims}.

%% Ships age cargo incrementally, so explicitly settle every ancestor of the
%% requested child even when the ship's routine tick selected another hold.
settle_path(_,_,I,[],_,_)->{I,I};
settle_path(W,P,I,[Key|Rest],Now,Claims)->
    Child=live(get(I,[Key]),Now,Claims),access(W,P,Child,Now),
    {Updated,Current}=settle_path(W,P,Child,Rest,Now,Claims),
    {set(I,[Key],Updated),Current}.

locate(W,P,{water_material,Cid,Id},Now)->locate_contained(W,P,Cid,Id,Now);
locate(W,P,{contained,Id},Now)->
    Cid=maps:get(open_container,P,none),
    case yonder_pile:source(W,P,Cid) of
        {ok,Members}->case [I||I<-Members,maps:get(id,I)=:=Id] of
            [I]->locate(W,P,{item,maps:get(id,I)});
            _->fail(<<"That item is no longer in the open pile">>) end;
        none->locate_contained(W,P,Cid,Id,Now)
    end;
locate(W,P,T,_)->locate(W,P,T).

locate(_,P,{inv,Id})->
    case yonder_player:item_by_id(P,Id) of
        {ok,I}->{carried,I,[]};_->fail(<<"No such inventory item">>) end;
locate(W,P,{item,Id}=T)->
    I=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(is_map(I),<<"No such world item">>),
    ensure(yonder_context:can_examine(W,P,T),<<"Move closer on the same floor">>),
    ensure(maps:get(ship_id,I,0)=:=0,<<"Choose the item on the ship's deck">>),
    {ground,I,case maps:is_key(construction,I) of true->[construction];false->[] end};
locate(W,P,{surface_item,Parent,Slot,Id}=T)->
    ensure(yonder_surface:can_examine(W,P,T),<<"That surface item changed or is out of reach">>),
    Root=maps:get(Parent,maps:get(items,W)),C=get(Root,[{surface_items,Slot}]),
    ensure(maps:get(id,C)=:=Id,<<"That surface item changed">>),
    {ground,Root,[{surface_items,Slot}]};
locate(W,P,{deck_item,_,Id}=T)->
    case yonder_vessel_deck:resolve(W,P,T) of
        {ok,Ship,_,_}->{ground,Ship,[{contents,Id}]};
        {error,E}->fail(E)
    end;
locate(W,P,T) when element(1,T)=:=edge;element(1,T)=:=wall;element(1,T)=:=tile->
    ensure(yonder_context:can_examine(W,P,T),<<"Move closer on the same floor">>),
    {Root,Key,_}=yonder_expansion:section(W,P,T),{ground,Root,[Key]};
locate(_,_,_)->fail(<<"Choose an inventory item or a reachable world item">>).

locate_contained(W,P,Cid,Id,Now)->
    case yonder_surface_container:source(W,P,Cid) of
        {ok,Root,C}->
            {_,Slot,_}=maps:get(open_surface,P),
            _=get(C,[{contents,Id}]),
            access(W,P,C,Now),
            {ground,Root,[{surface_items,Slot},{contents,Id}]};
        none->case yonder_water:source(W,P,Cid) of
            {ok,Where,C}->
                _=get(C,[{contents,Id}]),
                access(W,P,C,Now),
                case Where of
                    {ship,Ship}->{ground,Ship,[{contents,Cid},{contents,Id}]};
                    _->{Where,C,[{contents,Id}]}
                end;
            _->fail(<<"Open a reachable container with a matching key first">>)
        end
    end.

structural([construction])->true;
structural([{Field,_}]) when Field=:=sections;Field=:=roofs->true;
structural(_)->false.
access(W,P,I,Now)->
    ensure(yonder_item:damage(I)<100,<<"This item has been destroyed">>),
    ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(I),Now),<<"Disarm the trap first">>).
live(I,Now,Claims)->case yonder_item:advance(I,Now,Claims) of
    {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I) andalso yonder_item:damage(N)<100,
        <<"This item has changed or decayed">>),N;
    _->fail(<<"This item has decayed">>) end.

get(I,[])->I;
get(I,[{contents,Id}|Rest])->case yonder_item:content_by_id(I,Id) of
    {ok,C}->get(C,Rest);_->fail(<<"That item is no longer in the container">>) end;
get(I,[{Field,Key}|Rest])->case maps:find(Key,maps:get(Field,I,#{})) of
    {ok,C}->get(C,Rest);_->fail(<<"That item or structure has changed">>) end;
get(I,[Field|Rest])->case maps:find(Field,I) of
    {ok,C}->get(C,Rest);_->fail(<<"That structure has changed">>) end.

%% Material and target may share a container or a ship. Always apply the
%% second change to that root's already planned value, retaining the original
%% persisted snapshot as the transaction precondition.
rebase(W,Plan,#{where:=Where,old:=Old,path:=Path,root:=Root,claims:=Claims}=Ref,Now)->
    Id=maps:get(id,Old),
    Current=case Where of
        carried->case yonder_player:item_by_id(maps:get(player,Plan),Id) of {ok,Old}->Root;{ok,I}->I;_->Root end;
        ground->case [I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=Id] of [I]->I;_->Root end
    end,
    case structural(Path) of
        true->Ref#{root=>Current};
        false->{Settled,Item}=settle_path(W,maps:get(player,Plan),live(Current,Now,Claims),Path,Now,Claims),
            Ref#{root=>Settled,item=>Item}
    end.

consume(W,Plan,#{root:=Root,path:=Path,item:=I}=Ref,Kg,Now)->
    Left=max(0.0,round((yonder_item:body_weight(I)-Kg)*1000000)/1000000),
    Reduced=case Left<0.000001 of true->gone;false->I#{weight=>Left} end,
    Next0=set(Root,Path,Reduced),
    Next=case is_map(Next0) of
        true->N=yonder_well:changed(Root,Next0),
            case maps:is_key(vessel,N) of true->yonder_vessel_cargo:refresh(N);false->N end;
        false->Next0 end,
    P=maps:get(player,Plan),
    Selected=case {maps:get(selected_water,P,none),Reduced} of
        {{_,Id},gone}->case maps:get(id,I)=:=Id of true->P#{selected_water=>none};false->P end;
        _->P end,
    save(W,Plan#{player=>Selected},Ref,Next,
        unique(yonder_lock:released(maps:get(old,Ref),Root,Now,maps:get(claims,Ref)))).

%% Persist the settled target, retaining fractional wear. At 100 damage use
%% the normal collapse, scrap and spilling lifecycle rather than resurrecting it.
put(W,Plan,#{old:=Old,root:=Root,path:=Path,claims:=Claims}=Ref,Next,Now)->
    Proposed=set(Root,Path,Next),
    Final=case structural(Path) of
        true->structural_result(Proposed,Path,Next);
        false->case Path of
            []->fate(Proposed,Now,Claims);
            _->settle_child(Root,Path,Next,Now,Claims)
        end
    end,
    Released=yonder_lock:released(Old,Root,Now,Claims)++
        yonder_lock:released(Proposed,Final,Now,Claims)++
        case Final=:=gone orelse (is_map(Final) andalso maps:get(type,Final)=/=maps:get(type,Old)) of
            true->spill(yonder_item:contents(Proposed),Now,Claims);
            false->[]
        end,
    save(W,Plan,Ref,Final,unique(Released)).

structural_result(Root,Path,Next)->case yonder_item:damage(Next)<100 of
    true->Root;
    false->case Path of
        [construction]->gone;
        [{sections,_}]->set(Root,Path,yonder_expansion:collapsed_section(Next));
        [{roofs,_}]->set(Root,Path,gone)
    end end.

settle_child(Root,Path,Next,Now,Claims)->
    Out=fate(Next,Now,Claims),
    Spill=yonder_lock:released(Next,Out,Now,Claims)++case Out=:=gone orelse
        (is_map(Out) andalso maps:get(type,Out)=/=maps:get(type,Next)) of
        true->spill(yonder_item:contents(Next),Now,Claims);false->[] end,
    Changed=set(Root,Path,Out),
    %% A destroyed child releases its contents into the enclosing container.
    ParentPath=lists:droplast(Path),Parent=get(Changed,ParentPath),
    N=case {lists:last(Path),Spill} of
        {{surface_items,_},_}->Changed; %% Surface release spills onto the ground.
        {_,[]}->Changed;
        _->set(Changed,ParentPath,Parent#{contents=>yonder_item:contents(Parent)++unique(Spill)}) end,
    case maps:is_key(vessel,N) of true->fate(N,Now,Claims);false->N end.
spill(Is,Now,Claims)->lists:flatmap(fun(I)->
    Out=fate(I,Now,Claims),Kept=case Out of gone->[];_->[Out] end,
    Kept++yonder_lock:released(I,Out,Now,Claims)++case Out=:=gone orelse
        (is_map(Out) andalso maps:get(type,Out)=/=maps:get(type,I)) of
        true->spill(yonder_item:contents(I),Now,Claims);false->[] end
end,Is).
fate(I,Now,Claims)->case yonder_item:advance(I,Now,Claims) of
    {ok,N}->N;{scrap,N}->N;gone->gone end.

set(_,[],Next)->Next;
set(I,[{contents,Id}|Rest],Next)->
    I#{contents=>lists:flatmap(fun(C)->case maps:get(id,C)=:=Id of
        false->[C];true->case set(C,Rest,Next) of gone->[];N->[N] end end end,yonder_item:contents(I))};
set(I,[{Field,Key}|Rest],Next)->
    Children=maps:get(Field,I),case set(maps:get(Key,Children),Rest,Next) of
        gone->I#{Field=>maps:remove(Key,Children)};N->I#{Field=>Children#{Key=>N}} end;
set(I,[Field|Rest],Next)->I#{Field=>set(maps:get(Field,I),Rest,Next)}.

save(_W,Plan,#{where:=carried,old:=Old},Next,Released)->
    P=maps:get(player,Plan),Id=maps:get(id,Old),
    After=case Next of gone->{ok,_,N}=yonder_player:take_id(P,Id),N;
        _->{ok,N}=yonder_player:replace_id(P,Id,Next),N end,
    Plan#{player=>lists:foldl(fun(I,A)->yonder_player:add_item(A,yonder_item:strip_world(I)) end,After,Released)};
save(W,Plan,#{where:=ground,old:=Old},Next,Released)->
    Id=maps:get(id,Old),Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
    Spilled=[maps:merge(yonder_item:strip_world(I),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Old))||I<-Released],
    {Change,Event}=case Next of gone->{{delete,Id},{remove,Old}};_->{{put,Next},{spawn,Next}} end,
    Plan#{expected_ground=>keep_expected(Id,Expected,maps:get(expected_ground,Plan)),
        read_ground=>keep_expected(Id,Expected,maps:get(read_ground,Plan,[])),
        ground=>[C||C<-maps:get(ground,Plan),change_id(C)=/=Id]++[Change]++[{put,I}||I<-Spilled],
        events=>[E||E<-maps:get(events,Plan),event_id(E)=/=Id]++[Event]++[{spawn,I}||I<-Spilled],
        vessel_action=>maps:get(vessel_action,Plan,false) orelse maps:is_key(vessel,Old)}.

keep_expected(Id,Expected,Existing)->case lists:keymember(Id,1,Existing) of
    true->Existing;false->Existing++[{Id,Expected}] end.
change_id({put,I})->maps:get(id,I);
change_id({delete,Id})->Id.
event_id({spawn,I})->maps:get(id,I);
event_id({remove,I})->maps:get(id,I);
event_id(_)->none.

unique(Is)->maps:values(maps:from_list([{maps:get(id,I),I}||I<-Is])).
signature(#{where:=Where,old:=Old,path:=Path,item:=I})->
    {Where,maps:get(id,Old),Path,identity(I),
        maps:with([type,tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id,yaw],Old),
        maps:with([ship_local],I)}.
identity(I)->maps:with([id,type,material,quality,weight,improvement_revision,progress,required],I).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
