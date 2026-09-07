-module(yonder_viewers).
-export([update/4, members/2, update_set/4, members_many/2]).

update(Index, _Viewer, Same, Same) -> Index;
update(Index, Viewer, Old, New) ->
    Removed = case maps:remove(Viewer, maps:get(Old,Index,#{})) of
        Empty when map_size(Empty) =:= 0 -> maps:remove(Old,Index);
        Remaining -> Index#{Old => Remaining}
    end,
    case New of
        none -> Removed;
        _ -> Removed#{New => (maps:get(New,Removed,#{}))#{Viewer => true}}
    end.
members(Index, Container) -> maps:keys(maps:get(Container,Index,#{})).

%% Chunk subscriptions change only at interest boundaries. Identical sets take
%% the fast path during ordinary movement and condition updates.
update_set(Index, _Viewer, Same, Same) -> Index;
update_set(Index, Viewer, Old, New) ->
    Removed = lists:foldl(fun(Key,Acc) -> update(Acc,Viewer,Key,none) end,
        Index,sets:to_list(sets:subtract(Old,New))),
    lists:foldl(fun(Key,Acc) -> update(Acc,Viewer,none,Key) end,
        Removed,sets:to_list(sets:subtract(New,Old))).
members_many(Index, Keys) ->
    maps:keys(lists:foldl(fun(Key,Acc) -> maps:merge(Acc,maps:get(Key,Index,#{})) end,#{},Keys)).
