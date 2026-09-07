#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Port]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),
    {ok,_} = application:ensure_all_started(epgsql),
    Connection = #{host=>"127.0.0.1",port=>list_to_integer(Port),username=>"yonder_test",database=>"postgres"},
    {ok,C} = epgsql:connect(Connection),
    {error,schema_missing} = yonder_pg:ready(C),
    ok = yonder_pg:migrate(C),
    ok = yonder_pg:migrate(C),
    ok = yonder_pg:ready(C),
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
        gen_server:stop(whereis(yonder_db_pool)),
        io:format("PASS migrations, bounded admission, retry deduplication, revisions, owner/generation fences, checkpoints, containment, interrupted transactions and pool recovery~n")
    after
        case whereis(yonder_db_pool) of undefined -> ok; Current -> gen_server:stop(Current) end,
        epgsql:close(C)
    end;
main([Port,"verify",Database]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,_} = application:ensure_all_started(epgsql),
    {ok,C} = epgsql:connect(#{host=>"127.0.0.1",port=>list_to_integer(Port),username=>"yonder_test",database=>Database}),
    {ok,_,[{3}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=(SELECT id FROM yonder_worlds WHERE name='integration')",[]),
    {ok,_,[{3}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_operations WHERE result IS NOT NULL AND world_id=(SELECT id FROM yonder_worlds WHERE name='integration')",[]),
    {ok,_,[{0}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_operations WHERE result IS NULL",[]),
    {ok,_,[{<<"pose-10">>}]} = epgsql:equery(C,"SELECT payload FROM yonder_checkpoints",[]),
    {ok,#{revision:=4,snapshot_revision:=3,overlays:=[{128,4,<<50:16/little-signed,1,0:16/little-signed>>}]}} =
        yonder_pg:execute(C,{get_chunk,terrain_world(C),0,0}),
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT count(*) FROM yonder_entities item JOIN yonder_entities player"
        " ON player.world_id=item.world_id AND player.id=item.container_id"
        " WHERE player.kind=1 AND item.kind=2 AND item.world_id=(SELECT id FROM yonder_worlds WHERE name='transfer-gameplay')",[]),
    restored_economy(C),
    epgsql:close(C),
    io:format("PASS restored identities, operation outcomes, economic plans and checkpoints~n");
main(_) -> error({usage,"PORT (isolated test database only)"}).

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
    Original = binary:copy(<<10:16/little-signed,0,0:16/little-signed>>,1089),
    {ok,1} = epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",[W,Original]),
    {ok,[I]} = yonder_db_pool:request({allocate,item,1}),
    Item = entity(I,item,null,<<"soil">>),
    Edits = [{N,<<20:16/little-signed,1,0:16/little-signed>>} || N<-lists:seq(0,127)],
    Dig = mutation(W,I,[{I,0,0}],[{put,Item},{terrain,0,0,1,Edits}],<<"dug">>),
    {ok,<<"dug">>,committed} = yonder_db_pool:request(Dig),
    {ok,#{revision:=2,snapshot_revision:=1,needs_consolidation:=true,overlays:=Overlay}} = yonder_db_pool:request({get_chunk,W,0,0}),
    128 = length(Overlay),
    %% A stale terrain revision rolls back a simultaneous inventory mutation.
    Bad = mutation(W,I,[{I,1,1}],[{put,Item#{payload=><<"must roll back">>}},{terrain,0,0,1,Edits}],<<"bad">>),
    {error,revision_conflict} = yonder_db_pool:request(Bad),
    {ok,#{revision:=1,payload:=<<"soil">>}} = yonder_db_pool:request({get_entity,W,I}),
    {ok,2} = yonder_db_pool:request({consolidate_chunk,W,1,0,0,2}),
    {ok,#{revision:=2,snapshot_revision:=2,overlays:=[],snapshot:=Packed}} = yonder_db_pool:request({get_chunk,W,0,0}),
    <<20:16/little-signed,1,0:16/little-signed>> = binary:part(Packed,127*5,5),
    <<10:16/little-signed,0,0:16/little-signed>> = binary:part(Packed,128*5,5),
    {ok,<<"dug">>,replayed} = yonder_db_pool:request(Dig),
    A = mutation(W,I,[],[{terrain,0,0,2,[{0,<<30:16/little-signed,1,0:16/little-signed>>}]}],<<"a">>),
    B = mutation(W,I,[],[{terrain,0,0,2,[{0,<<40:16/little-signed,1,0:16/little-signed>>}]}],<<"b">>),
    {ok,_,RA} = yonder_db_pool:submit(A), {ok,_,RB} = yonder_db_pool:submit(B),
    Results = [await(RA),await(RB)],
    1 = length([ok || {ok,_,committed}<-Results]),
    1 = length([ok || {error,revision_conflict}<-Results]),
    {error,revision_conflict} = yonder_db_pool:request({consolidate_chunk,W,1,0,0,2}),
    {ok,3} = yonder_db_pool:request({consolidate_chunk,W,1,0,0,3}),
    After = mutation(W,I,[],[{terrain,0,0,3,[{128,<<50:16/little-signed,1,0:16/little-signed>>}]}],<<"after">>),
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
    _ = epgsql:squery(C,"CREATE TRIGGER test_creation_gate BEFORE INSERT ON yonder_entities"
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
        epgsql:squery(C,"DROP TRIGGER test_creation_gate ON yonder_entities"),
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
    {ok,Drop} = yonder_transfer:drop(Player,I,{10,10,0.5,0.5}),
    {ok,DropRequest} = yonder_transfer_pg:request(W,1,uuid(),crypto:hash(sha256,<<"drop command">>),Drop,transfer_rows(W,[P,I])),
    Gate0 = yonder_commits:new(#{limit=>2}),
    _ = epgsql:squery(C,"CREATE FUNCTION test_commit_gate() RETURNS trigger LANGUAGE plpgsql AS $$"
        " BEGIN PERFORM pg_advisory_xact_lock(894032720); RETURN NEW; END $$"),
    _ = epgsql:squery(C,"CREATE TRIGGER test_commit_gate BEFORE UPDATE ON yonder_entities"
        " FOR EACH ROW EXECUTE FUNCTION test_commit_gate()"),
    {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_lock(894032720)",[]),
    {ok,Token,Gate1} = yonder_commits:submit(Gate0,DropRequest,Drop,session_cookie),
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
    Packed = binary:copy(<<80:16/little-signed,0,20:16/little-signed>>,33*33),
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
        [{terrain,1,0,1,[{0,<<82:16/little-signed,1,20:16/little-signed>>}]}],<<"other edit">>)),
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
    {396,3,<<81:16/little-signed,1,20:16/little-signed>>} = lists:keyfind(396,1,Overlay),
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
    {396,3,<<81:16/little-signed,1,20:16/little-signed>>} = lists:keyfind(396,1,Overlay).
