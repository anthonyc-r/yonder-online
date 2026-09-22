-module(yonder_fluids).
-export([capacity/1,type/1,volume/1,quality/1,view/1,pour/5,plan/7]).

%% Integer microlitres. Existing ink fields remain readable without rewriting saves.
capacity(#{type:=T})->capacity(T);
capacity(fountain_pen)->2000;
capacity(ink_bottle)->100000;
capacity(watering_can)->1000000;
capacity(barrel)->100000000;
capacity(_)->0.
type(#{type:=T}) when T=:=water;T=:=ink->T;
type(I)->case {maps:get(ink_ul,I,0),round(yonder_water:volume(I)*1000000)} of
    {N,0} when N>0->ink;
    {0,N} when N>0->water;
    {0,0}->none;
    _->mixed end.
volume(#{type:=T}=I) when T=:=water;T=:=ink->round(yonder_item:body_weight(I)*1000000);
volume(I)->maps:get(ink_ul,I,0)+round(yonder_water:volume(I)*1000000).
quality(#{type:=T}=I) when T=:=water;T=:=ink->maps:get(quality,I)* (1-yonder_item:damage(I)/100);
quality(I)->case type(I) of
    ink->yonder_documents:ink_quality(I);
    water->Ws=[W||#{type:=water}=W<-yonder_item:contents(I)],
        case Ws of []->100.0;_->lists:sum([volume(W)*quality(W)||W<-Ws])/lists:sum([volume(W)||W<-Ws]) end;
    _->1.0 end.
view(I)->
    Rows=[case maps:get(type,C) of water->C#{fluid_ul=>volume(C)};_->C end||C<-yonder_item:contents(I)],
    case maps:get(ink_ul,I,0) of
        N when N>0->[#{id=>0,type=>ink,quality=>yonder_documents:ink_quality(I),damage=>0,weight=>N/1000000,fluid_ul=>N}|Rows];
        _->Rows end.

pour(From,To,Kind,Alloc,Now)->
    ensure(Kind=:=water orelse Kind=:=ink,<<"Unknown fluid">>),
    ensure(type(From)=:=Kind,<<"The source fluid changed">>),
    ensure(type(To)=:=none orelse type(To)=:=Kind,<<"Different fluids cannot be mixed">>),
    ensure(lists:all(fun(C)->maps:get(type,C)=:=Kind end,yonder_item:contents(To)),<<"Empty the container first">>),
    N=min(volume(From),capacity(To)-volume(To)),
    ensure(N>0,<<"The source is empty or the destination is full">>),
    B=volume(To),Q=(N*quality(From)+B*quality(To))/(N+B),
    Source=remove(From,Kind,N,Alloc,Now),
    Dest=case Kind of
        ink->maps:remove(ink_decay_state,To#{ink_ul=>B+N,ink_ql=>Q,ink_damage=>0,ink_last_decay_ms=>Now});
        water->Water=case yonder_item:contents(To) of [W|_]->W;[]->yonder_item:new(Alloc(),water,Q,(B+N)/1000000) end,
            (maps:remove(water_uses,To))#{contents=>[maps:remove(decay_state,Water#{weight=>(B+N)/1000000,quality=>Q,damage=>0,last_decay_ms=>Now})]}
    end,
    {Source,Dest,N}.
remove(#{type:=Kind}=I,Kind,N,_,_)->case volume(I)-N of 0->none;Left->I#{weight=>Left/1000000} end;
remove(I,ink,N,_,_)->I#{ink_ul=>maps:get(ink_ul,I)-N};
remove(I,water,N,Alloc,Now)->{ok,Next}=yonder_water:consume(I,N/1000000,Alloc,Now),Next.

plan(W,P,Source,Target,Kind,Alloc,Now)->
    try
        ensure(Source=/=Target,<<"Choose another container">>),
        {ok,FromWhere,From}=yonder_water:source(W,P,Source),
        {ok,ToWhere,To}=yonder_water:source(W,P,Target),
        ensure(FromWhere=:=carried andalso ToWhere=:=carried,<<"Use fluid containers in your inventory">>),
        ensure(capacity(To)>0,<<"Choose a fluid container">>),
        {NextFrom,NextTo,_}=pour(From,To,Kind,Alloc,Now),
        Base=(yonder_economy:plan(P,P,[]))#{expansion=>true},
        AfterSource=case NextFrom of
            none->{ok,_,P1}=yonder_player:take_id(P,Source),Base#{player=>P1};
            _->yonder_water:update_source(W,Base,FromWhere,From,NextFrom) end,
        Plan=yonder_water:update_source(W,AfterSource,ToWhere,To,NextTo),
        Player=maps:get(player,Plan),Final=Player#{equipment=>yonder_equipment:normalize(Player)},
        {ok,Plan#{player=>Final,messages=>[{inventory,Final},{log,<<"You pour the fluid.">>}]}}
    catch throw:E->{error,E};error:{badmatch,_}->{error,<<"Choose accessible fluid containers">>} end.
ensure(true,_)->ok;
ensure(false,E)->throw(E).
