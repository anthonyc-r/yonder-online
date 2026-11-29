-module(yonder_rappel_usage_tests).
-include_lib("eunit/include/eunit.hrl").

cross_region_exclusion_test()->with_service(fun()->
    A=owner(),B=owner(),
    try
        ?assertEqual(ok,invoke(A,{claim,11,1,travel})),
        ?assertEqual(ok,invoke(B,{claim,11,2,travel})),
        ?assertMatch({error,_},yonder_rappel_usage:claim(11,3,recover)),
        invoke(A,{release,11,1}),
        ?assertMatch({error,_},yonder_rappel_usage:claim(11,3,recover)),
        invoke(B,{release,11,2}),
        ?assertEqual(ok,yonder_rappel_usage:claim(11,3,recover)),
        ?assert(yonder_rappel_usage:recover_ready(11,3)),
        ?assertNot(invoke(A,{recover_ready,11,3})),
        ?assertMatch({error,_},invoke(B,{claim,11,2,travel})),
        ?assertMatch({error,_},invoke(A,{claim,11,4,recover})),
        %% A stale region cannot release a current owner's lease, even when
        %% the player identity is the same after a handoff.
        invoke(A,{release,11,3}),
        ?assert(yonder_rappel_usage:recover_ready(11,3)),
        yonder_rappel_usage:release(11,3),
        ?assertNot(yonder_rappel_usage:recover_ready(11,3)),
        ?assertEqual(ok,invoke(A,{claim,11,1,travel}))
    after exit(A,kill),exit(B,kill) end
end).

owner_death_waits_for_router_to_fence_recovery_test()->with_service(fun()->
    A=owner(),B=owner(),
    try
        invoke(A,{claim,11,1,recover}),invoke(A,{claim,12,1,travel}),
        invoke(B,{claim,12,2,travel}),
        exit(A,kill),await(fun()->maps:get(dead,maps:get(A,maps:get(owners,sys:get_state(yonder_rappel_usage))),false) end),
        ?assertMatch({error,_},yonder_rappel_usage:claim(11,3,travel)),
        ?assertMatch({error,_},yonder_rappel_usage:claim(12,3,recover)),
        yonder_rappel_usage:release_owner(A),
        ?assertEqual(ok,yonder_rappel_usage:claim(11,3,travel)),
        ?assertMatch({error,_},yonder_rappel_usage:claim(12,3,recover)),
        invoke(B,{release,12,2}),
        ?assertEqual(ok,yonder_rappel_usage:claim(12,3,recover))
    after exit(A,kill),exit(B,kill) end
end).

router_fence_before_delayed_monitor_is_safe_test()->with_service(fun()->
    A=owner(),
    try
        invoke(A,{claim,11,1,recover}),
        #{ref:=Ref}=maps:get(A,maps:get(owners,sys:get_state(yonder_rappel_usage))),
        yonder_rappel_usage:release_owner(A),
        ?assertEqual(ok,yonder_rappel_usage:claim(11,2,recover)),
        %% Even an already queued notification for the previous owner cannot
        %% remove the lease held by the replacement regional process.
        yonder_rappel_usage!{'DOWN',Ref,process,A,killed},
        ?assert(yonder_rappel_usage:recover_ready(11,2))
    after exit(A,kill) end
end).

simultaneous_travel_and_recovery_have_one_winner_test()->with_service(fun()->
    A=owner(),B=owner(),
    try
        Ref=make_ref(),A!{invoke,self(),Ref,{claim,11,1,travel}},
        B!{invoke,self(),Ref,{claim,11,2,recover}},
        Replies=[receive {Ref,Reply}->Reply after 1000->error(timeout) end||_<-[1,2]],
        ?assertEqual(1,length([ok||ok<-Replies])),
        ?assertEqual(1,length([E||{error,_}=E<-Replies]))
    after exit(A,kill),exit(B,kill) end
end).

with_service(F)->
    {ok,Pid}=yonder_rappel_usage:start_link(),
    try F() after gen_server:stop(Pid) end.
owner()->spawn(fun owner_loop/0).
owner_loop()->receive
    {invoke,From,Ref,Command}->
        [Name|Args]=tuple_to_list(Command),Reply=apply(yonder_rappel_usage,Name,Args),
        %% Flush the asynchronous release before reporting its completion.
        case Name of release->sys:get_state(yonder_rappel_usage);_->ok end,
        From!{Ref,Reply},owner_loop()
end.
invoke(Owner,Command)->Ref=make_ref(),Owner!{invoke,self(),Ref,Command},
    receive {Ref,Reply}->Reply after 1000->error(timeout) end.
await(F)->await(F,100).
await(_,0)->error(timeout);
await(F,N)->case F() of true->ok;false->timer:sleep(5),await(F,N-1) end.
