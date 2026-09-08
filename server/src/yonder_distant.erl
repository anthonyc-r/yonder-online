-module(yonder_distant).
-export([shared/2,install_shared/4,new/2,chunk/4,update/4,page/3,grid/2]).
new(W,H)->
    Sx=length(yonder_map:distant_sample_coords(W,16)),Sy=length(yonder_map:distant_sample_coords(H,16)),
    #{width=>W,height=>H,stride=>16,sx=>Sx,sy=>Sy,revision=>1,corners=>array:new(Sx*Sy,[fixed,{default,{0,grass}}])}.
chunk(#{width:=W,height:=H}=Grid,X,Y,Chunk)->
    {Cw,Ch}=yonder_ymap_stream:extent(W,H,{X,Y}),
    T=yonder_terrain:install(yonder_terrain:new(W,H),X,Y,Chunk),
    Xs=[V || V<-lists:seq(X*32,X*32+Cw-1),V rem 16=:=0 orelse V=:=W],
    Ys=[V || V<-lists:seq(Y*32,Y*32+Ch-1),V rem 16=:=0 orelse V=:=H],
    lists:foldl(fun({Cx,Cy},Acc)->set(Acc,Cx,Cy,yonder_terrain:get({Cx,Cy},T)) end,Grid,[{Cx,Cy} || Cy<-Ys,Cx<-Xs]).
update(#{shared:=true}=Grid,_,_,_)->Grid;
update(Grid,X,Y,Corner)->
    case sampled(Grid,X,Y) of true->(set(Grid,X,Y,Corner))#{revision=>maps:get(revision,Grid)+1}; false->Grid end.
sampled(#{width:=W,height:=H},X,Y)->(X rem 16=:=0 orelse X=:=W) andalso (Y rem 16=:=0 orelse Y=:=H).
set(#{sx:=Sx,sy:=Sy,corners:=A}=Grid,X,Y,Corner)->
    I=min(Sx-1,(X+15) div 16),J=min(Sy-1,(Y+15) div 16),
    Grid#{corners=>array:set(J*Sx+I,{yonder_map:corner_height(Corner),yonder_map:corner_material(Corner)},A)}.
page(#{shared:=true,sx:=Sx,sy:=Sy}=Grid,_,Offset)->
    N=min(1024,Sx*Sy-Offset),true=N>0,
    [{revision,Rev}]=ets:lookup(yonder_distant_shared,revision),
    Rows=[begin [{_,Corner,Occ}]=ets:lookup(yonder_distant_shared,I),{Corner,Occ} end || I<-lists:seq(Offset,Offset+N-1)],
    case ets:lookup(yonder_distant_shared,revision) of
        [{revision,Rev}] when Rev rem 2=:=0->
            (maps:with([stride,sx,sy],Grid))#{revision=>Rev,offset=>Offset,count=>N,
                corners=>yonder_proto:encode_corner_list([C || {C,_}<-Rows]),occupancy=><< <<O:8>> || {_,O}<-Rows >>,more=>Offset+N<Sx*Sy};
        _->erlang:yield(),page(Grid,shared,Offset)
    end;
page(#{sx:=Sx,sy:=Sy,corners:=A}=Grid,Occupancy,Offset)->
    N=min(1024,Sx*Sy-Offset),true=N>0,
    Corners=yonder_proto:encode_corner_list([array:get(I,A) || I<-lists:seq(Offset,Offset+N-1)]),
    Occ= << <<(occupancy(Occupancy,I)):8>> || I<-lists:seq(Offset,Offset+N-1) >>,
    (maps:with([stride,sx,sy,revision],Grid))#{offset=>Offset,count=>N,corners=>Corners,occupancy=>Occ,more=>Offset+N<Sx*Sy}.
grid(#{shared:=true,sx:=Sx,sy:=Sy}=Grid,_)->
    Rows=[begin [{_,C,O}]=ets:lookup(yonder_distant_shared,I),{C,O} end || I<-lists:seq(0,Sx*Sy-1)],
    (maps:with([stride,sx,sy],Grid))#{corners=>[C || {C,_}<-Rows],tree_occupancy=>[O || {_,O}<-Rows]};
grid(#{corners:=A}=Grid,Occupancy)->
    (maps:with([stride,sx,sy],Grid))#{corners=>array:to_list(A),tree_occupancy=>case is_list(Occupancy) of true->Occupancy; false->array:to_list(Occupancy) end}.
occupancy(Occ,I) when is_list(Occ)->lists:nth(I+1,Occ);
occupancy(Occ,I)->array:get(I,Occ).

%% One world overview, owned by the router. Region heaps retain only metadata.
shared(#{corners:=A,sx:=Sx,sy:=Sy}=Grid,Occ)->
    ets:new(yonder_distant_shared,[named_table,protected,set,{read_concurrency,true}]),
    ets:insert(yonder_distant_shared,{revision,2}),
    [ets:insert(yonder_distant_shared,{I,array:get(I,A),occupancy(Occ,I)}) || I<-lists:seq(0,Sx*Sy-1)],
    (maps:remove(corners,Grid))#{shared=>true,revision=>1}.
install_shared(Grid,X,Y,#{chunk:=Chunk,trees:=Trees})->
    Local=chunk(new(maps:get(width,Grid),maps:get(height,Grid)),X,Y,Chunk),
    #{sx:=Sx,sy:=Sy}=Grid,
    {Cw,Ch}=yonder_ymap_stream:extent(maps:get(width,Grid),maps:get(height,Grid),{X,Y}),
    Xs=[V || V<-lists:seq(X*32,X*32+Cw-1),V rem 16=:=0 orelse V=:=maps:get(width,Grid)],
    Ys=[V || V<-lists:seq(Y*32,Y*32+Ch-1),V rem 16=:=0 orelse V=:=maps:get(height,Grid)],
    Counts=lists:foldl(fun(#{tile_x:=Tx,tile_y:=Ty},A)->K=(Ty div 16)*Sx+Tx div 16,A#{K=>maps:get(K,A,0)+1} end,#{},Trees),
    ets:update_counter(yonder_distant_shared,revision,1),
    [begin I=min(Sy-1,(Ty+15) div 16)*Sx+min(Sx-1,(Tx+15) div 16),
        ets:insert(yonder_distant_shared,{I,array:get(I,maps:get(corners,Local)),min(255,maps:get(I,Counts,0))})
    end || Ty<-Ys,Tx<-Xs],
    ets:update_counter(yonder_distant_shared,revision,1),ok.
