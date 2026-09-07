-module(yonder_viewers).
-export([update/4, members/2]).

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
