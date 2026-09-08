-module(yonder_distant).
-export([new/2,chunk/4,update/4,page/3,grid/2]).
new(W,H)->
    Sx=length(yonder_map:distant_sample_coords(W,16)),Sy=length(yonder_map:distant_sample_coords(H,16)),
    #{width=>W,height=>H,stride=>16,sx=>Sx,sy=>Sy,revision=>1,corners=>array:new(Sx*Sy,[fixed,{default,{0,grass}}])}.
chunk(#{width:=W,height:=H}=Grid,X,Y,Chunk)->
    {Cw,Ch}=yonder_ymap_stream:extent(W,H,{X,Y}),
    T=yonder_terrain:install(yonder_terrain:new(W,H),X,Y,Chunk),
    Xs=[V || V<-lists:seq(X*32,X*32+Cw-1),V rem 16=:=0 orelse V=:=W],
    Ys=[V || V<-lists:seq(Y*32,Y*32+Ch-1),V rem 16=:=0 orelse V=:=H],
    lists:foldl(fun({Cx,Cy},Acc)->set(Acc,Cx,Cy,yonder_terrain:get({Cx,Cy},T)) end,Grid,[{Cx,Cy} || Cy<-Ys,Cx<-Xs]).
update(Grid,X,Y,Corner)->
    case sampled(Grid,X,Y) of true->(set(Grid,X,Y,Corner))#{revision=>maps:get(revision,Grid)+1}; false->Grid end.
sampled(#{width:=W,height:=H},X,Y)->(X rem 16=:=0 orelse X=:=W) andalso (Y rem 16=:=0 orelse Y=:=H).
set(#{sx:=Sx,sy:=Sy,corners:=A}=Grid,X,Y,Corner)->
    I=min(Sx-1,(X+15) div 16),J=min(Sy-1,(Y+15) div 16),
    Grid#{corners=>array:set(J*Sx+I,{yonder_map:corner_height(Corner),yonder_map:corner_material(Corner)},A)}.
page(#{sx:=Sx,sy:=Sy,corners:=A}=Grid,Occupancy,Offset)->
    N=min(1024,Sx*Sy-Offset),true=N>0,
    Corners=yonder_proto:encode_corner_list([array:get(I,A) || I<-lists:seq(Offset,Offset+N-1)]),
    Occ= << <<(occupancy(Occupancy,I)):8>> || I<-lists:seq(Offset,Offset+N-1) >>,
    (maps:with([stride,sx,sy,revision],Grid))#{offset=>Offset,count=>N,corners=>Corners,occupancy=>Occ,more=>Offset+N<Sx*Sy}.
grid(#{corners:=A}=Grid,Occupancy)->
    (maps:with([stride,sx,sy],Grid))#{corners=>array:to_list(A),tree_occupancy=>case is_list(Occupancy) of true->Occupancy; false->array:to_list(Occupancy) end}.
occupancy(Occ,I) when is_list(Occ)->lists:nth(I+1,Occ);
occupancy(Occ,I)->array:get(I,Occ).
