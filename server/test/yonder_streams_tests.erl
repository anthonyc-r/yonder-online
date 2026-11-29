-module(yonder_streams_tests).
-include_lib("eunit/include/eunit.hrl").

selective_tree_recovery_preserves_pending_work_test()->
    A={1,1},B={2,2},C={3,3},
    S0=yonder_streams:start(yonder_streams:new(),1,[A,B]),
    S1=yonder_streams:recover_trees(S0,1,[C]),
    ?assertEqual({[A,B,{tree_page,C,none}],true},yonder_streams:checkpoint(S1,1)),
    ?assertEqual(S1,yonder_streams:recover_trees(S1,1,[])),
    ?assertEqual(S1,yonder_streams:recover_trees(S1,1,[A,C])).

resident_chunks_follow_pending_work_test() ->
    S0=yonder_streams:start(yonder_streams:new(),1,[{0,0},{1,0},{2,0}]),
    {1,distant,Far}=yonder_streams:next(S0),
    {1,{chunk,{0,0}},S1}=yonder_streams:next(Far),
    S2=yonder_streams:continue_chunk(S1,1,{0,0},1,0,64),
    %% Movement may reorder a partial page behind a newly prioritised chunk.
    S3=yonder_streams:update(S2,1,[{1,0},{0,0},{2,0}],[]),
    ?assertEqual([{0,0},{1,0}],yonder_streams:resident_chunks(S3)),
    {1,{chunk,{1,0}},S4}=yonder_streams:next(S3),
    {1,{page,{0,0},1,0,64,none},S5}=yonder_streams:next(S4),
    ?assertEqual([{2,0}],yonder_streams:resident_chunks(S5)),
    ?assertEqual([],yonder_streams:resident_chunks(yonder_streams:remove(S5,1))).

round_robin_and_cancellation_test() ->
    S0 = yonder_streams:start(yonder_streams:new(),1,[{0,0},{1,0}]),
    S1 = yonder_streams:start(S0,2,[{0,1}]),
    {1,distant,F1} = yonder_streams:next(S1),
    {2,distant,F2} = yonder_streams:next(F1),
    {1,{chunk,{0,0}},S2} = yonder_streams:next(F2),
    {2,{chunk,{0,1}},S3} = yonder_streams:next(S2),
    %% Movement keeps only still-wanted pending chunks and newly entered chunks.
    S4 = yonder_streams:update(S3,1,[{2,0},{0,0}],[{2,0}]),
    {1,{chunk,{2,0}},S5} = yonder_streams:next(S4),
    S7 = S5,
    ?assertEqual(none,yonder_streams:next(S7)),
    %% Completed chunks do not get requested again just because they're wanted.
    ?assertEqual(0,yonder_streams:size(yonder_streams:update(S7,1,[{0,0}],[]))),
    S8 = yonder_streams:update(S7,1,[{1,0}],[{1,0}]),
    ?assertEqual(none,yonder_streams:next(yonder_streams:remove(S8,1))).

bounded_replacement_and_removal_test() ->
    Chunks = [{X,Y} || X<-lists:seq(0,8),Y<-lists:seq(0,8)],
    S = lists:foldl(fun(Id,A)->yonder_streams:start(A,Id,Chunks) end,
        yonder_streams:new(),lists:seq(1,2000)),
    ?assertEqual(2000,yonder_streams:size(S)),
    Replaced = lists:foldl(fun(_,A)->yonder_streams:update(A,1000,Chunks,Chunks) end,
        S,lists:seq(1,1000)),
    ?assertEqual(S,Replaced),
    Empty = lists:foldl(fun(Id,A)->yonder_streams:remove(A,Id) end,Replaced,lists:seq(1,2000)),
    ?assertEqual(0,yonder_streams:size(Empty)),
    ?assertEqual(none,yonder_streams:next(Empty)).

handoff_preserves_completed_chunks_test() ->
    Have=[{7,0},{8,0}],Wanted=[{8,0},{9,0}],
    Saved=yonder_streams:checkpoint(yonder_streams:new(),1),
    S=yonder_streams:resume(yonder_streams:new(),1,Wanted,Have,Saved),
    {1,{chunk,{9,0}},Done}=yonder_streams:next(S),
    %% Neither the retained chunk nor the completed distant overview reloads.
    ?assertEqual(none,yonder_streams:next(Done)),
    ?assertEqual(none,yonder_streams:next(
        yonder_streams:resume(Done,1,Have,Have,Saved))).

