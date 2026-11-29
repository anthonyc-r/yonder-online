-module(yonder_primitive).
-export([is_type/1,quality/2,chance/2,decay_ms/0,empty_house/1,needs_decay_job/1,prepare/2]).

is_type(T) -> lists:member(T,[rough_table,rough_bench,rough_stool,brush_bed,
    rough_shelf,twig_basket,brush_fence,wattle_gate,wattle_wall,wattle_window,
    wattle_doorway,brush_roof]).
quality(T,Q) -> case is_type(T) of true->min(10.0,Q);false->Q end.
chance(T,C) -> case is_type(T) of true->max(75.0,C);false->C end.
%% Ordinary quality scaling gives 79.5 hours at 1 QL and 120 hours at 10 QL.
%% Temporary camps have no settlement decay discount (see yonder_decay).
decay_ms() -> 300*3600000.

%% Release a wholly temporary camp's plan when its final section decays.
empty_house(#{primitive_house:=true,sections:=Ss,roofs:=Rs}) ->
    map_size(Rs)=:=0 andalso lists:all(fun(S)->maps:get(type,S)=:=boundary_frame end,maps:values(Ss));
empty_house(_) -> false.

needs_decay_job(I) ->
    is_type(yonder_item:intended_type(I)) orelse maps:get(primitive_house,I,false) orelse
    lists:any(fun needs_decay_job/1,maps:values(maps:get(sections,I,#{}))++
        maps:values(maps:get(roofs,I,#{}))++yonder_item:contents(I)).


prepare(#{type:=unfinished_craft}=I,_) ->
    I#{quality=>quality(yonder_item:intended_type(I),maps:get(quality,I,1.0))};
prepare(#{construction:=C}=I,Now) -> I#{construction=>stamp(C,Now)};
prepare(#{type:=building_plan,sections:=Ss,roofs:=Rs}=I,Now) ->
    Parts=maps:values(Ss)++maps:values(Rs),
    Temporary=lists:any(fun(S)->is_type(maps:get(type,S,none)) end,Parts),
    case Temporary orelse maps:is_key(primitive_house,I) of
        false->I;
        true->OnlyTemporary=lists:all(fun(S)->T=maps:get(type,S),T=:=boundary_frame orelse is_type(T) end,Parts),
            I#{sections=>maps:map(fun(_,S)->stamp(S,Now) end,Ss),
               roofs=>maps:map(fun(_,S)->stamp(S,Now) end,Rs),
               primitive_house=>maps:get(primitive_house,I,true) andalso OnlyTemporary}
    end;
prepare(I,_) -> I.
stamp(S,Now) ->
    case is_type(maps:get(type,S,none)) andalso not maps:is_key(last_decay_ms,S) of
        true->S#{last_decay_ms=>Now};false->S
    end.
