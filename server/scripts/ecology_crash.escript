#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Two separate VMs, with SIGKILL between a committed ecology transaction and
%% publication. A second transaction is deliberately left open when killed.
main([Phase,Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),{ok,_}=application:ensure_all_started(epgsql),
    Connection=yonder_db_config:connection(),"yonder_test"=maps:get(username,Connection),
    {ok,C}=epgsql:connect(Connection),
    try
        case Phase of "prepare"->prepare(C,Directory);"recover"->recover(C,Directory) end
    after epgsql:close(C) end.

prepare(C,Directory)->
    ok=yonder_pg:migrate(C),
    {ok,W}=execute(C,{create_world,<<"ecology-crash">>,64,32,crypto:hash(sha256,<<"crash">>)}),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    Now=erlang:system_time(second) div 60,
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"batch-seed">>)]),
    State=yonder_ecology:new(6,Now-180*1440),
    [seed(C,W,X,State)||X<-[0,1]],
    Summary=yonder_ecology_trees:put(yonder_ecology_trees:new(),330,1,Now-43200),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$2,tree_borders=$3 WHERE world_id=$1 AND x=0",
        [W,Summary,<<0:1024,1:32/little,0:(4096-1056)>>]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,0,0,$2,$2,$3)",
        [W,Now,yonder_ecology:candidates([31,330])]),
    {ok,#{births:=2}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),
    Notices=[{_,1,0,0},{_,1,0,0}]=yonder_ecology_pg:tree_notices(C,W),
    {ok,#{revision:=R,state:=After}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,#{packet:=Packet}}=execute(C,{ecology_mutate,W,1,0,0,R,[{55,#{cover=>8}}],Now,Now}),
    true=is_binary(Packet),
    %% Leave a real partially processed candidate page alongside the notices.
    Pending=lists:foldl(fun(I,S)->yonder_ecology:edit(S,I,#{suitable_since=>Now-43200}) end,
        yonder_ecology:edit(After,55,#{cover=>8}),lists:seq(100,199)),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET state=$2 WHERE world_id=$1 AND x=0",[W,Pending]),
    {ok,_,[{TreeMask}]}=epgsql:equery(C,"SELECT candidates FROM yonder_ecology_due WHERE world_id=$1 AND x=0",[W]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_due SET due_minute=$2,oldest_minute=$2,cursor=0,next_minute=NULL,candidates=$3 WHERE world_id=$1 AND x=0",
        [W,Now,yonder_ecology:merge(TreeMask,yonder_ecology:candidates(lists:seq(100,199)))]),
    {ok,#{changed:=60}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),
    {ok,_,[{Cursor}]}=epgsql:equery(C,"SELECT cursor FROM yonder_ecology_due WHERE world_id=$1 AND x=0",[W]),
    true=Cursor>100 andalso Cursor<200,
    Snapshot=snapshot(C,W),
    ok=file:write_file(filename:join(Directory,"checkpoint"),term_to_binary({W,Epoch,Now,Notices,Snapshot})),
    {ok,[],[]}=epgsql:squery(C,"BEGIN"),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET revision=revision+99 WHERE world_id=$1 AND x=0",[W]),
    {ok,2}=epgsql:equery(C,"DELETE FROM yonder_ecology_tree_notices WHERE world_id=$1",[W]),
    ok=file:write_file(filename:join(Directory,"ready"),<<"kill this VM">>),
    receive never->error(unexpected_message) end.

recover(C,Directory)->
    {ok,Bin}=file:read_file(filename:join(Directory,"checkpoint")),
    {W,OldEpoch,Now,Notices,Before}=binary_to_term(Bin),
    %% Exact packed state, cursor, event identities and notifications survive;
    %% the open transaction was rolled back by connection death.
    Before=snapshot(C,W),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),true=Epoch>OldEpoch,
    {error,stale_runtime}=execute(C,{runtime,OldEpoch,{ecology_cycle,W,1,Now,none}}),
    {ok,#{result:=idle,tree_notices:=Notices,notices:=[{0,0,SR,_}]}}=
        execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now,none}}),
    {ok,#{result:=#{changed:=Changed,births:=0},tree_notices:=[]}}=
        execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now,#{surface=>{0,0,SR},trees=>Notices}}}),
    true=Changed>0 andalso Changed=<64,
    {ok,#{state:=Settled}}=execute(C,{ecology_read,W,1,0,0}),
    [#{suitable_since:=0}=yonder_ecology:cell(Settled,I)||I<-lists:seq(100,199)],
    [begin {ok,_}=execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now,none}}) end||_<-lists:seq(1,3)],
    {ok,_,[{2}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1",[W]),
    {ok,_,[{2}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted",[W]),
    {ok,_,[{1},{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 ORDER BY x",[W]),
    undefined=whereis(yonder_router),undefined=whereis(yonder_world),
    io:format("PASS ecology abrupt restart: rollback, cursor recovery, durable notices, runtime fencing and unique births~n").

seed(C,W,X,State)->
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,0,$3)",
        [W,X,binary:copy(<<40:32/little-signed,0,20:32/little-signed>>,1089)]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface)"
        " VALUES($1,$2,0,$3,$4,$5,$6,2,$7)",[W,X,binary:copy(<<0,0,128,128,0,6,1,0>>,1024),
        State,yonder_ecology:candidates(),binary:copy(<<255>>,128),yonder_ecology:surface(State)]),ok.

snapshot(C,W)->
    [begin {ok,_,Rows}=epgsql:equery(C,Sql,[W]),Rows end||Sql<-[
        "SELECT x,y,revision,state,trees,natural_trees,surface_revision FROM yonder_ecology_pages WHERE world_id=$1 ORDER BY x,y",
        "SELECT x,y,due_minute,oldest_minute,candidates,cursor,next_minute FROM yonder_ecology_due WHERE world_id=$1 ORDER BY x,y",
        "SELECT entity_id,revision,x,y FROM yonder_ecology_tree_notices WHERE world_id=$1 ORDER BY entity_id",
        "SELECT x,y,revision,packet FROM yonder_ecology_notices WHERE world_id=$1 ORDER BY x,y",
        "SELECT x,y,cell,event_minute,entity_id FROM yonder_ecology_establishments WHERE world_id=$1 ORDER BY entity_id",
        "SELECT id,revision,payload FROM yonder_entities WHERE world_id=$1 ORDER BY id"]].

%% These offline fixtures deliberately exercise wrapped runtime transactions.
%% Give them an explicit bounded maintenance scope instead of online sessions.
execute(C,{runtime,_,Q}=Request) when element(1,Q)=:=ecology_work; element(1,Q)=:=ecology_cycle ->
    yonder_simulation_interest:with_scope(element(2,Q),[{0,0},{1,0}],
        fun()->yonder_pg:execute(C,Request) end);
execute(C,Request)->yonder_pg:execute(C,Request).
