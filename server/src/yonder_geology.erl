-module(yonder_geology).
-export([minerals/0, neighbourhood/5, sample/5, deposits/5, deposits/6, starter_sample/6, quality/2, reserve/2, floor_div/2]).

minerals() -> [iron_ore,copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,limestone].
cfg(K)->maps:get(K,yonder_mining_config:generation(1)).
depth_fraction(D)->min(1.0,max(0,D)/cfg(rich_depth)).
interpolate(A,B,D)->cfg(A)+(cfg(B)-cfg(A))*depth_fraction(D).
floor_div(N,D) -> floor(N/D).
%% A geological cell is 4m square and 4m deep, independent of tunnel direction.
%% Ref returns immutable bedrock metres, never the editable surface height.
neighbourhood(Seed,{BX,BY,Band}=Block,Ref,W,H) ->
    lists:foldl(fun({Mineral,Index},Acc) ->
        Key={Seed,1,Block,Mineral},
        Span=cfg(neighbourhood),
        X=origin(BX*Span,min(Span,W-BX*Span),{Key,x}),
        Y=origin(BY*Span,min(Span,H-BY*Span),{Key,y}),
        case X>=0 andalso Y>=0 andalso X<W andalso Y<H of
            false->Acc;
            true->Depth=Band*cfg(depth_band)+4+hash({Key,depth},cfg(depth_band)-8),
                Z=floor_div(Ref(X,Y)-Depth,4),D=max(0,Depth),
                Minimum=round(interpolate(near_cells_min,deep_cells_min,D)),
                Maximum=round(interpolate(near_cells_max,deep_cells_max,D)),
                Count=Minimum+hash({Key,size},Maximum-Minimum+1),
                Q=quality(unit({Key,quality}),D),
                Start=free_start({X,Y,Z},Index,Acc,Ref,W,H),
                case Start of none->Acc;_->
                    Cells=grow([Start],#{Start=>true},Count-1,Key,Acc,Ref,W,H,0),
                    maps:fold(fun(Cell,_,A)->A#{Cell=>#{mineral=>Mineral,quality=>Q,
                        reserve=>reserve(unit({Key,Cell,reserve}),D),vein=>{Block,Mineral}}} end,Acc,Cells)
                end
        end
    end,#{},lists:zip(minerals(),lists:seq(1,7))).
free_start(C,0,Used,Ref,W,H) -> case valid(C,Used,Ref,W,H) of true->C;false->none end;
free_start({X,Y,Z}=C,N,Used,Ref,W,H) -> case valid(C,Used,Ref,W,H) of
    true->C;false->free_start({X,Y,Z-N},N-1,Used,Ref,W,H) end.
