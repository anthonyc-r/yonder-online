#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    File=filename:join(Directory,"furniture-rotation.ymap"),
    ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),
    Chair=at(item(chair)),Cid=maps:get(id,Chair),Bench=at(item(town_bench)),Bid=maps:get(id,Bench),
    Waypost=item(carved_waypost),Wid=maps:get(id,Waypost),
    ChestCargo=item(rock),ChestCargoId=maps:get(id,ChestCargo),
    Chest=(item(chest))#{contents=>[ChestCargo]},ChestId=maps:get(id,Chest),
    Press=item(printing_press),
    Planter=(item(wooden_planter))#{soil=>true,garden=>yonder_gardening:new(daisy,
        yonder_garden_genetics:new(rotation_planter),80.0,Now)},
    RackCargo=item(log),RackCargoId=maps:get(id,RackCargo),
    Rack=(item(log_rack))#{contents=>[RackCargo]},RackId=maps:get(id,Rack),
    Added=[Chest,Press,Planter,Rack],
    {ok,Cup}=yonder_water:fill(item(wooden_cup),fun fixture_pg:next_item_id/0,Now),
    CupId=maps:get(id,Cup),[Water]=yonder_item:contents(Cup),WaterId=maps:get(id,Water),
    Lamp=(item(clay_lamp))#{fuel_ms=>60000,lit=>true,heat_tick=>Now,temperature=>20.0},Lid=maps:get(id,Lamp),
    Rock=item(rock),Rid=maps:get(id,Rock),
    Crate=(at(item(storage_crate)))#{surface_items=>#{1=>Cup,2=>Lamp},contents=>[Rock]},Tid=maps:get(id,Crate),
    [ok=fixture_pg:save_ground_item(I)||I<-[Chair,Bench,Crate]],
    ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Waypost|Added]}),
    ok=fixture_pg:seed_player(yonder_player:new(<<"b">>,{10.5,10.5})),
    {ok,Sup}=yonder_sup:start_link(),put(rotation_fixture_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
    try
        {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),
        {ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
        {ok,[{context_menu,7,Menu}]}=yonder_world:context_query(A,7,{4,0,0,0,Tid}),
        true=lists:keymember(1942,1,Menu),true=lists:keymember(1943,1,Menu),
        %% Completed actions gain Mind; rotation trains no crafting skills.
        Skills=maps:remove(mind,maps:get(skills,player(A))),
        work(A,1943,Tid),Skills=maps:remove(mind,maps:get(skills,player(A))),
        Turn=math:pi()/4,near(Turn,maps:get(yaw,load(Tid))),
        assert_parent(CupId,Tid),assert_parent(WaterId,CupId),assert_parent(Lid,Tid),assert_parent(Rid,Tid),
        [LiveCup,LiveLamp]=yonder_surface:items(load(Tid)),250000=yonder_fluids:volume(LiveCup),
        Fuel=maps:get(fuel_ms,LiveLamp),true=Fuel>0 andalso Fuel<60000,
        %% One completion produces one mutation, including duplicated delivery.
        Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},timer:sleep(50),
        near(Turn,maps:get(yaw,load(Tid))),
        %% A carried waypost gains normal rotation actions when dropped. Its
        %% rendered heading follows both turns and survives pickup/drop.
        {ok,_}=yonder_world:context_act(A,2,{6,0,0,0,Wid}),
        {ok,[{context_menu,8,WaypostMenu}]}=yonder_world:context_query(A,8,{4,0,0,0,Wid}),
        true=lists:keymember(1942,1,WaypostMenu),true=lists:keymember(1943,1,WaypostMenu),
        work(A,1942,Wid),near(7*Turn,maps:get(yaw,load(Wid))),
        work(A,1943,Wid),near(0.0,maps:get(yaw,load(Wid))),
        work(A,1943,Wid),near(Turn,maps:get(yaw,load(Wid))),
        [{carved_waypost,_,_,_,_,_,_,WaypostYaw,_,_,_}]=yonder_expansion:render(load(Wid),erlang:system_time(millisecond)),
        near(Turn,WaypostYaw),
        {ok,_}=act(A,5,Wid),{ok,_}=yonder_world:context_act(A,2,{6,0,0,0,Wid}),
        near(Turn,maps:get(yaw,load(Wid))),
        %% Other free-standing furnishings use the same menu and real timer.
        %% Composite plants and container cargo retain their own identities.
        [drop_and_turn(A,I)||I<-Added],
        assert_parent(ChestCargoId,ChestId),assert_parent(RackCargoId,RackId),
        work(A,1943,Bid),{ok,_}=act(A,1930,Bid),await(fun()->yonder_rest:mode(player(A))=:=sitting end),
        R=maps:get(rest,player(A)),Expected=yonder_rest:anchor(load(Bid),yonder_rest:profile(town_bench),maps:get(slot,R)),
        near(maps:get(x,Expected),maps:get(x,player(A))),near(maps:get(y,Expected),maps:get(y,player(A))),
        near(5*Turn,maps:get(yaw,R)),
        {error,<<"That furniture is occupied">>}=act(A,1942,Bid),sitting=yonder_rest:mode(player(A)),
        {error,<<"That furniture is occupied">>}=act(B,1942,Bid),near(Turn,maps:get(yaw,load(Bid))),
        {ok,_}=act(A,1932,Bid),
        %% A seat can become occupied after Rotate was admitted. Revalidation
        %% at timer completion must reject it rather than move the occupant.
        {ok,_}=act(B,1930,Cid),timer:sleep(250),flush(),{ok,_}=act(A,1943,Cid),
        await(fun()->yonder_rest:mode(player(B))=:=sitting end),1=done(1943),
        near(0.0,maps:get(yaw,load(Cid),0.0)),sitting=yonder_rest:mode(player(B)),{ok,_}=act(B,1932,Cid),
        %% Rotate submits first while the pool is paused; Sit then reserves a
        %% slot before either commit replies. The final state must never retain
        %% a seat anchor from the old orientation.
        flush(),{ok,_}=act(A,1943,Cid),{ok,_}=act(B,1930,Cid),
        await(fun()->maps:get(pending,gen_server:call(yonder_router:player(A),commit_status))=:=0 end),
        Pool=whereis(yonder_db_pool),ok=sys:suspend(Pool),
        try
            %% Deliver the two existing timer messages in a known order. The
            %% earlier cases exercise their actual one-second deadlines.
            yonder_router:player(A)!{action_complete,A,maps:get(action_seq,player(A))},
            await(fun()->maps:get(busy,player(A))=:=none end),
            yonder_router:player(B)!{action_complete,B,maps:get(action_seq,player(B))},
            await(fun()->maps:is_key(rest_pending,player(B)) end),
            true=maps:get(pending,gen_server:call(yonder_router:player(A),commit_status))>=2
        after ok=sys:resume(Pool) end,
        0=done(1943),await(fun()->not maps:is_key(rest_pending,player(B)) end),
        await(fun()->maps:get(pending,gen_server:call(yonder_router:player(A),commit_status))=:=0 end),
        near(Turn,maps:get(yaw,load(Cid))),standing=yonder_rest:mode(player(B)),
        []=yonder_rest:occupants(Cid),
        %% Taking the target during the timer makes completion fail. The
        %% previously persisted yaw survives inventory ownership and drop.
        flush(),{ok,_}=act(A,1943,Bid),{ok,_}=act(B,5,Bid),1=done(1943),
        {error,_}=yonder_world:context_act(B,1943,{6,0,0,0,Bid}),
        {ok,_}=yonder_world:context_act(B,2,{6,0,0,0,Bid}),near(Turn,maps:get(yaw,load(Bid))),
        %% Full supervisor restart reloads the orientation and each child chain.
        ok=yonder_world:leave(A),ok=yonder_world:leave(B),
        await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
        stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(rotation_fixture_sup,Reloaded),
        {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),
        Saved=load(Tid),near(Turn,maps:get(yaw,Saved)),near(Turn,maps:get(yaw,load(Bid))),
        near(Turn,maps:get(yaw,load(Wid))),
        [near(Turn,maps:get(yaw,load(maps:get(id,I))))||I<-Added],
        assert_parent(ChestCargoId,ChestId),assert_parent(RackCargoId,RackId),
        assert_parent(CupId,Tid),assert_parent(WaterId,CupId),assert_parent(Lid,Tid),assert_parent(Rid,Tid),
        [SavedCup,SavedLamp]=yonder_surface:items(Saved),250000=yonder_fluids:volume(SavedCup),
        true=maps:get(fuel_ms,SavedLamp)=<Fuel,
        [{_,1,CupId,_},{_,2,Lid,_}]=yonder_surface:render_entries(Saved,erlang:system_time(millisecond)),
        work(A,1942,Tid),near(0.0,maps:get(yaw,load(Tid))),
        io:format("PASS furniture rotation live timers, expanded furnishings, rotated seating, occupancy revalidation, pending commit race, duplicate delivery, target removal, child identities, fuel and server restart~n")
    after exit(SB,kill),stop(get(rotation_fixture_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
act(P,A,I)->yonder_world:context_act(P,A,{4,0,0,0,I}).
drop_and_turn(P,I)->
    Id=maps:get(id,I),{ok,_}=yonder_world:context_act(P,2,{6,0,0,0,Id}),
    {ok,[{context_menu,9,Menu}]}=yonder_world:context_query(P,9,{4,0,0,0,Id}),
    true=lists:keymember(1942,1,Menu),true=lists:keymember(1943,1,Menu),
    work(P,1943,Id),near(math:pi()/4,maps:get(yaw,load(Id))),
    Parts=yonder_expansion:render(load(Id),erlang:system_time(millisecond)),
    true=length(Parts)>0,[near(math:pi()/4,element(8,Part))||Part<-Parts],ok.
sink(P)->receive M->P!{b,M},sink(P) end.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
    [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of
    {_,_,Items}->maps:get(Id,Items);
    {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1)
end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
near(A,B) when abs(A-B)<1.0e-6->ok;near(A,B)->error({different,A,B}).
work(Id,A,T)->flush(),{ok,Messages}=act(Id,A,T),
    {action_started,A,1000,_}=lists:keyfind(action_started,1,Messages),0=done(A),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
flush()->receive {push,_}->flush() after 0->ok end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),
    receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.
