-module(yonder_ecology_delivery_tests).
-include_lib("eunit/include/eunit.hrl").

bounded_delivery_retry_test()->
    Tables=[yonder_chunk_readers,yonder_chunk_subscribers],
    [ets:new(T,[named_table,public,bag])||T<-Tables],Key={1,1},
    ets:insert(yonder_chunk_readers,{Key,self()}),
    try
        N=[{9,2,1,1}],R=make_ref(),
        D=#{phase=>cache,key=>Key,notices=>N,ref=>R,pending=>#{},stamps=>#{},failed=>false},
        {prepare,Ready}=yonder_ecology_delivery:handle({yonder_cache,R,invalidated},D),
        receive {ecology_tree_prepare,_,_,_,_}->error(stamp_before_cooldown) after 0->ok end,
        {wait,Preparing}=yonder_ecology_delivery:prepare(Ready),
        Ref=receive {ecology_tree_prepare,Me,Ref0,Key,[9]} when Me=:=self()->Ref0 after 100->error(no_prepare) end,
        {read,Reading}=yonder_ecology_delivery:handle({ecology_tree_prepared,Ref,self(),{ok,stamp}},Preparing),
        {wait,Applying}=yonder_ecology_delivery:rows(Reading,[#{id=>9}]),
        Applied=receive {ecology_tree_apply,Me2,Ref1,stamp,Key,[#{id:=9}]} when Me2=:=self()->Ref1 after 100->error(no_apply) end,
        %% A player mutation wins: no retry is queued in any owner mailbox.
        {retry,Retry}=yonder_ecology_delivery:handle({ecology_tree_applied,Applied,self(),{error,stale_delivery}},Applying),
        receive {ecology_tree_prepare,_,_,_,_}->error(unbounded_retry) after 0->ok end,
        %% There is deliberately no read-cache process here. A retry must only
        %% prepare the bounded recipients, without another cache invalidation.
        {wait,P2}=yonder_ecology_delivery:retry(Retry#{phase=>retry}),
        Ref2=receive {ecology_tree_prepare,_,R2,Key,[9]}->R2 end,
        {read,RD2}=yonder_ecology_delivery:handle({ecology_tree_prepared,Ref2,self(),{ok,new_stamp}},P2),
        {wait,AD2}=yonder_ecology_delivery:rows(RD2,[#{id=>9,deleted=>true}]),
        Ref3=receive {ecology_tree_apply,_,R3,new_stamp,Key,_}->R3 end,
        ?assertEqual({done,N},yonder_ecology_delivery:handle({ecology_tree_applied,Ref3,self(),ok},AD2))
    after [ets:delete(T)||T<-Tables] end.

unloaded_delivery_does_not_activate_test()->
    Tables=[yonder_chunk_readers,yonder_chunk_subscribers],
    [ets:new(T,[named_table,public,bag])||T<-Tables],
    try
        R=make_ref(),N=[{9,1,2000,2000}],D=#{phase=>cache,key=>{2000,2000},notices=>N,ref=>R,pending=>#{},stamps=>#{},failed=>false},
        {prepare,Ready}=yonder_ecology_delivery:handle({yonder_cache,R,invalidated},D),
        {read,Reading}=yonder_ecology_delivery:prepare(Ready),
        %% Unloaded delivery reads only the same two identities and four totals,
        %% without opening a region or a player terrain/object cache page.
        ?assertEqual({done,N},yonder_ecology_delivery:rows(Reading,[]))
    after [ets:delete(T)||T<-Tables] end.

unresponsive_owner_has_bounded_wait_test()->
    Tables=[yonder_chunk_readers,yonder_chunk_subscribers],
    [ets:new(T,[named_table,public,bag])||T<-Tables],Key={1,1},
    ets:insert(yonder_chunk_readers,{Key,self()}),
    try
        D=#{phase=>prepare_ready,key=>Key,notices=>[{9,2,1,1}],pending=>#{},stamps=>#{},failed=>false},
        {wait,Waiting}=yonder_ecology_delivery:prepare(D),
        Ref=receive {ecology_tree_prepare,_,R,Key,[9]}->R after 100->error(no_prepare) end,
        Timeout=receive {ecology_delivery_timeout,Ref}=Message->Message after 1500->error(no_timeout) end,
        {retry,Retry}=yonder_ecology_delivery:handle(Timeout,Waiting),
        {wait,New}=yonder_ecology_delivery:retry(Retry#{phase=>retry,pending=>#{},stamps=>#{}}),
        NewRef=receive {ecology_tree_prepare,_,R2,Key,[9]}->R2 end,
        %% Late acknowledgement cannot settle a replacement batch.
        ?assertEqual({wait,New},yonder_ecology_delivery:handle({ecology_tree_prepared,Ref,self(),{ok,stale}},New)),
        {read,Ready}=yonder_ecology_delivery:handle({ecology_tree_prepared,NewRef,self(),{ok,fresh}},New),
        ?assertEqual(#{self()=>fresh},maps:get(stamps,Ready)),
        ?assertEqual(false,erlang:read_timer(maps:get(timeout,Ready)))
    after [ets:delete(T)||T<-Tables] end.
