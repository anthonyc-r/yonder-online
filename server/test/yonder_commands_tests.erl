-module(yonder_commands_tests).
-include_lib("eunit/include/eunit.hrl").

completion_admission_retry_test()->
    ets:new(yonder_db_pool,[named_table,public,set]),
    A=atomics:new(2,[]),atomics:put(A,1,1),atomics:put(A,2,1),
    ets:insert(yonder_db_pool,{handle,self(),A,1}),
    Id = <<"00000000-0000-0000-0000-000000000001">>,
    Query={finish_command,Id,1,1,Id,<<0:256>>,1},
    try
        State=yonder_commands:new(),
        {deferred,Token,Pending}=yonder_commands:request(State,Query,#{phase=>finish}),
        ?assertMatch(#{queries:=1},yonder_commands:status(Pending)),
        ?assertEqual(#{},maps:get(refs,Pending)),
        Cost=maps:get(bytes,Pending),?assert(Cost>0),
        ?assertMatch({error,busy,_},yonder_commands:retry(Token,Pending)),
        %% Repeated refusal cannot create additional retained entries.
        atomics:put(A,1,0),
        {ok,Sent}=yonder_commands:retry(Token,Pending),
        ?assertEqual(Cost,maps:get(bytes,Sent)),
        Ref=receive {submit,_,R,Query,_}->R after 1000->error(missing_submit) end,
        {[{retry_command,Token}],Again}=yonder_commands:handle({yonder_db,Ref,{error,busy}},Sent),
        atomics:put(A,1,0),
        {ok,Retried}=yonder_commands:retry(Token,Again),
        Ref2=receive {submit,_,R2,Query,_}->R2 after 1000->error(missing_retry) end,
        {[{command_result,#{phase:=finish},{ok,1}}],Done}=yonder_commands:handle({yonder_db,Ref2,{ok,1}},Retried),
        ?assertMatch(#{queries:=0,bytes:=0},yonder_commands:status(Done)),
        %% Claims retain one existing bounded slot while admission is busy.
        atomics:put(A,1,1),
        {deferred,Claim,Waiting}=yonder_commands:request(State,Query,#{phase=>claim}),
        ?assertMatch({deferred,25,Waiting},yonder_commands:retry(Claim,Waiting)),
        Entry=maps:get(Claim,maps:get(queries,Waiting)),
        Expired=Waiting#{queries=>#{Claim=>Entry#{admission_deadline=>erlang:monotonic_time(millisecond)-1}}},
        {expired,#{phase:=claim},Released}=yonder_commands:retry(Claim,Expired),
        ?assertMatch(#{queries:=0,bytes:=0},yonder_commands:status(Released)),
        atomics:put(A,1,0),
        {ok,Admitted}=yonder_commands:retry(Claim,Waiting),
        ?assertNot(maps:is_key(admission_deadline,maps:get(Claim,maps:get(queries,Admitted)))),
        ClaimRef=receive {submit,_,CR,Query,Deadline}->
            ?assertEqual(maps:get(admission_deadline,Entry),Deadline),CR
        after 1000->error(missing_claim) end,
        {[{retry_command,Claim}],Uncertain}=yonder_commands:handle({yonder_db,ClaimRef,{error,outcome_unknown}},Admitted),
        %% Once SQL might have executed, a deadline must never discard its claim.
        atomics:put(A,1,1),
        ?assertMatch({error,busy,Uncertain},yonder_commands:retry(Claim,Uncertain)),
        ?assertMatch({error,busy,_},yonder_commands:request(State#{bytes=>1048576},Query,#{phase=>finish}))
    after ets:delete(yonder_db_pool) end.

journal_completion_boundaries_test()->
    ?assertEqual({true,1},yonder_commands:completion(#{},#{kind=>call})),
    ?assertEqual({false,1},yonder_commands:completion(#{},#{kind=>sip})),
    ?assertEqual({false,1},yonder_commands:completion(#{continuation=>{forage,1,2}},#{kind=>call})),
    ?assertEqual({false,1},yonder_commands:completion(#{continuation=>{resume,request,0}},#{kind=>call})),
    ?assertEqual({true,2},yonder_commands:completion(#{continuation=>{error,reason}},#{kind=>call})).
