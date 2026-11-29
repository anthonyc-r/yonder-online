-module(yonder_streams).
-export([new/0, start/3, update/4, remove/2, next/1, size/1,continue_distant/3,continue_chunk/6,continue_chunk/7,
    checkpoint/2, resume/5, resident_chunks/1, recover_trees/3, continue_trees/4, refresh_pending_terrain/2]).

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
        {value,{Pending,Distant}} -> {[checkpoint_key(P) || P<-Pending],Distant}
    end.
resume({Jobs,Cursor}=Streams,Id,Wanted,Have,{Pending,Distant}) when length(Wanted) =< 81 ->
    {Local,LocalDistant}=checkpoint(Streams,Id),
    Full=lists:usort([C||C<-Pending++Local,not tree_page(C)]++(Wanted--Have)),
    Trees=lists:usort([chunk_key(P)||P<-Pending++Local,tree_page(P)]),
    Needed=[case lists:member(C,Full) of true->C;false->{tree_page,C,none} end
        ||C<-Wanted,lists:member(C,Full) orelse lists:member(C,Trees)],
    %% Keep invalidations queued by the destination while its join completed.
    Far=case LocalDistant of false->Distant; _->true end,
    {store(Jobs,Id,Needed,Far),Cursor}.
update({Jobs,Cursor},Id,Wanted,Added) when length(Wanted) =< 81 ->
    {Pending,Distant} = case gb_trees:lookup(Id,Jobs) of
        none -> {[],false};
        {value,Job} -> Job
    end,
    Existing=maps:from_list([{chunk_key(P),P} || P<-Pending]),
    Needed = sets:from_list(maps:keys(Existing)++Added,[{version,2}]),
    Chunks = [case lists:member(C,Added) of true->C;false->maps:get(C,Existing,C) end
        || C <- Wanted,sets:is_element(C,Needed)],
    {store(Jobs,Id,Chunks,Distant),Cursor}.
%% Physical corner deltas already reach every subscribed session. Only a
%% snapshot still being streamed may need to restart against refreshed bytes.
%% Never create work for completed chunks or discard tree-only recovery.
refresh_pending_terrain({Jobs,Cursor},Affected)->
    Keys=maps:from_keys(Affected,true),
    {gb_trees:from_orddict([{Id,{[case P of
        {page,C,_,_,_,_}->case maps:is_key(C,Keys) of true->C;false->P end;
        _->P end||P<-Pending],Far}}||{Id,{Pending,Far}}<-gb_trees:to_list(Jobs)]),Cursor}.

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
                    {Id,case Chunk of {page,_,_,_,_,_}->Chunk;{tree_page,_,_}->Chunk; _->{chunk,Chunk} end,{store(Jobs,Id,Rest,Distant),Id}};
                {false,[]} -> next({gb_trees:delete(Id,Jobs),Id})
            end
    end.
store(Jobs,Id,[],false) -> gb_trees:delete_any(Id,Jobs);
store(Jobs,Id,Chunks,Distant) -> gb_trees:enter(Id,{Chunks,Distant},Jobs).

continue_distant({Jobs,Cursor},Id,Offset) when is_integer(Offset),Offset>0 ->
    Chunks=case gb_trees:lookup(Id,Jobs) of none->[]; {value,{Pending,_}}->Pending end,
    {gb_trees:enter(Id,{Chunks,Offset},Jobs),Cursor}.

tree_page({tree_page,_,_})->true;
tree_page(_)->false.
checkpoint_key({tree_page,C,_})->{tree_page,C,none};
checkpoint_key(P)->chunk_key(P).
chunk_key({tree_page,C,_})->C;
chunk_key({page,C,_,_,_,_})->C;
chunk_key(C)->C.
continue_chunk(Streams,Id,Chunk,Epoch,Revision,Offset)->
    continue_chunk(Streams,Id,Chunk,Epoch,Revision,Offset,none).
continue_chunk({Jobs,Cursor},Id,Chunk,Epoch,Revision,Offset,After)->
    {Pending,Distant}=case gb_trees:lookup(Id,Jobs) of none->{[],false}; {value,Value}->Value end,
    {gb_trees:enter(Id,{[{page,Chunk,Epoch,Revision,Offset,After}|Pending],Distant},Jobs),Cursor}.

%% At most one descriptor per wanted chunk, sharing the normal round-robin
%% stream/output budgets. An existing full refresh always takes precedence.
recover_trees({Jobs,Cursor},Id,Wanted) when length(Wanted)=<81->
    {Pending,Distant}=case gb_trees:lookup(Id,Jobs) of none->{[],false};{value,V}->V end,
    Existing=maps:from_list([{chunk_key(P),P}||P<-Pending]),
    Added=[{tree_page,C,none}||C<-Wanted,not maps:is_key(C,Existing)],
    Combined=Pending++Added,true=length(Combined)=<81,
    {store(Jobs,Id,Combined,Distant),Cursor}.
continue_trees({Jobs,Cursor},Id,Chunk,After)->
    {Pending,Distant}=case gb_trees:lookup(Id,Jobs) of none->{[],false};{value,V}->V end,
    {store(Jobs,Id,[{tree_page,Chunk,After}|Pending],Distant),Cursor}.
