#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Port]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),
    application:set_env(yonder,animals,#{spawn_budget=>0}),
    {ok,_} = application:ensure_all_started(epgsql),
    Connection = #{host=>"127.0.0.1",port=>list_to_integer(Port),username=>"yonder_test",database=>"postgres"},
    {ok,C} = epgsql:connect(Connection),
    {error,schema_missing} = yonder_pg:ready(C),
    ok = yonder_pg:migrate(C),
    ok = yonder_pg:migrate(C),
    ok = yonder_pg:ready(C),
    previous_schema_upgrade(C,Connection),
    prepared_queries(C,Connection),
    {ok,Pool} = yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>1}),
    try
        wait_ready(100),
        ok = yonder_db_pool:request(health),
        backpressure(),
        {ok,W} = yonder_db_pool:request({create_world,<<"integration">>,512,512,crypto:hash(sha256,<<"fixture">>)}),
        {ok,[P]} = yonder_db_pool:request({allocate,player,1}),
        {ok,[A,B]} = yonder_db_pool:request({allocate,item,2}),
        Player = entity(P,player,null,<<"player">>),
        ItemA = entity(A,item,P,<<"a">>), ItemB = entity(B,item,P,<<"b">>),
        Create = mutation(W,P,[{P,0,0},{A,0,0},{B,0,0}],
            [{put,Player},{put,ItemA},{put,ItemB}],<<"created">>),
        {ok,<<"created">>,committed} = yonder_db_pool:request(Create),
        {ok,<<"created">>,replayed} = yonder_db_pool:request(Create),
        {ok,#{revision:=1}} = yonder_db_pool:request({get_entity,W,A}),
        Reused = setelement(6,Create,crypto:hash(sha256,<<"different command">>)),
        {error,operation_id_reused} = yonder_db_pool:request(Reused),
        {ok,[#{id:=A}]} = yonder_db_pool:request({container_page,W,P,1,0,1}),
        {ok,[#{id:=B}]} = yonder_db_pool:request({container_page,W,P,1,A,1}),
        Transfer = mutation(W,P,[{P,1,1},{A,1,1}],
            [{put,ItemA#{container_id=>null}}],<<"transferred">>),
        %% Concurrent retries share one committed outcome and one revision bump.
        {ok,_,R1} = yonder_db_pool:submit(Transfer),
        {ok,_,R2} = yonder_db_pool:submit(Transfer),
        {ok,<<"transferred">>,Status1} = await(R1), {ok,<<"transferred">>,Status2} = await(R2),
        [committed,replayed] = lists:sort([Status1,Status2]),
        {ok,#{revision:=2,container_id:=null}} = yonder_db_pool:request({get_entity,W,A}),
        {error,revision_conflict} = yonder_db_pool:request({container_page,W,P,1,0,10}),
        {ok,[#{id:=B}]} = yonder_db_pool:request({container_page,W,P,2,0,10}),
        {error,revision_conflict} = yonder_db_pool:request(mutation(W,P,[{A,1,1}],
            [{put,ItemA#{container_id=>null}}],<<"stale">>)),
        {error,stale_owner} = yonder_db_pool:request(mutation(W,P,[{A,2,2}],
            [{put,ItemA#{container_id=>null}}],<<"stale-owner">>)),
        CP = #{id=>A,owner_epoch=>1,sequence=>10,payload=><<"pose-10">>},
        ok = yonder_db_pool:request({checkpoint,W,1,[CP]}),
        ok = yonder_db_pool:request({checkpoint,W,1,[CP#{sequence=>9,payload=><<"old">>}]}),
        {ok,#{payload:=<<"pose-10">>}} = yonder_db_pool:request({get_checkpoint,W,A}),
        {error,stale_generation} = yonder_db_pool:request({checkpoint,W,2,[CP]}),
        {error,stale_owner} = yonder_db_pool:request({checkpoint,W,1,[CP#{owner_epoch=>2}]}),
        %% A failed containment change rolls back ALL entities and the op record.
        Cycle = mutation(W,P,[{P,2,1},{B,1,1}],
            [{put,Player#{container_id=>B}}],<<"cycle">>),
        {error,container_cycle} = yonder_db_pool:request(Cycle),
        {ok,#{revision:=2,container_id:=null}} = yonder_db_pool:request({get_entity,W,P}),
        {error,container_not_empty} = yonder_db_pool:request(mutation(W,P,[{P,2,1}],
            [{delete,P}],<<"delete">>)),
        interrupted_transaction(C,W,P,A,ItemA),
        %% Data remains authoritative after a pool restart.
        ok = gen_server:stop(Pool),
        {ok,_Pool2} = yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>1}),
        wait_ready(100),
        {ok,<<"transferred">>,replayed} = yonder_db_pool:request(Transfer),
        {ok,#{revision:=3}} = yonder_db_pool:request({get_entity,W,A}),
        {ok,1} = epgsql:equery(C,"UPDATE yonder_worlds SET generation=2 WHERE id=$1",[W]),
        %% The canonical command hash survives a new simulation generation.
        %% Replayed results must never apply newly computed tentative state.
        {ok,<<"transferred">>,replayed} = yonder_db_pool:request(setelement(5,Transfer,2)),
        {ok,#{revision:=3,container_id:=P}} = yonder_db_pool:request({get_entity,W,A}),
        {error,stale_generation} = yonder_db_pool:request(Transfer),
        terrain_transactions(C),
        creation_race(C),
        transfer_commits(C,Connection),
        economy_commits(C),
        wall_placement_race(C),
        wood_commits(),
        death_commits(),
        checkpoint_scheduling(),
        login_identities(),
        condition_barrier(),
        read_cache(),
        object_pages(),
        container_slices(),
        bulk_checkpoints(),
        cooldown_commits(),
        burial_commits(),
        apparel_commits(),
        gen_server:stop(whereis(yonder_db_pool)),
        live_postgres(C,Connection),
        io:format("PASS migrations, bounded admission, retry deduplication, revisions, owner/generation fences, checkpoints, containment, interrupted transactions and pool recovery~n")
    after
        case whereis(yonder_db_pool) of undefined -> ok; Current -> gen_server:stop(Current) end,
        epgsql:close(C)
    end;
main([Port,"verify",Database]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,_} = application:ensure_all_started(epgsql),
    [{module,M}=code:ensure_loaded(M)||M<-[yonder_strength,yonder_equipment,yonder_apparel,yonder_item,yonder_decay,yonder_expansion]],
    {ok,C} = epgsql:connect(#{host=>"127.0.0.1",port=>list_to_integer(Port),username=>"yonder_test",database=>Database}),
    {ok,_,[{3}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='integration')",[]),
    {ok,_,[{3}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_operations WHERE result IS NOT NULL AND world_id=(SELECT id FROM yonder_worlds WHERE name='integration')",[]),
    {ok,_,[{0}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_operations WHERE result IS NULL",[]),
    {ok,_,[{<<"pose-10">>}]} = epgsql:equery(C,"SELECT payload FROM yonder_checkpoints WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='integration')",[]),
    {ok,#{revision:=4,snapshot_revision:=3,overlays:=[{128,4,<<50:32/little-signed,1,0:32/little-signed>>}]}} =
        yonder_pg:execute(C,{get_chunk,terrain_world(C),0,0}),
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities item JOIN yonder_entities player"
        " ON player.world_id=item.world_id AND player.id=item.container_id"
        " WHERE player.kind=1 AND item.kind=2 AND item.world_id=(SELECT id FROM yonder_worlds WHERE name='transfer-gameplay')",[]),
    restored_economy(C),
    restored_wood(C),
    restored_death(C),
    restored_cooldowns(C),
    restored_burial(C),
    restored_apparel(C),
    restored_login(C),
    restored_condition_barrier(C),
    restored_object_pages(C),
    restored_live(C),
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='wall-gameplay')"
        " AND spatial_key='wall:h:32:12' AND NOT deleted",[]),
    epgsql:close(C),
    io:format("PASS restored identities, operation outcomes, economic plans and checkpoints~n");
main(_) -> error({usage,"PORT (isolated test database only)"}).

prepared_queries(C,Connection)->
    Sql="SELECT $1::bigint",Key=region_dimensions,
    Socket=yonder_pg_stats:socket(C),true=is_port(Socket),
    {Sent0,Received0}=yonder_pg_stats:read(Socket),
    [begin {ok,_,[{N}]}=yonder_pg_query:cached(C,Key,Sql,[N]) end || N<-lists:seq(1,20)],
    {Sent1,Received1}=yonder_pg_stats:read(Socket),true=Sent1>Sent0,true=Received1>Received0,
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM pg_prepared_statements WHERE name='yonder_cached_region_dimensions'",[]),
    {ok,C2}=epgsql:connect(Connection),
    try
        {ok,_,[{21}]}=yonder_pg_query:cached(C2,Key,Sql,[21]),
        {ok,_,[{22}]}=yonder_pg_query:cached(C,Key,Sql,[22]),
        {ok,_,[{24}]}=yonder_pg_query:cached(C,Key,"SELECT $1::bigint+1",[23])
    after epgsql:close(C2) end,
    {ok,C3}=epgsql:connect(Connection),
    try {ok,_,[{25}]}=yonder_pg_query:cached(C3,Key,Sql,[25])
    after epgsql:close(C3) end,
    io:format("PASS bounded prepared query reuse, independent connections and SQL replacement~n").

entity(Id,Kind,Parent,Payload) ->
    #{id=>Id,kind=>Kind,container_id=>Parent,owner_epoch=>1,region_x=>0,region_y=>0,
      chunk_x=>0,chunk_y=>0,payload=>Payload}.
mutation(W,Actor,Expected,Changes,Result) ->
    Hash = crypto:hash(sha256,term_to_binary({Expected,Changes,Result},[deterministic])),
    {mutate,W,Actor,uuid(),1,Hash,Expected,Changes,Result}.
uuid() ->
    Hex = binary:encode_hex(crypto:strong_rand_bytes(16)),
    <<A:8/binary,B:4/binary,C:4/binary,D:4/binary,E:12/binary>> = Hex,
    <<A/binary,"-",B/binary,"-",C/binary,"-",D/binary,"-",E/binary>>.
wait_ready(0) -> error(database_not_ready);
wait_ready(N) ->
    case yonder_db_pool:status() of
        #{connected:=2} -> ok;
        _ -> timer:sleep(20),wait_ready(N-1)
    end.
backpressure() ->
    {ok,_,A} = yonder_db_pool:submit({probe,200}),
    {ok,_,B} = yonder_db_pool:submit({probe,200}),
    {ok,_,C} = yonder_db_pool:submit({probe,200}),
    {error,busy} = yonder_db_pool:submit(health),
    ok = await(A), ok = await(B), ok = await(C).
await(Ref) -> receive {yonder_db,Ref,Result} -> Result after 5000 -> error(completion_timeout) end.

interrupted_transaction(C,W,P,A,ItemA) ->
    %% Install a test-only pause inside an entity write, then terminate that
    %% database backend while the production transaction is in flight.
    _ = epgsql:squery(C,"CREATE FUNCTION test_pause() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(1); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_pause BEFORE INSERT OR UPDATE ON yonder_entities FOR EACH ROW EXECUTE FUNCTION test_pause()"),
    Back = mutation(W,P,[{P,2,1},{A,2,1}],[{put,ItemA}],<<"back">>),
    {ok,_,Ref} = yonder_db_pool:submit(Back),
    Backend = wait_paused(C,100),
    {ok,_,[{true}]} = epgsql:equery(C,"SELECT pg_terminate_backend($1)",[Backend]),
    case await(Ref) of {error,outcome_unknown} -> ok; {error,database_error} -> ok; Other -> error({unexpected_interruption,Other}) end,
    _ = epgsql:squery(C,"DROP TRIGGER test_pause ON yonder_entities"),
    _ = epgsql:squery(C,"DROP FUNCTION test_pause()"),
    wait_ready(100),
    {ok,<<"back">>,committed} = yonder_db_pool:request(Back),
    {ok,<<"back">>,replayed} = yonder_db_pool:request(Back),
    {ok,#{revision:=3,container_id:=P}} = yonder_db_pool:request({get_entity,W,A}).
wait_paused(_,0) -> error(transaction_did_not_pause);
wait_paused(C,N) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT pid FROM pg_stat_activity WHERE application_name='yonder-storage' AND wait_event='PgSleep' LIMIT 1",[]),
    case Rows of [{Pid}] -> Pid; [] -> timer:sleep(10),wait_paused(C,N-1) end.

terrain_world(C) ->
    {ok,_,[{W}]} = epgsql:equery(C,"SELECT id::text FROM yonder_worlds WHERE name='terrain-integration'",[]), W.
terrain_transactions(C) ->
    {ok,W} = yonder_db_pool:request({create_world,<<"terrain-integration">>,32,32,crypto:hash(sha256,<<"terrain">>)}),
    Original = binary:copy(<<10:32/little-signed,0,0:32/little-signed>>,1089),
    {ok,1} = epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",[W,Original]),
    {ok,[I]} = yonder_db_pool:request({allocate,item,1}),
    Item = entity(I,item,null,<<"soil">>),
    Edits = [{N,<<20:32/little-signed,1,0:32/little-signed>>} || N<-lists:seq(0,127)],
    Dig = mutation(W,I,[{I,0,0}],[{put,Item},{terrain,0,0,1,Edits}],<<"dug">>),
    {ok,<<"dug">>,committed} = yonder_db_pool:request(Dig),
    {ok,#{revision:=2,snapshot_revision:=1,needs_consolidation:=true,overlays:=Overlay}} = yonder_db_pool:request({get_chunk,W,0,0}),
    128 = length(Overlay),
    %% A stale terrain revision rolls back a simultaneous inventory mutation.
    Bad = mutation(W,I,[{I,1,1}],[{put,Item#{payload=><<"must roll back">>}},{terrain,0,0,1,Edits}],<<"bad">>),
    {error,revision_conflict} = yonder_db_pool:request(Bad),
    %% Live callers distinguish a stale terrain page from stale player/item
    %% identities, so only the former can request a bounded terrain refresh.
    {error,terrain_revision_conflict} = yonder_db_pool:request({live_mutate,Bad}),
    {ok,#{revision:=1,payload:=<<"soil">>}} = yonder_db_pool:request({get_entity,W,I}),
    {ok,2} = yonder_db_pool:request({consolidate_chunk,W,1,0,0,2}),
    {ok,#{revision:=2,snapshot_revision:=2,overlays:=[],snapshot:=Packed}} = yonder_db_pool:request({get_chunk,W,0,0}),
    <<20:32/little-signed,1,0:32/little-signed>> = binary:part(Packed,127*9,9),
    <<10:32/little-signed,0,0:32/little-signed>> = binary:part(Packed,128*9,9),
    {ok,<<"dug">>,replayed} = yonder_db_pool:request(Dig),
    A = mutation(W,I,[],[{terrain,0,0,2,[{0,<<30:32/little-signed,1,0:32/little-signed>>}]}],<<"a">>),
    B = mutation(W,I,[],[{terrain,0,0,2,[{0,<<40:32/little-signed,1,0:32/little-signed>>}]}],<<"b">>),
    {ok,_,RA} = yonder_db_pool:submit(A), {ok,_,RB} = yonder_db_pool:submit(B),
    Results = [await(RA),await(RB)],
    1 = length([ok || {ok,_,committed}<-Results]),
    1 = length([ok || {error,revision_conflict}<-Results]),
    {error,revision_conflict} = yonder_db_pool:request({consolidate_chunk,W,1,0,0,2}),
    {ok,3} = yonder_db_pool:request({consolidate_chunk,W,1,0,0,3}),
    After = mutation(W,I,[],[{terrain,0,0,3,[{128,<<50:32/little-signed,1,0:32/little-signed>>}]}],<<"after">>),
    {ok,<<"after">>,committed} = yonder_db_pool:request(After),
    {ok,#{revision:=4,snapshot_revision:=3,overlays:=[{128,4,_}]}} = yonder_db_pool:request({get_chunk,W,0,0}),
    {error,invalid_corner} = yonder_db_pool:request(mutation(W,I,[],[{terrain,0,0,4,[{1089,<<0,0,0,0,0>>}]}],<<"outside">>)),
    interrupted_consolidation(C,W),
    io:format("PASS atomic terrain/item changes, bounded overlays, revision conflicts, consolidation and replay~n").

interrupted_consolidation(C,W) ->
    _ = epgsql:squery(C,"CREATE FUNCTION test_snapshot_pause() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN PERFORM pg_sleep(1); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_snapshot_pause BEFORE UPDATE ON yonder_chunks"
        " FOR EACH ROW EXECUTE FUNCTION test_snapshot_pause()"),
    try
        {ok,_,Ref} = yonder_db_pool:submit({consolidate_chunk,W,1,0,0,4}),
        Backend = wait_paused(C,100),
        {ok,_,[{true}]} = epgsql:equery(C,"SELECT pg_terminate_backend($1)",[Backend]),
        case await(Ref) of
            {error,outcome_unknown} -> ok;
            {error,database_error} -> ok;
            Other -> error({unexpected_consolidation_result,Other})
        end,
        wait_ready(100),
        %% Neither the previous snapshot nor its pending edit was lost.
        {ok,#{revision:=4,snapshot_revision:=3,overlays:=[{128,4,_}]}} =
            yonder_db_pool:request({get_chunk,W,0,0}),
        io:format("PASS interrupted consolidation preserves the snapshot and pending edit~n")
    after
        epgsql:squery(C,"DROP TRIGGER test_snapshot_pause ON yonder_chunks"),
        epgsql:squery(C,"DROP FUNCTION test_snapshot_pause()")
    end.

creation_race(C) ->
    {ok,W} = yonder_db_pool:request({create_world,<<"creation-race">>,32,32,crypto:hash(sha256,<<"creation">>)}),
    {ok,[Id]} = yonder_db_pool:request({allocate,item,1}),
    _ = epgsql:squery(C,"CREATE FUNCTION test_creation_gate() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN PERFORM pg_advisory_xact_lock(894032719); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_creation_gate BEFORE INSERT ON yonder_object_chunks"
        " FOR EACH ROW EXECUTE FUNCTION test_creation_gate()"),
    {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_lock(894032719)",[]),
    try
        A = mutation(W,Id,[{Id,0,0}],[{put,entity(Id,item,null,<<"a">>)}],<<"a">>),
        B = mutation(W,Id,[{Id,0,0}],[{put,entity(Id,item,null,<<"b">>)}],<<"b">>),
        {ok,_,RA} = yonder_db_pool:submit(A), {ok,_,RB} = yonder_db_pool:submit(B),
        wait_creation_gate(C,100),
        {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_unlock(894032719)",[]),
        Results = [await(RA),await(RB)],
        [Winner] = [Value || {ok,Value,committed} <- Results],
        1 = length([ok || {error,_} <- Results]),
        {ok,#{revision:=1,payload:=Winner}} = yonder_db_pool:request({get_entity,W,Id}),
        io:format("PASS forced simultaneous entity creation cannot overwrite an identity~n")
    after
        epgsql:equery(C,"SELECT pg_advisory_unlock(894032719)",[]),
        epgsql:squery(C,"DROP TRIGGER test_creation_gate ON yonder_object_chunks"),
        epgsql:squery(C,"DROP FUNCTION test_creation_gate()")
    end.
wait_creation_gate(_,0) -> error(creation_gate_timeout);
wait_creation_gate(C,N) ->
    {ok,_,[{Count}]} = epgsql:equery(C,"SELECT count(*) FROM pg_stat_activity"
        " WHERE application_name='yonder-storage' AND wait_event='advisory'",[]),
    case Count of 2 -> ok; _ -> timer:sleep(10),wait_creation_gate(C,N-1) end.

transfer_commits(C,Connection) ->
    {ok,W} = yonder_db_pool:request({create_world,<<"transfer-gameplay">>,32,32,crypto:hash(sha256,<<"transfer">>)}),
    {ok,[P]} = yonder_db_pool:request({allocate,player,1}),
    {ok,[I,ChildId]} = yonder_db_pool:request({allocate,item,2}),
    Child = yonder_item:new(ChildId,stick,40.0),
    Container = yonder_item:make_corpse(I,<<"transfer">>,[Child],erlang:system_time(millisecond)),
    Player = (yonder_player:new(<<"transfer">>,{10.5,10.5}))#{entity_id=>P,inventory=>[Container],selected=>0},
    Create = mutation(W,P,[{P,0,0},{I,0,0},{ChildId,0,0}],
        [{put,entity(P,player,null,yonder_transfer_pg:player_payload(Player))},
         {put,entity(I,item,P,yonder_transfer_pg:item_payload(Container))},
         {put,entity(ChildId,item,I,yonder_transfer_pg:item_payload(Child))}],<<"seeded">>),
    {ok,_,committed} = yonder_db_pool:request(Create),
    {ok,Drop0} = yonder_transfer:drop(Player,I,{10,10,0.5,0.5}),
    Drop=Drop0#{command=>#{}},
    {ok,DropRequest} = yonder_transfer_pg:request(W,1,uuid(),crypto:hash(sha256,<<"drop command">>),Drop,transfer_rows(W,[P,I])),
    Gate0 = yonder_commits:new(#{limit=>2}),
    _ = epgsql:squery(C,"CREATE FUNCTION test_commit_gate() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN PERFORM pg_advisory_xact_lock(894032720); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_commit_gate BEFORE UPDATE ON yonder_entities"
        " FOR EACH ROW EXECUTE FUNCTION test_commit_gate()"),
    {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_lock(894032720)",[]),
    %% A saturated pool defers this command within the same commit reservation.
    Probes=[begin {ok,_,Ref}=yonder_db_pool:submit({probe,60}),Ref end || _<-lists:seq(1,3)],
    {deferred,Token,Waiting}=yonder_commits:submit(Gate0,DropRequest,Drop,session_cookie),
    {error,conflict_in_flight,Waiting}=yonder_commits:submit(Waiting,DropRequest,Drop,session_cookie),
    [ok=await(Ref)||Ref<-Probes],
    {ok,Gate1}=yonder_commits:retry(Token,Waiting),
    ActorOnly = mutation(W,P,[],[],<<"another actor action">>),
    try
        wait_transfer_gate(C,100),
        %% Actor/resource conflicts are rejected before entering the DB queue.
        {error,conflict_in_flight,Gate1} = yonder_commits:submit(Gate1,DropRequest,Drop,session_cookie),
        {error,conflict_in_flight,Gate1} = yonder_commits:submit(Gate1,ActorOnly,#{},session_cookie),
        ok = yonder_db_pool:request(health),
        receive {yonder_db,_,_} -> error(premature_transfer_completion) after 20 -> ok end,
        {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_unlock(894032720)",[])
    after
        epgsql:equery(C,"SELECT pg_advisory_unlock(894032720)",[])
    end,
    {[{apply,Token,Drop,_Result,session_cookie}],Gate2} = gate_completion(Gate1),
    _ = epgsql:squery(C,"DROP TRIGGER test_commit_gate ON yonder_entities"),
    _ = epgsql:squery(C,"DROP FUNCTION test_commit_gate()"),
    #{pending:=0,bytes:=0} = yonder_commits:status(Gate2),
    {ok,#{container_id:=null,revision:=2}} = yonder_db_pool:request({get_entity,W,I}),
    {ok,#{container_id:=I,revision:=1}} = yonder_db_pool:request({get_entity,W,ChildId}),
    [{put,Ground}] = maps:get(ground,Drop),
    {ok,Take} = yonder_transfer:take_ground(#{width=>32,height=>32},maps:get(player,Drop),Ground),
    {ok,TakeRequest} = yonder_transfer_pg:request(W,1,uuid(),crypto:hash(sha256,<<"take command">>),Take,transfer_rows(W,[P,I])),
    {ok,TakeToken,Gate3} = yonder_commits:submit(Gate2,TakeRequest,Take,session_cookie),
    {[{apply,TakeToken,Take,_,session_cookie}],Gate4} = gate_completion(Gate3),
    %% Replaying the old drop after pickup must not restore its tentative world.
    {ok,ReplayToken,Gate5} = yonder_commits:submit(Gate4,DropRequest,#{must_never_apply=>true},session_cookie),
    {[{refresh,ReplayToken,_}],Gate6} = gate_completion(Gate5),
    {error,conflict_in_flight,Gate6} = yonder_commits:submit(Gate6,ActorOnly,#{},session_cookie),
    {ok,#{container_id:=P,revision:=3}} = yonder_db_pool:request({get_entity,W,I}),
    {ok,_,session_cookie,Gate7} = yonder_commits:refreshed(ReplayToken,Gate6),
    {ok,DropAgain} = yonder_transfer:drop(maps:get(player,Take),I,{10,10,0.5,0.5}),
    {ok,AgainRequest} = yonder_transfer_pg:request(W,1,uuid(),crypto:hash(sha256,<<"drop again">>),DropAgain,transfer_rows(W,[P,I])),
    _ = epgsql:squery(C,"CREATE FUNCTION test_transfer_pause() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN PERFORM pg_sleep(1); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_transfer_pause BEFORE UPDATE ON yonder_entities"
        " FOR EACH ROW EXECUTE FUNCTION test_transfer_pause()"),
    {ok,UnknownToken,Gate8} = yonder_commits:submit(Gate7,AgainRequest,DropAgain,session_cookie),
    Backend = wait_paused(C,100),
    {ok,_,[{true}]} = epgsql:equery(C,"SELECT pg_terminate_backend($1)",[Backend]),
    {[{uncertain,UnknownToken,session_cookie}],Gate9} = gate_completion(Gate8),
    #{pending:=1,in_flight:=0} = yonder_commits:status(Gate9),
    {error,conflict_in_flight,Gate9} = yonder_commits:submit(Gate9,ActorOnly,#{},session_cookie),
    _ = epgsql:squery(C,"DROP TRIGGER test_transfer_pause ON yonder_entities"),
    _ = epgsql:squery(C,"DROP FUNCTION test_transfer_pause()"),
    wait_ready(100),
    {ok,Gate10} = yonder_commits:retry(UnknownToken,Gate9),
    {[{apply,UnknownToken,DropAgain,_,session_cookie}],Gate11} = gate_completion(Gate10),
    #{pending:=0,bytes:=0,resources:=0} = yonder_commits:status(Gate11),
    {ok,#{container_id:=null,revision:=4}} = yonder_db_pool:request({get_entity,W,I}),
    {ok,#{container_id:=I,revision:=1}} = yonder_db_pool:request({get_entity,W,ChildId}),
    [{put,StoredContainer}] = maps:get(ground,DropAgain),
    {ok,TakeChild} = yonder_transfer:take_stored(#{width=>32,height=>32},maps:get(player,DropAgain),StoredContainer,ChildId),
    {ok,ChildRequest} = yonder_transfer_pg:request(W,1,uuid(),crypto:hash(sha256,<<"take contained child">>),
        TakeChild,transfer_rows(W,[P,I,ChildId])),
    {ok,ChildToken,Gate12} = yonder_commits:submit(Gate11,ChildRequest,TakeChild,session_cookie),
    {[{apply,ChildToken,TakeChild,_,session_cookie}],Gate13} = gate_completion(Gate12),
    #{pending:=0,bytes:=0} = yonder_commits:status(Gate13),
    {ok,#{container_id:=P,revision:=2}} = yonder_db_pool:request({get_entity,W,ChildId}),
    {ok,#{container_id:=null,revision:=5}} = yonder_db_pool:request({get_entity,W,I}),
    {ok,[]} = yonder_db_pool:request({container_page,W,I,5,0,10}),
    lost_commit_completion(W,P,Gate13,Connection),
    io:format("PASS pure gameplay transfers, deferred publication, resource fences, replay refresh and uncertain retries~n").

lost_commit_completion(W,P,Gate,Connection) ->
    Request = mutation(W,P,[],[],<<"committed before pool failure">>),
    {ok,Token,Pending} = yonder_commits:submit(Gate,Request,#{never_apply_on_replay=>true},session_cookie),
    %% Consume but deliberately do not deliver this completion to the owner
    %% state, modeling a lost success notification after PostgreSQL committed.
    Lost = receive {yonder_db,_,{ok,<<"committed before pool failure">>,committed}}=M -> M
        after 5000 -> error(missing_commit) end,
    Pool = whereis(yonder_db_pool), ok = gen_server:stop(Pool),
    Down = receive {'DOWN',_,process,Pool,_}=D -> D after 1000 -> error(missing_pool_monitor) end,
    {[{uncertain,Token,session_cookie}],Recovering} = yonder_commits:handle(Down,Pending),
    {[],Recovering} = yonder_commits:handle(Lost,Recovering),
    {error,unavailable,Recovering} = yonder_commits:retry(Token,Recovering),
    {ok,_} = yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>1}),
    wait_ready(100),
    {ok,Retried} = yonder_commits:retry(Token,Recovering),
    {[{refresh,Token,_}],Refresh} = gate_completion(Retried),
    {ok,_} = yonder_db_pool:request({get_entity,W,P}),
    {ok,<<"committed before pool failure">>,session_cookie,Done} = yonder_commits:refreshed(Token,Refresh),
    #{pending:=0,bytes:=0} = yonder_commits:status(Done),
    io:format("PASS committed-but-unacknowledged operation recovers through replay without reapplying state~n").

transfer_rows(W,Ids) -> maps:from_list([begin {ok,Row}=yonder_db_pool:request({get_entity,W,Id}),{Id,Row} end || Id<-Ids]).
gate_completion(Gate) ->
    receive {yonder_db,_,_}=Message ->
        FreshOwner = yonder_commits:new(),
        {[],FreshOwner} = yonder_commits:handle(Message,FreshOwner),
        yonder_commits:handle(Message,Gate)
    after 5000 -> error(commit_gate_timeout) end.
wait_transfer_gate(_,0) -> error(transfer_gate_timeout);
wait_transfer_gate(C,N) ->
    {ok,_,[{Count}]} = epgsql:equery(C,"SELECT count(*) FROM pg_stat_activity"
        " WHERE application_name='yonder-storage' AND wait_event='advisory'",[]),
    case Count of 1 -> ok; _ -> timer:sleep(10),wait_transfer_gate(C,N-1) end.

%% Use actual crafting outcomes and the same local terrain plan as gameplay.
economy_commits(C) ->
    {ok,W} = yonder_db_pool:request({create_world,<<"economy-gameplay">>,64,32,crypto:hash(sha256,<<"economy">>)}),
    {ok,[Actor]} = yonder_db_pool:request({allocate,player,1}),
    {ok,[SoilId,ProductId|StickIds]} = yonder_db_pool:request({allocate,item,7}),
    Soil = yonder_item:new(SoilId,dirt,40.0,25.0),
    Sticks = [yonder_item:new(Id,stick,40.0,0.3) || Id<-StickIds],
    P = (yonder_player:new(<<"crafter">>,{32.1,12.1}))#{entity_id=>Actor,inventory=>[Soil|Sticks],selected=>0},
    Entities = [entity(Actor,player,null,yonder_transfer_pg:player_payload(P))|
        [entity(maps:get(id,I),item,Actor,yonder_transfer_pg:item_payload(I)) || I<-[Soil|Sticks]]],
    {ok,_,committed} = yonder_db_pool:request(mutation(W,Actor,
        [{maps:get(id,R),0,0} || R<-Entities],[{put,R} || R<-Entities],<<"seed economy">>)),
    Packed = binary:copy(<<80:32/little-signed,0,20:32/little-signed>>,33*33),
    {ok,1} = epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,1,0,$2)",[W,Packed]),
    {ok,Ql,Remaining,Skill,Weight} = yonder_craft:craft_wall(P),
    Product = yonder_item:new(ProductId,wooden_wall,Ql,Weight),
    Skills = (maps:get(skills,P))#{carpentry=>Skill},
    After = P#{inventory=>Remaining++[Product],skills=>Skills},
    CraftPlan = yonder_economy:plan(P,After,[]),
    Rows = (transfer_rows(W,[Actor|StickIds]))#{ProductId=>absent},
    {ok,Craft} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"craft wall">>),CraftPlan,Rows,#{}),
    Gate = yonder_commits:new(#{}),
    {ok,Token,G1} = yonder_commits:submit(Gate,Craft,CraftPlan,craft),
    {[{apply,Token,CraftPlan,Receipt,craft}],_} = gate_completion(G1),
    {ok,Receipt,replayed} = yonder_db_pool:request(Craft),
    [begin {ok,#{deleted:=true}} = yonder_db_pool:request({get_entity,W,Id}) end || Id<-StickIds],
    {ok,#{payload:=ProductPayload,revision:=1}} = yonder_db_pool:request({get_entity,W,ProductId}),
    ProductPayload = yonder_transfer_pg:item_payload(Product),
    {ok,#{revision:=1}} = yonder_db_pool:request({get_entity,W,SoilId}),
    {ok,LeftPlayer} = yonder_player:replace_id(After,SoilId,Soil#{weight=>5.0}),
    FillPlan = yonder_economy:terrain(yonder_economy:plan(After,LeftPlayer,[]),
        {32,12},{80,grass,20},{81,dirt,20}),
    {ok,Chunk} = yonder_db_pool:request({get_chunk,W,1,0}),
    View = #{width=>64,height=>32,chunks=>#{{1,0}=>Chunk}},
    {ok,Fill} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"fill corner">>),
        FillPlan,transfer_rows(W,[Actor,SoilId]),View),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,Actor,[],
        [{terrain,1,0,1,[{0,<<82:32/little-signed,1,20:32/little-signed>>}]}],<<"other edit">>)),
    {error,revision_conflict} = yonder_db_pool:request(Fill),
    {ok,#{revision:=1,payload:=SoilPayload}} = yonder_db_pool:request({get_entity,W,SoilId}),
    SoilPayload = yonder_transfer_pg:item_payload(Soil),
    {ok,FreshChunk} = yonder_db_pool:request({get_chunk,W,1,0}),
    {ok,Fill2} = yonder_economy_pg:request(W,1,element(4,Fill),element(6,Fill),FillPlan,
        transfer_rows(W,[Actor,SoilId]),View#{chunks=>#{{1,0}=>FreshChunk}}),
    {ok,FillReceipt,committed} = yonder_db_pool:request(Fill2),
    {ok,FillReceipt,replayed} = yonder_db_pool:request(Fill2),
    {ok,#{revision:=2,payload:=LeftPayload}} = yonder_db_pool:request({get_entity,W,SoilId}),
    LeftPayload = yonder_transfer_pg:item_payload(Soil#{weight=>5.0}),
    {ok,#{revision:=3,overlays:=Overlay}} = yonder_db_pool:request({get_chunk,W,1,0}),
    {396,3,<<81:32/little-signed,1,20:32/little-signed>>} = lists:keyfind(396,1,Overlay),
    io:format("PASS economic plans: crafting consumes once, unchanged items stay cold, seam fill rollback and retry~n").

restored_economy(C) ->
    %% A fresh restore VM must load the known payload vocabulary before safe
    %% ETF decoding. Never permit the database to create arbitrary atoms.
    {module,yonder_item} = code:ensure_loaded(yonder_item),
    {module,yonder_transfer_pg} = code:ensure_loaded(yonder_transfer_pg),
    {ok,_,[{W}]} = epgsql:equery(C,"SELECT id::text FROM yonder_worlds WHERE name='economy-gameplay'",[]),
    {ok,_,[{5}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND deleted",[W]),
    {ok,_,Bodies} = epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND kind=2 AND NOT deleted",[W]),
    Items = [maps:get(item,binary_to_term(Bin,[safe])) || {Bin}<-Bodies],
    2 = length(Items),
    [#{weight:=5.0}] = [I || #{type:=dirt}=I<-Items],
    [_] = [I || #{type:=wooden_wall}=I<-Items],
    {ok,#{revision:=3,overlays:=Overlay}} = yonder_pg:execute(C,{get_chunk,W,1,0}),
    {396,3,<<81:32/little-signed,1,20:32/little-signed>>} = lists:keyfind(396,1,Overlay).

wall_placement_race(C) ->
    {ok,W} = yonder_db_pool:request({create_world,<<"wall-gameplay">>,64,32,crypto:hash(sha256,<<"walls">>)}),
    {ok,[A,B]} = yonder_db_pool:request({allocate,player,2}),
    {ok,[IA,IB]} = yonder_db_pool:request({allocate,item,2}),
    {ok,[WA,WB]} = yonder_db_pool:request({allocate,wall,2}),
    Edge = {h,32,12},
    {ReqA,PlanA} = wall_plan(W,A,IA,WA,Edge), {ReqB,PlanB} = wall_plan(W,B,IB,WB,Edge),
    _ = epgsql:squery(C,"CREATE FUNCTION test_wall_gate() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN PERFORM pg_advisory_xact_lock(894032721); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_wall_gate BEFORE INSERT ON yonder_object_chunks"
        " FOR EACH ROW EXECUTE FUNCTION test_wall_gate()"),
    {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_lock(894032721)",[]),
    try
        G0 = yonder_commits:new(#{}),
        {ok,Token,GA} = yonder_commits:submit(G0,ReqA,PlanA,a),
        %% One owner rejects overlap before DB admission, even for two actors.
        {error,conflict_in_flight,GA} = yonder_commits:submit(GA,ReqB,PlanB,b),
        %% Separate owners race at the database uniqueness boundary.
        {ok,_,RefB} = yonder_db_pool:submit(ReqB),
        wait_creation_gate(C,100),
        {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_unlock(894032721)",[]),
        ResultB = await(RefB), {ResultA,Next} = gate_completion(GA),
        #{pending:=0} = yonder_commits:status(Next),
        {Winner,WinnerItem,LoserItem,WinningRequest} = case {ResultA,ResultB} of
            {[{apply,Token,PlanA,_,a}],{error,edge_occupied}} -> {WA,IA,IB,ReqA};
            {[{failed,Token,edge_occupied,a}],{ok,_,committed}} -> {WB,IB,IA,ReqB};
            Other -> error({wall_race_result,Other})
        end,
        {ok,_,replayed} = yonder_db_pool:request(WinningRequest),
        {ok,#{deleted:=true}} = yonder_db_pool:request({get_entity,W,WinnerItem}),
        {ok,#{deleted:=false,revision:=1}} = yonder_db_pool:request({get_entity,W,LoserItem}),
        {ok,#{spatial_key:= <<"wall:h:32:12">>,chunk_x:=1,chunk_y:=0}} = yonder_db_pool:request({get_entity,W,Winner}),
        {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=3 AND NOT deleted",[W]),
        %% Test an occupied-edge result without a race too. It is definitive,
        %% and must release the owner fence rather than retry indefinitely.
        LosingRequest = case Winner of WA -> ReqB; WB -> ReqA end,
        {error,edge_occupied} = yonder_db_pool:request(LosingRequest),
        io:format("PASS wall placement: owner edge fences, concurrent uniqueness, item rollback and replay~n")
    after
        epgsql:equery(C,"SELECT pg_advisory_unlock(894032721)",[]),
        epgsql:squery(C,"DROP TRIGGER test_wall_gate ON yonder_object_chunks"),
        epgsql:squery(C,"DROP FUNCTION test_wall_gate()")
    end.
wall_plan(W,Actor,ItemId,WallId,Edge) ->
    Item = yonder_item:new(ItemId,wooden_wall,40.0),
    P = (yonder_player:new(integer_to_binary(Actor),{32.1,12.1}))#{entity_id=>Actor,inventory=>[Item],selected=>0},
    {ok,_,committed} = yonder_db_pool:request(mutation(W,Actor,[{Actor,0,0},{ItemId,0,0}],
        [{put,entity(Actor,player,null,yonder_transfer_pg:player_payload(P))},
         {put,entity(ItemId,item,Actor,yonder_transfer_pg:item_payload(Item))}],<<"seed builder">>)),
    {ok,_,After} = yonder_player:take_selected(P),
    Plan = yonder_economy:place_wall(P,After,{Edge,wooden_wall,40.0}),
    Rows = (transfer_rows(W,[Actor,ItemId]))#{WallId=>absent},
    {ok,Request} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary({place,Edge})),
        Plan,Rows,#{width=>64,height=>32,wall_ids=>#{Edge=>WallId}}),
    {Request,Plan}.

previous_schema_upgrade(Admin,Connection) ->
    {ok,_,_} = epgsql:squery(Admin,"CREATE DATABASE yonder_previous"),
    {ok,C} = epgsql:connect(Connection#{database=>"yonder_previous"}),
    try
        lists:foreach(fun({Version,Name}) ->
            {ok,Sql} = file:read_file(filename:join([code:priv_dir(yonder),"sql",Name])),
            Results = epgsql:squery(C,Sql),
            ResultList = case is_list(Results) of true -> Results; false -> [Results] end,
            false = lists:any(fun({error,_}) -> true; (_) -> false end,ResultList),
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_schema(version,checksum) VALUES($1,$2)",
                [Version,crypto:hash(sha256,Sql)])
        end,[{1,"001_world_storage.sql"},{2,"002_world_preparation.sql"}]),
        {ok,W} = yonder_pg:execute(C,{create_world,<<"previous-schema">>,32,32,crypto:hash(sha256,<<"previous">>)}),
        Id = yonder_identity:entity(wall,1),
        {ok,1} = epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
            " VALUES($1,$2,3,0,0,0,0,$3)",[W,Id,<<"existing wall">>]),
        Legacy=binary:copy(<<20000:16/little-signed,4,(-2000):16/little-signed>>,33*33),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",[W,Legacy]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_corner_overlays(world_id,chunk_x,chunk_y,corner_index,revision,value) VALUES($1,0,0,0,1,$2)",
            [W,<<40:16/little-signed,1,30:16/little-signed>>]),
        {error,schema_incompatible} = yonder_pg:ready(C),
        {ok,_,[{2}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_schema",[]),
        ok = yonder_pg:migrate(C), ok = yonder_pg:ready(C), ok = yonder_pg:migrate(C),
        {ok,#{payload:= <<"existing wall">>,revision:=1,spatial_key:=null}} = yonder_pg:execute(C,{get_entity,W,Id}),
        {ok,#{snapshot:=Upgraded,overlays:=[{0,1,Overlay}]}}=yonder_pg:execute(C,{get_chunk,W,0,0}),
        true=Upgraded=:=binary:copy(<<100000:32/little-signed,4,(-10000):32/little-signed>>,33*33),
        <<200:32/little-signed,1,150:32/little-signed>>=Overlay,
        io:format("PASS explicit spatial schema upgrade preserves existing rows and rejects premature readiness~n")
    after epgsql:close(C) end.

wood_commits() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"wood-gameplay">>,64,32,crypto:hash(sha256,<<"wood">>)}),
    {ok,[A]} = yonder_db_pool:request({allocate,player,1}), {ok,[TId]} = yonder_db_pool:request({allocate,tree,1}),
    {ok,[ToolId,FId,L1,L2]} = yonder_db_pool:request({allocate,item,4}),
    Tool = yonder_item:new(ToolId,hatchet,40.0),
    P = (yonder_player:new(<<"cutter">>,{10.1,10.1}))#{entity_id=>A,inventory=>[Tool],selected=>0},
    T = #{id=>TId,type=>0,stage=>2,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,yaw=>0,scale=>128,planted_ms=>0,quality=>40.0,damage=>95},
    Entities = [entity(A,player,null,yonder_transfer_pg:player_payload(P)),
        entity(ToolId,item,A,yonder_transfer_pg:item_payload(Tool)),entity(TId,tree,null,term_to_binary(T,[deterministic]))],
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{maps:get(id,R),0,0} || R<-Entities],
        [{put,R} || R<-Entities],<<"seed wood">>)),
    {ok,_,After} = yonder_player:apply_damage_id(P,ToolId,1),
    F = (yonder_item:new(FId,felled_tree,40.0,40.0))#{tile_x=>10,tile_y=>10,ox=>0.7,oy=>0.5},
    Stump = T#{stage=>4,damage=>0},
    Plan = (yonder_economy:plan(P,After,[]))#{trees=>[{T,Stump}],expected_ground=>[{FId,absent}],ground=>[{put,F}]},
    {ok,Request} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"fell">>),Plan,
        (transfer_rows(W,[A,ToolId,TId]))#{FId=>absent},#{}),
    #{TId:=TR} = transfer_rows(W,[TId]), TChanged = T#{damage=>96},
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{TId,1,1}],
        [{put,TR#{payload=>term_to_binary(TChanged,[deterministic])}}],<<"other chop">>)),
    {error,revision_conflict} = yonder_db_pool:request(Request),
    not_found = yonder_db_pool:request({get_entity,W,FId}),
    {ok,#{revision:=1}} = yonder_db_pool:request({get_entity,W,ToolId}),
    {ok,Fresh} = yonder_economy_pg:request(W,1,element(4,Request),element(6,Request),Plan#{trees=>[{TChanged,Stump}]},
        (transfer_rows(W,[A,ToolId,TId]))#{FId=>absent},#{}),
    {ok,Receipt,committed} = yonder_db_pool:request(Fresh), {ok,Receipt,replayed} = yonder_db_pool:request(Fresh),
    {ok,#{revision:=1}} = yonder_db_pool:request({get_entity,W,FId}),
    P2 = wood_log(W,After,ToolId,F,L1,20.0),
    P3 = wood_log(W,P2,ToolId,F#{weight=>20.0},L2,0.0),
    Remove = (yonder_economy:plan(P3,P3,[]))#{trees=>[{Stump,gone}]},
    {ok,RemoveReq} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"stump">>),Remove,transfer_rows(W,[A,TId]),#{}),
    {ok,_,committed} = yonder_db_pool:request(RemoveReq),
    {ok,#{deleted:=true}} = yonder_db_pool:request({get_entity,W,TId}),
    {ok,#{deleted:=true}} = yonder_db_pool:request({get_entity,W,FId}),
    io:format("PASS wood transactions: stale tree rollback, one felled trunk, bounded logs, replay and stump tombstone~n").
wood_log(W,P,ToolId,F,LogId,Left) ->
    {ok,_,After} = yonder_player:apply_damage_id(P,ToolId,1), A = maps:get(entity_id,P), FId = maps:get(id,F),
    Log = (yonder_item:new(LogId,log,40.0,20.0))#{tile_x=>10,tile_y=>10,ox=>0.8,oy=>0.5},
    Trunk = case Left =< 0.0 of true -> {delete,FId}; false -> {put,F#{weight=>Left}} end,
    Plan = (yonder_economy:plan(P,After,[]))#{expected_ground=>[{FId,F},{LogId,absent}],ground=>[Trunk,{put,Log}]},
    {ok,R} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary({log,LogId})),Plan,
        (transfer_rows(W,[A,ToolId,FId]))#{LogId=>absent},#{}),
    {ok,Receipt,committed} = yonder_db_pool:request(R), {ok,Receipt,replayed} = yonder_db_pool:request(R),
    After.
restored_wood(C) ->
    {module,yonder_item} = code:ensure_loaded(yonder_item),
    {ok,_,[{W}]} = epgsql:equery(C,"SELECT id::text FROM yonder_worlds WHERE name='wood-gameplay'",[]),
    {ok,_,[{2}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND deleted",[W]),
    {ok,_,Bodies} = epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND kind=2 AND container_id IS NULL AND NOT deleted",[W]),
    Items = [maps:get(item,binary_to_term(Bin,[safe])) || {Bin}<-Bodies],
    2 = length(Items), 40.0 = lists:sum([maps:get(weight,I) || #{type:=log}=I<-Items]).

death_commits() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"death-gameplay">>,512,32,crypto:hash(sha256,<<"death">>)}),
    put({fixture_world,<<"death-gameplay">>},W),
    {ok,[A]} = yonder_db_pool:request({allocate,player,1}),
    {ok,[B,ChildId,Cid]} = yonder_db_pool:request({allocate,item,3}),
    Child = yonder_item:new(ChildId,rock,40.0),
    Bag = yonder_item:make_corpse(B,<<"bag">>,[Child],erlang:system_time(millisecond)),
    {ok,ExtraIds}=yonder_db_pool:request({allocate,item,102}),
    Extras=[yonder_item:new(Id,rock,40.0)||Id<-ExtraIds],
    P = (yonder_player:new(<<"mortal">>,{300.1,12.1}))#{entity_id=>A,inventory=>[Bag|Extras],selected=>0},
    Entities = [entity(A,player,null,yonder_transfer_pg:player_payload(P)),
        entity(B,item,A,yonder_transfer_pg:item_payload(Bag)),entity(ChildId,item,B,yonder_transfer_pg:item_payload(Child))],
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{maps:get(id,R),0,0} || R<-Entities],
        [{put,R} || R<-Entities],<<"seed mortal">>)),
    [begin Batch=lists:sublist(lists:nthtail(Offset,Extras),32),
        {ok,#{revision:=SeedRevision}}=yonder_db_pool:request({get_entity,W,A}),
        {ok,_,committed}=yonder_db_pool:request(mutation(W,A,[{A,SeedRevision,1}|[{maps:get(id,I),0,0}||I<-Batch]],
            [{put,entity(maps:get(id,I),item,A,yonder_transfer_pg:item_payload(I))}||I<-Batch],<<"seed large inventory">>))
    end||Offset<-lists:seq(0,101,32)],
    {ok,#{revision:=SeededRevision}}=yonder_db_pool:request({get_entity,W,A}),
    CP = #{id=>A,owner_epoch=>1,entity_revision=>SeededRevision,sequence=>1,payload=><<"old life">>},
    ok = yonder_db_pool:request({checkpoint,W,1,[CP]}),
    {Plan,After,Corpse} = yonder_death:plan(P,Cid,{300,12,0.1,0.1},{10.1,10.1},erlang:system_time(millisecond),erlang:monotonic_time(microsecond)),
    {ok,R} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"die">>),Plan,
        (transfer_rows(W,[A,B|ExtraIds]))#{Cid=>absent},#{}),
    Gate = yonder_commits:new(), {ok,Token,G1} = yonder_commits:submit(Gate,R,Plan,death),
    {[{apply,Token,Plan,Receipt,death}],_} = gate_completion(G1),
    {ok,Receipt,replayed} = yonder_db_pool:request(R),
    {ok,#{owner_epoch:=2,payload:=PBody}} = yonder_db_pool:request({get_entity,W,A}),
    PBody = yonder_transfer_pg:player_snapshot_payload(After),
    {error,stale_owner} = yonder_db_pool:request({checkpoint,W,1,[CP#{sequence=>999}]}),
    {ok,#{container_id:=B,revision:=1}} = yonder_db_pool:request({get_entity,W,ChildId}),
    {ok,#{container_id:=Cid}} = yonder_db_pool:request({get_entity,W,B}),
    {ok,#{payload:=CBody}} = yonder_db_pool:request({get_entity,W,Cid}),
    CBody = yonder_transfer_pg:item_payload(Corpse),
    [begin {ok,#{container_id:=Cid}}=yonder_db_pool:request({get_entity,W,Id}) end||Id<-ExtraIds],
    io:format("PASS death transaction: 103 inventory roots, one corpse, cold nested children, replay and old-life checkpoint fence~n").
restored_death(C) ->
    [{module,M} = code:ensure_loaded(M) || M <- [yonder_condition,yonder_death,yonder_player,yonder_catalogue]],
    {ok,_,[{W}]} = epgsql:equery(C,"SELECT id::text FROM yonder_worlds WHERE name='death-gameplay'",[]),
    {ok,_,[{2,Payload}]} = epgsql:equery(C,"SELECT owner_epoch,payload FROM yonder_entities WHERE world_id=$1 AND kind=1",[W]),
    #{inventory_order:=[],life_state:=#{x:=10.1,condition:=_}} = binary_to_term(Payload,[safe]),
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities child JOIN yonder_entities bag ON bag.world_id=child.world_id AND bag.id=child.container_id"
        " JOIN yonder_entities corpse ON corpse.world_id=bag.world_id AND corpse.id=bag.container_id"
        " WHERE child.world_id=$1 AND child.kind=2 AND corpse.container_id IS NULL",[W]).


cooldown_commits() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"cooldown-gameplay">>,32,32,crypto:hash(sha256,<<"cooldown">>)}),
    {ok,[A,B]} = yonder_db_pool:request({allocate,player,2}),
    P = (yonder_player:new(<<"forager">>,{10.1,10.1}))#{entity_id=>A},
    PR = entity(A,player,null,yonder_transfer_pg:player_payload(P)),
    BR = entity(B,player,null,<<"other forager">>),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{A,0,0},{B,0,0}],[{put,PR},{put,BR}],<<"seed">>)),
    Plan = (yonder_economy:plan(P,P,[]))#{cooldowns=>[{{10,10},none,1000}]},
    {ok,R} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"reserve">>),Plan,
        transfer_rows(W,[A]),#{cooldowns=>#{{10,10}=>absent}}),
    {ok,T,G} = yonder_commits:submit(yonder_commits:new(),R,Plan,reserve),
    Other = mutation(W,B,[{B,1,1}],[{cooldown,forage,10,10,0,1000}],<<"contender">>),
    {error,conflict_in_flight,G} = yonder_commits:submit(G,Other,none,other),
    {[{apply,T,Plan,Receipt,reserve}],_} = gate_completion(G),
    {ok,#{revision:=Rev,until_ms:=1000}} = yonder_db_pool:request({get_cooldown,W,forage,10,10}),
    {ok,Receipt,replayed} = yonder_db_pool:request(R),
    {ok,#{revision:=Rev}} = yonder_db_pool:request({get_cooldown,W,forage,10,10}),
    {error,revision_conflict} = yonder_db_pool:request(Other),
    %% A cooldown conflict rolls back an otherwise valid player update.
    Failed = mutation(W,B,[{B,1,1}],[{put,BR#{payload=><<"should rollback">>}},{cooldown,forage,10,10,0,2000}],<<"stale">>),
    {error,revision_conflict} = yonder_db_pool:request(Failed),
    {ok,#{revision:=1,payload:=<<"other forager">>}} = yonder_db_pool:request({get_entity,W,B}),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,B,[{B,1,1}],[{cooldown,forage,11,10,0,1000}],<<"second tile">>)),
    {error,stale_generation} = yonder_db_pool:request({expire_cooldowns,W,2,1000,1}),
    {ok,0} = yonder_db_pool:request({expire_cooldowns,W,1,999,1}),
    {ok,1} = yonder_db_pool:request({expire_cooldowns,W,1,1000,1}),
    not_found = yonder_db_pool:request({get_cooldown,W,forage,10,10}),
    {ok,_} = yonder_db_pool:request({get_cooldown,W,forage,11,10}),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,B,[{B,1,1}],[{cooldown,forage,10,10,0,2000}],<<"recreate">>)),
    {ok,#{revision:=Rev2,until_ms:=2000}} = yonder_db_pool:request({get_cooldown,W,forage,10,10}),
    true = Rev2 > Rev,
    {error,revision_conflict} = yonder_db_pool:request(mutation(W,B,[{B,1,1}],[{cooldown,forage,10,10,Rev,3000}],<<"expired revision">>)),
    %% Exact expiry rolls back its other selected keys if one version changed.
    {ok,#{revision:=OtherRev}}=yonder_db_pool:request({get_cooldown,W,forage,11,10}),
    {error,revision_conflict}=yonder_db_pool:request({expire_cooldown_keys,W,1,3000,
        [{11,10,OtherRev,1000},{10,10,Rev,1000}]}),
    {ok,#{revision:=OtherRev}}=yonder_db_pool:request({get_cooldown,W,forage,11,10}),
    {ok,_,committed}=yonder_db_pool:request(mutation(W,B,[{B,1,1}],
        [{cooldown,forage,12,10,0,1000}],<<"exact expiry">>)),
    {ok,#{revision:=ExactRev}}=yonder_db_pool:request({get_cooldown,W,forage,12,10}),
    {ok,1}=yonder_db_pool:request({expire_cooldown_keys,W,1,1000,[{12,10,ExactRev,1000}]}),
    not_found=yonder_db_pool:request({get_cooldown,W,forage,12,10}),
    {ok,#{revision:=OtherRev}}=yonder_db_pool:request({get_cooldown,W,forage,11,10}),
    io:format("PASS cooldown reservation, conflict rollback, replay, bounded expiry and deletion/recreation fencing~n").
restored_cooldowns(C) ->
    {ok,_,[{2,1000,2000}]} = epgsql:equery(C,"SELECT count(*),min(until_ms),max(until_ms) FROM yonder_tile_cooldowns"
        " WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='cooldown-gameplay')",[]).


burial_commits() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"burial-gameplay">>,32,32,crypto:hash(sha256,<<"burial">>)}),
    {ok,[A]} = yonder_db_pool:request({allocate,player,1}),
    {ok,[C,B,L,S]} = yonder_db_pool:request({allocate,item,4}),
    Leaf = (yonder_item:new(L,rock,40.0))#{last_decay_ms=>1000},
    Bag = yonder_item:make_corpse(B,<<"nested">>,[Leaf],1000),
    Corpse = (yonder_item:make_corpse(C,<<"owner">>,[Bag],1000))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    P = (yonder_player:new(<<"digger">>,{10.5,10.5}))#{entity_id=>A},
    Seed = [entity(A,player,null,yonder_transfer_pg:player_payload(P)),entity(C,item,null,yonder_transfer_pg:item_payload(Corpse)),
        entity(B,item,C,yonder_transfer_pg:item_payload(Bag)),entity(L,item,B,yonder_transfer_pg:item_payload(Leaf))],
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{maps:get(id,R),0,0} || R<-Seed],[{put,R} || R<-Seed],<<"seed burial">>)),
    Plan = yonder_economy:bury(P,P,Corpse,Corpse),
    %% No descendants in the owner view for an unchanged root move.
    {ok,Request} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"bury">>),Plan,transfer_rows(W,[A,C]),#{}),
    {ok,Receipt,committed} = yonder_db_pool:request(Request),
    {ok,Receipt,replayed} = yonder_db_pool:request(Request),
    {ok,[#{id:=A}]} = yonder_db_pool:request({entity_page,W,0,0,0,256}),
    {ok,[#{id:=C,buried:=true,revision:=2}]} = yonder_db_pool:request({buried_page,W,0,0,0,256}),
    {ok,#{revision:=1,container_id:=C}} = yonder_db_pool:request({get_entity,W,B}),
    {ok,Fresh} = yonder_economy:unearth(yonder_economy:plan(P,P,[]),Corpse,1000,S),
    {ok,U} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"unearth">>),Fresh,transfer_rows(W,[A,C]),#{}),
    {ok,_,committed} = yonder_db_pool:request(U),
    {ok,[]} = yonder_db_pool:request({buried_page,W,0,0,0,256}),
    %% Bury an aged root, then uncover bones and preserve the nested identities.
    [{put,FreshCorpse}] = maps:get(ground,Fresh),
    Aged = FreshCorpse#{damage=>60.0},
    {ok,Again} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"bury aged">>),
        yonder_economy:bury(P,P,FreshCorpse,Aged),transfer_rows(W,[A,C]),#{}),
    {ok,_,committed} = yonder_db_pool:request(Again),
    {ok,Bones} = yonder_economy:unearth(yonder_economy:plan(P,P,[]),Aged,1000,S),
    {ok,Dig} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"bones">>),Bones,(transfer_rows(W,[A,C,B,L]))#{S=>absent},#{}),
    %% Failure must leave the buried source and its children untouched.
    Stale = setelement(7,Dig,[case E of {C,_,Epoch}->{C,1,Epoch}; _->E end || E<-element(7,Dig)]),
    {error,revision_conflict} = yonder_db_pool:request(Stale),
    {ok,[#{id:=C}]} = yonder_db_pool:request({buried_page,W,0,0,0,256}),
    {ok,DigReceipt,committed} = yonder_db_pool:request(Dig),
    {ok,DigReceipt,replayed} = yonder_db_pool:request(Dig),
    {ok,#{deleted:=true}} = yonder_db_pool:request({get_entity,W,C}),
    {ok,#{container_id:=null,buried:=false}} = yonder_db_pool:request({get_entity,W,B}),
    {ok,#{container_id:=B,revision:=1}} = yonder_db_pool:request({get_entity,W,L}),
    io:format("PASS buried object isolation, cold root moves, skeleton spill, rollback and replay~n").
restored_burial(C) ->
    {ok,_,[{3,1}]} = epgsql:equery(C,"SELECT count(*) FILTER (WHERE NOT deleted),count(*) FILTER (WHERE deleted) FROM yonder_entities"
        " WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='burial-gameplay') AND kind=2",[]),
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities child JOIN yonder_entities parent ON parent.world_id=child.world_id AND parent.id=child.container_id"
        " WHERE child.world_id=(SELECT id FROM yonder_worlds WHERE name='burial-gameplay') AND NOT parent.buried AND parent.container_id IS NULL",[]).


checkpoint_scheduling() ->
    W = get({fixture_world,<<"death-gameplay">>}),
    {ok,Rows} = yonder_db_pool:request({entity_page,W,0,0,0,256}),
    [#{id:=A}] = [R || #{kind:=player}=R<-Rows],
    {ok,#{entity:=Entity,checkpoint:=none}} = yonder_db_pool:request({get_entity_state,W,1,A}),
    {ok,#{x:=10.1}} = yonder_checkpoints:restore(1,Entity,none),
    {error,stale_generation} = yonder_db_pool:request({get_entity_state,W,2,A}),
    {ok,S} = yonder_checkpoints:register(yonder_checkpoints:new(),A,2,0,0),
    {[Due],S1} = yonder_checkpoints:due(S,5000,128),
    P = yonder_player:new(<<"mortal">>,{13.3,10.1}),
    Row = (maps:remove(token,Due))#{entity_revision=>maps:get(revision,Entity),payload=>yonder_checkpoints:payload(P)},
    {ok,_,Ref} = yonder_db_pool:submit({checkpoint,W,1,[Row]}),
    ok = await(Ref),
    S2 = yonder_checkpoints:complete(S1,Due,ok,5001),
    #{pending:=0,scheduled:=1} = yonder_checkpoints:status(S2,5001),
    {ok,#{entity:=Entity,checkpoint:=CP}} = yonder_db_pool:request({get_entity_state,W,1,A}),
    {ok,#{x:=13.3}} = yonder_checkpoints:restore(1,Entity,CP),
    io:format("PASS staggered asynchronous checkpoint scheduling and atomic current-life state loading~n").


login_identities() ->
    U = <<"pg_new_player">>, Password = <<"fixture password">>,
    {request,Lookup,LookupState} = yonder_auth_pg:start(U,Password),
    not_found = yonder_db_pool:request(Lookup),
    {request,Create1,State1} = yonder_auth_pg:complete(not_found,LookupState),
    {request,Create2,State2} = yonder_auth_pg:complete(not_found,LookupState),
    {ok,_,R1} = yonder_db_pool:submit(Create1), {ok,_,R2} = yonder_db_pool:submit(Create2),
    Results = [await(R1),await(R2)],
    [{error,account_exists},{ok,created}] = lists:sort(Results),
    lists:foreach(fun({Result,State}) ->
        case yonder_auth_pg:complete(Result,State) of
            ok -> ok;
            {request,Reload,Verify} -> ok = yonder_auth_pg:complete(yonder_db_pool:request(Reload),Verify)
        end
    end,lists:zip(Results,[State1,State2])),
    {request,_,Wrong} = yonder_auth_pg:start(U,<<"wrong password">>),
    {error,<<"Bad password">>} = yonder_auth_pg:complete(yonder_db_pool:request(Lookup),Wrong),
    {ok,W} = yonder_db_pool:request({create_world,<<"login-gameplay">>,32,32,crypto:hash(sha256,<<"login">>)}),
    {ok,[A,B]} = yonder_db_pool:request({allocate,player,2}),
    P = yonder_player:new(U,{10.1,10.1}), Life = binary_to_term(yonder_checkpoints:payload(P),[safe]),
    Body = yonder_transfer_pg:player_payload(P#{life_state=>Life}),
    E1 = starter_entity(P,entity(A,player,null,Body)), E2 = starter_entity(P,entity(B,player,null,Body)),
    not_found = yonder_db_pool:request({get_player_identity,W,1,U}),
    {ok,_,I1} = yonder_db_pool:submit({create_player_identity,W,1,U,E1}),
    {ok,_,I2} = yonder_db_pool:submit({create_player_identity,W,1,U,E2}),
    {ok,Id,Status1} = await(I1), {ok,Id,Status2} = await(I2),
    [created,existing] = lists:sort([Status1,Status2]),
    {ok,Id} = yonder_db_pool:request({get_player_identity,W,1,U}),
    {ok,Id,existing} = yonder_db_pool:request({create_player_identity,W,1,U,E1}),
    Other = case Id of A->B; B->A end,
    not_found = yonder_db_pool:request({get_entity,W,Other}),
    Winner=case Id of A->E1;B->E2 end,Loser=case Id of A->E2;B->E1 end,
    Expected=[maps:get(id,I)||I<-maps:get(initial_items,Winner)],
    {ok,StoredKit}=yonder_db_pool:request({container_page,W,Id,1,0,16}),
    true=lists:sort(Expected)=:=lists:sort([maps:get(id,R)||R<-StoredKit]),
    true=yonder_starter:item_count()=:=length(StoredKit),
    lists:foreach(fun(R)->#{item:=Item}=binary_to_term(maps:get(payload,R),[safe]),ExpectedQl=case maps:get(type,Item) of book->100.0;_->10.0 end,ExpectedQl=maps:get(quality,Item) end,StoredKit),
    [{save,BookId,0,ExpectedPage}]=yonder_starter:documents(Winner),
    {ok,ExpectedPage}=yonder_db_pool:request({document_read,W,1,BookId,1}),
    lists:foreach(fun(I)->not_found=yonder_db_pool:request({get_entity,W,maps:get(id,I)}) end,maps:get(initial_items,Loser)),
    {ok,Loaded}=yonder_db_pool:request({load_player,W,1,U,{10.1,10.1},Loser}),
    Expected=[maps:get(id,I)||I<-maps:get(inventory,maps:get(player,Loaded))],
    {error,account_missing} = yonder_db_pool:request({create_player_identity,W,1,<<"absent_user">>,E2}),
    {error,stale_generation} = yonder_db_pool:request({get_player_identity,W,2,U}),
    {ok,#{entity:=E,checkpoint:=none}} = yonder_db_pool:request({get_entity_state,W,1,Id}),
    {ok,#{x:=10.1}} = yonder_checkpoints:restore(1,E,none),
    io:format("PASS concurrent registration, credential preservation, stable first-join identity, atomic starter kit and initial recovery state~n").
starter_entity(P,E) ->
    {ok,Ids}=yonder_db_pool:request({allocate,item,yonder_starter:item_count()}),put(starter_ids,Ids),
    yonder_starter:attach(P,E,fun()->[Id|Rest]=get(starter_ids),put(starter_ids,Rest),Id end).

restored_login(C) ->
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_player_identity p JOIN yonder_entities e ON e.world_id=p.world_id AND e.id=p.entity_id"
        " JOIN yonder_accounts a ON a.username=p.username WHERE a.username='pg_new_player' AND NOT e.deleted",[]).


condition_barrier() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"condition-gameplay">>,32,32,crypto:hash(sha256,<<"condition">>)}),
    {ok,[A]} = yonder_db_pool:request({allocate,player,1}), {ok,[F]} = yonder_db_pool:request({allocate,item,1}),
    Food = yonder_item:new(F,blackberry,40.0,0.1),
    P0 = yonder_player:new(<<"eater">>,{10.1,10.1}),
    P = P0#{entity_id=>A,inventory=>[Food],condition=>(maps:get(condition,P0))#{hunger=>80.0}},
    PR = entity(A,player,null,yonder_transfer_pg:player_snapshot_payload(P)),
    IR = entity(F,item,A,yonder_transfer_pg:item_payload(Food)),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{A,0,0},{F,0,0}],[{put,PR},{put,IR}],<<"seed food">>)),
    BeforeCP = #{id=>A,owner_epoch=>1,entity_revision=>1,sequence=>1,payload=>yonder_checkpoints:payload(P)},
    ok = yonder_db_pool:request({checkpoint,W,1,[BeforeCP]}),
    After = P#{inventory=>[],selected=>none,condition=>(maps:get(condition,P))#{hunger=>10.0}},
    Plan = yonder_economy:plan(P,After,[]),
    {ok,Request} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"eat">>),Plan,transfer_rows(W,[A,F]),#{}),
    {ok,Receipt,committed} = yonder_db_pool:request(Request),
    {ok,Receipt,replayed} = yonder_db_pool:request(Request),
    {error,revision_conflict} = yonder_db_pool:request({checkpoint,W,1,[BeforeCP#{sequence=>999}]}),
    {ok,#{entity:=E,checkpoint:=none}} = yonder_db_pool:request({get_entity_state,W,1,A}),
    {ok,#{condition:=#{hunger:=10.0}}} = yonder_checkpoints:restore(1,E,none),
    {ok,#{deleted:=true}} = yonder_db_pool:request({get_entity,W,F}),
    Later = After#{x=>12.1,condition=>(maps:get(condition,After))#{hunger=>11.0}},
    CurrentCP = BeforeCP#{entity_revision=>2,sequence=>2,payload=>yonder_checkpoints:payload(Later)},
    ok = yonder_db_pool:request({checkpoint,W,1,[CurrentCP]}),
    {ok,#{entity:=E,checkpoint:=Saved}} = yonder_db_pool:request({get_entity_state,W,1,A}),
    {ok,#{x:=12.1,condition:=#{hunger:=11.0}}} = yonder_checkpoints:restore(1,E,Saved),
    %% A later ordinary inventory operation snapshots current condition/pose,
    %% rather than requiring runtime state to equal the earlier saved snapshot.
    {ok,NextRequest} = yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,<<"later action">>),
        yonder_economy:plan(Later,Later,[]),transfer_rows(W,[A]),#{}),
    {ok,_,committed} = yonder_db_pool:request(NextRequest),
    {ok,#{entity:=E2,checkpoint:=none}} = yonder_db_pool:request({get_entity_state,W,1,A}),
    {ok,#{x:=12.1,condition:=#{hunger:=11.0}}} = yonder_checkpoints:restore(1,E2,none),
    io:format("PASS economic condition snapshots, old checkpoint rejection, replay and current-state continuation~n").
restored_condition_barrier(C) ->
    {ok,_,[{W,A}]} = epgsql:equery(C,"SELECT e.world_id::text,e.id FROM yonder_entities e JOIN yonder_worlds w ON w.id=e.world_id"
        " WHERE w.name='condition-gameplay' AND e.kind=1",[]),
    {ok,#{entity:=Entity,checkpoint:=none}} = yonder_pg:execute(C,{get_entity_state,W,1,A}),
    {ok,#{x:=12.1,condition:=#{hunger:=11.0}}} = yonder_checkpoints:restore(1,Entity,none).


read_cache() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"read-cache">>,32,32,crypto:hash(sha256,<<"cache">>)}),
    {ok,[A,B]} = yonder_db_pool:request({allocate,item,2}),
    R = entity(A,item,null,<<"first">>),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{A,0,0}],[{put,R}],<<"seed read">>)),
    Q = {get_entity,W,A},
    {waiting,S1} = yonder_reads:request(yonder_reads:new(#{waiters=>2}),Q,one),
    {waiting,S2} = yonder_reads:request(S1,Q,two),
    #{pending:=1,waiters:=2} = yonder_reads:status(S2),
    {error,busy,S2} = yonder_reads:request(S2,Q,three),
    S3 = yonder_reads:invalidate_resource(S2,{entity,W,A}),
    {error,busy,S3} = yonder_reads:request(S3,Q,retry),
    {[{ready,one,{error,invalidated}},{ready,two,{error,invalidated}}],S4} = read_completion(S3),
    #{entries:=0,pending:=0,waiters:=0} = yonder_reads:status(S4),
    {waiting,S5} = yonder_reads:request(S4,Q,current),
    {[{ready,current,{ok,#{revision:=1}=Saved}}],S6} = read_completion(S5),
    {ready,{ok,Saved},S7} = yonder_reads:request(S6,Q,cached),
    Mutation = mutation(W,A,[{A,1,1}],[{put,R#{payload=><<"second">>}}],<<"replace cached">>),
    {ok,_,committed} = yonder_db_pool:request(Mutation),
    {waiting,S8} = yonder_reads:request(yonder_reads:invalidate_mutation(S7,Mutation,#{A=>Saved}),Q,new),
    {[{ready,new,{ok,#{revision:=2,payload:=<<"second">>}}}],S9} = read_completion(S8),
    {waiting,S10} = yonder_reads:request(S9,{get_entity,W,B},lost),
    [Monitor] = maps:keys(maps:get(monitors,S10)),
    {[{ready,lost,{error,unavailable}}],S11} = yonder_reads:handle({'DOWN',Monitor,process,self(),simulated},S10),
    %% A completion arriving after its pool-death notification is discarded.
    {[],S11} = read_completion(S11),
    {waiting,Small} = yonder_reads:request(yonder_reads:new(#{reply_bytes=>10}),Q,oversized),
    {[{ready,oversized,{error,read_size_budget}}],Empty} = read_completion(Small),
    #{entries:=0,pending:=0,waiters:=0} = yonder_reads:status(Empty),
    io:format("PASS read deduplication, waiter budgets, resource invalidation, late replies and response byte admission~n").
read_completion(State) ->
    receive {yonder_db,_,_}=Msg -> yonder_reads:handle(Msg,State)
    after 5000 -> error(read_timeout) end.


object_pages() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"object-pages">>,64,32,crypto:hash(sha256,<<"object pages">>)}),
    {ok,Ids=[A,B|_]} = yonder_db_pool:request({allocate,item,5}),
    Rows = [entity(Id,item,null,binary:copy(<<0>>,1000)) || Id<-Ids],
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{Id,0,0} || Id<-Ids],[{put,R} || R<-Rows],<<"seed pages">>)),
    {ok,Page1=#{revision:=1,rows:=First,next:=Cursor,more:=true}} = yonder_db_pool:request({object_page,W,1,0,0,surface,any,0,128,4096}),
    2 = length(First), true = erlang:external_size(Page1)=<4096,
    {ok,#{revision:=1,rows:=Second,next:=Cursor2,more:=true}} = yonder_db_pool:request({object_page,W,1,0,0,surface,1,Cursor,128,4096}),
    2 = length(Second),
    {ok,#{rows:=[Last],more:=false}} = yonder_db_pool:request({object_page,W,1,0,0,surface,1,Cursor2,128,4096}),
    Ids = [maps:get(id,R) || R<-First++Second++[Last]],
    [AR,BR|_] = Rows,
    {error,revision_conflict} = yonder_db_pool:request(mutation(W,A,[{A,9,1}],[{delete,A}],<<"stale page delete">>)),
    {ok,#{revision:=1}} = yonder_db_pool:request({object_page,W,1,0,0,surface,1,0,128,4096}),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{A,1,1}],[{put,AR#{chunk_x=>1}}],<<"move chunk">>)),
    {error,revision_conflict} = yonder_db_pool:request({object_page,W,1,0,0,surface,1,Cursor,128,4096}),
    {ok,#{revision:=1,rows:=[#{id:=A}],more:=false}} = yonder_db_pool:request({object_page,W,1,1,0,surface,any,0,128,4096}),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,B,[{B,1,1}],[{put,BR#{buried=>true}}],<<"bury page item">>)),
    {ok,#{revision:=3,rows:=[#{id:=B}],more:=false}} = yonder_db_pool:request({object_page,W,1,0,0,buried,any,0,128,4096}),
    %% An invalid write after touching the object revision rolls that revision back.
    {error,_} = yonder_db_pool:request(mutation(W,B,[{B,2,1}],[{put,BR#{buried=>true,owner_epoch=>0}}],<<"invalid page write">>)),
    {ok,#{revision:=3}} = yonder_db_pool:request({object_page,W,1,0,0,buried,3,0,128,4096}),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,A,[{A,2,1}],[{put,AR#{chunk_x=>1,payload=>binary:copy(<<0>>,6000)}}],<<"large description">>)),
    {error,object_size_budget} = yonder_db_pool:request({object_page,W,1,1,0,surface,any,0,128,1024}),
    {ok,Large=#{revision:=2,rows:=[#{id:=A}]}} = yonder_db_pool:request({object_page,W,1,1,0,surface,any,0,128,65536}),
    true = erlang:external_size(Large)=<65536,
    {error,stale_generation} = yonder_db_pool:request({object_page,W,2,1,0,surface,any,0,128,65536}),
    io:format("PASS byte-budgeted object pages, continuation revisions, cross-chunk moves, burial and rollback~n").
restored_object_pages(C) ->
    {ok,_,[{2,2,3}]} = epgsql:equery(C,"SELECT count(*),min(revision),max(revision) FROM yonder_object_chunks"
        " WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='object-pages')",[]).


container_slices() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"container-slices">>,32,32,crypto:hash(sha256,<<"container">>)}),
    {ok,[C,A,B,Nested,Child]} = yonder_db_pool:request({allocate,item,5}),
    Rows = [entity(C,item,null,<<"container">>),entity(A,item,C,binary:copy(<<0>>,1000)),
        entity(B,item,C,binary:copy(<<0>>,1000)),entity(Nested,item,C,binary:copy(<<0>>,1000)),entity(Child,item,Nested,<<"cold child">>)],
    {ok,_,committed} = yonder_db_pool:request(mutation(W,C,[{maps:get(id,R),0,0} || R<-Rows],[{put,R} || R<-Rows],<<"seed nested">>)),
    Query = {container_slice,W,1,C,any,0,128,4096},
    {waiting,S1} = yonder_reads:request(yonder_reads:new(),Query,page),
    {[{ready,page,{ok,#{revision:=1,rows:=Page,next:=Cursor,more:=true}}}],S2} = read_completion(S1),
    [A,B] = [maps:get(id,R) || R<-Page],
    {ok,#{rows:=[#{id:=Nested}],more:=false}} = yonder_db_pool:request({container_slice,W,1,C,1,Cursor,128,4096}),
    {ok,#{rows:=[#{id:=Child}]}} = yonder_db_pool:request({container_slice,W,1,Nested,1,0,128,4096}),
    [CR,AR|_] = Rows,
    Mutation = mutation(W,C,[{C,1,1},{A,1,1}],[{put,AR#{container_id=>null}}],<<"take child">>),
    {ok,_,committed} = yonder_db_pool:request(Mutation),
    {error,revision_conflict} = yonder_db_pool:request({container_slice,W,1,C,1,Cursor,128,4096}),
    {waiting,S3} = yonder_reads:request(yonder_reads:invalidate_mutation(S2,Mutation,#{C=>CR,A=>AR}),Query,new_page),
    {[{ready,new_page,{ok,#{revision:=2,rows:=Current,more:=false}}}],S4} = read_completion(S3),
    [B,Nested] = [maps:get(id,R) || R<-Current],
    %% Missing former locations on replay invalidate all bounded cached state.
    S5 = yonder_reads:invalidate_mutation(S4,Mutation,#{}),
    #{entries:=0} = yonder_reads:status(S5),
    io:format("PASS byte-budgeted container pages, cold descendants, stale continuations and automatic footprint invalidation~n").


bulk_checkpoints() ->
    {ok,W} = yonder_db_pool:request({create_world,<<"bulk-checkpoints">>,32,32,crypto:hash(sha256,<<"bulk">>)}),
    {ok,Ids} = yonder_db_pool:request({allocate,item,8}),
    {ok,_,committed} = yonder_db_pool:request(mutation(W,hd(Ids),[{I,0,0} || I<-Ids],
        [{put,entity(I,item,null,<<"checkpoint fixture">>)} || I<-Ids],<<"seed bulk">>)),
    Batch = [#{id=>I,owner_epoch=>1,entity_revision=>1,sequence=>1,payload=>integer_to_binary(I)} || I<-Ids],
    Bad = (lists:last(Batch))#{owner_epoch=>2},
    {error,stale_owner} = yonder_db_pool:request({checkpoint,W,1,[Bad|lists:droplast(Batch)]}),
    lists:foreach(fun(I)->not_found=yonder_db_pool:request({get_checkpoint,W,I}) end,Ids),
    ok = yonder_db_pool:request({checkpoint,W,1,lists:reverse(Batch)}),
    lists:foreach(fun(#{id:=I,payload:=Body}) ->
        {ok,#{sequence:=1,payload:=Body}}=yonder_db_pool:request({get_checkpoint,W,I})
    end,Batch),
    ok = yonder_db_pool:request({checkpoint,W,1,[R#{sequence=>0,payload=><<"old">>} || R<-Batch]}),
    {ok,#{sequence:=1}} = yonder_db_pool:request({get_checkpoint,W,hd(Ids)}),
    {error,_} = yonder_db_pool:request({checkpoint,W,1,[hd(Batch),hd(Batch)]}),
    io:format("PASS bulk checkpoint arrays: mixed-owner rollback, ordering, stale sequence rejection and duplicate admission~n").

live_postgres(C,Connection) ->
    Directory=filename:join(os:getenv("TMPDIR","/tmp"),"yonder-live-pg-"++binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(8)))),
    ok=file:make_dir(Directory), Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,64)]),
    ok=yonder_map:save(Path,#{width=>64,height=>32,spawn=>{10.1,10.1,0.0},corners=>Corners}),
    {ok,W,_}=yonder_world_admin:prepare(C,<<"live-runtime">>,Path),
    ok=yonder_world_admin:publish(C,W),
    application:set_env(yonder,postgres,#{connection=>Connection,size=>2,queue_limit=>8}),
    application:set_env(yonder,world_name,<<"live-runtime">>),
    application:set_env(yonder,map_file,filename:join(Directory,"missing-map-must-not-be-loaded.ymap")),
    application:set_env(yonder,port,0),
    {ok,_}=application:ensure_all_started(yonder),
    try
        false=lists:keymember(mnesia,1,application:which_applications()),
        {S,Id}=live_login(),
        player=yonder_identity:kind(Id),
        #{registered:=1}=gen_server:call(yonder_world,checkpoint_status),
        BeforeSequence=case yonder_pg:execute(C,{get_checkpoint,W,Id}) of {ok,#{sequence:=BSeq}}->BSeq; not_found->0 end,
        ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,1,0.8,0,0})),
        <<130:16/little,_/binary>>=live_frame_type(S,130),
        await_live_checkpoint(C,W,Id,BeforeSequence,erlang:monotonic_time(millisecond)+6000),
        {ok,Tool}=yonder_world:give(<<"liveplayer">>,hatchet,40.0,1.2),
        ToolId=maps:get(id,Tool),item=yonder_identity:kind(ToolId),
        ok=live_select(C,W,Id,ToolId),
        ok=gen_tcp:send(S,yonder_proto:encode_client(drop_selected)),
        <<109:16/little,_/binary>> = live_take(S,ToolId),
        {ok,#{container_id:=Id}}=yonder_pg:execute(C,{get_entity,W,ToolId}),
        live_economy(C,W,Id),
        {ok,_,[{PreviousRuntime}]}=epgsql:equery(C,"SELECT runtime_epoch FROM yonder_worlds WHERE id=$1",[W]),
        {ok,SavedCheckpoint}=yonder_pg:execute(C,{get_checkpoint,W,Id}),
        PreviousOwner=whereis(yonder_world),exit(whereis(yonder_router),kill),
        wait_restarted(PreviousOwner,500),
        StaleCP=SavedCheckpoint#{id=>Id,sequence=>maps:get(sequence,SavedCheckpoint)+1000},
        {error,stale_runtime}=yonder_pg:execute(C,{runtime,PreviousRuntime,{checkpoint,W,1,[StaleCP]}}),
        gen_tcp:close(S),
        {S2,Id}=live_login(),
        {ok,#{entity:=#{id:=Id},checkpoint:=_}}=yonder_pg:execute(C,{get_entity_state,W,1,Id}),
        ok=live_select(C,W,Id,ToolId),
        ok=gen_tcp:send(S2,yonder_proto:encode_client(drop_selected)),
        <<108:16/little,ToolId:64/little,_/binary>>=live_frame_type(S2,108),
        {ok,#{container_id:=null}}=yonder_pg:execute(C,{get_entity,W,ToolId}),
        live_nested_death(C,W,Id,S2),
        live_join_rejection(C,W),
        false=lists:keymember(mnesia,1,application:which_applications()),
        io:format("PASS live PostgreSQL startup, TCP authentication, stable identity, item transfer and world restart without Mnesia~n")
    after
        application:stop(yonder),
        application:unset_env(yonder,postgres),
        application:unset_env(yonder,world_name)
    end.
live_login() ->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
        yonder_proto:encode_client({login,<<"liveplayer">>,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=live_frame_type(S,101),
    <<126:16/little,_/binary>>=live_frame_type(S,126), {S,Id}.
live_select(C,W,Id,ItemId) ->
    {ok,Row}=yonder_pg:execute(C,{get_entity,W,Id}),
    #{inventory_order:=Order}=binary_to_term(maps:get(payload,Row),[safe]),
    true=lists:member(ItemId,Order),
    Index=length(lists:takewhile(fun(I)->I=/=ItemId end,Order)),
    {ok,_}=yonder_world:select_item(Id,Index),ok.
live_take(S,ToolId) ->
    <<108:16/little,ToolId:64/little,_/binary>>=live_frame_type(S,108),
    ok=gen_tcp:send(S,yonder_proto:encode_client({context_act,5,{4,0,0,0,ToolId}})),
    live_frame_type(S,109).
live_frame_type(S,Type) ->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),
    {ok,Body}=gen_tcp:recv(S,N,5000),
    case Body of
        <<Type:16/little,_/binary>> -> Body;
        <<114:16/little,Rest/binary>> -> error({unexpected_live_error,Rest});
        _ -> live_frame_type(S,Type)
    end.

await_live_checkpoint(C,W,Id,Previous,Deadline) ->
    case yonder_pg:execute(C,{get_checkpoint,W,Id}) of
        {ok,#{sequence:=Sequence,payload:=Body}} when Sequence>Previous ->
            #{yaw:=Yaw}=binary_to_term(Body,[safe]),true=abs(Yaw-0.8)<0.001,
            io:format("PASS live staggered asynchronous pose checkpoint~n");
        _ ->
            true=erlang:monotonic_time(millisecond)<Deadline,
            receive after 50 -> await_live_checkpoint(C,W,Id,Previous,Deadline) end
    end.

live_economy(C,W,Id) ->
    U = <<"liveplayer">>,
    {ok,Dirt}=yonder_world:give(U,dirt,40.0,45.0),
    {ok,Shovel}=yonder_world:give(U,shovel,40.0,1.2),
    [{ok,_}=yonder_world:give(U,stick,40.0,0.3) || _<-lists:seq(1,5)],
    ok=live_select(C,W,Id,maps:get(id,Dirt)),
    live_conflict(C,W,Id,{drop,Id}),
    {ok,_}=yonder_world:drop_selected(Id),
    82=live_height(C,W,10,10),
    live_conflict(C,W,Id,{craft,Id}),
    {ok,_}=yonder_world:craft_wall(Id),
    {ok,#{entity:=P1}}=yonder_pg:execute(C,{get_entity_state,W,1,Id}),
    #{inventory_order:=Order}=binary_to_term(maps:get(payload,P1),[safe]),
    Types=[begin {ok,R}=yonder_pg:execute(C,{get_entity,W,I}),
        #{item:=#{type:=T}}=binary_to_term(maps:get(payload,R),[safe]),T end || I<-Order],
    false=lists:member(stick,Types),true=lists:member(wooden_wall,Types),
    ok=live_select(C,W,Id,maps:get(id,Shovel)),
    {ok,_}=yonder_world:dig(Id),live_complete(Id,1),
    81=live_height(C,W,10,10),
    {ok,_}=yonder_world:context_act(Id,4,{1,11,10,0,0}),live_complete(Id,2),
    {ok,#{until_ms:=Until}}=yonder_pg:execute(C,{get_cooldown,W,forage,11,10}),
    true=Until>erlang:system_time(millisecond),
    {ok,Food}=yonder_world:give(U,blackberry,40.0,0.1),FoodId=maps:get(id,Food),
    ok=yonder_world:set_condition(U,hunger,80.0),
    {ok,_}=yonder_world:context_act(Id,10,{6,0,0,0,FoodId}),live_complete(Id,3),
    {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,FoodId}),
    {ok,#{entity:=AfterEat,checkpoint:=CP}}=yonder_pg:execute(C,{get_entity_state,W,1,Id}),
    {ok,#{condition:=Condition}}=yonder_checkpoints:restore(1,AfterEat,CP),
    true=maps:get(hunger,Condition)<80.0,
    io:format("PASS live PostgreSQL fill/craft rollback, digging, forage reservation/reward and consumption~n").
live_conflict(C,W,Id,Command) ->
    {ok,#{revision:=Revision}}=yonder_pg:execute(C,{get_entity,W,Id}),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET revision=revision+1 WHERE world_id=$1 AND id=$2",[W,Id]),
    try {error,_}=gen_server:call(yonder_world,Command),ok
    after {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET revision=$3 WHERE world_id=$1 AND id=$2",[W,Id,Revision]) end.

live_complete(Id,Sequence) ->
    sys:replace_state(yonder_world,fun(State) ->
        {noreply,Next}=yonder_world:handle_info({action_complete,Id,Sequence},State),Next
    end),await_live_commits(300).
await_live_commits(0) -> error(live_commit_timeout);
await_live_commits(Left) ->
    case gen_server:call(yonder_world,commit_status) of
        #{pending:=0}->ok;
        _->receive after 10->await_live_commits(Left-1) end
    end.
live_height(C,W,X,Y) ->
    {ok,#{snapshot:=Bin,overlays:=Overlay}}=yonder_pg:execute(C,{get_chunk,W,0,0}),
    I=Y*32+X,
    Value=case lists:keyfind(I,1,Overlay) of false->binary:part(Bin,I*9,9); {I,_,B}->B end,
    <<H:32/little-signed,_/binary>>=Value,H.

live_nested_death(C,W,Id,Socket) ->
    User = <<"liveplayer">>,
    {ok,#{owner_epoch:=BeforeDeath}}=yonder_pg:execute(C,{get_entity,W,Id}),
    dead=yonder_world:kill(User),
    {ok,[]}=gen_server:call(yonder_router:player(Id),{respawn,Id}),
    await_live_commits(300),
    [First]=live_corpses(C,W),
    {ok,_}=yonder_world:context_act(Id,5,{4,0,0,0,First}),
    dead=yonder_world:kill(User),
    {ok,[]}=gen_server:call(yonder_router:player(Id),{respawn,Id}),
    await_live_commits(300),
    [Second]=live_corpses(C,W),true=First=/=Second,
    {ok,#{container_id:=Second}}=yonder_pg:execute(C,{get_entity,W,First}),
    {ok,#{owner_epoch:=AfterDeaths}}=yonder_pg:execute(C,{get_entity,W,Id}),true=AfterDeaths=:=BeforeDeath+2,
    ok=supervisor:terminate_child(yonder_sup,yonder_world),
    {ok,_}=supervisor:restart_child(yonder_sup,yonder_world),gen_tcp:close(Socket),
    {NewSocket,Id}=live_login(),await_live_commits(300),
    {ok,_}=yonder_world:context_act(Id,6,{4,0,0,0,Second}),
    {ok,_}=yonder_world:context_act(Id,5,{9,0,0,0,First}),
    {ok,_}=yonder_world:context_act(Id,6,{6,0,0,0,First}),
    {ok,Container}=yonder_pg:execute(C,{get_entity,W,First}),
    {ok,Children}=yonder_pg:execute(C,{container_page,W,First,maps:get(revision,Container),0,64}),
    [Shovel]=[maps:get(id,R) || R<-Children,
        maps:get(type,maps:get(item,binary_to_term(maps:get(payload,R),[safe])))=:=shovel],
    {ok,_}=yonder_world:context_act(Id,5,{9,0,0,0,Shovel}),
    {ok,#{container_id:=Id}}=yonder_pg:execute(C,{get_entity,W,Shovel}),
    {ok,_}=yonder_world:select_item(Id,1),
    {ok,_}=yonder_world:context_act(Id,12,{4,0,0,0,Second}),live_complete(Id,1),
    {ok,#{buried:=true}}=yonder_pg:execute(C,{get_entity,W,Second}),
    {ok,_}=yonder_world:dig(Id),live_complete(Id,2),
    {ok,#{buried:=false,deleted:=false}}=yonder_pg:execute(C,{get_entity,W,Second}),
    gen_tcp:close(NewSocket),
    io:format("PASS live PostgreSQL death epochs, nested inventory recovery, container withdrawals, burial and unearthing~n").
live_corpses(C,W) ->
    {ok,Rows}=yonder_pg:execute(C,{entity_page,W,0,0,0,128}),
    [maps:get(id,R) || #{kind:=item}=R<-Rows,
        maps:get(type,maps:get(item,binary_to_term(maps:get(payload,R),[safe])))=:=corpse].

live_join_rejection(C,W) ->
    User = <<"join_failure">>,P=yonder_player:new(User,{10.1,10.1}),
    {ok,created}=yonder_pg:execute(C,{create_account,User,<<0:128>>,<<0:256>>}),
    {ok,[Id]}=yonder_pg:execute(C,{allocate,player,1}),
    Row=entity(Id,player,null,yonder_transfer_pg:player_snapshot_payload(P)),
    {ok,Id,created}=yonder_pg:execute(C,{create_player_identity,W,1,User,Row}),
    _=epgsql:squery(C,"CREATE FUNCTION reject_join_checkpoint() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN "
        "IF NEW.id="++integer_to_list(Id)++" THEN RAISE EXCEPTION 'fixture rejects join recovery'; END IF; RETURN NEW; END $$"),
    _=epgsql:squery(C,"CREATE TRIGGER reject_join_checkpoint BEFORE UPDATE ON yonder_entities"
        " FOR EACH ROW EXECUTE FUNCTION reject_join_checkpoint()"),
    World=whereis(yonder_world),Parent=self(),Ref=make_ref(),
    spawn(fun()->Parent!{Ref,yonder_world:join(Parent,User)} end),
    try
        receive {Ref,_}->error(premature_recovery_success) after 200->ok end,
        World=whereis(yonder_world),
        {ok,[{probe_reply,4321}]}=gen_server:call(yonder_world,{probe,4321})
    after
        _=epgsql:squery(C,"DROP TRIGGER reject_join_checkpoint ON yonder_entities"),
        _=epgsql:squery(C,"DROP FUNCTION reject_join_checkpoint()")
    end,
    receive {Ref,{ok,Id,_,_,_,_,_,_}}->ok after 3000->error(recovery_retry_timeout) end,
    yonder_world:leave(Id),_=gen_server:call(yonder_world,motion_handle),await_live_commits(300),
    io:format("PASS failed recovery commit withholds join; exact retry succeeds without restarting other players~n").
restored_live(C) ->
    {ok,_,[{W,Epoch}]}=epgsql:equery(C,"SELECT id::text,runtime_epoch FROM yonder_worlds WHERE name='live-runtime' AND active",[]),
    true=Epoch>=2,
    {ok,Id}=yonder_pg:execute(C,{get_player_identity,W,1,<<"liveplayer">>}),
    {ok,#{entity:=#{owner_epoch:=5,payload:=Payload},checkpoint:=_}}=yonder_pg:execute(C,{get_entity_state,W,1,Id}),
    #{inventory_order:=Order}=binary_to_term(Payload,[safe]),true=length(Order)>=2,
    [First|_]=Order,{ok,#{payload:=ContainerBody,container_id:=Id}}=yonder_pg:execute(C,{get_entity,W,First}),
    #{contents_order:=ChildOrder}=binary_to_term(ContainerBody,[safe]),
    true=length(ChildOrder)>=1,
    [begin {ok,#{container_id:=First,deleted:=false}}=yonder_pg:execute(C,{get_entity,W,Child}) end || Child<-ChildOrder],
    {ok,Roots}=yonder_pg:execute(C,{entity_page,W,0,0,0,128}),
    1=length([ok || #{kind:=item,payload:=B}<-Roots,maps:get(type,maps:get(item,binary_to_term(B,[safe])))=:=corpse]),
    io:format("PASS backup restores live terrain/items, life epoch and ordered nested inventories~n").

wait_restarted(_,0)->error(runtime_restart_timeout);
wait_restarted(Old,N)->case whereis(yonder_world) of
    P when is_pid(P),P=/=Old->ok; _->timer:sleep(10),wait_restarted(Old,N-1) end.

apparel_commits() ->
    {ok,W}=yonder_db_pool:request({create_world,<<"apparel-gameplay">>,32,32,crypto:hash(sha256,<<"apparel">>)}),
    {ok,[A]}=yonder_db_pool:request({allocate,player,1}),
    {ok,Ids}=yonder_db_pool:request({allocate,item,9}),[HideId,BarkId,WaterId,BucketId,VatId,RackId,GloveId,WetId,LeatherId]=Ids,
    Now=4102444800000,
    Make=fun(Id,T,Kg)->(yonder_item:new(Id,T,80.0,Kg))#{last_decay_ms=>Now} end,
    Hide=Make(HideId,scraped_hide,1.0),Bark=Make(BarkId,tanning_bark,0.2),Water=Make(WaterId,water,1.0),
    Bucket=(Make(BucketId,barrel,3.0))#{contents=>[Water]},Glove=Make(GloveId,plate_left_hand,0.84),
    Ground=fun(Id,T)->(Make(Id,T,8.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5} end,
    Vat=Ground(VatId,tanning_vat),Rack=Ground(RackId,drying_rack),
    Base=yonder_player:new(<<"tanner">>,{10.5,10.5}),
    P=Base#{id=>1,entity_id=>A,owner_epoch=>1,inventory=>[Hide,Bark,Bucket,Glove],selected=>0,
        strength_effort=>123.75,skills=>(maps:get(skills,Base))#{leatherworking=>100.0}},
    Rows=[entity(A,player,null,yonder_transfer_pg:player_snapshot_payload(P))|
        [entity(maps:get(id,I),item,Parent,yonder_transfer_pg:item_payload(I))||{I,Parent}<-[{Hide,A},{Bark,A},{Bucket,A},{Water,BucketId},{Glove,A},{Vat,null},{Rack,null}]]],
    {ok,_,committed}=yonder_db_pool:request(mutation(W,A,[{maps:get(id,R),0,0}||R<-Rows],[{put,R}||R<-Rows],<<"seed apparel">>)),
    Read=fun()->maps:from_list([case yonder_db_pool:request({get_entity,W,Id}) of {ok,R}->{Id,R};not_found->{Id,absent} end||Id<-[A|Ids]]) end,
    Commit=fun(Plan)->
        {ok,Request}=yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Read(),#{}),
        {ok,Receipt,committed}=yonder_db_pool:request(Request),
        {ok,Receipt,replayed}=yonder_db_pool:request(Request),
        {error,revision_conflict}=yonder_db_pool:request(setelement(4,Request,uuid())),
        maps:get(player,Plan)
    end,
    {ok,Equipped}=yonder_equipment:equip(P,left_hand,GloveId),
    P1=Commit(yonder_economy:plan(P,Equipped,[])),
    {Trained,100.0}=yonder_strength:training(P1,Now),
    P2=Commit(yonder_economy:plan(P1,Trained,[])),
    {ok,#{entity:=PlayerRow,checkpoint:=none}}=yonder_db_pool:request({get_entity_state,W,1,A}),
    {ok,#{strength_effort:=23.75}}=yonder_checkpoints:restore(1,PlayerRow,none),
    World=#{width=>32,height=>32,items=>#{VatId=>Vat,RackId=>Rack}},
    {ok,Tan}=yonder_apparel:plan(World,P2,1101,{item,VatId},Now,fun()->WetId end,success),
    P3=Commit(Tan),
    %% Reload the persisted station, rather than retaining the planned batch.
    {ok,#{payload:=StoredVat}}=yonder_db_pool:request({get_entity,W,VatId}),
    #{item:=VatBody}=binary_to_term(StoredVat,[safe]),Stored=VatBody#{id=>VatId,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    #{due:=Due,quality:=Quality}=maps:get(apparel_batch,Stored),true=Due=:=Now+6*3600000,
    Ready=yonder_apparel:evolve(Stored,Due),true=maps:get(quality,maps:get(apparel_batch,Ready))=:=Quality,
    {ok,Collect}=yonder_apparel:plan(World#{items=>#{VatId=>Stored}},P3,1102,{item,VatId},Due,fun()->WetId end,success),
    P4=Commit(Collect),[{put,Empty}]=maps:get(ground,Collect),
    {error,_}=yonder_apparel:plan(World#{items=>#{VatId=>Empty}},P4,1102,{item,VatId},Due,fun()->WetId end,success),
    Index=length(lists:takewhile(fun(I)->maps:get(id,I)=/=WetId end,maps:get(inventory,P4))),
    %% Selection itself is ephemeral; persist it with the drying transaction.
    {ok,Dry}=yonder_apparel:plan(World,P4#{selected=>Index},1103,{item,RackId},Due,fun()->LeatherId end,success),
    DryPlan=Dry#{before=>P4},P5=Commit(DryPlan),[{put,Drying}]=maps:get(ground,Dry),
    DoneAt=Due+2*3600000,
    {ok,Done}=yonder_apparel:plan(World#{items=>#{RackId=>Drying}},P5,1102,{item,RackId},DoneAt,fun()->LeatherId end,success),
    P6=Commit(Done),{ok,Leather}=yonder_player:item_by_id(P6,LeatherId),leather_sheet=maps:get(type,Leather),
    true=maps:get(quality,Leather)=<Quality,
    io:format("PASS durable equipment, Strength checkpoint, six-hour tanning and two-hour drying, stale attempts and exactly-once products~n").

restored_apparel(C)->
    {ok,_,[{Payload}]}=epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='apparel-gameplay') AND kind=1",[]),
    #{equipment:=#{left_hand:=Glove},skills:=#{strength:=Strength},life_state:=#{strength_effort:=23.75}}=binary_to_term(Payload),
    true=Glove>0,true=Strength>1,
    {ok,_,Items}=epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='apparel-gameplay') AND kind=2 AND NOT deleted",[]),
    Bodies=[B||{Data}<-Items,#{item:=B}<-[binary_to_term(Data)]],
    [_]=[B||#{type:=leather_sheet}=B<-Bodies],[]= [B||#{type:=wet_leather}=B<-Bodies],
    false=lists:any(fun(B)->maps:is_key(apparel_batch,B) end,Bodies).
