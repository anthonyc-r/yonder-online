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
    {ok,Sup}=yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),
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
        io:format("PASS async terrain, crafting, forage and consumption; current motion/physiology preserved~n")
    after
        unlink(Sup),M=monitor(process,Sup),exit(Sup,shutdown),
        receive {'DOWN',M,process,Sup,_}->ok after 5000->error(shutdown_timeout) end,
        fixture_pg:close()
    end.
item(Type,Weight)->yonder_item:new(fixture_pg:allocate(item),Type,40.0,Weight).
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
