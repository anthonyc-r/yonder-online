#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{case X=<3 of true->10;false-> -20 end,dirt,-30}} || X<-lists:seq(0,40),Y<-lists:seq(0,40)]),
    File=filename:join(Directory,"fishing.ymap"),Map=#{width=>40,height=>40,spawn=>{3.1,4.5,0.0},corners=>Corners},
    ok=yonder_map:save(File,Map),ok=fixture_pg:prepare(File),{C,W}=get(fixture_pg),
    {ok,Chunk}=yonder_pg_terrain:get(C,W,0,0),256=byte_size(maps:get(habitat,Chunk)),
    Terrain=yonder_terrain:install(yonder_terrain:new(40,40),0,0,Chunk),
    World=#{width=>40,height=>40,corners=>Terrain,forage_until=>#{}},
    P0=yonder_player:new(<<"fisher">>,{3.1,4.5}),Rod=yonder_item:new(fixture_pg:next_item_id(),fishing_rod,80),
    Legacy=(yonder_player:new(<<"legacy_fisher">>,{3.1,4.5}))#{skills=>maps:remove(fishing,(maps:get(skills,P0))#{foraging=>42.0})},
    LegacyItem=yonder_item:new(fixture_pg:next_item_id(),shaft,42.0),
    ok=fixture_pg:seed_player(Legacy#{inventory=>[LegacyItem],selected=>0}),
    Bait=yonder_item:new(fixture_pg:next_item_id(),worms,80,0.05),
    ok=fixture_pg:seed_player(P0#{selected=>0,inventory=>[Rod,Bait]}),P=player(),
    {ok,A}=yonder_fishing:plan(World,P,750,{tile,4,4},erlang:system_time(millisecond),fun fixture_pg:next_item_id/0),
    QA=project(A),StaleCast=project(A),
    {ok,_,_}=epgsql:squery(C,"CREATE FUNCTION fishing_failure() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'injected failure'; END $$"),
    {ok,_,_}=epgsql:squery(C,"CREATE TRIGGER fishing_failure BEFORE UPDATE ON yonder_entities FOR EACH ROW EXECUTE FUNCTION fishing_failure()"),
    {error,_}=yonder_pg:execute(C,QA),Before=player(),[]=fish(Before),
    {ok,Unspent}=yonder_player:item_by_id(Before,maps:get(id,Bait)),0.05=yonder_item:weight(Unspent),
    {ok,_,_}=epgsql:squery(C,"DROP TRIGGER fishing_failure ON yonder_entities"),
    %% Concurrent delivery of the exact same command creates exactly one reward.
    Results=race([{a,QA},{b,QA}]),
    1=length([R || {_,{ok,_,committed}=R}<-Results]),1=length([R || {_,{ok,_,replayed}=R}<-Results]),
    {ok,_,replayed}=yonder_pg:execute(C,QA),After=player(),[_]=fish(After),
    {error,revision_conflict}=yonder_pg:execute(C,StaleCast),After=player(),
    {ok,Spent}=yonder_player:item_by_id(After,maps:get(id,Bait)),0.04=yonder_item:weight(Spent),
    true=maps:get(fishing,maps:get(skills,After))>1,
    %% Backfill and authored override change only habitats, never the terrain/economy.
    {ok,_,[{Count}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W]),
    ok=yonder_fishing_habitat:backfill(C,W),
    Authored=binary:copy(<<2>>,1600),ok=yonder_map:save(File,Map#{fishing_habitat=>Authored}),
    {ok,#{fishing_habitat:=Authored}}=yonder_map:load(File),
    ok=yonder_fishing_habitat:import(C,W,File),
    {ok,NewChunk}=yonder_pg_terrain:get(C,W,0,0),true=maps:get(snapshot,NewChunk)=:=maps:get(snapshot,Chunk),
    true=maps:get(habitat,NewChunk)=:=binary:copy(<<170>>,256),
    {ok,_,[{Count}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W]),
    After=player(),
    fixture_pg:close(),{ok,C2}=epgsql:connect(yonder_db_config:connection()),put(fixture_pg,{C2,W}),After=player(),
    %% Cached terrain lookup and wire cost are independent of visible school count.
    Message=#{x=>0,y=>0,tw=>32,th=>32,corners=>yonder_map:chunk_corners(Corners,0,0,32,32),walls=>[],items=>[],trees=>[],habitat=>maps:get(habitat,Chunk)},
    Wire=yonder_proto:encode({chunk_data,Message}),5721=byte_size(Wire),
    {Micros,_}=timer:tc(fun()->[yonder_terrain:habitat(Terrain,4,4)||_<-lists:seq(1,100000)] end),
    live_casts(),
    io:format("PASS fishing atomic failure/retry, concurrent replay, restart, habitat backfill/import; chunk=~B bytes; 100k cached lookups=~B us~n",[byte_size(Wire),Micros]).
player()->{ok,P}=fixture_pg:load_player(<<"fisher">>),P#{id=>maps:get(entity_id,P)}.
fish(P)->[I || I<-maps:get(inventory,P),yonder_fishing:raw(maps:get(type,I))].

project(Plan) ->
 {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(entity_id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
 Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan)]++[I||{_,I}<-maps:get(read_ground,Plan,[])],
 Rows=(rows(Is))#{A=>PR},
 {ok,Q}=yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Rows,#{}),Q.
rows(Is) ->
 {C,W}=get(fixture_pg),Ids=lists:usort(lists:append([ids(I)||I<-Is])),
 maps:from_list([{Id,case yonder_pg:execute(C,{get_entity,W,Id}) of {ok,R}->R;not_found->absent end}||Id<-Ids]).
ids(I)->[maps:get(id,I)|lists:append([ids(C)||C<-yonder_item:contents(I)])].
uuid()-><<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).

race(Commands)->
 Parent=self(),
 Pids=[spawn(fun()->{ok,C}=epgsql:connect(yonder_db_config:connection()),Parent!{ready,self()},
     receive go->Result=yonder_pg:execute(C,Q),Parent!{race_result,User,Result},epgsql:close(C) end
 end)||{User,Q}<-Commands],
 [receive {ready,Pid}->ok after 5000->error(race_connect_timeout) end||Pid<-Pids],
 [Pid!go||Pid<-Pids],
 [receive {race_result,U,R}->{U,R} after 5000->error(race_timeout) end||_<-Pids].

live_casts()->
    {ok,Sup}=yonder_sup:start_link(),
    try
        legacy_login(),
        {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_router,{session_join,self(),<<"fisher">>}),
        gen_server:cast(yonder_router:player(Id),{stream_ready,Id,self()}),
        receive {push,{chunk_begin,_,#{x:=0,y:=0,habitat:=Habitat}}}->
            true=Habitat=:=binary:copy(<<170>>,256)
        after 5000->error(missing_streamed_habitat) end,
        {ok,[{context_menu,7,Actions}]}=yonder_world:context_query(Id,7,{1,4,4,0,0}),
        true=lists:keymember(750,1,Actions),
        Before=player(),
        {ok,Start}=yonder_world:context_act(Id,750,{1,4,4,0,0}),
        {action_started,750,Ms,<<"Fishing with worms">>}=lists:keyfind(action_started,1,Start),true=Ms>=30000 andalso Ms=<60000,
        {ok,_}=yonder_world:context_act(Id,750,{1,4,4,0,0}),
        {ok,_}=yonder_world:context_act(Id,0,{1,4,4,0,0}),
        Same=player(),true=maps:get(inventory,Before)=:=maps:get(inventory,Same),
        flush(),{ok,Cast}=yonder_world:context_act(Id,750,{1,4,4,0,0}),
        complete(Id,Cast),receive {push,{action_done,750,0}}->ok after 5000->error(fishing_completion_timeout) end,
        Landed=player(),2=length(fish(Landed)),
        {ok,Worms}=yonder_world:context_act(Id,751,{1,2,4,0,0}),
        complete(Id,Worms),receive {push,{action_done,751,0}}->ok after 5000->error(worm_completion_timeout) end,
        {error,_}=yonder_world:context_act(Id,751,{1,2,4,0,0}),
        {C,W}=get(fixture_pg),{error,stop_server_before_habitat_update}=yonder_fishing_habitat:backfill(C,W)
    after unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end.
legacy_login()->
    {ok,Before}=fixture_pg:load_player(<<"legacy_fisher">>),false=maps:is_key(fishing,maps:get(skills,Before)),
    Sid=spawn(fun()->receive stop->ok end end),
    try
        {ok,Id,Joined,_,_,_,_,_}=yonder_world:join(Sid,<<"legacy_fisher">>),
        1.0=maps:get(fishing,maps:get(skills,Joined)),42.0=maps:get(foraging,maps:get(skills,Joined)),
        {ok,Saved}=fixture_pg:load_player(<<"legacy_fisher">>),
        1.0=maps:get(fishing,maps:get(skills,Saved)),
        %% Login settles fractional deterioration too, not only its timestamp.
        %% Compare with the exact expected settlement rather than discarding it.
        OldItems=maps:get(inventory,Before),NewItems=maps:get(inventory,Saved),
        true=length(OldItems)=:=length(NewItems),
        [begin {ok,Expected}=yonder_item:settle(Old,maps:get(last_decay_ms,New)),
            true=Expected=:=New end||{Old,New}<-lists:zip(OldItems,NewItems)],
        yonder_world:leave(Id)
    after Sid!stop end.
flush()->receive {push,_}->flush() after 0->ok end.
complete(Id,Messages)->
    Owner=yonder_router:player(Id),
    %% Cancellation fences the old sequence; use the newly admitted action.
    {player_condition,P}=lists:keyfind(player_condition,1,Messages),
    Owner!{action_complete,Id,maps:get(action_seq,P)},ok.
