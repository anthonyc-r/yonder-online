#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(epgsql),
    {ok,C}=epgsql:connect(yonder_db_config:connection()),
    try
        ok=yonder_pg:migrate(C),W=world(C),
        %% All read-only consumers use immutable chunks without materializing
        %% their terrain, ecology, entities, or background work queues.
        {ok,#{snapshot:=Original}}=tx(C,fun()->yonder_pg_terrain:get(C,W,1,1) end),
        16=length(yonder_world_baseline:references(C,W,1,1)),
        {ok,#{points:=Points,occupancy:=Occupancy,next:=done}}=yonder_pg:execute(C,{terrain_overview,W,1,-1,-1}),
        81=length(Points),1=proplists:get_value({32,32},Occupancy),0=count(C,W,"yonder_chunks"),
        0=count(C,W,"yonder_ecology_due"),0=count(C,W,"yonder_animal_habitat_dirty"),
        rollback_and_reset_fence(C,W),
        0=count(C,W,"yonder_chunks"),0=count(C,W,"yonder_entities"),0=count(C,W,"yonder_ecology_pages"),
        concurrent(W,[{1,1},{1,1},{2,1},{2,1}]),
        2=count(C,W,"yonder_chunks"),2=count(C,W,"yonder_entities"),2=count(C,W,"yonder_ecology_pages"),
        2=count(C,W,"yonder_animal_habitat_dirty"),
        {ok,_,[{Id}]}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND chunk_x=1 AND chunk_y=1",[W]),
        {ok,#{snapshot:=Original}}=yonder_pg:execute(C,{get_chunk,W,1,1}),
        {ok,#{surface:=Objects}}=yonder_pg:execute(C,{object_bundle,W,1,1,1}),
        [{tree,#{id:=Id}}]=Objects,
        %% Mutation hooks preserve a felled tree, soil edit, and neighbour edge
        %% even when that neighbouring chunk has never been activated.
        ok=tx(C,fun()->
            ok=yonder_ecology_pg:lock_changes(C,W,[{delete,Id}]),
            {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=true,revision=revision+1 WHERE world_id=$1 AND id=$2",[W,Id]),
            ok=yonder_ecology_pg:tree_remove(C,W,Id),
            {ok,Page}=yonder_ecology_pg:read(C,W,1,1),Now=erlang:system_time(second) div 60,
            Cell=(yonder_ecology:cell(maps:get(state,Page),160))#{cover=>2},
            {ok,_}=yonder_ecology_pg:mutate(C,W,1,1,maps:get(revision,Page),[{160,Cell}],Now,Now),
            Changes=[{terrain,1,1,1,[{0,<<79:32/little-signed,0,20:32/little-signed>>}]}],
            _=yonder_pg_terrain:lock(C,W,Changes),ok=yonder_pg_terrain:apply(C,W,Changes)
        end),
        {ok,_}=yonder_pg:execute(C,{get_chunk,W,0,1}),
        {ok,_,[{Borders,TreeBorders}]}=epgsql:equery(C,"SELECT borders,tree_borders FROM yonder_ecology_pages WHERE world_id=$1 AND x=0 AND y=1",[W]),
        2=binary:at(Borders,32+5),<<0:32/little>>=binary:part(TreeBorders,(32+5)*4,4),
        %% New connections model restart: identities/deletions and terrain
        %% overlays come from durable visited rows, never regenerated baseline.
        {ok,Restart}=epgsql:connect(yonder_db_config:connection()),
        try
            {ok,#{overlays:=[{0,2,<<79:32/little-signed,0,20:32/little-signed>>}]}}=yonder_pg:execute(Restart,{get_chunk,W,1,1}),
            {ok,#{surface:=[]}}=yonder_pg:execute(Restart,{object_bundle,W,1,1,1}),
            {ok,_,[{Id,true}]}=epgsql:equery(Restart,"SELECT id,deleted FROM yonder_entities WHERE world_id=$1 AND chunk_x=1 AND chunk_y=1",[W])
        after epgsql:close(Restart) end,
        {ok,#{points:=Edited,occupancy:=EditedTrees}}=yonder_pg:execute(C,{terrain_overview,W,1,-1,-1}),
        {79,grass,20}=proplists:get_value({32,32},Edited),0=proplists:get_value({32,32},EditedTrees),
        %% Habitat's east/south seam reads must not recursively visit the map.
        ok=yonder_animal_pg:prepare_habitat(C,W),
        3=count(C,W,"yonder_chunks"),3=count(C,W,"yonder_entities"),0=count(C,W,"yonder_animal_habitat_dirty"),
        {ok,_,Reference}=epgsql:equery(C,"SELECT snapshot FROM yonder_geology_reference WHERE world_id=$1 AND x=1 AND y=1",[W]),
        [{Original}]=Reference,
        environment_activation(C,W),
        %% A retired world or an old runtime cannot create new durable pages.
        {ok,1}=epgsql:equery(C,"UPDATE yonder_worlds SET runtime_epoch=2 WHERE id=$1",[W]),
        {error,stale_runtime}=yonder_pg:execute(C,{runtime,1,{get_chunk,W,3,3}}),
        {ok,1}=epgsql:equery(C,"UPDATE yonder_worlds SET active=false WHERE id=$1",[W]),
        {error,stale_generation}=yonder_pg:execute(C,{get_chunk,W,3,3}),
        4=count(C,W,"yonder_chunks"),
        refuge_startup(C),
        io:format("PASS compact baseline: atomic activation, persistent edits and IDs, live borders, overview, geology, cold environment, background bounds and reset fencing~n")
    after epgsql:close(C) end.

world(C)->world(C,false).
world(C,Refuge)->
    {ok,1,_,[{W}]}=epgsql:equery(C,"INSERT INTO yonder_worlds(name,width,height,map_sha256) VALUES('compact',128,128,$1) RETURNING id::text",[crypto:hash(sha256,<<"compact">>)]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds(world_id,format_version,generation_seed,generation_version) VALUES($1,1,$2,6)",[W,crypto:hash(sha256,<<"seed">>)]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_imports(world_id,spawn_x,spawn_y,spawn_yaw,complete,chunks,trees) VALUES($1,$2,64,0,true,16,$3)",
        [W,case Refuge of true->32.0;false->64.0 end,case Refuge of true->15;false->16 end]),
    Overview= <<16:16/little,9:16/little,9:16/little,(iolist_to_binary([<<80:32/little-signed,0,20:32/little-signed,
        (case X<128 andalso Y<128 andalso X rem 32=:=0 andalso Y rem 32=:=0 of true->1;false->0 end)>>
        ||Y<-lists:seq(0,128,16),X<-lists:seq(0,128,16)]))/binary>>,
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_baselines VALUES($1,$2)",[W,Overview]),
    [begin
        {Cw,Ch}=yonder_ymap_stream:extent(128,128,{X,Y}),
        Height=iolist_to_binary([<<160,1,(binary:copy(<<0>>,Cw-1))/binary>>||_<-lists:seq(1,Ch)]),
        Depth=iolist_to_binary([<<120,(binary:copy(<<0>>,Cw-1))/binary>>||_<-lists:seq(1,Ch)]),
        Planes=iolist_to_binary([binary:copy(<<V>>,1024)||V<-[0,0,128,128,0,0,1,0,0]]),
        {TreeCount,First,Trees}=case Refuge andalso X=:=2 andalso Y=:=2 of
            true->{0,0,<<>>};false->{1,Y*4+X+1,<<160,0,0,3,0,128,0,128,0,160>>} end,
        Raw= <<1,0,4:16/little,TreeCount:16/little,First:32/little,1:32/little,Height/binary,Depth/binary,
            (binary:copy(<<0>>,Cw*Ch))/binary,Planes/binary,0:2048,Trees/binary>>,
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_baseline_chunks VALUES($1,$2,$3,$4,$5)",[W,X,Y,byte_size(Raw),zlib:compress(Raw)])
    end||Y<-lists:seq(0,3),X<-lists:seq(0,3)],W.
count(C,W,Table)->{ok,_,[{N}]}=epgsql:equery(C,"SELECT count(*) FROM "++Table++" WHERE world_id=$1",[W]),N.
tx(C,F)->epgsql:with_transaction(C,fun(_)->F() end,#{ensure_committed=>true,reraise=>true}).
environment_activation(C,W)->
    %% View prefetch can request weather before the nearby terrain stream has
    %% activated this compact chunk. Its environment row requires durable land.
    Now=erlang:system_time(millisecond),Climate=yonder_climate:new(128,128,W),
    Request={environment,W,1,3,2,Now,Climate,[]},
    {ok,#{cells:=Cells,moisture:=Moisture}=First}=yonder_pg:execute(C,Request),
    4096=byte_size(Cells),2048=byte_size(Moisture),
    4=count(C,W,"yonder_chunks"),4=count(C,W,"yonder_ecology_pages"),
    4=count(C,W,"yonder_entities"),1=count(C,W,"yonder_environment_pages"),
    {ok,#{surface:=[{tree,#{id:=Id,tile_x:=96,tile_y:=69}}]}}=
        yonder_pg:execute(C,{object_bundle,W,1,3,2}),
    %% Repeated weather reads reuse the same tree identities and visit no halo.
    {ok,First}=yonder_pg:execute(C,Request),
    {ok,#{surface:=[{tree,#{id:=Id}}]}}=yonder_pg:execute(C,{object_bundle,W,1,3,2}),
    4=count(C,W,"yonder_chunks"),4=count(C,W,"yonder_entities"),ok.
refuge_startup(C)->
    W=world(C,true),
    View=tx(C,fun()->yonder_civic_refuge_pg:local_world(C,W,{32,64},16) end),
    true=lists:any(fun(#{tile_x:=32,tile_y:=69})->true;(_)->false end,maps:values(maps:get(items,View))),
    0=count(C,W,"yonder_chunks"),
    application:set_env(yonder,starter_refuge,auto),
    application:set_env(yonder,world_name,<<"compact">>),
    application:set_env(yonder,postgres,#{connection=>yonder_db_config:connection(),size=>4,queue_limit=>64}),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    {ok,Sup}=yonder_sup:start_link(),
    try
        {ok,[Refuge]}=yonder_civic_pg:page(C,W,10,0),
        64=maps:get(x,Refuge),64=maps:get(y,Refuge),
        8=length(maps:get(guards,Refuge)),
        [begin Tower=yonder_civic_pg:required(C,W,tower,TowerId),
            4=length(maps:get(guards,Tower)) end||TowerId<-maps:get(towers,Refuge)],
        24=count(C,W,"yonder_animals"),
        BuildingIds=[maps:get(id,Refuge),maps:get(trader,Refuge)|maps:get(towers,Refuge)],
        [begin
            {ok,_,[{true,0}]}=epgsql:equery(C,"SELECT EXISTS(SELECT 1 FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3),"
                " (SELECT count(*) FROM yonder_ecology_tree_cells WHERE world_id=$1 AND x=$2 AND y=$3 AND cell=$4)",
                [W,Tx div 32,Ty div 32,(Ty rem 32)*32+Tx rem 32])
        end||{_,#{tile_x:=Tx,tile_y:=Ty}}<-yonder_civic_guard_pg:entities(C,W,BuildingIds)],
        9=count(C,W,"yonder_chunks"),
        io:format("PASS compact default refuge: rejects virtual forest, boots normal supervisor, keeps structures clear of trees~n")
    after Ref=monitor(process,Sup),unlink(Sup),exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end.
rollback_and_reset_fence(C,W)->
    {ok,Other}=epgsql:connect(yonder_db_config:connection()),
    try
        {ok,[],[]}=epgsql:squery(Other,"SET lock_timeout='5ms'"),
        try tx(C,fun()->
            ok=yonder_world_baseline:ensure(C,W,3,3),
            {error,E}=epgsql:equery(Other,"UPDATE yonder_worlds SET active=false WHERE id=$1",[W]),
            <<"55P03">>=element(3,E),throw(simulated_activation_failure)
        end) catch throw:simulated_activation_failure->ok end
    after epgsql:close(Other) end.
concurrent(W,Keys)->
    Parent=self(),
    Workers=[spawn_monitor(fun()->
        {ok,C}=epgsql:connect(yonder_db_config:connection()),Parent!{ready,self()},
        receive go->ok end,
        {ok,_}=yonder_pg:execute(C,{get_chunk,W,X,Y}),epgsql:close(C)
    end)||{X,Y}<-Keys],
    [receive {ready,P}->ok after 5000->error(connection_timeout) end||{P,_}<-Workers],
    [P!go||{P,_}<-Workers],
    [receive {'DOWN',Ref,process,P,normal}->ok;{'DOWN',Ref,process,P,Why}->error(Why)
        after 10000->error(activation_timeout) end||{P,Ref}<-Workers],ok.
