-module(yonder_cache_tests).
-include_lib("eunit/include/eunit.hrl").

lru_and_byte_accounting_test() ->
    V = binary:copy(<<0>>,100),
    {stored,S1} = yonder_cache:put(yonder_cache:new(4200),a,V),
    {stored,S2} = yonder_cache:put(S1,b,V),
    {hit,V,S3} = yonder_cache:get(S2,a),
    {stored,S4} = yonder_cache:put(S3,c,V),
    {miss,_} = yonder_cache:get(S4,b),
    ?assertMatch({hit,V,_},yonder_cache:get(S4,a)),
    ?assertMatch(#{entries:=2},yonder_cache:status(S4)),
    #{bytes:=Bytes,budget:=Budget} = yonder_cache:status(S4), ?assert(Bytes=<Budget),
    Empty = yonder_cache:invalidate(yonder_cache:invalidate(S4,a),c),
    ?assertMatch(#{entries:=0,bytes:=0},yonder_cache:status(Empty)).

oversized_replacement_and_bounded_evictions_test() ->
    S = lists:foldl(fun(N,A)->{stored,Next}=yonder_cache:put(A,N,<<>>),Next end,yonder_cache:new(100000),lists:seq(1,80)),
    {uncached,S1} = yonder_cache:put(S,large,binary:copy(<<0>>,9000)),
    ?assertMatch(#{entries:=48},yonder_cache:status(S1)),
    {stored,S2} = yonder_cache:put(S1,large,binary:copy(<<0>>,9000)),
    {uncached,S3} = yonder_cache:put(S2,large,binary:copy(<<0>>,20000)),
    ?assertMatch({miss,_},yonder_cache:get(S3,large)),
    ?assertMatch({error,invalid_request,_},yonder_reads:request(yonder_reads:new(),{probe,1},token)).


resource_invalidation_does_not_leave_area_sized_metadata_test() ->
    {stored,S1} = yonder_cache:put(yonder_cache:new(100000),page1,<<"one">>,chunk),
    {stored,S2} = yonder_cache:put(S1,page2,<<"two">>,chunk),
    Invalid = yonder_cache:invalidate_tag(S2,chunk),
    {miss,S3} = yonder_cache:get(Invalid,page1),
    {stored,S4} = yonder_cache:put(S3,page1,<<"new">>,chunk),
    {miss,S5} = yonder_cache:get(S4,page2),
    ?assertMatch({hit,<<"new">>,_},yonder_cache:get(S5,page1)),
    Empty = yonder_cache:invalidate(S5,page1),
    ?assertMatch(#{entries:=0,tags:=0,bytes:=0},yonder_cache:status(Empty)),
    Unknown = lists:foldl(fun(N,S)->yonder_cache:invalidate_tag(S,N) end,Empty,lists:seq(1,10000)),
    ?assertEqual(Empty,Unknown).
