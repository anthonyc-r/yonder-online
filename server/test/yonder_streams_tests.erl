-module(yonder_streams_tests).
-include_lib("eunit/include/eunit.hrl").

round_robin_and_cancellation_test() ->
    S0 = yonder_streams:start(yonder_streams:new(),1,[{0,0},{1,0}]),
    S1 = yonder_streams:start(S0,2,[{0,1}]),
    {1,{chunk,{0,0}},S2} = yonder_streams:next(S1),
    {2,{chunk,{0,1}},S3} = yonder_streams:next(S2),
    %% Movement keeps only still-wanted pending chunks and newly entered chunks.
    S4 = yonder_streams:update(S3,1,[{2,0},{0,0}],[{2,0}]),
    {1,{chunk,{2,0}},S5} = yonder_streams:next(S4),
    {2,distant,S6} = yonder_streams:next(S5),
    {1,distant,S7} = yonder_streams:next(S6),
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
