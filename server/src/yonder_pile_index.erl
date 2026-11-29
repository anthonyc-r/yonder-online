-module(yonder_pile_index).
-export([new/1,replace/3,chunk/2,members/2,first/2,count/2,version/2,changes/4]).

%% Ground ownership is unchanged. This index contains the bounded scenery
%% view and an ordered membership tree, updated only when a root changes.
new(Items)->maps:fold(fun(_,I,A)->replace(A,#{},I) end,
    #{groups=>#{},chunks=>#{},clock=>0},Items).

replace(Index,Old,New) when Old=:=New->Index;
replace(Index,Old,New)->
    Keys=keys([Old,New]),
    Before=views(Index,Keys)++singles([Old]),
    Removed=change_group(Index,Old,remove),
    Added=change_group(Removed,New,put),
    After=views(Added,Keys)++singles([New]),
    Chunks0=maps:get(chunks,Added),
    Chunks1=lists:foldl(fun(I,A)->scene_remove(A,I) end,Chunks0,Before),
    Added#{chunks=>lists:foldl(fun(I,A)->scene_put(A,I) end,Chunks1,After)}.

chunk(Index,K)->maps:get(K,maps:get(chunks,Index),#{}).
members(Index,K)->gb_trees:values(tree(Index,K)).
first(Index,K)->T=tree(Index,K),case gb_trees:is_empty(T) of
    true->none;false->element(2,gb_trees:smallest(T)) end.
count(Index,K)->gb_trees:size(tree(Index,K)).
version(Index,K)->element(1,maps:get(K,maps:get(groups,Index),{0,gb_trees:empty()})).
tree(Index,K)->element(2,maps:get(K,maps:get(groups,Index),{0,gb_trees:empty()})).

change_group(Index,I,Op)->case yonder_pile:eligible(I) of
    false->Index;
    true->K=yonder_pile:key(I),T=tree(Index,K),Id=maps:get(id,I),
        Next=case Op of remove->gb_trees:delete_any(Id,T);put->gb_trees:enter(Id,I,T) end,
        Clock=maps:get(clock,Index)+1,Groups=maps:get(groups,Index),
        Index#{clock=>Clock,groups=>case gb_trees:is_empty(Next) of
            true->maps:remove(K,Groups);false->Groups#{K=>{Clock,Next}} end}
end.

keys(Items)->lists:usort([yonder_pile:key(I)||I<-Items,yonder_pile:eligible(I)]).
singles(Items)->[I||#{id:=_}=I<-Items,not yonder_pile:eligible(I)].
views(Index,Keys)->lists:append([view(Index,K)||K<-Keys]).
view(Index,{X,Y,Cell,Z}=K)->
    T=tree(Index,K),case gb_trees:size(T) of
        N when N>3->{Id,_}=gb_trees:smallest(T),
            [#{id=>Id,type=>stick,quality=>1.0,weight=>0.05,damage=>0,
               tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,mine_cell=>Cell,
               floor_z=>Z/100,pile_count=>N}];
        _->gb_trees:values(T)
    end.

scene_remove(Chunks,#{id:=Id}=I)->lists:foldl(fun(K,A)->
    C=maps:remove(Id,maps:get(K,A,#{})),case map_size(C) of
        0->maps:remove(K,A);_->A#{K=>C} end
end,Chunks,yonder_expansion_storage:chunks(I)).
scene_put(Chunks,#{id:=Id}=I)->lists:foldl(fun(K,A)->
    A#{K=>(maps:get(K,A,#{}))#{Id=>I}}
end,Chunks,yonder_expansion_storage:chunks(I)).

%% Only the groups touched by this transaction are compared. A thousand
%% hidden members still produce at most one summary on either side.
changes(Before,After,Old,New)->
    Keys=keys(Old++New),
    B=maps:from_list([{maps:get(id,I),I}||I<-views(Before,Keys)++singles(Old)]),
    A=maps:from_list([{maps:get(id,I),I}||I<-views(After,Keys)++singles(New)]),
    Removed=[I||{Id,I}<-maps:to_list(B),not maps:is_key(Id,A) orelse
        yonder_expansion_storage:chunks(I)=/=yonder_expansion_storage:chunks(maps:get(Id,A))],
    Put=[I||{Id,I}<-maps:to_list(A),maps:get(Id,B,none)=/=I],
    {Removed,Put}.
