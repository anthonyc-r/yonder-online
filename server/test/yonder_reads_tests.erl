-module(yonder_reads_tests).
-include_lib("eunit/include/eunit.hrl").
invalidated_read_uses_newer_committed_cache_test()->
    Q={get_chunk,world,1,2},Resource={chunk,world,1,2},
    Old=#{revision=>7,snapshot=><<7>>,overlays=>[]},New=Old#{revision=>8,snapshot=><<8>>},
    lists:foreach(fun(Unknown)->
        Ref=make_ref(),Mon=monitor(process,self()),Base=yonder_reads:new(),
        {_,Cache}=yonder_cache:put(maps:get(cache,Base),Q,{ok,Old},Resource),
        S=Base#{cache=>Cache,pending=>#{Q=>#{ref=>Ref,monitor=>Mon,contexts=>[waiter],invalid=>false}},
            refs=>#{Ref=>Q},monitors=>#{Mon=>Q},waiters=>1},
        Published=yonder_reads:invalidate_committed(S,[Resource],[{Q,New}]),
        Current=case Unknown of true->yonder_reads:invalidate_resource(Published,Resource);false->Published end,
        {Effects,Finished}=yonder_reads:handle({yonder_db,Ref,{ok,Old}},Current),
        Expected=case Unknown of true->{error,invalidated};false->{ok,New} end,
        ?assertEqual([{ready,waiter,Expected}],Effects),
        ?assertEqual(0,maps:get(waiters,Finished)),?assertEqual(#{},maps:get(pending,Finished))
    end,[false,true]).

committed_terrain_cache_requires_revision_floor_test()->
    Q={get_chunk,world,1,2},Resource={chunk,world,1,2},
    Old=#{revision=>7,snapshot=><<7>>,overlays=>[]},New=Old#{revision=>8,snapshot=><<8>>},
    Base=yonder_reads:new(),{_,Cache}=yonder_cache:put(maps:get(cache,Base),Q,{ok,Old},Resource),
    S=Base#{cache=>Cache,pending=>#{Q=>#{invalid=>false}}},
    Updated=yonder_reads:invalidate_committed(S,[Resource],[{Q,New}]),
    ?assertMatch({hit,{ok,New},_},yonder_cache:get(maps:get(cache,Updated),Q)),
    ?assert(maps:get(invalid,maps:get(Q,maps:get(pending,Updated)))),
    %% Arrival order across owners cannot restore an earlier commit.
    Late=yonder_reads:invalidate_committed(Updated,[Resource],[{Q,Old}]),
    ?assertMatch({hit,{ok,New},_},yonder_cache:get(maps:get(cache,Late),Q)),
    Cold=yonder_reads:invalidate_committed(Base,[Resource],[{Q,New}]),
    ?assertMatch({miss,_},yonder_cache:get(maps:get(cache,Cold),Q)),
    %% A raw invalidation may represent an unknown newer commit. Do not seed
    %% from a delayed proposal until a fresh read establishes a revision floor.
    Unknown=yonder_reads:invalidate_resource(Updated,Resource),
    Refused=yonder_reads:invalidate_committed(Unknown,[Resource],[{Q,Old}]),
    ?assertMatch({miss,_},yonder_cache:get(maps:get(cache,Refused),Q)),
    #{bytes:=Bytes,budget:=Limit}=yonder_cache:status(maps:get(cache,Late)),
    ?assert(Bytes=<Limit).
