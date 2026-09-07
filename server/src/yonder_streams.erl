-module(yonder_streams).
-export([new/0, start/3, update/4, remove/2, next/1, size/1]).

%% One bounded descriptor list per session. Round-robin selection uses the
%% active job index, without scanning idle players or retaining cancelled jobs.
new() -> {gb_trees:empty(),0}.
size({Jobs,_}) -> gb_trees:size(Jobs).
start({Jobs,Cursor},Id,Chunks) when length(Chunks) =< 81 ->
    {gb_trees:enter(Id,{Chunks,true},Jobs),Cursor}.
update({Jobs,Cursor},Id,Wanted,Added) when length(Wanted) =< 81 ->
    {Pending,Distant} = case gb_trees:lookup(Id,Jobs) of
        none -> {[],false};
        {value,Job} -> Job
    end,
    Needed = sets:from_list(Pending++Added),
    Chunks = [C || C <- Wanted,sets:is_element(C,Needed)],
    {store(Jobs,Id,Chunks,Distant),Cursor}.
remove({Jobs,Cursor},Id) -> {gb_trees:delete_any(Id,Jobs),Cursor}.
next({Jobs,Cursor}) ->
    case gb_trees:is_empty(Jobs) of
        true -> none;
        false ->
            {Id,{Chunks,Distant}} = case gb_trees:next(gb_trees:iterator_from(Cursor+1,Jobs)) of
                none -> gb_trees:smallest(Jobs);
                {Key,Value,_} -> {Key,Value}
            end,
            case Chunks of
                [Chunk|Rest] ->
                    {Id,{chunk,Chunk},{store(Jobs,Id,Rest,Distant),Id}};
                [] -> {Id,distant,{gb_trees:delete(Id,Jobs),Id}}
            end
    end.
store(Jobs,Id,[],false) -> gb_trees:delete_any(Id,Jobs);
store(Jobs,Id,Chunks,Distant) -> gb_trees:enter(Id,{Chunks,Distant},Jobs).
