-module(yonder_fluids).
-export([capacity/1,type/1,volume/1,quality/1,view/1,pour/5,plan/7]).

%% Integer microlitres. Existing ink fields remain readable without rewriting saves.
capacity(#{type:=well}=I)->round(yonder_water:capacity(I)*1000000);
capacity(well)->100000000;
capacity(#{type:=T})->capacity(T);
capacity(T) when T=:=ceramic_mug;T=:=metal_tankard->round(yonder_table_crafts:water_capacity(T)*1000000);
capacity(pottery_amphora)->25000000;
capacity(fountain_pen)->2000;
capacity(ink_bottle)->100000;
capacity(watering_can)->1000000;
capacity(barrel)->100000000;
capacity(T) when T=:=waterskin;T=:=wooden_bucket->round(yonder_trail_crafts:water_capacity(T)*1000000);
capacity(T)->round(yonder_homestead:water_capacity(T)*1000000).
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
    water->water_portion_quality(I,volume(I));
    _->1.0 end.

%% Match consume/4's FIFO order. Old watering-can uses become a final 100 QL
%% row when consumed, so include them after the stored water identities.
water_portion_quality(I,N)->
    Rows=[{volume(W),quality(W)}||#{type:=water}=W<-yonder_item:contents(I)],
    Stored=lists:sum([V||{V,_}<-Rows]),
    Legacy=max(0,round(yonder_water:volume(I)*1000000)-Stored),
    {0,Total}=lists:foldl(fun({V,Q},{Need,Sum})->
        Take=min(V,Need),{Need-Take,Sum+Take*Q}
    end,{N,0.0},Rows++[{Legacy,100.0}]),
    Total/N.
portion_quality(#{type:=water}=I,water,_)->quality(I);
portion_quality(I,water,N)->water_portion_quality(I,N);
portion_quality(I,ink,_)->quality(I).
view(I)->
    Rows=[case maps:get(type,C) of water->C#{fluid_ul=>volume(C)};_->C end||C<-yonder_item:contents(I),maps:get(type,C)=/=water orelse volume(C)>0],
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
    B=volume(To),Q=(N*portion_quality(From,Kind,N)+B*quality(To))/(N+B),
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
        {ok,FromWhere,OldFrom}=yonder_water:source(W,P,Source),
        {ok,ToWhere,OldTo}=yonder_water:source(W,P,Target),
        From=settled(OldFrom,Now),To=settled(OldTo,Now),
        ensure((FromWhere=:=carried orelse FromWhere=:=ground) andalso
            (ToWhere=:=carried orelse ToWhere=:=ground),<<"Use carried vessels or reachable ground containers">>),
        [ensure(not yonder_trap:armed(yonder_trap:storage(C),Now),<<"Open the container first">>)||C<-[From,To]],
        ensure(maps:get(ship_id,From,0)=:=0 andalso maps:get(ship_id,To,0)=:=0,<<"Take the vessel from the deck first">>),
        ensure(FromWhere=:=carried orelse capacity(From)>0,<<"Choose a water vessel">>),
        ensure(capacity(To)>0,<<"Choose a fluid container">>),
        {NextFrom,NextTo,_}=pour(From,To,Kind,Alloc,Now),
        Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now},
        AfterSource=case NextFrom of
            none->{ok,_,P1}=yonder_player:take_id(P,Source),Base#{player=>P1};
            _->yonder_water:update_source(W,Base,FromWhere,OldFrom,NextFrom) end,
        Plan0=yonder_water:update_source(W,AfterSource,ToWhere,OldTo,NextTo),
        Reads=[{maps:get(id,C),maps:get(maps:get(id,C),maps:get(stored_items,W,#{}),C)}
            ||{ground,C}<-[{FromWhere,OldFrom},{ToWhere,OldTo}]],
        Plan=Plan0#{expected_ground=>Reads,read_ground=>Reads},
        Player=maps:get(player,Plan),Final=Player#{equipment=>yonder_equipment:normalize(Player)},
        {ok,Plan#{player=>Final,messages=>[{inventory,Final},{log,<<"You pour the fluid.">>}]}}
    catch throw:E->{error,E};error:{badmatch,_}->{error,<<"Choose accessible fluid containers">>} end.
settled(I,Now)->case yonder_item:advance(I,Now) of
    {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I) andalso yonder_item:damage(N)<100,
        <<"That fluid container has decayed">>),N;
    _->throw(<<"That fluid container has decayed">>) end.
ensure(true,_)->ok;
ensure(false,E)->throw(E).
