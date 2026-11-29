#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),{ok,_}=application:ensure_all_started(epgsql),
    {ok,Metrics}=yonder_metrics:start_link(),
    Connection=yonder_db_config:connection(),"yonder_test"=maps:get(username,Connection),
    {ok,C}=epgsql:connect(Connection),
    try
        ok=yonder_pg:migrate(C),ok=yonder_pg:migrate(C),
        {ok,W}=yonder_pg:execute(C,{create_world,<<"climate-fixture">>,64,32,crypto:hash(sha256,<<"climate">>)}),
        [begin {Cw,Ch}=yonder_ymap_stream:extent(64,32,{X,0}),
            {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,0,$3)",
                [W,X,binary:copy(<<-20:32/little-signed,2,-30:32/little-signed>>,Cw*Ch)]) end||X<-[0,1]],
        Now=1780000000000,
        Cold=(yonder_climate:set_weather(yonder_climate:new(64,32,W),snow,255))#{temperature_override=>5.0},
        Q=fun(X,T,Climate,Breaks)->{environment,W,1,X,0,T,Climate,Breaks} end,
        {ok,#{revision:=1}}=yonder_pg:execute(C,Q(0,Now,Cold,[])),
        {ok,#{revision:=2,cells:=Frozen}}=yonder_pg:execute(C,Q(0,Now+86400000,Cold,[])),
        #{ice:=Ice}=yonder_environment:cell(Frozen,31),true=Ice>=120,
        {ok,#{cells:=Neighbour}}=yonder_pg:execute(C,Q(1,Now+86400000,Cold,[])),
        #{ice:=Ice}=yonder_environment:cell(Neighbour,0),
        Break=[{31,Now+86400000}],
        {ok,#{revision:=3,cells:=Hole}}=yonder_pg:execute(C,Q(0,Now+86400000,Cold,Break)),
        true=maps:get(ice,yonder_environment:cell(Hole,31))==0,
        {ok,#{revision:=3,cells:=Hole}}=yonder_pg:execute(C,Q(0,Now+86400000,Cold,Break)),
        {ok,#{cells:=Regrown}}=yonder_pg:execute(C,Q(0,Now+90000000,Cold,Break)),
        #{ice:=RegrownIce}=yonder_environment:cell(Regrown,31),true=RegrownIce>0,
        {ok,C2}=epgsql:connect(Connection),
        {ok,#{cells:=Regrown}}=yonder_pg:execute(C2,Q(0,Now+90000000,Cold,Break)),epgsql:close(C2),
        Parent=self(),Stamp=Now+90600000,
        Workers=[spawn_monitor(fun()->
            {ok,Conn}=epgsql:connect(Connection),
            Result=yonder_pg:execute(Conn,Q(0,Stamp,Cold,[{31,Stamp}])),
            epgsql:close(Conn),Parent!{break_result,self(),Result}
        end)||_<-[1,2]],
        Concurrent=[receive {break_result,Pid,Result}->Result after 5000->error(concurrent_break_timeout) end||{Pid,_}<-Workers],
        [{ok,#{revision:=BreakRevision,cells:=SharedHole}},{ok,#{revision:=BreakRevision,cells:=SharedHole}}]=Concurrent,
        true=maps:get(ice,yonder_environment:cell(SharedHole,31))==0,
        [receive {'DOWN',Ref,process,Pid,normal}->ok after 5000->error(break_worker_failed) end||{Pid,Ref}<-Workers],
        ThinAt=Stamp+3600000,
        {ok,#{cells:=BeforeThin}}=yonder_pg:execute(C,Q(0,ThinAt,Cold,[])),
        ThinIce=maps:get(ice,yonder_environment:cell(BeforeThin,31)),true=ThinIce>0 andalso ThinIce<120,
        ThickIce=maps:get(ice,yonder_environment:cell(BeforeThin,30)),true=ThickIce>=120,
        ThinBreaks=[{30,ThinAt,thin},{31,ThinAt,thin}],
        {ok,#{cells:=ThinOpened}}=yonder_pg:execute(C,Q(0,ThinAt,Cold,ThinBreaks)),
        true=maps:get(ice,yonder_environment:cell(ThinOpened,31))==0,
        ThickIce=maps:get(ice,yonder_environment:cell(ThinOpened,30)),
        {ok,_,[{EncodedTimes}]}=epgsql:equery(C,"SELECT break_times FROM yonder_environment_pages WHERE world_id=$1 AND x=0 AND y=0",[W]),
        <<_:(30*8)/binary,SkippedThin:64/little,ThinAt:64/little,_/binary>>=EncodedTimes,
        SkippedThin=ThinAt bor (1 bsl 63),8192=byte_size(EncodedTimes),
        %% A fresh connection must decode persisted conditional no-op markers.
        %% Original event times suppress replay after regrowth, while an
        %% unconditional break in the same millisecond can upgrade the no-op.
        Later=ThinAt+600000,{ok,C3}=epgsql:connect(Connection),
        try
            {ok,#{cells:=ThinRegrown}}=yonder_pg:execute(C3,Q(0,Later,Cold,ThinBreaks)),
            RegrownThin=maps:get(ice,yonder_environment:cell(ThinRegrown,31)),true=RegrownThin>0,
            true=maps:get(ice,yonder_environment:cell(ThinRegrown,30))>=120,
            {ok,#{cells:=ThinRegrown}}=yonder_pg:execute(C3,Q(0,Later,Cold,[{31,ThinAt-1}])),
            {ok,#{cells:=Upgraded}}=yonder_pg:execute(C3,Q(0,Later,Cold,[{30,ThinAt}])),
            true=maps:get(ice,yonder_environment:cell(Upgraded,30))==0,
            RegrownThin=maps:get(ice,yonder_environment:cell(Upgraded,31)),
            {ok,#{cells:=Upgraded}}=yonder_pg:execute(C3,Q(0,Later,Cold,ThinBreaks))
        after epgsql:close(C3) end,
        {ok,#{cells:=Thawed}}=yonder_pg:execute(C,Q(0,Now+4*86400000,Cold#{temperature_override=>70.0},[])),
        true=maps:get(ice,yonder_environment:cell(Thawed,31))==0,
        %% A cold page checkpoints bounded history. Losing a response or
        %% reconnecting resumes that checkpoint, while an ice-break intent is
        %% applied only after all historical weather has been reconstructed.
        Goal=Now+49*86400000,Intent=[{1,Goal}],
        {ok,_,[{OldAt,OldCells,OldWet,OldTimes}]}=epgsql:equery(C,
            "SELECT settled_ms,cells,moisture,break_times FROM yonder_environment_pages WHERE world_id=$1 AND x=1 AND y=0",[W]),
        Env=#{x=>1,y=>0,heights=>binary:copy(<<-20:32/little-signed>>,1024),salt=><<0:8192>>},
        {Reference,ReferenceWet}=yonder_environment:advance(OldCells,OldWet,OldAt,Goal,Cold,Env),
        {ok,#{complete:=false,at:=Checkpoint}}=yonder_pg:execute(C,Q(1,Goal,Cold,Intent)),
        true=Checkpoint>OldAt,true=Checkpoint=<OldAt+3*86400000,
        {ok,Catchup}=epgsql:connect(Connection),
        try
            {ok,_,[{Checkpoint,OldAt,OldCells,OldWet,OldTimes}]}=epgsql:equery(Catchup,
                "SELECT catchup_ms,settled_ms,cells,moisture,break_times FROM yonder_environment_pages WHERE world_id=$1 AND x=1 AND y=0",[W]),
            Finish=fun Step(Previous,Count)->
                {ok,Result=#{at:=Through,complete:=Complete}}=yonder_pg:execute(Catchup,Q(1,Goal,Cold,Intent)),
                true=Through>Previous,true=Through=<Previous+3*86400000,
                case Complete of true->{Result,Count+1};false->Step(Through,Count+1) end
            end,
            {#{at:=Goal,cells:=CaughtUp,moisture:=ReferenceWet},16}=Finish(Checkpoint,1),
            CaughtUp=yonder_environment:break(Reference,1),
            {ok,_,[{Goal,null,null,null}]}=epgsql:equery(Catchup,
                "SELECT settled_ms,catchup_ms,catchup_cells,catchup_moisture FROM yonder_environment_pages WHERE world_id=$1 AND x=1 AND y=0",[W]),
            {ok,#{complete:=true,cells:=CaughtUp}}=yonder_pg:execute(Catchup,Q(1,Goal,Cold,Intent))
        after epgsql:close(Catchup) end,
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
        {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
        {ok,_}=yonder_pg:execute(C,{runtime,Epoch,Q(0,Now+4*86400000,Cold,[])}),
        {ok,_}=yonder_pg:execute(C,{claim_runtime,W,1}),
        {error,_}=yonder_pg:execute(C,{runtime,Epoch,Q(0,Now+4*86400000,Cold,[])}),
        io:format("PASS climate storage: additive migration, freeze/thaw, border agreement, durable holes, thin-only edits, persisted conditional markers, same-time unconditional upgrade, idempotent retries, concurrent breaks, reconnect, bounded history checkpoints, runtime fencing, unchanged terrain~n")
    after epgsql:close(C),gen_server:stop(Metrics) end.