handoff_restarts_partial_chunks_and_keeps_distant_cursor_test() ->
    S0=yonder_streams:start(yonder_streams:new(),1,[{7,0},{8,0},{9,0}]),
    {1,distant,Far}=yonder_streams:next(S0),
    {1,{chunk,{7,0}},S1}=yonder_streams:next(Far),
    S2=yonder_streams:continue_chunk(S1,1,{7,0},123,4,64),
    S3=yonder_streams:continue_distant(S2,1,1024),
    Saved=yonder_streams:checkpoint(S3,1),
    ?assertEqual({[{7,0},{8,0},{9,0}],1024},Saved),
    Resumed=yonder_streams:resume(yonder_streams:new(),1,[{8,0},{7,0}],
        [{7,0},{8,0},{9,0}],Saved),
    {1,{distant,1024},R1}=yonder_streams:next(Resumed),
    {1,{chunk,{8,0}},R2}=yonder_streams:next(R1),
    {1,{chunk,{7,0}},R3}=yonder_streams:next(R2),
    ?assertEqual(none,yonder_streams:next(R3)).

handoff_keeps_destination_invalidations_test() ->
    Local=yonder_streams:update(yonder_streams:new(),1,[{7,0},{8,0}],[{7,0}]),
    Resumed=yonder_streams:resume(Local,1,[{7,0},{8,0}],[{7,0},{8,0}],{[],false}),
    {1,{chunk,{7,0}},Done}=yonder_streams:next(Resumed),
    ?assertEqual(none,yonder_streams:next(Done)).

overview_cannot_be_starved_by_chunk_retries_test() ->
    S0=yonder_streams:start(yonder_streams:new(),1,[{0,0}]),
    {1,distant,S1}=yonder_streams:next(S0),
    S2=yonder_streams:continue_distant(S1,1,1024),
    S3=yonder_streams:update(S2,1,[{0,0},{1,0}],[{0,0},{1,0}]),
    {1,{distant,1024},S4}=yonder_streams:next(S3),
    S5=yonder_streams:continue_distant(S4,1,2048),
    {1,{distant,2048},S6}=yonder_streams:next(S5),
    {1,{chunk,{0,0}},S7}=yonder_streams:next(S6),
    {1,{chunk,{1,0}},Done}=yonder_streams:next(S7),
    ?assertEqual(none,yonder_streams:next(Done)).

keyset_cursor_survives_reordering_test()->
    S0=yonder_streams:update(yonder_streams:new(),1,[{0,0},{1,0}],[{0,0},{1,0}]),
    {1,{chunk,{0,0}},S1}=yonder_streams:next(S0),
    S2=yonder_streams:continue_chunk(S1,1,{0,0},12,4,64,{2,62}),
    S3=yonder_streams:update(S2,1,[{1,0},{0,0}],[]),
    ?assertEqual([{0,0},{1,0}],yonder_streams:resident_chunks(S3)),
    {1,{chunk,{1,0}},S4}=yonder_streams:next(S3),
    ?assertMatch({1,{page,{0,0},12,4,64,{2,62}},_},yonder_streams:next(S4)).


tree_recovery_preserves_terrain_across_handoffs_test()->
    Want=[{7,0},{8,0}],
    S=yonder_streams:recover_trees(yonder_streams:new(),1,Want),
    {1,{tree_page,{7,0},none},S1}=yonder_streams:next(S),
    S2=yonder_streams:continue_trees(S1,1,{7,0},64),
    Saved=yonder_streams:checkpoint(S2,1),
    R=yonder_streams:resume(yonder_streams:new(),1,Want,Want,Saved),
    {1,{tree_page,{7,0},none},R1}=yonder_streams:next(R),
    %% A physical invalidation takes precedence over a tree-only recovery.
    R2=yonder_streams:update(R1,1,Want,[{8,0}]),
    {1,{chunk,{8,0}},Done}=yonder_streams:next(R2),
    ?assertEqual(none,yonder_streams:next(Done)),
    ?assertEqual(1,yonder_streams:size(yonder_streams:recover_trees(S,1,Want))).

physical_refresh_only_restarts_unfinished_snapshots_test()->
    A={0,0},B={1,0},C={2,0},
    S0=yonder_streams:update(yonder_streams:new(),1,[A,B],[A,B]),
    {1,{chunk,A},S1}=yonder_streams:next(S0),
    S2=yonder_streams:continue_chunk(S1,1,A,99,4,64,{2,62}),
    S3=yonder_streams:recover_trees(S2,2,[C]),
    Refreshed=yonder_streams:refresh_pending_terrain(S3,[A,C,{9,9}]),
    ?assertEqual(2,yonder_streams:size(Refreshed)),
    {2,{tree_page,C,none},R1}=yonder_streams:next(Refreshed),
    {1,{chunk,A},R2}=yonder_streams:next(R1),
    {1,{chunk,B},Done}=yonder_streams:next(R2),
    ?assertEqual(none,yonder_streams:next(Done)),
    ?assertEqual(Done,yonder_streams:refresh_pending_terrain(Done,[A,B,C])),
    %% Unrelated edits preserve the exact object cursor and epoch.
    ?assertEqual(S2,yonder_streams:refresh_pending_terrain(S2,[C])).