grow(_,Seen,0,_,_,_,_,_,_) -> Seen;
grow(_,Seen,_,_,_,_,_,_,1000) -> Seen;
grow(Cells,Seen,Left,Key,Used,Ref,W,H,N) ->
    {X,Y,Z}=lists:nth(1+hash({Key,N,parent},length(Cells)),Cells),
    {DX,DY,DZ}=lists:nth(1+hash({Key,N,dir},6),[{1,0,0},{-1,0,0},{0,1,0},{0,-1,0},{0,0,1},{0,0,-1}]),
    C={X+DX,Y+DY,Z+DZ},
    {_,1,{_,_,Band},_}=Key,
    case not maps:is_key(C,Seen) andalso valid(C,Used,Ref,W,H) andalso
        in_band(C,Band,Ref) of
        true->grow([C|Cells],Seen#{C=>true},Left-1,Key,Used,Ref,W,H,N+1);
        false->grow(Cells,Seen,Left,Key,Used,Ref,W,H,N+1)
    end.
in_band({X,Y,Z},Band,Ref)->Depth=Ref(X,Y)-Z*4,Depth>=Band*cfg(depth_band) andalso Depth<(Band+1)*cfg(depth_band).
valid({X,Y,Z}=C,Used,Ref,W,H) -> X>=0 andalso Y>=0 andalso X<W andalso Y<H
    andalso Z*4>=-1000 andalso (Z+1)*4=<Ref(X,Y) andalso not maps:is_key(C,Used).
quality(U,Depth) -> 1.0+99.0*math:pow(U,interpolate(near_quality_exponent,deep_quality_exponent,Depth)).
reserve(U,Depth) -> Low=round(interpolate(near_reserve_min,deep_reserve_min,Depth)/20),
    High=round(interpolate(near_reserve_max,deep_reserve_max,Depth)/20),20*(Low+floor(U*(High-Low+1))).
sample(Seed,{X,Y,Z},Ref,W,H) ->
    Cells=deposits(Seed,{X,Y,Z*4},Ref,W,H),
    maps:get({X,Y,Z},Cells,#{mineral=>rock,quality=>100.0,reserve=>800,vein=>none}).
deposits(Seed,{X,Y,Z},Ref,W,H) ->
    Span=cfg(neighbourhood),BX=floor_div(X,Span),BY=floor_div(Y,Span),Band=max(0,floor_div(Ref(X,Y)-Z,cfg(depth_band))),
    %% Adjacent neighbourhoods may grow into this one. Stable sorted precedence
    %% makes overlapping geological seeds independent of discovery order.
    lists:foldl(fun(B,A)->maps:merge(neighbourhood(Seed,B,Ref,W,H),A) end,#{},
        [{I,J,K} || I<-lists:seq(max(0,BX-1),min((W-1) div Span,BX+1)),
            J<-lists:seq(max(0,BY-1),min((H-1) div Span,BY+1)),K<-lists:seq(max(0,Band-1),Band+1)]).
%% A separate, versioned layer fills ordinary, unexcavated rock near the world
%% spawn. Base veins win every overlap, preserving their quality and reserves.
deposits(Seed,Point,Ref,W,H,Spawn)->
    Base=deposits(Seed,Point,Ref,W,H),
    maps:merge(starter_deposits(Seed,Point,Ref,W,H,Spawn),Base).
starter_deposits(Seed,{X,Y,_},Ref,W,H,{SX,SY}) when is_number(SX),is_number(SY)->
    C=yonder_mining_config:starter_generation(1),Span=maps:get(neighbourhood,C),
    Radius=maps:get(radius,C)/4,
    case abs(X-SX)>Radius+16 orelse abs(Y-SY)>Radius+16 of
        true->#{};
        false->BX=floor_div(X,Span),BY=floor_div(Y,Span),
            %% Two blocks either side cover the 32m prospect radius, including
            %% cell centres. Veins stay inside their own block and depth band.
            lists:foldl(fun(Block,A)->maps:merge(A,starter_block(Seed,Block,Ref,W,H,{SX,SY},C)) end,#{},
                [{I,J,K}||I<-lists:seq(max(0,BX-2),min((W-1) div Span,BX+2)),
                    J<-lists:seq(max(0,BY-2),min((H-1) div Span,BY+2)),K<-lists:seq(0,maps:get(bands,C)-1)])
    end;
starter_deposits(_,_,_,_,_,_)->#{}.
%% A single bounded block suffices to refresh an old tunnel's visible walls.
starter_sample(Seed,{X,Y,Z}=Cell,Ref,W,H,{SX,SY}=Spawn) when is_number(SX),is_number(SY),X>=0,Y>=0,X<W,Y<H->
    C=yonder_mining_config:starter_generation(1),Span=maps:get(neighbourhood,C),
    Radius=maps:get(radius,C)/4,
    case math:pow(X+0.5-SX,2)+math:pow(Y+0.5-SY,2)=<Radius*Radius of
        false->none;
        true->Band=floor_div(Ref(X,Y)-Z*4,maps:get(depth_band,C)),
            case Band>=0 andalso Band<maps:get(bands,C) of
                false->none;
                true->maps:get(Cell,starter_block(Seed,{X div Span,Y div Span,Band},Ref,W,H,Spawn,C),none)
            end
    end;
starter_sample(_,_,_,_,_,_)->none.
starter_block(Seed,{BX,BY,Band}=Block,Ref,W,H,{SX,SY},Cfg)->
    Span=maps:get(neighbourhood,Cfg),DepthBand=maps:get(depth_band,Cfg),
    Radius=maps:get(radius,Cfg)/4,
    Valid=fun({X,Y,Z})->X>=BX*Span andalso X<min(W,(BX+1)*Span)
        andalso Y>=BY*Span andalso Y<min(H,(BY+1)*Span)
        andalso math:pow(X+0.5-SX,2)+math:pow(Y+0.5-SY,2)=<Radius*Radius
        andalso valid({X,Y,Z},#{},Ref,W,H) andalso
        begin D=Ref(X,Y)-Z*4,D>=Band*DepthBand andalso D<(Band+1)*DepthBand end end,
    lists:foldl(fun(Mineral,Used)->
        Key={Seed,starter_ores,1,Block,Mineral},
        X=origin(BX*Span,min(Span,W-BX*Span),{Key,x}),
        Y=origin(BY*Span,min(Span,H-BY*Span),{Key,y}),
        Depth=Band*DepthBand+4+hash({Key,depth},DepthBand-8),
        Start={X,Y,floor_div(Ref(X,Y)-Depth,4)},
        case Valid(Start) andalso not maps:is_key(Start,Used) of
            false->Used;
            true->{Min,Max}=case Mineral of
                iron_ore->{maps:get(iron_cells_min,Cfg),maps:get(iron_cells_max,Cfg)};
                _->{maps:get(other_cells_min,Cfg),maps:get(other_cells_max,Cfg)} end,
                Count=Min+hash({Key,size},Max-Min+1),
                Cells=starter_grow([Start],#{Start=>true},Count-1,Key,Used,Valid,0),
                Q=quality(unit({Key,quality}),Depth),
                maps:fold(fun(Cell,_,A)->A#{Cell=>#{mineral=>Mineral,quality=>Q,
                    reserve=>reserve(unit({Key,Cell,reserve}),Depth),vein=>{starter_ores,1,Block,Mineral}}} end,Used,Cells)
        end
    end,#{},[iron_ore,copper_ore,tin_ore]).
starter_grow(_,Seen,0,_,_,_,_)->Seen;
starter_grow(_,Seen,_,_,_,_,128)->Seen;
starter_grow(Cells,Seen,Left,Key,Used,Valid,N)->
    {X,Y,Z}=lists:nth(1+hash({Key,N,parent},length(Cells)),Cells),
    {DX,DY,DZ}=lists:nth(1+hash({Key,N,dir},6),[{1,0,0},{-1,0,0},{0,1,0},{0,-1,0},{0,0,1},{0,0,-1}]),
    Next={X+DX,Y+DY,Z+DZ},
    case not maps:is_key(Next,Seen) andalso not maps:is_key(Next,Used) andalso Valid(Next) of
        true->starter_grow([Next|Cells],Seen#{Next=>true},Left-1,Key,Used,Valid,N+1);
        false->starter_grow(Cells,Seen,Left,Key,Used,Valid,N+1)
    end.
origin(Base,Size,Key)->Margin=min(8,max(0,(Size-1) div 4)),Base+Margin+hash(Key,max(1,Size-2*Margin)).
hash(T,N) -> <<I:64,_/binary>>=crypto:hash(sha256,term_to_binary(T,[deterministic])),I rem N.
unit(T) -> (hash(T,1000000)+0.5)/1000000.
