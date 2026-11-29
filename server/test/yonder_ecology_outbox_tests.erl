-module(yonder_ecology_outbox_tests).
-include_lib("eunit/include/eunit.hrl").

coalescing_and_recovery_test()->
    {ok,Pid}=yonder_outbox:start_link(),unlink(Pid),
    ets:new(yonder_ecology_cache,[named_table,public,set]),
    try
        {_,Counters}=Box=yonder_outbox:register(),
        S=yonder_ecology:new(0,100),
        S1=yonder_ecology:edit(S,32,#{cover=>7}),
        S2=yonder_ecology:edit(S1,64,#{cover=>18}),
        A=yonder_ecology:snapshot(1,S),
        B=yonder_ecology:delta(1,2,[{32,yonder_ecology:cell(S1,32)}]),
        C=yonder_ecology:delta(2,3,[{64,yonder_ecology:cell(S2,64)}]),
        push(A),push(B),push(C),
        ?assertEqual(2198,atomics:get(Counters,1)),
        ?assertEqual([wire(yonder_ecology:snapshot(3,S2))],yonder_outbox:drain(Box,64)),
        ?assertEqual(0,atomics:get(Counters,1)),
        %% Two queued deltas use the already resident latest snapshot, with
        %% no new storage request. An older stream snapshot cannot replace it.
        ets:insert(yonder_ecology_cache,{{0,0},{3,yonder_ecology:surface(S2)}}),
        push(B),push(C),push(A),
        ?assertEqual([wire(yonder_ecology:snapshot(3,S2))],yonder_outbox:drain(Box,64)),
        %% Recovery at the same revision must replace a queued delta: the
        %% client's missing base is exactly why it requested this snapshot.
        push(C),push(yonder_ecology:snapshot(3,S2)),
        ?assertEqual([wire(yonder_ecology:snapshot(3,S2))],yonder_outbox:drain(Box,64)),
        Springs= <<1,0:1016>>,
        push(<<A/binary,"SP",Springs/binary>>),push(B),push(C),
        Full=yonder_ecology:snapshot(3,S2),
        ?assertEqual([wire(<<Full/binary,"SP",Springs/binary>>)],yonder_outbox:drain(Box,64)),
        %% Older stream metadata still accompanies a newer coalesced surface.
        push(Full),push(<<A/binary,"SP",Springs/binary>>),
        ?assertEqual([wire(<<Full/binary,"SP",Springs/binary>>)],yonder_outbox:drain(Box,64)),
        push(B),yonder_outbox:push(self(),{chunk_unload,0,0}),
        ?assertEqual([yonder_proto:encode({chunk_unload,0,0})],yonder_outbox:drain(Box,64)),
        ?assertEqual(0,atomics:get(Counters,1))
    after
        ets:delete(yonder_ecology_cache),gen_server:stop(Pid),
        receive flush_outbox->ok after 0->ok end
    end.
push(Packet)->yonder_outbox:push(self(),{ecology,0,0,Packet}).
wire(Packet)->yonder_proto:encode({ecology,0,0,Packet}).
