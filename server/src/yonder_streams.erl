-module(yonder_streams).
-export([new/0, start/3, update/4, remove/2, next/1, size/1,continue_distant/3,continue_chunk/6,continue_chunk/7,
    checkpoint/2, resume/5, resident_chunks/1]).

%% One bounded descriptor list per session. Round-robin selection uses the
%% active job index, without scanning idle players or retaining cancelled jobs.
new() -> {gb_trees:empty(),0}.
size({Jobs,_}) -> gb_trees:size(Jobs).
%% Keep the next chunk's reads and every unfinished object page alive across
%% eviction. Completed client chunks need no server-side object residency.
resident_chunks({Jobs,_}) ->
    lists:usort(lists:append([case Pending of
        []->[];
        [Head|_]->[chunk_key(Head)|[C || {page,C,_,_,_,_}<-Pending]]
    end || {_,{Pending,_}}<-gb_trees:to_list(Jobs)])).
start({Jobs,Cursor},Id,Chunks) when length(Chunks) =< 81 ->
    {gb_trees:enter(Id,{Chunks,true},Jobs),Cursor}.
%% Chunk page revisions belong to a regional runtime. Restart only unfinished
%% chunks at the successor; completed client meshes survive ownership changes.
checkpoint({Jobs,_},Id) ->
    case gb_trees:lookup(Id,Jobs) of
        none -> {[],false};
        {value,{Pending,Distant}} -> {[chunk_key(P) || P<-Pending],Distant}
    end.
resume({Jobs,Cursor}=Streams,Id,Wanted,Have,{Pending,Distant}) when length(Wanted) =< 81 ->
    {Local,LocalDistant}=checkpoint(Streams,Id),
    Needed=lists:usort(Pending++Local++(Wanted--Have)),
    %% Keep invalidations queued by the destination while its join completed.
    Far=case LocalDistant of false->Distant; _->true end,
    {store(Jobs,Id,[C || C<-Wanted,lists:member(C,Needed)],Far),Cursor}.
update({Jobs,Cursor},Id,Wanted,Added) when length(Wanted) =< 81 ->
    {Pending,Distant} = case gb_trees:lookup(Id,Jobs) of
        none -> {[],false};
        {value,Job} -> Job
    end,
    Existing=maps:from_list([{chunk_key(P),P} || P<-Pending]),
    Needed = sets:from_list(maps:keys(Existing)++Added,[{version,2}]),
    Chunks = [maps:get(C,Existing,C) || C <- Wanted,sets:is_element(C,Needed)],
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
            %% The bounded world overview must not wait for every nearby tree,
            %% item page or a repeatedly retried residency read. It provides
            %% visible land while full-resolution chunks are still arriving.
            case {Distant,Chunks} of
                {Far,_} when Far=/=false ->
                    {Id,case Far of true->distant; Offset->{distant,Offset} end,{store(Jobs,Id,Chunks,false),Id}};
                {false,[Chunk|Rest]} ->
                    {Id,case Chunk of {page,_,_,_,_,_}->Chunk; _->{chunk,Chunk} end,{store(Jobs,Id,Rest,Distant),Id}};
                {false,[]} -> next({gb_trees:delete(Id,Jobs),Id})
            end
    end.
store(Jobs,Id,[],false) -> gb_trees:delete_any(Id,Jobs);
store(Jobs,Id,Chunks,Distant) -> gb_trees:enter(Id,{Chunks,Distant},Jobs).

continue_distant({Jobs,Cursor},Id,Offset) when is_integer(Offset),Offset>0 ->
    Chunks=case gb_trees:lookup(Id,Jobs) of none->[]; {value,{Pending,_}}->Pending end,
    {gb_trees:enter(Id,{Chunks,Offset},Jobs),Cursor}.

chunk_key({page,C,_,_,_,_})->C;
chunk_key(C)->C.
continue_chunk(Streams,Id,Chunk,Epoch,Revision,Offset)->
    continue_chunk(Streams,Id,Chunk,Epoch,Revision,Offset,none).
continue_chunk({Jobs,Cursor},Id,Chunk,Epoch,Revision,Offset,After)->
    {Pending,Distant}=case gb_trees:lookup(Id,Jobs) of none->{[],false}; {value,Value}->Value end,
    {gb_trees:enter(Id,{[{page,Chunk,Epoch,Revision,Offset,After}|Pending],Distant},Jobs),Cursor}.
