#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{80,dirt,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    File=filename:join(Directory,"dormancy.ymap"),
    ok=yonder_map:save(File,#{width=>64,height=>64,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(File),{C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    %% Keep actual terrain small; remote rows model a large visited world.
    {ok,1}=epgsql:equery(C,"UPDATE yonder_worlds SET width=32000,height=32000 WHERE id=$1",[W]),
    Active=fixture_pg:next_item_id(),
    Item=(yonder_item:new(Active,watchtower,80.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,fixed=>true,last_decay_ms=>Now},
    ok=fixture_pg:save_ground_item(Item),Tower=tower(Active,10,10,Now),
    ok=tx(C,fun()->yonder_civic_pg:save(C,W,Tower) end),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_lifecycle_jobs(world_id,entity_id,kind,due_at,revision,payload)"
        " VALUES($1,$2,20,clock_timestamp()-interval '1 second',1,$3)"
        " ON CONFLICT(world_id,entity_id,kind) DO UPDATE SET due_at=EXCLUDED.due_at",[W,Active,<<>>]),
    seed_dormant(C,W,Now,10000),
    {ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_entities"),
    {ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_civic_records"),
    {ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_lifecycle_jobs"),Before=remote_state(C,W),
    {ok,[]}=yonder_simulation_interest:with_scope(W,[],fun()->yonder_pg:execute(C,{expansion_due,<<"fixture">>}) end),
    {ok,[{0,0,0,0,Active}]}=yonder_simulation_interest:with_scope(W,[{0,0}],fun()->yonder_pg:execute(C,{expansion_due,<<"fixture">>}) end),
    %% Global law deadlines run with no interest; physical clocks stay intact.
    Court=#{kind=>court,id=>Active,parent=>0,lawkeeper=>0,ballots=>#{},case_type=>pardon_player,
        eligible=>[],required=>1,status=>open,due=>Now-1},
    ok=tx(C,fun()->yonder_civic_pg:save(C,W,Court) end),
    ok=work(C,W,Now,[]),#{status:=failed}=yonder_civic_pg:get(C,W,court,Active),
    Tower=yonder_civic_pg:get(C,W,tower,Active),Before=remote_state(C,W),
    %% Ten thousand older dormant heads do not block this active tower.
    ok=work(C,W,Now,[{0,0}]),#{due:=Due}=yonder_civic_pg:get(C,W,tower,Active),true=Due>Now,
    Before=remote_state(C,W),
    %% Moving the scope wakes one remote site without rewriting its neighbors.
    ColdId=yonder_identity:entity(item,1000001),ColdBefore=yonder_civic_pg:get(C,W,tower,ColdId),
    {CX,CY}={maps:get(x,ColdBefore) div 32,maps:get(y,ColdBefore) div 32},
    ok=work(C,W,Now,[{CX,CY}]),#{due:=ColdDue}=yonder_civic_pg:get(C,W,tower,ColdId),true=ColdDue>Now,
    deleted_guard_cleanup(C,W,Tower,Now),
    io:format("PASS physical dormancy: 10000 older dormant jobs unchanged, active jobs resume, global court closes~n"),
    fixture_pg:close().

tower(Id,X,Y,Now)->#{kind=>tower,id=>Id,parent=>0,x=>X,y=>Y,radius=>40,quality=>40.0,health=>100.0,
    active=>true,outlaw=>false,guards=>[],created=>Now,repaired=>Now,guard_due=>Now+60000,due=>Now-1}.
work(C,W,Now,Keys)->yonder_simulation_interest:with_scope(W,Keys,fun()->tx(C,fun()->yonder_civic_pg:work(C,W,1,Now) end) end).
tx(C,F)->epgsql:with_transaction(C,fun(_)->F() end,#{ensure_committed=>true,reraise=>true}).
deleted_guard_cleanup(C,W,Tower,Now)->
    Guard=tx(C,fun()->yonder_civic_guard_pg:spawn_guard(C,W,Tower,1,Now) end),
    D=#{kind=>deployment,id=>Guard,parent=>maps:get(id,Tower),target_kind=>tower,
        x=>maps:get(x,Tower),y=>maps:get(y,Tower),phase=>outbound,due=>Now-1},
    ok=tx(C,fun()->yonder_civic_pg:save(C,W,D) end),
    [{Row,_}]=yonder_civic_guard_pg:entities(C,W,[Guard]),
    ok=tx(C,fun()->yonder_civic_guard_pg:save_item(C,W,Row,gone) end),
    ok=work(C,W,Now,[]),D=yonder_civic_pg:get(C,W,deployment,Guard),
    ok=work(C,W,Now,[{0,0}]),#{phase:=ended}=yonder_civic_pg:get(C,W,deployment,Guard),
    []=[R||R<-yonder_civic_pg:children(C,W,deployment,maps:get(id,Tower)),
        lists:member(maps:get(phase,R),[outbound,defending])],
    io:format("PASS dormant deleted guard deployment releases incoming slot when target wakes~n").
seed_dormant(C,W,Now,N)->
    Values=[begin Id=yonder_identity:entity(item,1000000+I),CX=100+I rem 100,CY=100+I div 100,
        {Id,CX,CY,(tower(Id,CX*32,CY*32,Now))#{due=>Now-100000}}
    end||I<-lists:seq(1,N)],
    EntityRows=[[W,Id,2,CX div 8,CY div 8,CX,CY,term_to_binary(#{item=>#{id=>Id,type=>watchtower,tile_x=>CX*32,tile_y=>CY*32}},[deterministic])]
        ||{Id,CX,CY,_}<-Values],
    copy(C,"COPY yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload) FROM STDIN WITH (FORMAT binary)",
        [uuid,int8,int2,int4,int4,int4,int4,bytea],EntityRows),
    CivicRows=[[W,2,Id,CX*32,CY*32,40.0,Now-100000,term_to_binary(R,[compressed,deterministic]),2]||{Id,CX,CY,R}<-Values],
    copy(C,"COPY yonder_civic_records(world_id,kind,id,x,y,radius,due_ms,payload,priority) FROM STDIN WITH (FORMAT binary)",
        [uuid,int2,int8,float8,float8,float8,int8,bytea,int2],CivicRows),
    {ok,N}=epgsql:equery(C,"INSERT INTO yonder_lifecycle_jobs(world_id,entity_id,kind,due_at,revision,payload)"
        " SELECT world_id,id,20,clock_timestamp()-interval '1 day',1,$2 FROM yonder_entities"
        " WHERE world_id=$1 AND chunk_x>=100",[W,<<>>]),ok.
copy(C,Sql,Types,Rows)->
    {ok,_}=epgsql:copy_from_stdin(C,Sql,{binary,Types}),ok=epgsql:copy_send_rows(C,Rows,60000),
    {ok,_}=epgsql:copy_done(C),ok.
remote_state(C,W)->
    {ok,_,[State]}=epgsql:equery(C,"SELECT (SELECT sum(revision) FROM yonder_entities WHERE world_id=$1 AND chunk_x>=100),"
        "(SELECT sum(revision) FROM yonder_civic_records WHERE world_id=$1 AND x>=3200),"
        "(SELECT min(due_ms) FROM yonder_civic_records WHERE world_id=$1 AND x>=3200),"
        "(SELECT count(*) FROM yonder_lifecycle_jobs j JOIN yonder_entities e ON e.world_id=j.world_id AND e.id=j.entity_id"
        " WHERE j.world_id=$1 AND e.chunk_x>=100 AND j.due_at<clock_timestamp())",[W]),State.
