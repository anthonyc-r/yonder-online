#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,mining,#{swing_min_ms=>1000,swing_max_ms=>1000}),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    Path=filename:join(Directory,"quarry.ymap"),
    Corners=maps:from_list([{{X,Y},case X>=20 andalso X=<21 andalso Y>=20 andalso Y=<21 of
        true->{101,clay,100};false->case {X,Y} of
            {24,24}->{100,limestone_outcrop,100};{26,26}->{100,slate_outcrop,100};
            _->{100,rock,100} end end}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.75,10.75,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),{C,W}=get(fixture_pg),
    Pick=yonder_item:new(fixture_pg:allocate(item),metal_pickaxe,50.0),
    ok=fixture_pg:seed_player((yonder_player:new(<<"quarry">>,{10.75,10.75}))#{selected=>0,inventory=>[Pick]}),
    Shovel=yonder_item:new(fixture_pg:allocate(item),metal_shovel,50.0),
    ok=fixture_pg:seed_player((yonder_player:new(<<"clay">>,{20.75,20.75}))#{selected=>0,inventory=>[Shovel]}),
    [begin
        Tool=yonder_item:new(fixture_pg:allocate(item),metal_pickaxe,50.0),
        ok=fixture_pg:seed_player((yonder_player:new(Name,{N-0.25,N-0.25}))#{selected=>0,inventory=>[Tool]})
    end||{Name,N}<-[{<<"limestone">>,24},{<<"slate">>,26}]],
    {ok,_}=application:ensure_all_started(yonder),
    try
        {Socket,Id}=login(),
        {ok,#{revision:=InitialRevision}}=yonder_pg:execute(C,{get_chunk,W,0,0}),
        Cancel=crypto:strong_rand_bytes(16),CancelWire=command(Cancel),
        ok=gen_tcp:send(Socket,CancelWire),0=ack(Socket,Cancel),
        ok=gen_tcp:send(Socket,yonder_proto:encode_client({context_act,0,{1,10,10,0,0}})),
        3=ack(Socket,Cancel),ok=gen_tcp:send(Socket,CancelWire),3=ack(Socket,Cancel),
        {ok,#{revision:=InitialRevision}}=yonder_pg:execute(C,{get_chunk,W,0,0}),
        {ok,#{inventory:=[_]}}=fixture_pg:load_player(<<"quarry">>),
        Done=crypto:strong_rand_bytes(16),Wire=command(Done),
        ok=gen_tcp:send(Socket,Wire),0=ack(Socket,Done),
        Quality=force_terrain_race(C,W,yonder_router:player(Id),rock),1=ack(Socket,Done),
        assert_saved(C,W,InitialRevision+2,1),
        {ok,#{inventory:=FirstItems}}=fixture_pg:load_player(<<"quarry">>),
        [Quality]=[maps:get(quality,I)||#{type:=rock}=I<-FirstItems],gen_tcp:close(Socket),
        {Again,Id}=login(),ok=gen_tcp:send(Again,Wire),1=ack(Again,Done),
        assert_saved(C,W,InitialRevision+2,1),
        %% A client retaining the old action ID must lower the same corner,
        %% consume ordinary wear and obey command deduplication as well.
        Legacy=crypto:strong_rand_bytes(16),LegacyWire=command(Legacy,436),
        ok=gen_tcp:send(Again,LegacyWire),0=ack(Again,Legacy),1=ack(Again,Legacy),
        assert_saved(C,W,InitialRevision+3,2),
        ok=gen_tcp:send(Again,LegacyWire),1=ack(Again,Legacy),
        assert_saved(C,W,InitialRevision+3,2),gen_tcp:close(Again),
        clay_alias(C,W,InitialRevision+3),
        geological_quarry(C,W,<<"limestone">>,24,limestone_outcrop,limestone),
        geological_quarry(C,W,<<"slate">>,26,slate_outcrop,slate),
        [{terrain_action_retries,Retries}]=ets:lookup(yonder_metrics,terrain_action_retries),true=Retries>=1,
        io:format("PASS quarry TCP: ordinary timed action, terrain race retry, fixed quality, legacy alias, cancellation, atomic rock/wear/height, reconnect and command replay~n")
    after application:stop(yonder),fixture_pg:close() end.
command(Id)->command(Id,717).
command(Id,Action)->command(Id,Action,{1,10,10,0,0}).
command(Id,Action,Target)->yonder_proto:encode_client({command,Id,0,{context_act,Action,Target}}).
clay_alias(C,W,Previous)->
    {S,_}=login(<<"clay">>),Id=crypto:strong_rand_bytes(16),
    Wire=command(Id,430,{1,20,20,0,0}),
    ok=gen_tcp:send(S,Wire),0=ack(S,Id),1=ack(S,Id),
    ok=gen_tcp:send(S,Wire),1=ack(S,Id),
    {ok,#{inventory:=Items}}=fixture_pg:load_player(<<"clay">>),
    [Clay]=[I||#{type:=clay}=I<-Items],20.0=maps:get(weight,Clay),
    [Shovel]=[I||#{type:=metal_shovel}=I<-Items],true=yonder_item:damage(Shovel)>0,
    Revision=Previous+1,
    {ok,#{revision:=Revision}=Chunk}=yonder_pg:execute(C,{get_chunk,W,0,0}),
    <<100:32/little-signed,4,100:32/little-signed>>=binary:part(yonder_terrain:packed(Chunk),714*9,9),
    %% The nearest corner is now bedrock; the old ID cannot keep yielding clay.
    Blocked=crypto:strong_rand_bytes(16),ok=gen_tcp:send(S,command(Blocked,430,{1,20,20,0,0})),
    2=ack(S,Blocked),
    {ok,#{revision:=Revision}}=yonder_pg:execute(C,{get_chunk,W,0,0}),gen_tcp:close(S).

geological_quarry(C,W,Name,N,Surface,Product)->
    {S,_}=login(Name),Id=crypto:strong_rand_bytes(16),
    Wire=command(Id,717,{1,N-1,N-1,0,0}),
    {ok,#{revision:=Before}}=yonder_pg:execute(C,{get_chunk,W,0,0}),
    ok=gen_tcp:send(S,Wire),0=ack(S,Id),1=ack(S,Id),
    ok=gen_tcp:send(S,Wire),1=ack(S,Id),
    {ok,#{inventory:=Items}}=fixture_pg:load_player(Name),
    [Material]=[I||#{type:=T}=I<-Items,T=:=Product],20.0=maps:get(weight,Material),
    [Pick]=[I||#{type:=metal_pickaxe}=I<-Items],true=yonder_item:damage(Pick)>0,
    After=Before+1,{ok,#{revision:=After}=Chunk}=yonder_pg:execute(C,{get_chunk,W,0,0}),
    Idx=N*33+N,Code=yonder:material_id(Surface),
    <<99:32/little-signed,Code,99:32/little-signed>>=binary:part(yonder_terrain:packed(Chunk),Idx*9,9),
    gen_tcp:close(S).

force_terrain_race(C,W,Owner,Material)->
    %% Hold dispatch after action acceptance, then change an unrelated corner
    %% after the timed action has prepared its transaction against the old page.
    ok=sys:suspend(yonder_db_pool),
    try
        Plan=pending_terrain_plan(Owner,500),
        [Quality]=[maps:get(quality,I)||#{type:=T}=I<-maps:get(inventory,maps:get(player,Plan)),T=:=Material],
        {ok,#{revision:=Revision}}=yonder_pg:execute(C,{get_chunk,W,0,0}),
        Op= <<"00000000-0000-0000-0000-000000005000">>,
        Unique=case Material of rock->Op;clay-> <<"00000000-0000-0000-0000-000000005001">> end,
        {ok,_,committed}=yonder_pg:execute(C,{mutate,W,0,Unique,1,crypto:hash(sha256,Unique),[],
            [{terrain,0,0,Revision,[{0,<<100:32/little-signed,4,100:32/little-signed>>}]}],<<"competing terrain edit">>}),
        Quality
    after ok=sys:resume(yonder_db_pool) end.
pending_terrain_plan(_,0)->error(terrain_plan_timeout);
pending_terrain_plan(Owner,N)->
    Parent=self(),Ref=make_ref(),
    sys:replace_state(Owner,fun(S)->
        Plans=[P||#{plan:=P,context:={_,#{kind:=job,terrain_retry:=_}}}<-
            maps:values(maps:get(entries,maps:get(commits,get(yonder_store_pg))))],
        Parent!{Ref,Plans},S end),
    receive {Ref,[Plan]}->Plan;{Ref,[]}->timer:sleep(10),pending_terrain_plan(Owner,N-1) end.
assert_saved(C,W,Revision,Steps)->
    {ok,#{inventory:=Items}}=fixture_pg:load_player(<<"quarry">>),
    Mass=Steps*20.0,Mass=lists:sum([maps:get(weight,I)||#{type:=rock}=I<-Items]),
    [Pick]=[I||#{type:=metal_pickaxe}=I<-Items],true=yonder_item:damage(Pick)>=Steps*0.5,
    {ok,#{revision:=Revision}=Chunk}=yonder_pg:execute(C,{get_chunk,W,0,0}),
    Height=100-Steps,
    <<Height:32/little-signed,4,Height:32/little-signed>>=binary:part(yonder_terrain:packed(Chunk),374*9,9),ok.
login()->login(<<"quarry">>).
login(Name)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],3000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
        yonder_proto:encode_client({login,Name,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next(S,101),next(S,126),next(S,136),
    wait_stream(Id,500),{S,Id}.
wait_stream(_,0)->error(stream_timeout);
wait_stream(Id,N)->case maps:get(jobs,gen_server:call(yonder_router:player(Id),stream_status)) of
    0->ok;_->timer:sleep(10),wait_stream(Id,N-1) end.
next(S,Type)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    case B of <<Type:16/little,_/binary>>->B;_->next(S,Type) end.
ack(S,Id)->case next(S,134) of <<134:16/little,Id:16/binary,Status:8,_:64>>->Status;_->ack(S,Id) end.
