-module(yonder_cache).
-export([new/1,get/2,put/3,put/4,invalidate/2,invalidate_tag/2,status/1]).

%% Byte-charged LRU for committed read results only. No dirty values or flushes.
%% Conservative serialized-size charging includes term/index overhead. It is a
%% retention budget, not an RSS measurement. Admission evicts at most 32 entries
%% per call; large replacements may be returned uncached to bound owner work.
new(Budget) when is_integer(Budget),Budget>0 ->
    #{budget=>Budget,bytes=>0,entries=>#{},ages=>gb_trees:empty(),clock=>0,tags=>#{}}.
get(State,Key) ->
    case maps:find(Key,maps:get(entries,State)) of
        error -> {miss,State};
        {ok,#{value:=V,age:=Age,tag:=Tag,version:=Version}=E} ->
            case maps:get(version,maps:get(Tag,maps:get(tags,State))) =:= Version of
                false -> {miss,invalidate(State,Key)};
                true ->
            Next = maps:get(clock,State)+1,
            Q = gb_trees:insert(Next,Key,gb_trees:delete(Age,maps:get(ages,State))),
            {hit,V,State#{clock=>Next,ages=>Q,entries=>(maps:get(entries,State))#{Key=>E#{age=>Next}}}}
            end
    end.
put(State,Key,Value) -> put(State,Key,Value,Key).
put(State,Key,Value,Tag) ->
    Cost = erlang:external_size({Key,Value,Tag})*8+1024,
    S = invalidate(State,Key),
    case Cost =< maps:get(budget,S) of
        false -> {uncached,S};
        true ->
            S1 = evict(S,Cost,32),
            case maps:get(bytes,S1)+Cost =< maps:get(budget,S1) of
                false -> {uncached,S1};
                true ->
                    Age = maps:get(clock,S1)+1,
                    Tags = maps:get(tags,S1), Group = maps:get(Tag,Tags,#{version=>Age,count=>0}),
                    Entry = #{value=>Value,cost=>Cost,age=>Age,tag=>Tag,version=>maps:get(version,Group)},
                    {stored,S1#{clock=>Age,tags=>Tags#{Tag=>Group#{count=>maps:get(count,Group)+1}},bytes=>maps:get(bytes,S1)+Cost,
                        entries=>(maps:get(entries,S1))#{Key=>Entry},ages=>gb_trees:insert(Age,Key,maps:get(ages,S1))}}
            end
    end.
invalidate(State,Key) ->
    case maps:take(Key,maps:get(entries,State)) of
        error -> State;
        {#{cost:=Cost,age:=Age,tag:=Tag},Rest} ->
            Tags = maps:get(tags,State), #{count:=Count}=Group = maps:get(Tag,Tags),
            NextTags = case Count of 1->maps:remove(Tag,Tags); _->Tags#{Tag=>Group#{count=>Count-1}} end,
            State#{entries=>Rest,tags=>NextTags,bytes=>maps:get(bytes,State)-Cost,
                ages=>gb_trees:delete(Age,maps:get(ages,State))}
    end.
invalidate_tag(State,Tag) ->
    Tags = maps:get(tags,State),
    case maps:find(Tag,Tags) of
        error -> State;
        {ok,Group} ->
            Version = maps:get(clock,State)+1,
            State#{clock=>Version,tags=>Tags#{Tag=>Group#{version=>Version}}}
    end.
evict(S,_,0) -> S;
evict(#{bytes:=Bytes,budget:=Budget}=S,Cost,_) when Bytes+Cost=<Budget -> S;
evict(S,Cost,N) ->
    {_,Key} = gb_trees:smallest(maps:get(ages,S)),
    evict(invalidate(S,Key),Cost,N-1).
status(S) -> #{entries=>map_size(maps:get(entries,S)),bytes=>maps:get(bytes,S),budget=>maps:get(budget,S),tags=>map_size(maps:get(tags,S))}.
