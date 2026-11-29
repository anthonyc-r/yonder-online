-module(yonder_collision).
-export([move/3, trees/4]).
%% Sweep both axes against canonical edge keys. Small bounded substeps prevent
%% diagonal corner tunnelling; slide along the unblocked axis.
move(Walls,{X,Y},{NX,NY}) ->
 N=max(1,ceil(max(abs(NX-X),abs(NY-Y))/0.2)),
 case N=<64 of false->{X,Y};true->steps(Walls,X,Y,(NX-X)/N,(NY-Y)/N,N) end.
steps(_,X,Y,_,_,0) -> {X,Y};
steps(W,X,Y,DX,DY,N) ->
 X1=axis(W,v,X,Y,DX),Y1=axis(W,h,Y,X1,DY),steps(W,X1,Y1,DX,DY,N-1).
axis(W,A,V,Other,D) ->
 Next=V+D,Radius=0.24/yonder_map:tile_metres(),Low=floor(Other-Radius),High=floor(Other+Radius),
 Edge=case D>=0 of true->floor(V)+1;false->ceil(V)-1 end,
 Cross=case D>=0 of true->Next+Radius>=Edge;false->Next-Radius=<Edge end,
 Block=Cross andalso lists:any(fun(K)->Key=case A of v->{v,Edge,K};h->{h,K,Edge} end,maps:is_key(Key,W) end,lists:seq(Low,High)),
 case Block of true->case D>=0 of true->min(V,Edge-Radius-0.001);false->max(V,Edge+Radius+0.001) end;false->Next end.

trees(TreeAt,_Trees,_Old,New) when map_size(TreeAt)=:=0 -> New;
trees(TreeAt,Trees,{X,Y}=Old,{NX,NY}=New) ->
    Near=[T || TX<-lists:seq(floor(NX)-1,floor(NX)+1),TY<-lists:seq(floor(NY)-1,floor(NY)+1),
        {ok,Id}<-[maps:find({TX,TY},TreeAt)],{ok,T}<-[maps:find(Id,Trees)]],
    case lists:any(fun(T)->
        CX=maps:get(tile_x,T)+maps:get(ox,T,0.5),CY=maps:get(tile_y,T)+maps:get(oy,T,0.5),
        Radius=(0.24+0.30*maps:get(scale,T,128)/128)/yonder_map:tile_metres(),
        (NX-CX)*(NX-CX)+(NY-CY)*(NY-CY)<Radius*Radius andalso
        (NX-CX)*(NX-CX)+(NY-CY)*(NY-CY)<(X-CX)*(X-CX)+(Y-CY)*(Y-CY)
    end,Near) of true->Old;false->New end.
