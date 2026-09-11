#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Exercise the production request against enough unrelated entities to expose
%% a missing partial-index predicate. No wall-clock threshold or forced plan.
main([]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),
    {ok,_}=application:ensure_all_started(epgsql),
    Connection=yonder_db_config:connection(),
    "yonder_test"=maps:get(username,Connection),
    {ok,C}=epgsql:connect(Connection),
    try
        ok=yonder_pg:migrate(C),
        {ok,W}=yonder_pg:execute(C,{create_world,<<"overview">>,512,512,crypto:hash(sha256,<<"overview">>)}),
        Snapshot=binary:copy(<<40:32/little-signed,0,20:32/little-signed>>,1024),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",[W,Snapshot]),
        Tree=#{id=>yonder_identity:entity(tree,1),type=>0,stage=>2,tile_x=>1,tile_y=>1,
            ox=>0.5,oy=>0.5,yaw=>0,scale=>128,planted_ms=>0,quality=>40.0,damage=>0},
        Payload=term_to_binary(Tree,[deterministic]),
        {ok,65536}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
            " SELECT $1,(4::bigint<<56)+n,4,1,1,8+(n%8),8+((n/8)%8),$2 FROM generate_series(1,65536) n",[W,Payload]),
        {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET region_x=0,region_y=0,chunk_x=0,chunk_y=0 WHERE world_id=$1 AND id=$2",[W,maps:get(id,Tree)]),
        {ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_entities"),
        stats_flush(C),
        Before=scans(C),
        {ok,#{trees:=[Tree]}}=yonder_pg:execute(C,{chunk_overview,W,1,0,0}),
        stats_flush(C),
        After=scans(C),
        true=After=:=Before,
        %% Tombstones disappear; dense chunks still fail before loading bodies.
        {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=true WHERE world_id=$1 AND id=$2",[W,maps:get(id,Tree)]),
        {ok,#{trees:=[]}}=yonder_pg:execute(C,{chunk_overview,W,1,0,0}),
        {ok,4097}=epgsql:equery(C,"UPDATE yonder_entities SET region_x=0,region_y=0,chunk_x=0,chunk_y=0 WHERE world_id=$1 AND id BETWEEN (4::bigint<<56)+2 AND (4::bigint<<56)+4098",[W]),
        {error,overview_budget}=yonder_pg:execute(C,{chunk_overview,W,1,0,0}),
        {ok,4097}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=true WHERE world_id=$1 AND chunk_x=0 AND chunk_y=0 AND NOT deleted",[W]),
        {ok,33}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=false,payload=$2 WHERE world_id=$1 AND id BETWEEN (4::bigint<<56)+2 AND (4::bigint<<56)+34",[W,binary:copy(<<0>>,32768)]),
        {error,overview_budget}=yonder_pg:execute(C,{chunk_overview,W,1,0,0}),
        io:format("PASS overview uses chunk index with 65536 entities, omits tombstones and enforces density budget~n")
    after epgsql:close(C) end.

stats_flush(C)->
    {ok,_,_}=epgsql:squery(C,"SELECT pg_stat_force_next_flush()"),
    {ok,_,_}=epgsql:squery(C,"SELECT pg_stat_clear_snapshot()"),ok.
scans(C)->
    {ok,_,[{N}]}=epgsql:squery(C,"SELECT seq_scan FROM pg_stat_user_tables WHERE relname='yonder_entities'"),N.
