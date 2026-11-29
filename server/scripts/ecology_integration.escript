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
        {ok,W}=execute(C,{create_world,<<"ecology-fixture">>,64,32,crypto:hash(sha256,<<"ecology">>)}),
        {ok,not_generated}=legacy(C,W),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"seed">>)]),
        Now=100000,
        S=yonder_ecology:edit(yonder_ecology:new(0,Now),0,#{cover=>8}),
        seed(C,W,0,S,Now,[1]),seed(C,W,1,yonder_ecology:new(0,Now),Now,[]),
        {ok,#{changed:=1}}=execute(C,{ecology_work,W,1,Now}),
        {ok,#{revision:=2,state:=Waiting}}=execute(C,{ecology_read,W,1,0,0}),
        #{cover:=0,suitable_since:=Now}=yonder_ecology:cell(Waiting,1),
        %% A clock-only mutation is durable, but has no surface notification.
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_notices WHERE world_id=$1",[W]),
        {ok,<<1,0,1:64/little,_/binary>>}=execute(C,{ecology_surface,W,1,0,0}),
        {ok,idle}=execute(C,{ecology_work,W,1,Now+43199}),
        {ok,#{changed:=1}}=execute(C,{ecology_work,W,1,Now+43200}),
        {ok,#{revision:=3,state:=Spread}}=execute(C,{ecology_read,W,1,0,0}),
        #{cover:=8,event:=1}=yonder_ecology:cell(Spread,1),
        %% A player using the pre-spread revision cannot overwrite its result.
        {error,revision_conflict}=execute(C,{ecology_mutate,W,1,0,0,2,[{1,#{cover=>0}}],Now+43200,Now+43200}),
        {ok,#{revision:=4}}=execute(C,{ecology_mutate,W,1,0,0,3,
            [{1,#{cover=>0,harvest_due=>Now+43200+1440,suitable_since=>0}}],Now+43200,Now+43200}),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
        {ok,_,[{Packet}]}=epgsql:equery(C,"SELECT packet FROM yonder_ecology_notices WHERE world_id=$1 AND x=0 AND y=0",[W]),
        {ok,{3,_}}=yonder_ecology:apply_packet(none,Packet),
        true=byte_size(Packet)=<1034,
        concurrent(C,Connection,W,Now+43200),
        borders(C,W,Now),
        admission(C,Connection,W,Now),
        admission_headroom(Connection,W,Now),
        environment_admission(C,Connection),
        prepared_ecology_queries(Connection,W,Now),
        worker(C,Connection,W),
        transaction_deadline(C,Connection,W),
        weather(C,W),
        trees(C,W),
        mine_ecology_protection(C,W),
        atomic_harvest(C,W),
        habitat_harvest(C,W),
        habitat_planting(C,W),
        field_actions(C,W),
        road_traffic(C,W),
        grazing_occupancy(C,W),
        independent_surface_revision(C,W),
        deferred_work_keeps_age(C,W),
        dense_chunk_does_not_starve_queue(C),
        dormant_chunks_preserve_due_work(C),
        dormant_backlog_does_not_expand_scope(C),
        dormant_tree_attempt_rolls_back_touch(C,Connection),
        batched_tree_births(C),
        registered_seedling_growth(C),
        quarry_atomic_protection(C,Connection),
        existing_building_ground(C),
        future_map_import(C),
        io:format("PASS ecology storage: opt-in, no terrain writes, sustained spread, revision races, bounded notices, cross-chunk wakeups, lock timeout and foreground priority~n")
    after epgsql:close(C),gen_server:stop(Metrics) end.

existing_building_ground(C)->
    {ok,W}=execute(C,{create_world,<<"existing-building-ground">>,2,2,crypto:hash(sha256,<<"existing-ground">>)}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",
        [W,binary:copy(<<110:32/little-signed,1,100:32/little-signed>>,9)]),
    {ok,[Id,NewId]}=execute(C,{allocate,item,2}),
    Building=(yonder_item:new(Id,building_plan,50.0))#{tile_x=>0,tile_y=>0,
        tiles=>[{0,0}],sections=>#{},roofs=>#{},finished=>false},
    Row=fun(I)->#{id=>maps:get(id,I),kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,
        chunk_x=>0,chunk_y=>0,payload=>yonder_transfer_pg:item_payload(I)} end,
    Query=fun(N,Expected,Changes)->Op=iolist_to_binary(io_lib:format("00000000-0000-0000-0000-~12..0B",[N])),
        {mutate,W,0,Op,1,crypto:hash(sha256,Op),Expected,Changes,<<"existing building">>} end,
    {ok,_,committed}=execute(C,Query(4901,[{Id,0,0}],[{put,Row(Building)}])),
    %% Existing soil digging can leave an older building on uneven ground.
    %% Adding quarry protection must not make that building unrepairable.
    {ok,_,committed}=execute(C,Query(4902,[],[{terrain,0,0,1,[{4,<<109:32/little-signed,1,100:32/little-signed>>}]}])),
    {ok,_,committed}=execute(C,Query(4903,[{Id,1,1}],[{put,Row(Building#{quality=>55.0})}])),
    {ok,#{revision:=2,payload:=Payload}}=execute(C,{get_entity,W,Id}),
    #{item:=#{quality:=55.0}}=yonder_expansion_storage:decode(Payload),
    {error,construction_ground_changed}=execute(C,Query(4904,[{NewId,0,0}],
        [{put,Row(Building#{id=>NewId,tiles=>[{1,1}]})}])),ok.

batched_tree_births(C)->
    Now=erlang:system_time(second) div 60,
    {ok,W}=execute(C,{create_world,<<"ecology-batched-trees">>,64,32,crypto:hash(sha256,<<"batched">>)}),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"batch-seed">>)]),
    seed(C,W,0,yonder_ecology:new(6,Now-180*1440),Now,[31,330]),
    seed(C,W,1,yonder_ecology:new(6,Now-180*1440),Now,[]),
    Summary=yonder_ecology_trees:put(yonder_ecology_trees:new(),330,1,Now-43200),
    Borders= <<0:1024,1:32/little,0:(4096-1056)>>,
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$2,tree_borders=$3,baseline=$4,tree_capacity=2"
        " WHERE world_id=$1 AND x=0 AND y=0",[W,Summary,Borders,binary:copy(<<0,0,128,128,0,6,1,0>>,1024)]),
    {ok,#{births:=2,input_bytes:=Bytes}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),true=Bytes=<65536,
    {ok,#{natural_trees:=2,trees:=After}}=execute(C,{ecology_read,W,1,0,0}),
    Maturity=Now+172800,{Maturity,0}=yonder_ecology_trees:cell(After,31),
    {ok,_,[{2}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_tree_cells WHERE world_id=$1 AND is_natural",[W]),
    {ok,_,[{2}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1",[W]),
    {ok,#{tree_borders:=Neighbour}}=execute(C,{ecology_read,W,1,1,0}),
    <<Maturity:32/little>>=binary:part(Neighbour,96*4,4),
    [{A,1,0,0},{B,1,0,0}]=yonder_ecology_pg:tree_notices(C,W),
    %% Both births advance the shared object revision once. The combined tail
    %% must return one surface packet, not duplicate it for its two tree rows.
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_object_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
    {ok,#{revision:=Revision}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,Revision,[{55,#{cover=>8}}],Now,Now}),
    {ok,#{result:=idle,notices:=[{0,0,SurfaceRevision,_}],tree_notices:=[{A,1,0,0},{B,1,0,0}]}}=
        execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now,none}}),
    {ok,#{result:=idle,notices:=[],tree_notices:=[{A,1,0,0}]}}=
        execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now,
            #{surface=>{0,0,SurfaceRevision},trees=>[{A,2,0,0},{B,1,0,0}]}}}),
    ok=yonder_ecology_pg:tree_ack(C,W,[{A,1,0,0}]),
    %% Re-running the same real-time instant cannot repeat either seed event.
    {ok,_}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),
    {ok,_,[{2}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1",[W]),
    cleared_border_establishes_again(C,W,Epoch,Now).

registered_seedling_growth(C)->
    Now=erlang:system_time(second) div 60,
    {ok,W}=execute(C,{create_world,<<"registered-seedling">>,32,32,crypto:hash(sha256,<<"registered-seedling">>)}),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"registered-seedling">>)]),
    seed(C,W,0,yonder_ecology:new(6,Now),Now,[]),
    {ok,[Id]}=execute(C,{allocate,tree,1}),
    Row=yonder_ecology_trees:row(Id,{0,0},{330,330,Now},42,Now),
    Op= <<"00000000-0000-0000-0000-000000004960">>,
    {ok,_,committed}=execute(C,{mutate,W,0,Op,1,crypto:hash(sha256,Op),
        [{Id,0,0}],[{put,Row}],<<"register seedling">>}),
    ok=drain_canopy(C,W,Epoch,Now,64),
    First=Now+57600,
    {ok,_,[{First}]}=epgsql:equery(C,"SELECT due_minute FROM yonder_ecology_due WHERE world_id=$1",[W]),
    {ok,idle}=execute(C,{runtime,Epoch,{ecology_work,W,1,First-1}}),
    {ok,#{growth_updates:=1}}=execute(C,{runtime,Epoch,{ecology_work,W,1,First}}),
    {ok,#{revision:=2,payload:=Payload}}=execute(C,{get_entity,W,Id}),
    #{stage:=1}=yonder_tree_payload:decode(Payload),
    ok=drain_canopy(C,W,Epoch,First,64),
    Second=Now+115200,
    {ok,_,[{Second}]}=epgsql:equery(C,"SELECT due_minute FROM yonder_ecology_due WHERE world_id=$1",[W]),ok.

cleared_border_establishes_again(C,W,Epoch,Now)->
    {ok,_,[{Id}]}=epgsql:equery(C,"SELECT entity_id FROM yonder_ecology_tree_cells WHERE world_id=$1 AND x=0 AND y=0 AND cell=31",[W]),
    %% Leave room for the interior parent if clearing crosses a UTC minute.
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET tree_capacity=3 WHERE world_id=$1 AND x=0 AND y=0",[W]),
    Op= <<"00000000-0000-0000-0000-000000004950">>,
    {ok,_,committed}=execute(C,{mutate,W,0,Op,1,crypto:hash(sha256,Op),
        [{Id,1,1}],[{delete,Id}],<<"clear border tree">>}),
    {ok,#{trees:=Summary,natural_trees:=1}}=execute(C,{ecology_read,W,1,0,0}),
    {0,ClearedAt}=yonder_ecology_trees:cell(Summary,31),true=ClearedAt>=Now,
    Cycle=fun(At)->drain_ecology(C,W,Epoch,At,128) end,
    Cycle(ClearedAt+43199),
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_tree_cells WHERE world_id=$1 AND x=0 AND y=0 AND cell=31",[W]),
    Cycle(ClearedAt+43200),
    {ok,_,[{NewId}]}=epgsql:equery(C,"SELECT entity_id FROM yonder_ecology_tree_cells WHERE world_id=$1 AND x=0 AND y=0 AND cell=31",[W]),
    true=NewId=/=Id,
    {ok,_,[{First},{Second}]}=epgsql:equery(C,"SELECT event_minute FROM yonder_ecology_establishments WHERE world_id=$1 AND x=0 AND y=0 AND cell=31 ORDER BY event_minute",[W]),
    true=Second>First,Second=ClearedAt+43200,
    %% Replaying the new instant cannot produce another identity either.
    Cycle(Second),
    {ok,_,[{2}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1 AND x=0 AND y=0 AND cell=31",[W]),ok.

%% A chunk at its existing object admission limit cannot accept a tree. It
%% must retain that due work without monopolising the world-wide queue head.
dense_chunk_does_not_starve_queue(C)->
    Now=erlang:system_time(second) div 60,Oldest=Now-180*1440,
    {ok,W}=execute(C,{create_world,<<"ecology-dense-fairness">>,64,32,crypto:hash(sha256,<<"dense-fairness">>)}),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"dense-fairness">>)]),
    seed(C,W,0,yonder_ecology:new(6,Oldest),Oldest,[330]),
    Open=yonder_ecology:edit(yonder_ecology:new(8,Oldest),0,#{cover=>0,suitable_since=>Oldest}),
    seed(C,W,1,Open,Oldest,[0]),
    Summary=yonder_ecology_trees:put(yonder_ecology_trees:new(),330,1,Oldest-43200),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$2,baseline=$3 WHERE world_id=$1 AND x=0 AND y=0",
        [W,Summary,binary:copy(<<0,0,128,128,0,6,1,0>>,1024)]),
    %% Thirty-two legal-size durable bodies exactly fill the 4 MiB decoded
    %% object budget. Only their bounded SQL size totals may be inspected.
    Empty=#{item=>#{type=>stone,tile_x=>0,tile_y=>0},fixture_padding=><<>>},
    Payload=term_to_binary(Empty#{fixture_padding=>binary:copy(<<0>>,65024-byte_size(term_to_binary(Empty)))}),
    65024=byte_size(Payload),First=yonder_identity:entity(item,1000000),
    {ok,32}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
        " SELECT $1,$2::bigint+n,2,0,0,0,0,$3 FROM generate_series(0,31) n",[W,First,Payload]),
    {ok,#{revision:=Before}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,#{deferred:=object_density_budget}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),
    {ok,#{revision:=Before,natural_trees:=0}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_,[{Oldest}]}=epgsql:equery(C,"SELECT oldest_minute FROM yonder_ecology_due WHERE world_id=$1 AND x=0",[W]),
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1",[W]),
    {ok,#{chunk:={1,0},transitions:=1}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),
    %% Once capacity is available, the same pending seed attempt can commit.
    {ok,32}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=true WHERE world_id=$1 AND kind=2",[W]),
    {ok,#{chunk:={0,0},births:=1}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now+1}}),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1",[W]),ok.

independent_surface_revision(C,W)->
    Now=erlang:system_time(second) div 60,
    {ok,#{revision:=R,state:=S,surface_revision:=SR}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_notices WHERE world_id=$1",[W]),
    {ok,#{revision:=R1,packet:=none}}=execute(C,{ecology_mutate,W,1,0,0,R,
        [{10,#{fertility=>-2,harvest_due=>Now+1440,maintained=>Now}}],Now,Now+1440}),
    R1=R+1,
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_notices WHERE world_id=$1",[W]),
    {ok,Snapshot}=execute(C,{ecology_surface,W,1,0,0}),
    {ok,{SR,Before}}=yonder_ecology:apply_packet(none,Snapshot),
    Before=yonder_ecology:surface(S),
    {error,revision_conflict}=execute(C,{ecology_mutate,W,1,0,0,R,[{10,#{density=>2}}],Now,Now}),
    {ok,#{packet:=Delta}}=execute(C,{ecology_mutate,W,1,0,0,R1,[{10,#{density=>2}}],Now,Now}),
    {ok,{Next,After}}=yonder_ecology:apply_packet({SR,Before},Delta),Next=SR+1,
    2=binary:at(After,10) bsr 5,
    22=byte_size(Delta),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),ok.

weather(C,W)->
    Now=erlang:system_time(second) div 60,Rain=binary:copy(<<255>>,64),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    {ok,baseline}=execute(C,{ecology_weather_region,W,1,4,4}),
    {ok,Initial}=yonder_ecology_weather:advance_grid(none,Now,Rain),
    Q=fun(Observed)->{runtime,Epoch,{ecology_weather,W,1,Now,Observed}} end,
    true=yonder_pg:ecology_request(Q(Initial)),
    {ok,#{weather:=First,input_bytes:=9272}}=execute(C,Q(Initial)),
    3080=byte_size(First),
    {ok,#{weather:=First}}=execute(C,Q(Initial)),
    {ok,OneMinute}=yonder_ecology_weather:advance_grid(Initial,Now+1,Rain),
    {ok,#{weather:=Second}}=execute(C,Q(OneMinute)),
    {ok,#{weather:=Second}}=execute(C,Q(Initial)),
    {ok,Region}=execute(C,{ecology_weather_region,W,1,4,4}),
    48=byte_size(Region),48=binary:referenced_byte_size(Region),
    {ok,#{observed:=1,rain_units:=255,baseline:=0}}=yonder_ecology_weather:decode(Region),
    %% Two hours without database admission lose no observed rainfall. Reusing
    %% the same origin also covers an earlier commit whose reply was lost.
    Deferred=lists:foldl(fun(N,S)->{ok,Next}=yonder_ecology_weather:advance_grid(S,Now+N,Rain),Next end,
        OneMinute,lists:seq(2,121)),
    {ok,#{weather:=CaughtUp}}=execute(C,Q(Deferred)),
    {ok,#{weather:=CaughtUp}}=execute(C,Q(Deferred)),
    {ok,CaughtCell}=yonder_ecology_weather:region(CaughtUp,64,32,4,4),
    {ok,#{observed:=121,rain_units:=30855,baseline:=0}}=yonder_ecology_weather:decode(CaughtCell),
    {ok,NewEpoch}=execute(C,{claim_runtime,W,1}),
    {error,stale_runtime}=execute(C,Q(Deferred)),
    {ok,ShiftedStart}=yonder_ecology_weather:advance_grid(none,Now+120,Rain),
    {ok,Shifted}=yonder_ecology_weather:advance_grid(ShiftedStart,Now+122,Rain),
    {error,{weather_rebase,CaughtUp}}=execute(C,{runtime,NewEpoch,{ecology_weather,W,1,Now+120,Shifted}}),
    RestartAt=Now+121+180*1440,
    {ok,Restart}=yonder_ecology_weather:advance_grid(none,RestartAt,Rain),
    {ok,#{weather:=Offline}}=execute(C,{runtime,NewEpoch,{ecology_weather,W,1,RestartAt,Restart}}),
    {ok,After}=yonder_ecology_weather:region(Offline,64,32,4,4),
    {ok,#{observed_minutes:=0,baseline_minutes:=259200}}=yonder_ecology_weather:exposure(CaughtCell,After,100),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
    {ok,Legacy}=execute(C,{create_world,<<"weather-legacy">>,32,32,crypto:hash(sha256,<<"weather-legacy">>)}),
    {ok,#{weather:=legacy,input_bytes:=0}}=execute(C,{ecology_weather,Legacy,1,Now,Initial}),
    not_found=execute(C,{ecology_weather_region,Legacy,1,0,0}),
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_worlds WHERE world_id=$1",[Legacy]),ok.

trees(C,W)->
    Now=erlang:system_time(second) div 60,
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_due WHERE world_id=$1",[W]),
    S=yonder_ecology:new(8,Now-200*1440),
    Summary=yonder_ecology_trees:put(yonder_ecology_trees:new(),330,1,Now-43200),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET state=$2,baseline=$3,trees=$4,tree_capacity=1 WHERE world_id=$1 AND x=0 AND y=0",
        [W,S,binary:copy(<<0,0,128,128,0,8,1,0>>,1024),Summary]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,0,0,$2,$2,$3)",
        [W,Now,yonder_ecology:candidates([330])]),
    {ok,#{births:=1,input_bytes:=Bytes,changed:=Changed}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),
    true=Bytes=<65536,true=Changed=<64,
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT natural_trees FROM yonder_ecology_pages WHERE world_id=$1 AND x=0 AND y=0",[W]),
    {ok,_,[{Id,Payload}]}=epgsql:equery(C,"SELECT id,payload FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted",[W]),
    #{natural:=true,stage:=0,planted_ms:=At}=yonder_tree_payload:decode(Payload),Now=At div 60000,
    {ok,_,[{Id}]}=epgsql:equery(C,"SELECT entity_id FROM yonder_ecology_establishments WHERE world_id=$1",[W]),
    [{Id,1,0,0}]=yonder_ecology_pg:tree_notices(C,W),
    NoticeAge=Now-1441,
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_tree_notices SET oldest_minute=$2 WHERE world_id=$1 AND entity_id=$3",[W,NoticeAge,Id]),
    {ok,#{result:=idle,oldest_due:=NoticeAge}}=yonder_ecology_pg:cycle(C,W,1,Now,none),
    {ok,#{tree_rows:=[#{id:=Id,revision:=1,deleted:=false}],tree_counts:={_,Counts}}}=
        execute(C,{ecology_tree_read,W,1,[{Id,1,0,0}]}),
    1=lists:sum(tuple_to_list(Counts)),
    %% Retry cannot repeat this identity; a full chunk cannot gain another tree.
    ok=drain_canopy(C,W,Epoch,Now,64),
    {ok,#{births:=0}}=execute(C,{runtime,Epoch,{ecology_work,W,1,Now+43200}}),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=4",[W]),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
    %% Each intermediate growth stage updates the ordinary durable entity,
    %% publishes immediately, and leaves physical pages unchanged.
    {ok,#{result:=#{growth_updates:=1,maturations:=0},tree_notices:=[{Id,2,0,0}]}}=
        execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now+57600,#{surface=>none,trees=>[{Id,1,0,0}]}}}),
    {ok,#{revision:=2,payload:=YoungPayload}}=execute(C,{get_entity,W,Id}),
    #{stage:=1}=yonder_tree_payload:decode(YoungPayload),
    ok=drain_canopy(C,W,Epoch,Now+57600,64),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_tree_notices SET oldest_minute=$2 WHERE world_id=$1 AND entity_id=$3",[W,NoticeAge,Id]),
    {ok,#{growth_updates:=1,maturations:=0}}=
        execute(C,{runtime,Epoch,{ecology_work,W,1,Now+115200}}),
    {ok,#{revision:=3,payload:=OlderPayload}}=execute(C,{get_entity,W,Id}),
    #{stage:=2}=yonder_tree_payload:decode(OlderPayload),
    {ok,#{maturations:=1,growth_updates:=1,input_bytes:=MatureBytes}}=
        execute(C,{runtime,Epoch,{ecology_work,W,1,Now+172800}}),
    true=MatureBytes=<65536,
    {ok,#{revision:=4,payload:=MaturePayload}}=execute(C,{get_entity,W,Id}),
    #{stage:=3}=yonder_tree_payload:decode(MaturePayload),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
    %% An acknowledgement for an older stage cannot erase the latest growth.
    ok=yonder_ecology_pg:tree_ack(C,W,[{Id,2,0,0}]),
    [{Id,4,0,0}]=yonder_ecology_pg:tree_notices(C,W),
    {ok,_,[{NoticeAge}]}=epgsql:equery(C,"SELECT oldest_minute FROM yonder_ecology_tree_notices WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    %% Construction protection follows the live claims transaction. Claims
    %% themselves (ownership) are not consulted by natural establishment.
    {ok,#{revision:=BeforeBuilding,state:=BeforeState,surface_revision:=BeforeSurface}}=
        execute(C,{runtime,Epoch,{ecology_read,W,1,0,0}}),
    Interrupted=yonder_ecology:edit(BeforeState,99,#{suitable_since=>Now-43200}),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET state=$2 WHERE world_id=$1 AND x=0 AND y=0",[W,Interrupted]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,'building:3:3',$2)",[W,Id]),
    {ok,#{protected:=Protected,revision:=ProtectedRevision,state:=ProtectedState,surface_revision:=BeforeSurface}}=
        execute(C,{runtime,Epoch,{ecology_read,W,1,0,0}}),
    ProtectedRevision=BeforeBuilding+1,
    #{suitable_since:=0,maintained:=Maintained}=yonder_ecology:cell(ProtectedState,99),
    true=Maintained>=Now,
    %% No worker runs between insertion and demolition. Neither an old player
    %% edit nor the old suitability timestamp may survive that interruption.
    {error,revision_conflict}=execute(C,{ecology_mutate,W,1,0,0,BeforeBuilding,
        [{99,#{suitable_since=>Now-43200}}],Now,Now}),
    true=yonder_ecology:member(99,Protected),
    {ok,1}=epgsql:equery(C,"DELETE FROM yonder_construction_claims WHERE world_id=$1 AND slot='building:3:3'",[W]),
    {ok,#{protected:=Cleared,revision:=ClearedRevision,state:=ClearedState,surface_revision:=BeforeSurface}}=
        execute(C,{runtime,Epoch,{ecology_read,W,1,0,0}}),
    ClearedRevision=ProtectedRevision+1,
    #{suitable_since:=0}=yonder_ecology:cell(ClearedState,99),
    %% Clock changes preserve every other cell and the physical/surface page.
    true=binary:part(Interrupted,0,99*24)=:=binary:part(ClearedState,0,99*24),
    true=binary:part(Interrupted,100*24,924*24)=:=binary:part(ClearedState,100*24,924*24),
    false=yonder_ecology:member(99,Cleared),
    {ok,[],[]}=epgsql:squery(C,"BEGIN"),
    _=yonder_pg:animal_apply(C,W,1,[{Id,4,1}],[{delete,Id}]),
    {ok,[],[]}=epgsql:squery(C,"COMMIT"),
    %% Delivery rereads current state after felling; it cannot replay the
    %% queued living-tree payload. Four occupancy totals are part of that read.
    {ok,#{tree_rows:=[#{id:=Id,revision:=5,deleted:=true}],tree_counts:={_,{0,0,0,0}}}}=
        execute(C,{ecology_tree_read,W,1,[{Id,4,0,0}]}),
    ok=yonder_ecology_pg:tree_ack(C,W,[{Id,4,0,0}]),
    []=yonder_ecology_pg:tree_notices(C,W),
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT natural_trees FROM yonder_ecology_pages WHERE world_id=$1 AND x=0 AND y=0",[W]),
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_tree_cells WHERE world_id=$1",[W]),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_establishments WHERE world_id=$1",[W]),
    ok.

atomic_harvest(C,W)->
    Now=erlang:system_time(second) div 60,
    {ok,#{revision:=R}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_,[{N}]}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence')",[]),
    Id=yonder_identity:entity(item,N),Item=yonder_item:new(Id,rock,30.0,20.0,stone),
    Row=#{id=>Id,kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
        payload=>yonder_transfer_pg:item_payload(Item#{tile_x=>3,tile_y=>3,ox=>0.5,oy=>0.5})},
    Op = <<"00000000-0000-0000-0000-000000000099">>,Hash=crypto:hash(sha256,Op),
    Edit=fun(Rev)->{ecology,0,0,Rev,[{99,#{harvest_due=>Now+1440,maintained=>Now}}],Now,Now+1440} end,
    Query=fun(Rev)->{mutate,W,0,Op,1,Hash,[{Id,0,0}],[{put,Row},Edit(Rev)],<<"harvested">>} end,
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,R,[{99,#{density=>1}}],Now,Now+1440}),
    {error,revision_conflict}=execute(C,Query(R)),
    not_found=execute(C,{get_entity,W,Id}),
    {ok,<<"harvested">>,committed}=execute(C,Query(R+1)),
    {ok,<<"harvested">>,replayed}=execute(C,Query(R+1)),
    {ok,#{revision:=1}}=execute(C,{get_entity,W,Id}),
    {ok,#{state:=S}}=execute(C,{ecology_read,W,1,0,0}),
    #{harvest_due:=Due}=yonder_ecology:cell(S,99),Due=Now+1440,
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),ok.

habitat_harvest(C,W)->
    Now=erlang:system_time(second) div 60,
    {ok,#{revision:=R}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,R,[{98,#{cover=>7,density=>2,harvest_due=>0}}],Now,Now}),
    {ok,_,[{N}]}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence')",[]),
    Id=yonder_identity:entity(item,N),Item=yonder_item:new(Id,reeds,30.0,1.0),
    Row=#{id=>Id,kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
        payload=>yonder_transfer_pg:item_payload(Item#{tile_x=>2,tile_y=>3,ox=>0.5,oy=>0.5})},
    Query=fun(Op,Cover)->{mutate,W,0,Op,1,crypto:hash(sha256,Op),[{Id,0,0}],
        [{put,Row},{ecology,0,0,{harvest,98,Cover},[],Now,Now+7*1440}],<<"cut reeds">>} end,
    A = <<"00000000-0000-0000-0000-000000000098">>,
    B = <<"00000000-0000-0000-0000-000000000097">>,
    true=yonder_pg:valid_request(Query(A,7)),
    {error,habitat_changed}=execute(C,Query(A,8)),
    not_found=execute(C,{get_entity,W,Id}),
    {ok,{<<"cut reeds">>,#{ecology:=Visible}},committed}=execute(C,{live_mutate,Query(A,7)}),
    true=maps:is_key({0,0},Visible),undefined=get({yonder_pg,visible_ecology}),
    {ok,<<"cut reeds">>,replayed}=execute(C,Query(A,7)),
    {mutate,_,_,_,_,_,_,Changes,Result}=Query(B,7),
    {error,habitat_exhausted}=execute(C,{mutate,W,0,B,1,crypto:hash(sha256,B),[],tl(Changes),Result}),
    {ok,#{state:=S}}=execute(C,{ecology_read,W,1,0,0}),
    #{harvest_due:=Due,fertility:= -2}=yonder_ecology:cell(S,98),Due=Now+7*1440,
    {ok,#{revision:=1}}=execute(C,{get_entity,W,Id}),
    %% A second cut after recovery changes only clocks/fertility when no worker
    %% has restored the visual density. It must not rebroadcast the whole page.
    ClockOp= <<"00000000-0000-0000-0000-000000000091">>,
    ClockQuery={mutate,W,0,ClockOp,1,crypto:hash(sha256,ClockOp),[],
        [{ecology,0,0,{harvest,98,7},[],Due,Due+7*1440}],<<"clock only">>},
    {ok,{<<"clock only">>,#{ecology:=Silent}},committed}=execute(C,{live_mutate,ClockQuery}),
    0=map_size(Silent),undefined=get({yonder_pg,visible_ecology}),
    {ok,#{state:=Later}}=execute(C,{ecology_read,W,1,0,0}),
    #{harvest_due:=LaterDue,fertility:= -4}=yonder_ecology:cell(Later,98),LaterDue=Due+7*1440,ok.

habitat_planting(C,W)->
    Now=erlang:system_time(second) div 60,I=100,
    {ok,#{revision:=R,baseline:=B}}=execute(C,{ecology_read,W,1,0,0}),
    <<Head:(I*8)/binary,_:8/binary,Tail/binary>>=B,
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET baseline=$2 WHERE world_id=$1 AND x=0 AND y=0",
        [W,<<Head/binary,1,4,160,128,0,7,0,128,Tail/binary>>]),
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,R,[{I,#{cover=>0,density=>0,harvest_due=>0}}],Now,Now}),
    Query=fun(Op,Cover)->{mutate,W,0,Op,1,crypto:hash(sha256,Op),[],
        [{ecology,0,0,{plant,I,Cover},[],Now,Now+43200}],<<"planted">>} end,
    Op= <<"00000000-0000-0000-0000-000000000096">>,
    true=yonder_pg:valid_request(Query(Op,7)),
    %% Quarry exposure cannot be covered by planting, even when generated
    %% baseline suitability still says reeds. Failed output remains atomic.
    {0,0,Corner}=yonder_ymap_stream:owner(64,32,4,3),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_corner_overlays(world_id,chunk_x,chunk_y,corner_index,revision,value) VALUES($1,0,0,$2,1,$3)",[W,Corner,<<20:32/little-signed,2,20:32/little-signed>>]),
    {error,habitat_exposed_rock}=execute(C,Query(Op,7)),
    {ok,1}=epgsql:equery(C,"DELETE FROM yonder_corner_overlays WHERE world_id=$1 AND chunk_x=0 AND chunk_y=0 AND corner_index=$2",[W,Corner]),
    {error,habitat_unsuitable}=execute(C,Query(Op,9)),
    {ok,<<"planted">>,committed}=execute(C,Query(Op,7)),
    {ok,<<"planted">>,replayed}=execute(C,Query(Op,7)),
    {error,habitat_established}=execute(C,Query(<<"00000000-0000-0000-0000-000000000095">>,7)),
    {ok,#{state:=S}}=execute(C,{ecology_read,W,1,0,0}),
    #{cover:=7,density:=0,harvest_due:=Due}=yonder_ecology:cell(S,I),Due=Now+43200,ok.

grazing_occupancy(C,W)->
    Now=erlang:system_time(millisecond),Minute=Now div 60000,I=10*32+31,
    {ok,[Id]}=execute(C,{allocate,animal,1}),
    Animal=yonder_grazing:pasture(yonder_animal:new(Id,horse,{31.5,10.5},Now,991),100,Now),
    Op=fun(N)->iolist_to_binary(io_lib:format("00000000-0000-0000-0000-~12..0B",[N])) end,
    Mutate=fun(N,Expected,Changes)->O=Op(N),execute(C,{mutate,W,0,O,1,crypto:hash(sha256,O),Expected,Changes,<<"grazing">>}) end,
    {ok,_,committed}=Mutate(7201,[{Id,0,0}],[{put,yonder_animal_pg:row(Animal)}]),
    {ok,#{revision:=R,grazers:=G}}=execute(C,{ecology_read,W,1,0,0}),
    true=yonder_ecology:member(I,G),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=true WHERE world_id=$1 AND id=$2",[W,Id]),
    {ok,#{grazers:=Hidden}}=execute(C,{ecology_read,W,1,0,0}),false=yonder_ecology:member(I,Hidden),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=false WHERE world_id=$1 AND id=$2",[W,Id]),
    {ok,#{revision:=GroundRevision,grazers:=Restored}}=execute(C,{ecology_read,W,1,0,0}),true=yonder_ecology:member(I,Restored),
    true=GroundRevision>R,
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,GroundRevision,[{I,#{cover=>9,density=>1}}],Minute,Minute}),
    {ok,_,[{true,50}]}=epgsql:equery(C,"SELECT grazing,grazing_percent FROM yonder_animal_environment_events"
        " WHERE world_id=$1 AND tile_x=31 AND tile_y=10 ORDER BY at_ms DESC LIMIT 1",[W]),
    ok=yonder_animal_pg:terrain_events(C,W,[{terrain,0,0,1,[{10*32+31,<<40:32/little-signed,0,20:32/little-signed>>}]}]),
    {ok,_,[{true,50}]}=epgsql:equery(C,"SELECT grazing,grazing_percent FROM yonder_animal_environment_events"
        " WHERE world_id=$1 AND tile_x=31 AND tile_y=10 ORDER BY at_ms DESC LIMIT 1",[W]),
    %% Crossing the page boundary updates compact occupancy without loading
    %% neighbouring animal collections; dormant ecology sees the same masks.
    Moved=yonder_animal:locate(Animal,{32.5,10.5}),
    {ok,_,committed}=Mutate(7202,[{Id,1,1}],[{put,yonder_animal_pg:row(Moved)}]),
    {ok,#{grazers:=Left}}=execute(C,{ecology_read,W,1,0,0}),false=yonder_ecology:member(I,Left),
    {ok,#{grazers:=Right}}=execute(C,{ecology_read,W,1,1,0}),true=yonder_ecology:member(320,Right),
    {ok,_,committed}=Mutate(7203,[{Id,2,1}],[{delete,Id}]),
    {ok,#{grazers:=Gone}}=execute(C,{ecology_read,W,1,1,0}),false=yonder_ecology:member(320,Gone),ok.

road_traffic(C,W)->
    Now=erlang:system_time(second) div 60,I=210,
    {ok,#{revision:=R}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,R,
        [{I,#{cover=>10,use=>1,density=>1,maintained=>Now-43200}}],Now,Now}),
    {ok,#{surface_revision:=SR}}=execute(C,{ecology_read,W,1,0,0}),
    Q={ecology_traffic,W,1,0,0,1 bsl I,Now,Now},true=yonder_pg:ecology_request(Q),
    {ok,#{traffic:=true,changed:=1,input_bytes:=Bytes}}=execute(C,Q),true=Bytes=<65536,
    {ok,#{traffic:=true,changed:=0}}=execute(C,Q),
    {ok,#{cell:=#{use:=1,density:=1,maintained:=Now}}}=execute(C,{ecology_action_cell,W,1,0,0,I,Now}),
    %% Walking maintains the road but never clears existing weeds or churns
    %% geometry/surface versions. Retrying the same observation is idempotent.
    {ok,#{surface_revision:=SR}}=execute(C,{ecology_read,W,1,0,0}),
    false=yonder_pg:valid_request({ecology_traffic,W,1,0,0,(1 bsl 65)-1,Now,Now}),ok.

field_actions(C,W)->
    Now=erlang:system_time(second) div 60,I=200,
    {ok,#{revision:=R}}=execute(C,{ecology_read,W,1,0,0}),
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,R,[{I,#{cover=>1,use=>3,fertility=> -30}}],Now,Now}),
    {ok,Soil}=execute(C,{ecology_action_cell,W,1,0,0,I,Now}),
    true=erlang:external_size({ok,Soil})=<1024,
    #{cell:=#{use:=3,fertility:= -30},protected:=false,moisture:=M,revision:=Revision}=Soil,
    true=M>=0 andalso M=<255,
    {ok,[Id]}=execute(C,{allocate,item,1}),
    Row=#{id=>Id,kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
        payload=>yonder_transfer_pg:item_payload((yonder_item:new(Id,wheat,50.0,1.0))#{tile_x=>8,tile_y=>6})},
    Plan=yonder_field:apply(#{},#{field_action=>Soil},harvest,Now*60000),
    [{X,Y,Rev,Edits,At,Due}]=maps:get(ecology,Plan),Revision=Rev,
    Op= <<"00000000-0000-0000-0000-000000000094">>,
    Q=fun(E)->{mutate,W,0,Op,1,crypto:hash(sha256,Op),[{Id,0,0}],
        [{put,Row},{ecology,X,Y,E,Edits,At,Due}],<<"harvest crop">>} end,
    %% A concurrent mutation wins first: neither stale crop output nor its
    %% fertility adjustment may escape the rolled-back player transaction.
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,Rev,[{201,#{density=>1}}],Now,Now}),
    {error,revision_conflict}=execute(C,Q(Rev)),
    not_found=execute(C,{get_entity,W,Id}),
    {ok,<<"harvest crop">>,committed}=execute(C,Q(Rev+1)),
    {ok,<<"harvest crop">>,replayed}=execute(C,Q(Rev+1)),
    {ok,#{cell:=#{use:=2,fertility:= -35,maintained:=Now}}}=
        execute(C,{ecology_action_cell,W,1,0,0,I,Now}),ok.

legacy(C,W)->
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_pages WHERE world_id=$1",[W]),
    not_found=execute(C,{ecology_read,W,1,0,0}),
    {ok,idle}=execute(C,{ecology_work,W,1,100000}),{ok,not_generated}.
seed(C,W,X,S,Now,Is)->
    {Cw,Ch}=yonder_ymap_stream:extent(64,32,{X,0}),
    Physical=binary:copy(<<40:32/little-signed,0,20:32/little-signed>>,Cw*Ch),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,0,$3)",[W,X,Physical]),
    B=binary:copy(<<0,0,128,128,0,8,0,0>>,1024),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface)"
        " VALUES($1,$2,0,$3,$4,$5,$6,64,$7)",[W,X,B,S,yonder_ecology:candidates(),binary:copy(<<255>>,128),yonder_ecology:surface(S)]),
    case Is of []->ok;_->
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,$2,0,$3,$3,$4)",
            [W,X,Now,yonder_ecology:candidates(Is)]) end.

concurrent(C,Connection,W,Now)->
    {ok,Other}=epgsql:connect(Connection),
    try
        {ok,[],[]}=epgsql:squery(C,"BEGIN"),
        {ok,_,[{R}]}=epgsql:equery(C,"SELECT revision FROM yonder_ecology_pages WHERE world_id=$1 AND x=0 AND y=0 FOR UPDATE",[W]),
        HarvestDue=Now+7*1440,
        {ok,_}=yonder_ecology_pg:mutate(C,W,0,0,R,[{1,#{harvest_due=>HarvestDue,suitable_since=>0}}],Now,Now),
        T=erlang:monotonic_time(millisecond),
        {error,lock_timeout}=execute(Other,{ecology_work,W,1,Now}),
        true=erlang:monotonic_time(millisecond)-T<100,
        {ok,[],[]}=epgsql:squery(C,"COMMIT"),
        %% Connection settings are restored even on a failed transaction.
        {ok,_,[{<<"0">>}]}=epgsql:squery(Other,"SHOW transaction_timeout"),
        {ok,_,[{<<"0">>}]}=epgsql:squery(Other,"SHOW lock_timeout"),
        {ok,_}=execute(Other,{ecology_work,W,1,Now}),
        {ok,#{state:=After}}=execute(Other,{ecology_read,W,1,0,0}),
        #{harvest_due:=HarvestDue}=yonder_ecology:cell(After,1),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1 AND x=0 AND y=0",[W])
    after epgsql:close(Other) end.

borders(C,W,Now)->
    {ok,#{revision:=R,state:=S}}=execute(C,{ecology_read,W,1,0,0}),
    S1=yonder_ecology:edit(yonder_ecology:edit(S,30,#{cover=>8}),31,#{suitable_since=>Now}),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET state=$2 WHERE world_id=$1 AND x=0 AND y=0",[W,S1]),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_due WHERE world_id=$1",[W]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,0,0,$2,$2,$3)",
        [W,Now+43200,yonder_ecology:candidates([31])]),
    {ok,#{changed:=1,revision:=Next}}=execute(C,{ecology_work,W,1,Now+43200}),true=Next=:=R+1,
    {ok,#{borders:=B,occupancy_revision:=OR}}=execute(C,{ecology_read,W,1,1,0}),8=binary:at(B,96),
    %% A player clearing that edge must invalidate the neighbour's suitability
    %% input under the same revision fence as natural spread.
    {ok,_}=execute(C,{ecology_mutate,W,1,0,0,Next,[{31,#{cover=>0,suitable_since=>0}}],Now+43200,Now+43200}),
    {ok,#{borders:=Cleared,occupancy_revision:=OR2}}=execute(C,{ecology_read,W,1,1,0}),
    0=binary:at(Cleared,96),true=OR2>OR,
    {ok,_,[{Mask}]}=epgsql:equery(C,"SELECT candidates FROM yonder_ecology_due WHERE world_id=$1 AND x=1 AND y=0",[W]),
    true=yonder_ecology:member(0,Mask),ok.

admission(_C,Connection,W,Now)->
    {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>4}),
    try
        wait_ready(2,100),
        %% One busy foreground worker means a two-worker pool cannot admit eco.
        {ok,Pool,P1}=yonder_db_pool:submit({probe,100}),
        {error,busy}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        receive {yonder_db,P1,ok}->ok after 1000->error(probe_timeout) end,
        _=yonder_db_pool:status(),
        %% A completed isolated slow query must not create a permanent
        %% cooldown under steady foreground traffic. A sampled breach still
        %% activates the bounded circuit breaker.
        {ok,Pool,AfterSlow}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        receive {yonder_db,AfterSlow,{ok,idle}}->ok after 1000->error(stale_pressure_blocked_progress) end,
        ok=yonder_db_pool:foreground_pressure(),
        {error,busy}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        timer:sleep(1050),
        %% Foreground already admitted to the mailbox wins even when its
        %% submit message follows the ecology message.
        ok=sys:suspend(Pool),
        {ok,Pool,E}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        {error,busy}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        {ok,Pool,P2}=yonder_db_pool:submit(health),
        ok=sys:resume(Pool),
        receive {yonder_db,E,{error,busy}}->ok after 1000->error(ecology_priority) end,
        receive {yonder_db,P2,ok}->ok after 1000->error(foreground_timeout) end,
        #{admitted:=0,ecology_admitted:=0,waiting:=0}=yonder_db_pool:status(),
        {ok,Pool,E2}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        receive {yonder_db,E2,{ok,idle}}->ok after 1000->error(ecology_progress) end,
        {error,busy}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now})
    after gen_server:stop(Pool) end.
admission_headroom(Connection,W,Now)->
    {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>4,queue_limit=>4}),
    try
        wait_ready(4,100),
        {ok,Pool,A}=yonder_db_pool:submit({probe,100}),
        {ok,Pool,B}=yonder_db_pool:submit({probe,100}),
        %% No request is queued, but a half-busy pool must preserve enough
        %% headroom for the next foreground burst before admitting ecology.
        {error,busy}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        receive {yonder_db,A,ok}->ok after 1000->error(headroom_foreground_timeout) end,
        receive {yonder_db,B,ok}->ok after 1000->error(headroom_foreground_timeout) end,
        _=yonder_db_pool:status(),
        {ok,Pool,E}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        receive {yonder_db,E,{ok,idle}}->ok after 1000->error(headroom_starved_ecology) end
    after gen_server:stop(Pool) end.

environment_admission(C,Connection)->
    Now=erlang:system_time(millisecond),Minute=Now div 60000,
    {ok,W}=execute(C,{create_world,<<"environment-admission">>,64,32,crypto:hash(sha256,<<"environment-admission">>)}),
    {ok,Epoch}=execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"environment-admission">>)]),
    seed(C,W,0,yonder_ecology:new(0,Minute),Minute,[]),
    Climate=yonder_climate:new(64,32,W),
    Environment=fun(At)->{runtime,Epoch,{environment,W,1,0,0,At,Climate,[]}} end,
    Ecology={runtime,Epoch,{ecology_work,W,1,Minute}},
    {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>4,queue_limit=>4}),
    try
        wait_ready(4,100),
        {ok,Pool,EcoRef}=yonder_db_pool:submit_ecology(Ecology),
        receive {yonder_db,EcoRef,{ok,idle}}->ok after 1000->error(environment_ecology_timeout) end,
        #{busy:=0,admitted:=0,ecology_admitted:=0}=yonder_db_pool:status(),
        %% Keep the successful ecology start's pacing window open for the
        %% whole test, independent of machine speed. Ordinary environmental
        %% settlement must keep committing while new ecology starts wait.
        [{ecology,E}]=ets:lookup(yonder_db_pool,ecology),
        atomics:put(E,2,erlang:monotonic_time(millisecond)+60000),
        [begin
            {error,busy}=yonder_db_pool:submit_ecology(Ecology),
            {ok,Pool,Ref}=yonder_db_pool:submit_environment(Environment(At)),
            receive {yonder_db,Ref,{ok,#{complete:=true,at:=At}}}->ok
                after 3000->error(environment_starved_by_ecology_pacing) end,
            {ok,_,[{At}]}=epgsql:equery(C,"SELECT settled_ms FROM yonder_environment_pages WHERE world_id=$1 AND x=0 AND y=0",[W])
        end||At<-[Now,Now+1000]],
        %% Foreground requests admitted while the mailbox is paused still
        %% count against headroom before any database worker receives them.
        ok=sys:suspend(Pool),
        {A,B}=try
            {ok,Pool,A0}=yonder_db_pool:submit(health),
            {ok,Pool,B0}=yonder_db_pool:submit(health),
            {error,busy}=yonder_db_pool:submit_environment(Environment(Now+2000)),
            {A0,B0}
        after ok=sys:resume(Pool) end,
        [receive {yonder_db,Ref,ok}->ok after 1000->error(environment_headroom_timeout) end||Ref<-[A,B]],
        #{busy:=0,admitted:=0}=yonder_db_pool:status(),
        ok=yonder_db_pool:foreground_pressure(),
        {error,busy}=yonder_db_pool:submit_environment(Environment(Now+2000))
    after gen_server:stop(Pool) end.

prepared_ecology_queries(Connection,W,Now)->
    {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>4}),
    wait_ready(2,100),{ok,Cache}=yonder_ecology_cache:start_link(),
    try
        #{charged:=Charged,limit:=Limit}=yonder_ecology_cache:status(),
        true=Charged>=131072+512+2*8*8192,true=Charged=<Limit,
        {ok,Pool,A}=yonder_db_pool:submit_ecology({ecology_cycle,W,1,Now,none}),
        receive {yonder_db,A,{ok,#{result:=idle}}}->ok after 1000->error(prepare_query_timeout) end,
        #{ecology_worker:=Preferred}=sys:get_state(Pool),true=is_pid(Preferred),
        [{ecology_sql_cache_prepares,Prepares}]=ets:lookup(yonder_metrics,ecology_sql_cache_prepares),
        true=Prepares>=3,
        %% Completion does not remove the global pacing window. Foreground
        %% work can still run while another background start is rejected.
        timer:sleep(260),
        {error,busy}=yonder_db_pool:submit_ecology({ecology_cycle,W,1,Now,none}),
        {ok,Pool,Foreground}=yonder_db_pool:submit(health),
        receive {yonder_db,Foreground,ok}->ok after 1000->error(pacing_blocked_foreground) end,
        timer:sleep(yonder_db_pool:ecology_interval_ms()),
        {ok,Pool,B}=yonder_db_pool:submit_ecology({ecology_cycle,W,1,Now,none}),
        receive {yonder_db,B,{ok,#{result:=idle}}}->ok after 1000->error(cached_query_timeout) end,
        #{ecology_worker:=Preferred}=sys:get_state(Pool),
        [{ecology_sql_cache_hits,Hits}]=ets:lookup(yonder_metrics,ecology_sql_cache_hits),true=Hits>=3,
        [{ecology_sql_descriptor_bytes_max,Bytes}]=ets:lookup(yonder_metrics,ecology_sql_descriptor_bytes_max),true=Bytes=<8192,
        %% The same slot retains the background role after a failed connection;
        %% no extra connection is added and a different warm worker is not used.
        exit(Preferred,kill),
        wait_replacement(Pool,Preferred,300),
        #{ecology_worker:=Replacement,workers:=Workers}=sys:get_state(Pool),
        true=is_pid(Replacement),true=maps:is_key(Replacement,Workers),2=map_size(Workers)
    after gen_server:stop(Cache),gen_server:stop(Pool) end.

wait_replacement(_,_,0)->error(background_connection_not_replaced);
wait_replacement(Pool,Old,N)->
    #{ecology_worker:=New}=sys:get_state(Pool),
    case is_pid(New) andalso New=/=Old andalso maps:get(connected,yonder_db_pool:status())=:=2 of
        true->ok;false->timer:sleep(10),wait_replacement(Pool,Old,N-1)
    end.

wait_ready(N,0)->error({pool_not_ready,N});
wait_ready(N,Retries)->case yonder_db_pool:status() of #{connected:=N}->ok;_->timer:sleep(10),wait_ready(N,Retries-1) end.

worker(C,Connection,W)->
    %% A suspended/restarted worker leaves durable work intact and admits no
    %% reads. Resuming progresses without a region process or a terrain cache.
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_due WHERE world_id=$1",[W]),
    Now=erlang:system_time(second) div 60,
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,0,0,$2,$2,$3)",
        [W,Now,yonder_ecology:candidates([0])]),
    {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>4}),
    {ok,J}=yonder_ecology_jobs:start_link(#{world=>W,generation=>1}),
    try
        wait_ready(2,100),
        #{enabled:=false,starts:=0,reserved_bytes:=0}=yonder_ecology_jobs:status(),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1",[W]),
        ok=gen_server:stop(J),
        {ok,_}=yonder_ecology_jobs:start_link(#{world=>W,generation=>1}),
        #{enabled:=false,starts:=0}=yonder_ecology_jobs:status(),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1",[W]),
        ok=yonder_ecology_jobs:set_enabled(true),wait_work(100),
        ok=yonder_ecology_jobs:set_enabled(false),
        #{enabled:=false,completed:=Done}=yonder_ecology_jobs:status(),true=Done>0,
        [{_,Sent}]=ets:lookup(yonder_metrics,ecology_database_sent_bytes),true=Sent>0,
        [{_,Received}]=ets:lookup(yonder_metrics,ecology_database_received_bytes),true=Received>0,
        []=ets:lookup(yonder_metrics,ecology_database_bytes_unavailable_jobs),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1",[W]),
        undefined=whereis(yonder_world),undefined=whereis(yonder_router)
    after gen_server:stop(yonder_ecology_jobs),gen_server:stop(Pool) end.
wait_work(0)->error(worker_no_progress);
wait_work(Retries)->case yonder_ecology_jobs:status() of
    #{completed:=N} when N>0->ok;_->timer:sleep(10),wait_work(Retries-1) end.

transaction_deadline(C,Connection,W)->
    %% Three separately short statements exceed the transaction deadline. This
    %% catches implementations that enforce only the per-statement timeout.
    Now=erlang:system_time(second) div 60,
    {ok,#{revision:=R,state:=S}}=execute(C,{ecology_read,W,1,0,0}),
    Next=yonder_ecology:edit(S,1,#{cover=>0,suitable_since=>Now-43200}),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET state=$2 WHERE world_id=$1 AND x=0 AND y=0",[W,Next]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,0,0,$2,$2,$3)",
        [W,Now,yonder_ecology:candidates([1])]),
    {ok,[],[]}=epgsql:squery(C,"CREATE FUNCTION ecology_fixture_delay() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(0.020); RETURN NEW; END $$"),
    [begin {ok,[],[]}=epgsql:squery(C,"CREATE TRIGGER ecology_delay BEFORE INSERT OR UPDATE ON "++Table++
        " FOR EACH ROW EXECUTE FUNCTION ecology_fixture_delay()") end||Table<-["yonder_ecology_due","yonder_ecology_pages","yonder_ecology_notices"]],
    {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>4}),
    try
        wait_ready(2,100),T=erlang:monotonic_time(millisecond),
        {ok,Pool,Ref}=yonder_db_pool:submit_ecology({ecology_work,W,1,Now}),
        receive {yonder_db,Ref,{error,_}}->ok after 1000->error(deadline_not_enforced) end,
        true=erlang:monotonic_time(millisecond)-T<200,
        {ok,#{revision:=R,state:=Next}}=execute(C,{ecology_read,W,1,0,0}),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_due WHERE world_id=$1 AND x=0 AND y=0",[W]),
        %% A terminated PostgreSQL session is replaced, not reused as a dead
        %% foreground worker. Work remains in the durable queue for retry.
        %% A routine ecology deadline must not remove foreground capacity for
        %% the outage retry interval (one second).
        wait_ready(2,30),ok=yonder_db_pool:request(health)
    after
        gen_server:stop(Pool),
        [{ok,[],[]}=epgsql:squery(C,"DROP TRIGGER ecology_delay ON "++Table)||Table<-["yonder_ecology_due","yonder_ecology_pages","yonder_ecology_notices"]]
    end.

mine_ecology_protection(C,W)->
    {ok,Ids}=execute(C,{allocate,item,2}),[OpeningId,DeepId]=Ids,
    Make=fun(Id,Entrance)->(yonder_item:new(Id,mine_section,50.0))#{tile_x=>3,tile_y=>3,
        fixed=>true,mining=>#{floor=>-5.0,rise=>0,dir=>0,entrance=>Entrance,geological=>{3,3,-2},
            quality=>20.0,mineral=>rock,remaining=>0,initial_reserve=>100,status=>open,support_until=>0,collapse_at=>0,links=>#{}}} end,
    Row=fun(I)->#{id=>maps:get(id,I),kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,
        chunk_x=>0,chunk_y=>0,payload=>yonder_transfer_pg:item_payload(I)} end,
    Commit=fun(N,Expected,Changes)->Op=iolist_to_binary(io_lib:format("00000000-0000-0000-0000-~12..0B",[N])),
        {ok,_,committed}=execute(C,{mutate,W,0,Op,1,crypto:hash(sha256,Op),Expected,Changes,<<"mine protection">>}) end,
    {ok,_,[{Physical}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
    Commit(201,[{OpeningId,0,0}],[{put,Row(Make(OpeningId,true))}]),
    Protected=fun()->{ok,#{protected:=Mask}}=execute(C,{ecology_read,W,1,0,0}),yonder_ecology:member(99,Mask) end,
    true=Protected(),
    Commit(202,[{OpeningId,1,1}],[{put,Row(Make(OpeningId,false))}]),false=Protected(),
    Commit(203,[{OpeningId,2,1}],[{put,Row(Make(OpeningId,true))}]),true=Protected(),
    %% A separate deep tunnel never reserves surface vegetation. Offset its
    %% floor/deposit so its ordinary mining claims do not overlap the opening.
    Deep=Make(DeepId,false),DM=maps:get(mining,Deep),
    Commit(204,[{DeepId,0,0}],[{put,Row(Deep#{mining=>DM#{floor=>-15.0,geological=>{3,3,-4}}})}]),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_mine_cells WHERE world_id=$1",[W]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,'building:3:3',$2)",[W,DeepId]),
    {ok,1}=epgsql:equery(C,"DELETE FROM yonder_construction_claims WHERE world_id=$1 AND slot='building:3:3'",[W]),
    true=Protected(),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,'building:3:3',$2)",[W,DeepId]),
    Commit(205,[{OpeningId,3,1}],[{delete,OpeningId}]),true=Protected(),
    {ok,1}=epgsql:equery(C,"DELETE FROM yonder_construction_claims WHERE world_id=$1 AND slot='building:3:3'",[W]),
    false=Protected(),
    {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_mine_cells WHERE world_id=$1",[W]),
    {ok,_,[{Physical}]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),ok.

quarry_atomic_protection(C,Connection)->
    {ok,W}=execute(C,{create_world,<<"quarry-atomic">>,2,2,crypto:hash(sha256,<<"quarry">>)}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",
        [W,binary:copy(<<100:32/little-signed,4,100:32/little-signed>>,9)]),
    Ids=[yonder_identity:entity(item,N)||N<-lists:seq(800000,800002)],
    [PickId,RockId,BuildingId]=Ids,
    Pick=yonder_item:new(PickId,metal_pickaxe,50.0),
    Located=fun(I)->I#{tile_x=>0,tile_y=>0,ox=>0.5,oy=>0.5} end,
    Row=fun(I)->#{id=>maps:get(id,I),kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,
        chunk_x=>0,chunk_y=>0,payload=>yonder_transfer_pg:item_payload(Located(I))} end,
    Building=(yonder_item:new(BuildingId,building_plan,50.0))#{tiles=>[{1,1}],sections=>#{},roofs=>#{},finished=>false},
    Make=fun(N,Expected,Changes)->Op=iolist_to_binary(io_lib:format("00000000-0000-0000-0000-~12..0B",[N])),
        {mutate,W,0,Op,1,crypto:hash(sha256,Op),Expected,Changes,<<"quarry-fixture">>} end,
    {ok,_,committed}=execute(C,Make(801,[{PickId,0,0},{BuildingId,0,0}],[{put,Row(Pick)},{put,Row(Building)}])),
    Worn=Pick#{damage=>0.5},Output=yonder_item:new(RockId,rock,30.0,20.0),
    Edit={terrain,0,0,1,[{4,<<99:32/little-signed,4,99:32/little-signed>>}]},
    Guard={quarry,1,1,{100,rock,100},{99,rock,99}},
    Q=Make(802,[{PickId,1,1},{RockId,0,0}],[{put,Row(Worn)},{put,Row(Output)},Edit,Guard]),
    {error,quarry_building_protected}=execute(C,Q),
    not_found=execute(C,{get_entity,W,RockId}),
    {ok,#{revision:=1}}=execute(C,{get_entity,W,PickId}),
    {ok,#{revision:=1}}=execute(C,{get_chunk,W,0,0}),
    {ok,_,committed}=execute(C,Make(803,[{BuildingId,1,1}],[{delete,BuildingId}])),
    %% A concurrent construction footprint lock blocks quarry admission even
    %% on an empty tile. The later query must observe the committed claim.
    {ok,Other}=epgsql:connect(Connection),
    try
        {ok,[],[]}=epgsql:squery(C,"BEGIN"),
        {ok,_,[_]}=epgsql:equery(C,"SELECT revision FROM yonder_object_chunks WHERE world_id=$1 AND x=0 AND y=0 FOR UPDATE",[W]),
        Parent=self(),Ref=make_ref(),spawn(fun()->Parent!{Ref,execute(Other,Q)} end),
        receive {Ref,_}->error(quarry_bypassed_footprint_lock) after 30->ok end,
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,'building:1:1',$2)",[W,BuildingId]),
        {ok,[],[]}=epgsql:squery(C,"COMMIT"),
        receive {Ref,{error,quarry_building_protected}}->ok after 3000->error(quarry_race_timeout) end,
        {ok,1}=epgsql:equery(C,"DELETE FROM yonder_construction_claims WHERE world_id=$1 AND slot='building:1:1'",[W]),
        {ok,_,committed}=execute(C,Q),
        {ok,_,replayed}=execute(C,Q),
        {ok,#{revision:=2}}=execute(C,{get_entity,W,PickId}),
        {ok,#{revision:=1}}=execute(C,{get_entity,W,RockId}),
        {ok,#{revision:=2,overlays:=[{4,2,<<99:32/little-signed,4,99:32/little-signed>>}]}}=execute(C,{get_chunk,W,0,0}),
        %% Construction planned before the quarry may no longer be level.
        NewBuildingId=yonder_identity:entity(item,800003),
        {error,construction_ground_changed}=execute(C,Make(804,[{NewBuildingId,0,0}],[{put,Row(Building#{id=>NewBuildingId})}])),
        MineId=yonder_identity:entity(item,800004),
        Mine=(yonder_item:new(MineId,mine_section,50.0))#{fixed=>true,mining=>#{
            floor=>5.9,rise=>0,dir=>0,entrance=>false,geological=>{0,0,1},quality=>20.0,
            mineral=>rock,remaining=>0,initial_reserve=>100,status=>open,support_until=>0,collapse_at=>0,links=>#{}}},
        {ok,_,committed}=execute(C,Make(805,[{MineId,0,0}],[{put,Row(Mine)}])),
        {error,quarry_mine_protected}=execute(C,Make(806,[{PickId,2,1}],
            [{put,Row(Worn#{damage=>1.0})},{terrain,0,0,2,[{4,<<98:32/little-signed,4,98:32/little-signed>>}]},
             {quarry,1,1,{99,rock,99},{98,rock,98}}])),
        {ok,#{revision:=2}}=execute(C,{get_entity,W,PickId}),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_pages WHERE world_id=$1",[W])
    after epgsql:close(Other) end.

%% Finishing a page sweep is not completion when the two-attempt tree budget
%% defers other already-due candidates. Their original deadline must survive.
deferred_work_keeps_age(C,W)->
    Now=erlang:system_time(second) div 60,Oldest=Now-180*1440,
    Cells=[1000,1001,1002,1003],
    Summary=lists:foldl(fun(I,T)->yonder_ecology_trees:put(T,I,1,Oldest-43200) end,
        yonder_ecology_trees:new(),Cells),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_due WHERE world_id=$1",[W]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET state=$2,baseline=$3,trees=$4,tree_capacity=64 WHERE world_id=$1 AND x=0 AND y=0",
        [W,yonder_ecology:new(0,Oldest),binary:copy(<<0,0,128,128,0,0,1,0>>,1024),Summary]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,0,0,$2,$2,$3)",
        [W,Oldest,yonder_ecology:candidates(Cells)]),
    {ok,#{births:=0,changed:=2}}=execute(C,{ecology_work,W,1,Now}),
    {ok,_,[{0,Now,Oldest}]}=epgsql:equery(C,"SELECT cursor,due_minute,oldest_minute FROM yonder_ecology_due WHERE world_id=$1 AND x=0 AND y=0",[W]),
    {ok,#{births:=0,changed:=2}}=execute(C,{ecology_work,W,1,Now}),
    Next=Now+43200,
    {ok,_,[{0,Next,Next}]}=epgsql:equery(C,"SELECT cursor,due_minute,oldest_minute FROM yonder_ecology_due WHERE world_id=$1 AND x=0 AND y=0",[W]),
    {ok,idle}=execute(C,{ecology_work,W,1,Now}),ok.


future_map_import(C)->
    Width=33,Height=2,Seed=crypto:hash(sha256,<<"future-map-format">>),
    E=#{format_version=>1,generation_version=>7,generation_seed=>Seed,
        tiles=>binary:copy(<<0,12,173,80,0,6,1,200,6>>,Width*Height),
        tree_capacity=><<256:16/little,1:16/little>>},
    Corners=maps:from_list([{{X,Y},{20,grass,10}}||Y<-lists:seq(0,Height),X<-lists:seq(0,Width)]),
    Tree=#{id=>1,type=>0,stage=>3,tile_x=>31,tile_y=>0,ox=>0.5,oy=>0.5,yaw=>0,scale=>128},
    Map=#{width=>Width,height=>Height,spawn=>{1.0,1.0,0.0},corners=>Corners,trees=>#{1=>Tree},ecology=>E},
    Path=filename:join("/tmp","yonder-ecology-import-"++integer_to_list(erlang:unique_integer([positive]))++".ymap"),
    try
        ok=yonder_map:save(Path,Map),
        {ok,W,#{chunks:=2,trees:=1}}=yonder_world_admin:prepare(C,<<"future-ecology-map">>,Path),
        {ok,_,[{1,Seed,7}]}=epgsql:equery(C,"SELECT format_version,generation_seed,generation_version FROM yonder_ecology_worlds WHERE world_id=$1",[W]),
        {ok,_,[{false}]}=epgsql:equery(C,"SELECT active FROM yonder_worlds WHERE id=$1",[W]),
        {ok,_,[{State,Protected,Borders,1,TreeBorders}]}=epgsql:equery(C,"SELECT state,protected,borders,tree_capacity,tree_borders FROM yonder_ecology_pages WHERE world_id=$1 AND x=1 AND y=0",[W]),
        #{cover:=6}=yonder_ecology:cell(State,0),
        false=yonder_ecology:member(0,Protected),true=yonder_ecology:member(1,Protected),
        false=yonder_ecology:member(32,Protected),true=yonder_ecology:member(64,Protected),
        6=binary:at(Borders,96),<<1:32/little>>=binary:part(TreeBorders,96*4,4),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT natural_trees FROM yonder_ecology_pages WHERE world_id=$1 AND x=0 AND y=0",[W]),
        {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_tree_cells WHERE world_id=$1",[W]),
        {ok,_,Physical}=epgsql:equery(C,"SELECT x,y,revision,snapshot_revision,snapshot FROM yonder_chunks WHERE world_id=$1 ORDER BY x,y",[W]),
        ok=yonder_map:save(Path,maps:remove(ecology,Map)),
        {ok,Legacy,_}=yonder_world_admin:prepare(C,<<"legacy-map-stays-legacy">>,Path),
        %% Fishing habitat import advances both revisions; ecology must add no
        %% geometry changes or extra revision beyond the ordinary legacy import.
        {ok,_,Physical}=epgsql:equery(C,"SELECT x,y,revision,snapshot_revision,snapshot FROM yonder_chunks WHERE world_id=$1 ORDER BY x,y",[Legacy]),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_worlds WHERE world_id=$1",[Legacy]),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_pages WHERE world_id=$1",[Legacy]),
        %% An authored map exceeding its declared capacity cannot be published.
        %% Import may leave an incomplete inactive world for administrative
        %% inspection, but its failed tree transaction must leave no entity.
        Bad=Map#{ecology=>E#{tree_capacity=><<0:16/little,1:16/little>>}},
        ok=yonder_map:save(Path,Bad),
        {error,object_density_budget}=yonder_world_admin:prepare(C,<<"over-capacity-ecology-map">>,Path),
        {ok,_,[{Failed,false,false}]}=epgsql:equery(C,"SELECT w.id::text,w.active,i.complete FROM yonder_worlds w"
            " JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.name=$1",[<<"over-capacity-ecology-map">>]),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[Failed]),
        {error,replacement_not_ready}=yonder_world_admin:publish(C,Failed),
        {ok,_,Physical}=epgsql:equery(C,"SELECT x,y,revision,snapshot_revision,snapshot FROM yonder_chunks WHERE world_id=$1 ORDER BY x,y",[W]),
        io:format("PASS explicit future-map metadata import; legacy world unchanged~n")
    after file:delete(Path) end.

%% Shade may wake ground cells after a birth/growth event. They remain bounded
%% work and must neither duplicate tree identities nor prevent eventual idle.
drain_canopy(_,_,_,_,0)->error(canopy_did_not_settle);
drain_canopy(C,W,Epoch,Now,N)->
    case execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}) of
        {ok,idle}->ok;
        {ok,#{births:=0,changed:=Changed,input_bytes:=Bytes}} when Changed=<64,Bytes=<65536->
            drain_canopy(C,W,Epoch,Now,N-1)
    end.

drain_ecology(_,_,_,_,0)->error(ecology_did_not_settle);
drain_ecology(C,W,Epoch,Now,N)->
    case execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}) of
        {ok,idle}->ok;
        {ok,#{births:=Births,changed:=Changed,input_bytes:=Bytes}} when Births=<2,Changed=<64,Bytes=<65536->
            drain_ecology(C,W,Epoch,Now,N-1)
    end.

%% These offline fixtures deliberately exercise wrapped runtime transactions.
%% Give them an explicit bounded maintenance scope instead of online sessions.
execute(C,{runtime,_,Q}=Request) when element(1,Q)=:=ecology_work; element(1,Q)=:=ecology_cycle ->
    yonder_simulation_interest:with_scope(element(2,Q),[{0,0},{1,0}],
        fun()->yonder_pg:execute(C,Request) end);
execute(C,Request)->yonder_pg:execute(C,Request).

dormant_chunks_preserve_due_work(C)->
    {ok,W}=yonder_pg:execute(C,{create_world,<<"dormant-ecology">>,64,32,crypto:hash(sha256,<<"dormant">>)}),
    {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"dormant-seed">>)]),
    Started=100000,Now=Started+10*365*1440,
    Initial=lists:foldl(fun(I,S)->yonder_ecology:edit(S,I,#{use=>2,maintained=>Started}) end,
        yonder_ecology:new(8,Started),lists:seq(0,99)),
    seed(C,W,0,Initial,Started,lists:seq(0,99)),
    seed(C,W,1,yonder_ecology:edit(yonder_ecology:new(8,Started),0,#{use=>2}),Started+1,[0]),
    Work=fun(Keys)->yonder_simulation_interest:with_scope(W,Keys,
        fun()->yonder_pg:execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}) end) end,
    Frozen=fun()->{ok,_,Rows}=epgsql:equery(C,
        "SELECT p.revision,p.state,d.due_minute,d.oldest_minute,d.candidates,d.cursor,d.next_minute"
        " FROM yonder_ecology_pages p JOIN yonder_ecology_due d USING(world_id,x,y)"
        " WHERE p.world_id=$1 AND p.x=0 AND p.y=0",[W]),Rows end,
    Before=Frozen(),
    %% The earlier dormant queue head cannot starve the interested chunk.
    {ok,#{chunk:={1,0},changed:=1}}=Work([{1,0}]),Before=Frozen(),
    {ok,idle}=Work([{1,0}]),Before=Frozen(),
    {ok,#{result:=idle,oldest_due:=none}}=yonder_simulation_interest:with_scope(W,[],
        fun()->yonder_pg:execute(C,{runtime,Epoch,{ecology_cycle,W,1,Now,none}}) end),
    Before=Frozen(),
    %% No router and no explicit maintenance scope cannot advance runtime work.
    {ok,idle}=yonder_pg:execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}),Before=Frozen(),
    {ok,#{chunk:={0,0},changed:=60}}=Work([{0,0}]),
    Partial=[{_,_,Now,Started,_,60,_}]=Frozen(),
    {ok,idle}=Work([]),Partial=Frozen(),
    {ok,#{chunk:={0,0},changed:=40}}=Work([{0,0}]),
    []=Frozen(),
    {ok,#{state:=Recovered}}=yonder_pg:execute(C,{ecology_read,W,1,0,0}),
    [#{use:=0}=yonder_ecology:cell(Recovered,I)||I<-lists:seq(0,99)],
    {ok,idle}=Work([{0,0}]),
    io:format("PASS dormant ecology: inactive due head, frozen clocks/cursor, bounded elapsed catch-up and no runtime fallback~n").

dormant_backlog_does_not_expand_scope(C)->
    {ok,W}=yonder_pg:execute(C,{create_world,<<"dormant-ecology-backlog">>,1024,1024,
        crypto:hash(sha256,<<"dormant-backlog">>)}),
    {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"backlog-seed">>)]),
    Corner= <<40:32/little-signed,0,20:32/little-signed>>,
    {ok,1024}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot)"
        " SELECT $1,x,y,CASE WHEN x=31 AND y=31 THEN $4::bytea"
        " WHEN x=31 OR y=31 THEN $3::bytea ELSE $2::bytea END"
        " FROM generate_series(0,31) x CROSS JOIN generate_series(0,31) y",
        [W,binary:copy(Corner,1024),binary:copy(Corner,1056),binary:copy(Corner,1089)]),
    Started=100000,Now=Started+10*365*1440,
    State=yonder_ecology:edit(yonder_ecology:new(8,Started),0,#{use=>2}),
    {ok,1024}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface)"
        " SELECT world_id,x,y,$2,$3,$4,$5,0,$6 FROM yonder_chunks WHERE world_id=$1",
        [W,binary:copy(<<0,0,128,128,0,8,0,0>>,1024),State,
         yonder_ecology:candidates(),binary:copy(<<255>>,128),yonder_ecology:surface(State)]),
    {ok,1024}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)"
        " SELECT world_id,x,y,$2::bigint+CASE WHEN x=31 AND y=31 THEN 1 ELSE 0 END,$2,$3"
        " FROM yonder_ecology_pages WHERE world_id=$1",[W,Started,yonder_ecology:candidates([0])]),
    %% Inspect the actual bounded head shape against the synthetic backlog.
    %% MATERIALIZED + the lateral LIMIT preserves one PK lookup per live key.
    {ok,_,PlanRows}=epgsql:equery(C,"EXPLAIN (ANALYZE,BUFFERS) WITH interested AS MATERIALIZED"
        " (SELECT DISTINCT x,y FROM unnest($3::integer[],$4::integer[]) k(x,y)),"
        " head AS MATERIALIZED (SELECT d.* FROM interested i CROSS JOIN LATERAL"
        " (SELECT * FROM yonder_ecology_due WHERE world_id=$1 AND x=i.x AND y=i.y AND due_minute<=$2 LIMIT 1) d"
        " ORDER BY d.due_minute,d.x,d.y LIMIT 1) SELECT * FROM head",[W,Now,[31],[31]]),
    Plan=iolist_to_binary([[Line,<<"\n">>]||{Line}<-PlanRows]),
    true=binary:match(Plan,<<"Index Scan using yonder_ecology_due_pkey">>)=/=nomatch,
    ok=file:write_file("/tmp/yonder-ecology-interest-plan.txt",Plan),
    {ok,#{chunk:={31,31},changed:=1}}=yonder_simulation_interest:with_scope(W,[{31,31}],
        fun()->yonder_pg:execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}) end),
    {ok,_,[{1023,Started,Started}]}=epgsql:equery(C,
        "SELECT count(*),min(due_minute),max(due_minute) FROM yonder_ecology_due WHERE world_id=$1",[W]),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_pages WHERE world_id=$1 AND revision<>1",[W]),
    {ok,idle}=yonder_simulation_interest:with_scope(W,[],
        fun()->yonder_pg:execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}) end),
    {ok,#{chunk:={0,0},changed:=1}}=yonder_simulation_interest:with_scope(W,[{0,0}],
        fun()->yonder_pg:execute(C,{runtime,Epoch,{ecology_work,W,1,Now}}) end),
    {ok,_,[{1022}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_pages WHERE world_id=$1 AND revision=1",[W]),
    io:format("PASS ecology interest: one active page bypasses 1023 older dormant due rows without advancing them~n").

dormant_tree_attempt_rolls_back_touch(C,Connection)->
    {ok,W}=yonder_pg:execute(C,{create_world,<<"ecology-leave-during-birth">>,64,32,
        crypto:hash(sha256,<<"leave-during-birth">>)}),
    {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"leave-seed">>)]),
    Now=500000,State=yonder_ecology:new(6,Now-180*1440),
    seed(C,W,0,State,Now,[330]),
    Summary=yonder_ecology_trees:put(yonder_ecology_trees:new(),330,1,Now-43200),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$2,baseline=$3 WHERE world_id=$1 AND x=0",
        [W,Summary,binary:copy(<<0,0,128,128,0,6,1,0>>,1024)]),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_object_chunks(world_id,x,y,revision) VALUES($1,0,0,7)",[W]),
    Tables=[yonder_player_replicas,yonder_region_routes,yonder_player_subscriptions,yonder_chunk_subscribers],
    Previous=persistent_term:get({yonder_router,boot},undefined),
    [ets:new(T,[named_table,public,case T of yonder_chunk_subscribers->bag;_->set end])||T<-Tables],
    true=register(yonder_router,self()),
    persistent_term:put({yonder_router,boot},#{context=>#{world=>W,runtime_epoch=>Epoch},width=>64,height=>32}),
    ets:insert(yonder_region_routes,{{0,0},self(),testing}),
    ets:insert(yonder_player_replicas,{1,#{region=>{0,0},owner=>self(),token=>testing}}),
    ets:insert(yonder_player_subscriptions,{{1,self()},sets:from_list([{0,0}],[{version,2}])}),
    ets:insert(yonder_chunk_subscribers,{{0,0},1,self()}),
    Parent=self(),
    try
        {ok,[],[]}=epgsql:squery(C,"BEGIN"),
        {ok,_,[{7}]}=epgsql:equery(C,"SELECT revision FROM yonder_object_chunks WHERE world_id=$1 AND x=0 AND y=0 FOR UPDATE",[W]),
        spawn_link(fun()->
            {ok,Other}=epgsql:connect(Connection),
            try
                {ok,_,[{Backend}]}=epgsql:equery(Other,"SELECT pg_backend_pid()",[]),Parent!{birth_backend,Backend},
                Result=epgsql:with_transaction(Other,fun(_)->
                    put({yonder_pg,runtime_epoch},Epoch),put({yonder_pg,region_owner},animal_background),
                    try yonder_ecology_pg:work(Other,W,1,Now)
                    after erase({yonder_pg,runtime_epoch}),erase({yonder_pg,region_owner}) end
                end,#{ensure_committed=>true,reraise=>true}),
                Parent!{birth_finished,Result}
            after epgsql:close(Other) end
        end),
        receive {birth_backend,Backend}->wait_birth_lock(C,Backend,500) after 5000->error(no_birth_backend) end,
        %% The worker already selected the interested chunk and is waiting in
        %% object admission. Remove interest, then let its revision touch run.
        ets:delete(yonder_player_replicas,1),
        {ok,[],[]}=epgsql:squery(C,"COMMIT"),
        receive {birth_finished,{ok,idle}}->ok after 5000->error(inactive_birth_not_cancelled) end,
        {ok,_,[{7}]}=epgsql:equery(C,"SELECT revision FROM yonder_object_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]),
        {ok,_,[{1,State,Summary}]}=epgsql:equery(C,"SELECT revision,state,trees FROM yonder_ecology_pages WHERE world_id=$1 AND x=0 AND y=0",[W]),
        {ok,_,[{Now,Now,0}]}=epgsql:equery(C,"SELECT due_minute,oldest_minute,cursor FROM yonder_ecology_due WHERE world_id=$1",[W]),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W]),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_region_owners WHERE world_id=$1",[W]),
        io:format("PASS ecology leave race: pre-validation object/region writes roll back with cancelled birth~n")
    after
        epgsql:squery(C,"ROLLBACK"),unregister(yonder_router),[ets:delete(T)||T<-Tables],
        case Previous of undefined->persistent_term:erase({yonder_router,boot});
            _->persistent_term:put({yonder_router,boot},Previous) end
    end.
wait_birth_lock(_,_,0)->error(birth_not_waiting_on_object_lock);
wait_birth_lock(C,Backend,N)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT wait_event_type FROM pg_stat_activity WHERE pid=$1",[Backend]),
    case Rows of [{<<"Lock">>}]->ok;_->timer:sleep(2),wait_birth_lock(C,Backend,N-1) end.
