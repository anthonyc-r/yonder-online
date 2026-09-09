-module(yonder_geology).
-export([minerals/0, neighbourhood/5, sample/5, deposits/5, quality/2, reserve/2, floor_div/2]).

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
origin(Base,Size,Key)->Margin=min(8,max(0,(Size-1) div 4)),Base+Margin+hash(Key,max(1,Size-2*Margin)).
hash(T,N) -> <<I:64,_/binary>>=crypto:hash(sha256,term_to_binary(T,[deterministic])),I rem N.
unit(T) -> (hash(T,1000000)+0.5)/1000000.
