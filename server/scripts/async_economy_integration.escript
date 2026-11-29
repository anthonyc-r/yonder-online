#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    {ok,[]}=file:list_dir(Directory),ok=file:set_cwd(Directory),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Soil=item(dirt,45.0),Food=item(blackberry,0.1),
    Inv=[Soil,Food|[item(stick,0.3) || _<-lists:seq(1,5)]],
    User= <<"async_economy">>,
    ok=fixture_pg:seed_player((yonder_player:new(User,{10.1,10.1}))#{inventory=>Inv,selected=>0}),
    ok=fixture_pg:seed_player(yonder_player:new(<<"waiting_join">>,{11.1,10.1})),
    [ok=fixture_pg:seed_player((yonder_player:new(U,{14.1,14.1}))#{
        inventory=>[item(shovel,1.5)],selected=>0})||U<-[<<"digger_a">>,<<"digger_b">>]],
    {ok,Sup}=yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),
        %% The immediate join waits for terrain, while movement also needs the
        %% nearby environment page. Load it before deliberately pausing storage.
        await_motion_environment(200),
        Pool=whereis(yonder_db_pool),
        %% Terrain and inventory remain old until their shared commit finishes.
        ok=sys:suspend(Pool),
        Fill=try
            R=async(fun()->yonder_world:drop_selected(Id) end),await_pending(1,100),
            responsive(Id),
            [BeforeSoil|_]=maps:get(inventory,player(Id)),45.0=yonder_item:weight(BeforeSoil),
            none=corners(),no_terrain(),R
        after ok=sys:resume(Pool) end,
        {ok,_}=reply(Fill),#{ {10,10}:={82,dirt,20}}=corners(),flush(),
        ok=sys:suspend(Pool),
        Join=try
            RJ=async(fun()->yonder_world:join(self(),<<"waiting_join">>) end),
            receive after 30->ok end,responsive(Id),RJ
        after ok=sys:resume(Pool) end,
        {ok,_,_,_,_,_,_,_}=reply(Join),
        %% A delayed stamina charge applies to current condition, not its older
        %% planning snapshot, and cannot rewind the movement performed above.
        ok=yonder_world:set_condition(User,stamina,80.0),
        ok=sys:suspend(Pool),
        {Craft,CurrentY}=try
            R2=async(fun()->yonder_world:craft_wall(Id) end),await_pending(1,100),
            responsive(Id),ok=yonder_world:set_condition(User,stamina,60.0),
            {R2,maps:get(y,player(Id))}
        after ok=sys:resume(Pool) end,
        {ok,CraftMsgs}=reply(Craft),{inventory,Crafted}=lists:keyfind(inventory,1,CraftMsgs),
        true=maps:get(y,Crafted)>=CurrentY,
        Expected=max(0.0,60.0-yonder_condition:stamina_cost(5)),
        true=abs(maps:get(stamina,maps:get(condition,Crafted))-Expected)<0.1,
        {ok,StoredCraft}=fixture_pg:load_player(User),
        1=length([I || #{type:=wooden_wall}=I<-maps:get(inventory,StoredCraft)]),
        %% Forage does not start its timer until reservation storage completes.
        ok=sys:suspend(Pool),
        Forage=try
            RF=async(fun()->yonder_world:forage(Id) end),await_pending(1,100),
            none=maps:get(busy,player(Id),none),responsive(Id),RF
        after ok=sys:resume(Pool) end,
        {ok,ForageMsgs}=reply(Forage),true=lists:keymember(action_started,1,ForageMsgs),
        Seq=maps:get(action_seq,player(Id)),flush(),
        ok=sys:suspend(Pool),
        Selection=try
            RS=async(fun()->yonder_world:select_item(Id,0) end),await_pending(1,100),
            complete(Id,Seq),responsive(Id),no_done(4),RS
        after ok=sys:resume(Pool) end,
        {ok,_}=reply(Selection),done(4),flush(),
        %% A replica refresh removes the page before its replacement arrives.
        %% Absence during that interval is not proof that forage is available.
        Cache=whereis(yonder_read_cache),ok=sys:suspend(Cache),
        ReloadForage=try
            ets:insert(yonder_replica_dirty,{{whereis(yonder_world),{objects,0,0}},true}),
            await_object_pages(0,100),
            RetryForage=async(fun()->yonder_world:forage(Id) end),
            receive {RetryForage,Premature}->error({forage_used_unloaded_cooldown,Premature})
            after 100->ok end,
            {ok,[{probe_reply,321}]}=gen_server:call(yonder_world,{probe,321},500),
            RetryForage
        after ok=sys:resume(Cache) end,
        {error,<<"This area is exhausted">>}=reply(ReloadForage),
        %% A just-dropped item is still reachable while its object page is
        %% refreshing. Missing cache data must not become a distance rejection.
        [Wall]=[I||#{type:=wooden_wall}=I<-maps:get(inventory,player(Id))],
        WallId=maps:get(id,Wall),
        {ok,_}=yonder_world:context_act(Id,2,{6,0,0,0,WallId}),
        ok=sys:suspend(Cache),
        ReloadPickup=try
            ets:insert(yonder_replica_dirty,{{whereis(yonder_world),{objects,0,0}},true}),
            await_object_pages(0,100),
            RetryPickup=async(fun()->yonder_world:context_act(Id,5,{4,0,0,0,WallId}) end),
            receive {RetryPickup,EarlyPickup}->error({pickup_used_unloaded_object_page,EarlyPickup})
            after 100->ok end,
            {ok,[{probe_reply,322}]}=gen_server:call(yonder_world,{probe,322},500),
            RetryPickup
        after ok=sys:resume(Cache) end,
        {ok,_}=reply(ReloadPickup),
        {ok,_}=yonder_player:item_by_id(player(Id),WallId),
        {ok,PickedUp}=fixture_pg:load_player(User),
        {ok,_}=yonder_player:item_by_id(PickedUp,WallId),
        %% A background ground settlement can own the item when pickup arrives.
        %% The foreground request waits and settles the committed replacement.
        {ok,_}=yonder_world:context_act(Id,2,{6,0,0,0,WallId}),
        ok=sys:suspend(Pool),
        ContendedPickup=try
            sys:replace_state(yonder_world,fun(S)->
                [OldWall]=[V||M<-tuple_to_list(S),is_map(M),{ok,V}<-[maps:find(WallId,M)],
                    is_map(V),maps:is_key(tile_x,V),maps:get(type,V,none)=:=wooden_wall],
                NextWall=OldWall#{last_decay_ms=>yonder_item:last_decay_ms(OldWall)+1},
                {ok,_}=yonder_store_pg:submit_decay(OldWall,NextWall,#{kind=>decay}),S
            end),
            await_pending(1,100),
            PickupWait=async(fun()->yonder_world:context_act(Id,5,{4,0,0,0,WallId}) end),
            receive {PickupWait,PrematurePickup}->error({pickup_failed_during_settlement,PrematurePickup})
            after 100->ok end,
            {ok,[{probe_reply,323}]}=gen_server:call(yonder_world,{probe,323},500),PickupWait
        after ok=sys:resume(Pool) end,
        {ok,_}=reply(ContendedPickup),
        {ok,AfterContendedPickup}=fixture_pg:load_player(User),
        {ok,_}=yonder_player:item_by_id(AfterContendedPickup,WallId),
        %% Consumption benefits and mass are withheld together while ordinary
        %% physiology keeps advancing. An intervening condition change survives.
        ok=yonder_world:set_condition(User,hunger,80.0),
        {ok,_}=yonder_world:context_act(Id,10,{6,0,0,0,maps:get(id,Food)}),
        FoodSeq=maps:get(action_seq,player(Id)),
        ok=sys:suspend(Pool),
        try
            complete(Id,FoodSeq),await_pending(1,100),
            {ok,FoodBefore}=yonder_player:item_by_id(player(Id),maps:get(id,Food)),
            0.1=yonder_item:weight(FoodBefore),
            ok=yonder_world:set_condition(User,hunger,81.0),
            no_done(10),_=gen_server:call(yonder_world,{probe,123},500)
        after ok=sys:resume(Pool) end,
        done(10),
        none=yonder_player:item_by_id(player(Id),maps:get(id,Food)),
        {ok,Eaten}=fixture_pg:load_player(User),
        StoredHunger=maps:get(hunger,maps:get(condition,Eaten)),
        LiveHunger=maps:get(hunger,maps:get(condition,player(Id))),
        true=abs((LiveHunger-StoredHunger)-1.0)<0.1,
        concurrent_dig(),
        io:format("PASS async terrain, crafting, forage and consumption; current motion/physiology preserved~n")
    after
        unlink(Sup),M=monitor(process,Sup),exit(Sup,shutdown),
        receive {'DOWN',M,process,Sup,_}->ok after 5000->error(shutdown_timeout) end,
        fixture_pg:close()
    end.
item(Type,Weight)->yonder_item:new(fixture_pg:allocate(item),Type,40.0,Weight).
concurrent_dig()->
    Parent=self(),A=spawn_link(fun()->dig_sink(dig_a,Parent) end),B=spawn_link(fun()->dig_sink(dig_b,Parent) end),
    try
        {ok,IdA,_,_,_,_,_,_}=yonder_world:join(A,<<"digger_a">>),
        {ok,IdB,_,_,_,_,_,_}=yonder_world:join(B,<<"digger_b">>),
        {ok,_}=yonder_world:dig(IdA),{ok,_}=yonder_world:dig(IdB),
        ok=sys:suspend(yonder_db_pool),
        try
            complete(IdA,1),await_pending(1,100),complete(IdB,1),
            #{busy:=#{terrain_retry:=#{deadline:=Deadline}}}=player(IdB),
            Remaining=Deadline-erlang:monotonic_time(millisecond),true=Remaining>0,true=Remaining=<3000,
            timer:sleep(100),
            #{busy:=#{seq:=1,terrain_retry:=#{deadline:=Deadline}}}=player(IdB),
            0.0=soil(player(IdA)),0.0=soil(player(IdB)),
            receive {dig_b,{action_done,9,_}}->error(dig_failed_while_chunk_reserved) after 0->ok end
        after ok=sys:resume(yonder_db_pool) end,
        receive {dig_a,{action_done,9,0}}->ok after 2000->error(first_dig_timeout) end,
        receive {dig_b,{action_done,9,0}}->ok after 2000->error(second_dig_timeout) end,
        {ok,PA}=fixture_pg:load_player(<<"digger_a">>),{ok,PB}=fixture_pg:load_player(<<"digger_b">>),
        20.0=soil(PA),20.0=soil(PB),
        {78,_,20}=maps:get({14,14},corners()),
        ToolA=hd([I||#{type:=shovel}=I<-maps:get(inventory,PA)]),true=yonder_item:damage(ToolA)>0,
        complete(IdA,1),complete(IdB,1),
        {ok,PA2}=fixture_pg:load_player(<<"digger_a">>),
        20.0=soil(PA2),
        ToolA=hd([I||#{type:=shovel}=I<-maps:get(inventory,PA2)]),
        {78,_,20}=maps:get({14,14},corners()),
        cancelled_dig(IdA,IdB,PB),
        concurrent_fill(IdA,IdB),
        stale_fill(IdA)
    after A!stop,B!stop end.
cancelled_dig(IdA,IdB,BeforeB)->
    {ok,_}=yonder_world:dig(IdA),{ok,_}=yonder_world:dig(IdB),
    ok=sys:suspend(yonder_db_pool),
    try
        complete(IdA,2),await_pending(1,100),complete(IdB,2),
        #{busy:=#{terrain_retry:=#{deadline:=_}}}=player(IdB),
        {ok,Stopped}=yonder_world:context_act(IdB,0,{1,14,14,0,0}),
        true=lists:member({action_done,9,1},Stopped),
        none=maps:get(busy,player(IdB)),complete(IdB,2)
    after ok=sys:resume(yonder_db_pool) end,
    receive {dig_a,{action_done,9,0}}->ok after 2000->error(dig_after_cancel_timeout) end,
    complete(IdB,2),
    {ok,AfterB}=fixture_pg:load_player(<<"digger_b">>),
    20.0=soil(AfterB),
    [Wear]=[yonder_item:damage(I)||#{type:=shovel}=I<-maps:get(inventory,BeforeB)],
    [Wear]=[yonder_item:damage(I)||#{type:=shovel}=I<-maps:get(inventory,AfterB)],
    {77,_,20}=maps:get({14,14},corners()).
soil(P)->lists:foldl(fun(#{type:=dirt}=I,N)->N+yonder_item:weight(I);(_,N)->N end,0.0,maps:get(inventory,P)).
concurrent_fill(IdA,IdB)->
    [SoilA|_]=[I||#{type:=dirt}=I<-maps:get(inventory,player(IdA))],
    [SoilB|_]=[I||#{type:=dirt}=I<-maps:get(inventory,player(IdB))],
    ok=sys:suspend(yonder_db_pool),
    {FillA,FillB}=try
        RA=async(fun()->yonder_world:context_act(IdA,2,{6,0,0,0,maps:get(id,SoilA)}) end),
        await_pending(1,100),
        RB=async(fun()->yonder_world:context_act(IdB,2,{6,0,0,0,maps:get(id,SoilB)}) end),
        receive {RB,EarlyFill}->error({fill_failed_during_terrain_commit,EarlyFill}) after 100->ok end,
        {77,_,20}=maps:get({14,14},corners()),20.0=soil(player(IdB)),{RA,RB}
    after ok=sys:resume(yonder_db_pool) end,
    {ok,_}=reply(FillA),{ok,_}=reply(FillB),
    {ok,FinalB}=fixture_pg:load_player(<<"digger_b">>),0.0=soil(FinalB),
    {Height,_,20}=maps:get({14,14},corners()),true=Height>=79.
stale_fill(Id)->
    [Soil]=[I||#{type:=dirt}=I<-maps:get(inventory,player(Id))],
    20.0=yonder_item:weight(Soil),
    %% Simulate a neighbouring owner's committed edit before its dirty notice
    %% is consumed. The stale transaction must roll back, reload and apply once.
    ok=fixture_pg:save_corner({14,14},{90,dirt,20}),
    Wire=crypto:strong_rand_bytes(16),
    Command={command,Id,Wire,0,{context_act,Id,2,{6,0,0,0,maps:get(id,Soil)}}},
    {ok,Messages}=gen_server:call(yonder_world,Command),
    {command_result,Wire,1,_}=lists:keyfind(command_result,1,Messages),
    {ok,Final}=fixture_pg:load_player(<<"digger_a">>),0.0=soil(Final),
    {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_world,Command),
    {91,dirt,20}=maps:get({14,14},corners()).
dig_sink(Tag,Parent)->receive stop->ok;{push,M}->Parent!{Tag,M},dig_sink(Tag,Parent);_->dig_sink(Tag,Parent) end.
async(Fun)->Parent=self(),Ref=make_ref(),spawn(fun()->Parent!{Ref,Fun()} end),Ref.
reply(Ref)->receive {Ref,R}->R after 5000->error(reply_timeout) end.
await_pending(_,0)->error(pending_timeout);
await_pending(N,Left)->case gen_server:call(yonder_world,commit_status,500) of
    #{pending:=N}->ok; _->receive after 5->await_pending(N,Left-1) end end.
player(Id)->
    [P]=[V || M<-tuple_to_list(sys:get_state(yonder_world,500)),is_map(M),
        {ok,V}<-[maps:find(Id,M)],is_map(V),maps:is_key(inventory,V)],P.
responsive(Id)->
    Y=maps:get(y,player(Id)),yonder_world:move(Id,0.0,1,0),
    receive after 100->ok end,
    true=maps:get(y,player(Id))>Y,
    {ok,[{probe_reply,42}]}=gen_server:call(yonder_world,{probe,42},500).
complete(Id,Seq)->sys:replace_state(yonder_world,fun(S)->{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end).
corners()->{C,_,_}=fixture_pg:load_world(),C.
no_terrain()->receive {push,{corners_updated,_}}->error(premature_terrain) after 0->ok end.
no_done(Act)->receive {push,{action_done,Act,_}}->error(premature_success) after 0->ok end.
done(Act)->receive {push,{action_done,Act,0}}->ok after 2000->error({completion_timeout,Act}) end.
flush()->receive {push,_}->flush() after 0->ok end.

await_object_pages(_,0)->error(object_refresh_timeout);
await_object_pages(N,Left)->
    case gen_server:call(yonder_world,object_residency_status,500) of
        #{pages:=N}->ok;
        _->timer:sleep(5),await_object_pages(N,Left-1)
    end.

await_motion_environment(0)->error(initial_motion_environment_timeout);
await_motion_environment(N)->case yonder_environment_cache:motion_ready({0,0}) of
    true->ok;false->timer:sleep(10),await_motion_environment(N-1) end.
