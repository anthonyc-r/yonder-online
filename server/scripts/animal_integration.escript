#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Port])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),{ok,_}=application:ensure_all_started(epgsql),
    Opt=#{host=>"127.0.0.1",port=>list_to_integer(Port),username=>"yonder_test",database=>"postgres"},
    put(connection_options,Opt),{ok,C}=epgsql:connect(Opt),
    try run(C) after epgsql:close(C) end.
run(C)->
    ok=yonder_pg:migrate(C),ok=yonder_pg:migrate(C),ok=yonder_pg:ready(C),
    application:set_env(yonder,animals,#{spawn_budget=>0}),
    {ok,W}=yonder_pg:execute(C,{create_world,<<"animals">>,512,512,crypto:hash(sha256,<<"animals">>)}),
    {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_imports(world_id,spawn_x,spawn_y,spawn_yaw,complete) VALUES($1,250,250,0,true)",[W]),
    [begin Bin=binary:copy(<<10:32/little-signed,0,0:32/little-signed>>,(32+case X of 15->1;_->0 end)*(32+case Y of 15->1;_->0 end)), {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,$3,$4)",[W,X,Y,Bin]) end||X<-lists:seq(0,15),Y<-lists:seq(0,15)],
    yonder_simulation_interest:with_scope(W,[{X,Y}||X<-lists:seq(0,15),Y<-lists:seq(0,15)],
        fun()->run_ready(C,W,Epoch) end),
    dormancy(C,W,Epoch),
    natural_cover_encounters(C),
    tack_persistence(C).
run_ready(C,W,Epoch)->
    Now=erlang:system_time(millisecond),
    [Male,Female,Child]=allocate(C,animal,3),
    M=owned(yonder_animal:new(Male,rabbit,{10.5,10.5},Now,1),male),
    F=owned(yonder_animal:new(Female,rabbit,{10.5,10.5},Now,2),female),
    {ok,_,Preg}=yonder_animal:breed(M,F,Child,Now,42),
    seed(C,W,[M,Preg]),
    2=count(C,W),
    #{due:=Due}=maps:get(pregnancy,maps:get(animal,Preg)),
    {ok,Resources}=work(C,W,Epoch,Due),true=Resources=/=[],3=count(C,W),
    {ok,_}=work(C,W,Epoch,Due),3=count(C,W),
    {ok,#{entity:=#{kind:=animal}}}=yonder_pg:execute(C,{get_entity_state,W,1,Child}),
    {ok,Bundle}=yonder_pg:execute(C,{object_bundle,W,1,0,0}),
    3=length([I||{item,#{animal:=_}=I}<-maps:get(surface,Bundle)]),
    {error,stale_runtime}=work(C,W,Epoch+1,Due),
    io:format("PASS persisted inheritance, birth exactly once, chunk loading, runtime fence~n"),
    [Feeder,FoodId]=allocate(C,item,2),
    Food=yonder_item:new(FoodId,raw_meat,100.0,0.2),
    Container=(yonder_item:new(Feeder,animal_feeder,100.0))#{tile_x=>12,tile_y=>12,ox=>0.5,oy=>0.5,contents=>[Food]},
    [D1,D2]=allocate(C,animal,2),
    Dogs=[begin I=yonder_animal:new(Id,dog,{12.5,12.5},Now,Id),A=maps:get(animal,I),
        I#{animal=>A#{fed_until=>Now+1000,feeder=>Feeder}} end||Id<-[D1,D2]],
    seed(C,W,[Container|Dogs]),
    CR=(yonder_animal_pg:row(Food#{tile_x=>12,tile_y=>12}))#{container_id=>Feeder},
    {ok,FR}=yonder_pg:execute(C,{get_entity,W,Feeder}),
    mutate(C,W,[{FoodId,0,0},yonder_animal_pg:lock(FR)],[{put,CR}]),
    {ok,StockedFR}=yonder_pg:execute(C,{get_entity,W,Feeder}),
    {error,revision_conflict}=yonder_pg:execute(C,request(W,[{FoodId,1,1},yonder_animal_pg:lock(StockedFR)],[{delete,FoodId}])),
    {ok,_,[{StockAt}]}=epgsql:equery(C,"SELECT at_ms FROM yonder_animal_feed_events WHERE world_id=$1 AND feeder_id=$2",[W,Feeder]),
    {Leaving,[]}=yonder_animal:advance(hd(Dogs),StockAt+1),LA=maps:get(animal,Leaving),
    {error,revision_conflict}=yonder_pg:execute(C,request(W,[{D1,1,1}],[{put,yonder_animal_pg:row(Leaving#{animal=>LA#{feeder=>0}})}])),
    {ok,_}=work(C,W,Epoch,Now+1000),
    {ok,_}=work(C,W,Epoch,Now+1000),
    {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,FoodId}),
    {ok,NewFR}=yonder_pg:execute(C,{get_entity,W,Feeder}),
    #{contents_order:=[]}=binary_to_term(maps:get(payload,NewFR),[safe]),
    DogBodies=[body(C,W,Id)||Id<-[D1,D2]],
    1=length([A||#{animal:=A}<-DogBodies,maps:get(fed_until,A)>Now+1000]),
    io:format("PASS shared feeder ration consumed once with atomic container order~n"),
    {ok,_}=work(C,W,Epoch,Now+1000+24*3600000),
    1=length([R||Id<-[D1,D2],{ok,#{deleted:=true}=R}<-[yonder_pg:execute(C,{get_entity,W,Id})]]),
    Before=count(C,W),{ok,_}=work(C,W,Epoch,Now+1000+24*3600000),Before=count(C,W),
    io:format("PASS starvation produces one carcass and updates population~n"),
    {ok,MR}=yonder_pg:execute(C,{get_entity,W,Male}),Old=body(C,W,Male),
    Moved=yonder_animal:locate(Old,{260.5,10.5}),Row=(yonder_animal_pg:row(Moved))#{owner_epoch=>maps:get(owner_epoch,MR)+1},
    mutate(C,W,[yonder_animal_pg:lock(MR)],[{put,Row}]),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT population FROM yonder_animal_population WHERE world_id=$1 AND region_x=1 AND region_y=0 AND species=0",[W]),
    {error,revision_conflict}=yonder_pg:execute(C,request(W,[yonder_animal_pg:lock(MR)],[{put,Row}])),
    io:format("PASS region transfer counts and competing stale write rejection~n"),
    %% Migration handles old live-item identity once, preserving carcasses.
    [LegacyId]=allocate(C,item,1),Legacy=(yonder_item:new(LegacyId,deer,60.0))#{tile_x=>14,tile_y=>14,ox=>0.5,oy=>0.5},
    seed(C,W,[Legacy]),
    ok=epgsql:with_transaction(C,fun(_)->yonder_animal_pg:migrate(C) end),
    {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,LegacyId}),
    N=count(C,W),ok=epgsql:with_transaction(C,fun(_)->yonder_animal_pg:migrate(C) end),N=count(C,W),
    io:format("PASS legacy animal conversion is idempotent~n"),
    %% A terrain change ends historical grazing at its effective event time.
    [Grazer]=allocate(C,animal,1),Past=yonder_animal:new(Grazer,horse,{20.5,20.5},Now-5*86400000,99),
    PA=maps:get(animal,Past),seed(C,W,[Past#{animal=>PA#{grazing=>true}}]),
    {ok,GR}=yonder_pg:execute(C,{get_entity,W,Grazer}),
    {ok,#{revision:=TerrainRevision}}=yonder_pg_terrain:get(C,W,0,0),
    Edits=[{Y*32+X,<<10:32/little-signed,1,0:32/little-signed>>}||X<-[20,21],Y<-[20,21]],
    mutate(C,W,[yonder_animal_pg:lock(GR)],[{terrain,0,0,TerrainRevision,Edits}]),
    {ok,_,[{At,false}]}=epgsql:equery(C,"SELECT at_ms,grazing FROM yonder_animal_environment_events WHERE world_id=$1 AND tile_x=20 AND tile_y=20",[W]),
    [begin {ok,_}=work(C,W,Epoch,At+1000) end||_<-lists:seq(1,12)],
    #{animal:=Settled}=body(C,W,Grazer),false=maps:get(grazing,Settled),
    Until=At+round(yonder_animal:cfg(fullness_ms)*yonder_animal:food_multiplier(Past)),Until=maps:get(fed_until,Settled),
    true=maps:get(health,Settled)>0,
    io:format("PASS offline pasture changes preserve effective feeding time~n"),
    %% Notices replay until acknowledged; an old acknowledgement cannot erase a
    %% newer publication for the same resource.
    {ok,Notices}=work(C,W,Epoch,At+1000),true=Notices=/=[],
    {B,V}=hd(Notices),{ok,1}=epgsql:equery(C,"UPDATE yonder_animal_notices SET revision=revision+1 WHERE world_id=$1 AND resource=$2",[W,B]),
    ok=yonder_pg:execute(C,{runtime,Epoch,{animal_ack,W,1,Notices}}),
    {ok,_,[{V1}]}=epgsql:equery(C,"SELECT revision FROM yonder_animal_notices WHERE world_id=$1 AND resource=$2",[W,B]),true=V1=:=V+1,
    {ok,_}=epgsql:equery(C,"UPDATE yonder_animal_population SET population=population+1 WHERE world_id=$1 AND region_x=1 AND region_y=0 AND species=0",[W]),
    epgsql:with_transaction(C,fun(_)->yonder_animal_pg:reconcile(C,W,{-1,-1,-1},16) end),
    {ok,_,[{1}]}=epgsql:equery(C,"SELECT population FROM yonder_animal_population WHERE world_id=$1 AND region_x=1 AND region_y=0 AND species=0",[W]),
    io:format("PASS publication retry fencing and paged population repair~n"),
    [Dad,Mum,Kid1,Kid2]=allocate(C,animal,4),BreedAt=erlang:system_time(millisecond),
    DadI=owned(yonder_animal:new(Dad,dog,{22.5,22.5},BreedAt,12),male),
    MumI=owned(yonder_animal:new(Mum,dog,{22.5,22.5},BreedAt,13),female),seed(C,W,[DadI,MumI]),
    Queries=[begin {ok,DM,DF}=yonder_animal:breed(DadI,MumI,Kid,BreedAt,Kid),
        request(W,[{Dad,1,1},{Mum,1,1}],[{put,yonder_animal_pg:row(DM)},{put,yonder_animal_pg:row(DF)}]) end||Kid<-[Kid1,Kid2]],
    Parent=self(),Opt=get(connection_options),
    [spawn_link(fun()->{ok,Conn}=epgsql:connect(Opt),R=yonder_pg:execute(Conn,{runtime,Epoch,Q}),epgsql:close(Conn),Parent!{bred,Q,R} end)||Q<-Queries],
    Results=[receive {bred,Q,R}->{Q,R} after 5000->error(breeding_timeout) end||_<-Queries],
    [{Winner,{ok,Receipt,committed}}]=[{Q,R}||{Q,{ok,_,committed}=R}<-Results],
    [{_,{error,revision_conflict}}]=[{Q,R}||{Q,{error,_}=R}<-Results],
    {ok,Receipt,replayed}=yonder_pg:execute(C,{runtime,Epoch,Winner}),
    #{animal:=#{pregnancy:=#{child:=#{id:=Won}}}}=body(C,W,Mum),true=lists:member(Won,[Kid1,Kid2]),
    io:format("PASS concurrent conception has one winner and replay preserves the conceived identity~n"),
    competing_taming(C,W,Epoch),
    handling_roundtrip(C,W,Epoch),
    hungry_arrival(C,W,Epoch),
    priority_habitat(C,W,Epoch),
    ok=yonder_animal_pg:prepare_habitat(C,W),
    application:set_env(yonder,animals,#{spawn_budget=>2}),BeforeSpawn=count(C,W),
    {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,erlang:system_time(millisecond)}}),
    Spawned=count(C,W)-BeforeSpawn,true=Spawned>0,true=Spawned=<2,
    undefined=whereis(yonder_world),undefined=whereis(yonder_router),
    io:format("PASS bounded replenishment from prepared habitat without region activation~n"),
    forest_spawning(C,W,Epoch),
    new_feeder_without_activation(C,W,Epoch),
    queued_feeder_chronology(C,W,Epoch),
    simultaneous_outage(C,W,Epoch).
owned(I,Sex)->A=maps:get(animal,I),I#{animal=>A#{owner=>1,sex=>Sex,genes=>maps:map(fun(_,_) -> {0,0} end,maps:get(genes,A))}}.
allocate(C,K,N)->{ok,Ids}=yonder_pg:execute(C,{allocate,K,N}),Ids.
seed(C,W,Is)->mutate(C,W,[{maps:get(id,I),0,0}||I<-Is],[{put,yonder_animal_pg:row(I)}||I<-Is]).
mutate(C,W,Locks,Writes)->{ok,_,committed}=yonder_pg:execute(C,request(W,Locks,Writes)),ok.
request(W,Locks,Writes)->{mutate,W,element(1,hd(Locks)),yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
    crypto:hash(sha256,term_to_binary(Writes)),Locks,Writes,<<>>}.
work(C,W,Epoch,At)->yonder_pg:execute(C,{runtime,Epoch,{animal_work,W,1,At}}).
body(C,W,Id)->{ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),#{item:=I}=binary_to_term(maps:get(payload,R),[safe]),I#{id=>Id}.
count(C,W)->{ok,_,[{N}]}=epgsql:equery(C,"SELECT sum(population)::bigint FROM yonder_animal_population WHERE world_id=$1",[W]),N.

hungry_arrival(C,W,Epoch)->
    [Fid,FoodId]=allocate(C,item,2),[Id]=allocate(C,animal,1),
    Food=yonder_item:new(FoodId,raw_meat,100.0,0.2),
    F=(yonder_item:new(Fid,animal_feeder,100.0))#{tile_x=>24,tile_y=>24,ox=>0.5,oy=>0.5,contents=>[Food]},
    seed(C,W,[F]),
    mutate(C,W,[{Fid,1,1},{FoodId,0,0}],[{put,(yonder_animal_pg:row(Food#{tile_x=>24,tile_y=>24}))#{container_id=>Fid}}]),
    {ok,_}=work(C,W,Epoch,erlang:system_time(millisecond)),
    At=erlang:system_time(millisecond),I=yonder_animal:new(Id,dog,{24.5,24.5},At,11),A=maps:get(animal,I),
    Hungry=I#{animal=>A#{health=>50.0,genes=>maps:map(fun(_,_) -> {0,0} end,maps:get(genes,A)),
        fed_until=>At-12*3600000,last_at=>At-12*3600000}},seed(C,W,[Hungry]),
    {Settled,[]}=yonder_animal:advance(Hungry,At),SA=maps:get(animal,Settled),
    mutate(C,W,[{Id,1,1}],[{put,yonder_animal_pg:row(Settled#{animal=>SA#{feeder=>Fid}})}]),
    {ok,_}=work(C,W,Epoch,At),{ok,_}=work(C,W,Epoch,At),
    #{animal:=Fed}=body(C,W,Id),true=maps:get(fed_until,Fed)>At,true=maps:get(health,Fed)>0,
    {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,FoodId}),
    io:format("PASS hungry feeder arrival schedules a ration and queued food prevents premature departure~n").

handling_roundtrip(C,W,Epoch)->
    [Actor]=allocate(C,player,1),[HorseId]=allocate(C,animal,1),[RopeId]=allocate(C,item,1),
    Now=erlang:system_time(millisecond),Rope=yonder_item:new(RopeId,rope,80.0),
    P=(yonder_player:new(<<"mounted-player">>,{28.5,28.5}))#{id=>Actor,entity_id=>Actor,inventory=>[Rope],selected=>0},
    Horse=yonder_animal:new(HorseId,horse,{28.5,28.5},Now,HorseId),
    PR=#{id=>Actor,kind=>player,container_id=>null,owner_epoch=>1,region_x=>0,region_y=>0,
        chunk_x=>0,chunk_y=>0,payload=>yonder_transfer_pg:player_snapshot_payload(P)},
    RR=(yonder_animal_pg:row(Rope#{tile_x=>28,tile_y=>28}))#{container_id=>Actor,payload=>yonder_transfer_pg:item_payload(Rope)},
    mutate(C,W,[{Actor,0,0},{RopeId,0,0},{HorseId,0,0}],
        [{put,PR},{put,RR},{put,yonder_animal_pg:row(Horse)}]),
    Read=fun()->maps:from_list([begin {ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),{Id,R} end||Id<-[Actor,RopeId,HorseId]]) end,
    Commit=fun(Plan)->
        Op=yonder_commands:uuid(crypto:strong_rand_bytes(16)),Hash=crypto:hash(sha256,term_to_binary(Plan)),
        {ok,Q}=case maps:is_key(move,Plan) of
            true->yonder_transfer_pg:request(W,1,Op,Hash,Plan,Read());
            false->yonder_economy_pg:request(W,1,Op,Hash,Plan,Read(),#{}) end,
        {ok,Receipt,committed}=yonder_pg:execute(C,{runtime,Epoch,Q}),
        {ok,Receipt,replayed}=yonder_pg:execute(C,{runtime,Epoch,Q}),
        {error,revision_conflict}=yonder_pg:execute(C,{runtime,Epoch,setelement(4,Q,yonder_commands:uuid(crypto:strong_rand_bytes(16)))}),
        After=maps:get(player,Plan),
        {ok,SavedRow}=yonder_pg:execute(C,{get_entity,W,Actor}),
        {ok,Life}=yonder_checkpoints:restore(1,SavedRow,none),
        Restored=yonder_animal_handling:normalize(maps:merge(After,Life)),
        Restored
    end,
    World=fun(I)->#{items=>#{HorseId=>I},width=>40,height=>40,walls=>#{},expansion_walls=>#{},
        corners=>maps:from_list([{{X,Y},{10,grass,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])} end,
    Action=fun(Player,I,A)->
        {ok,Plan}=yonder_animal_actions:plan(World(I),Player,A,HorseId,0,<<>>,Now,fun(_)->error(unexpected_allocation) end),
        {Commit(Plan),body(C,W,HorseId)}
    end,
    {Leading,Led}=Action(P,Horse,744),#{animal:=HorseId,rope:=RopeId}=maps:get(animal_lead,Leading),
    Deactivated=Commit(yonder_economy:plan(Leading,Leading#{selected=>none},[])),
    #{animal:=HorseId}=maps:get(animal_lead,Deactivated),
    {_,{follow,_}}=yonder_animal_handling:sim(Led,[Deactivated],Now+1),
    {Mounted,Ridden}=Action(Deactivated,Led,746),HorseId=yonder_animal_handling:mount_id(Mounted),
    0=map_size(maps:get(animal_lead,Mounted)),Actor=maps:get(rider,maps:get(animal,Ridden)),
    {Dismounted,Free}=Action(Mounted,Ridden,747),0=yonder_animal_handling:mount_id(Dismounted),
    0=maps:get(rider,maps:get(animal,Free),0),
    Reactivated=Commit(yonder_economy:plan(Dismounted,Dismounted#{selected=>0},[])),
    {LeadingAgain,LedAgain}=Action(Reactivated,Free,744),
    {ok,Drop}=yonder_transfer:drop(LeadingAgain,RopeId,{28,28,0.5,0.5},Now),
    Dropped=Commit(Drop),0=map_size(maps:get(animal_lead,Dropped)),
    {Released,stay}=yonder_animal_handling:sim(LedAgain,[Dropped],Now+1),
    0=maps:get(leader,maps:get(animal,Released),0),
    {ok,HR}=yonder_pg:execute(C,{get_entity,W,HorseId}),
    mutate(C,W,[yonder_animal_pg:lock(HR)],[{put,yonder_animal_pg:row(Released)}]),
    0=maps:get(leader,maps:get(animal,body(C,W,HorseId)),0),
    {ok,#{container_id:=null}}=yonder_pg:execute(C,{get_entity,W,RopeId}),
    io:format("PASS lead, deactivation, mount, dismount and rope drop persist atomically with replay and stale-write fences~n").

competing_taming(C,W,Epoch)->
    [Id]=allocate(C,animal,1),[F1,F2]=allocate(C,item,2),At=erlang:system_time(millisecond),
    Wild=yonder_animal:new(Id,dog,{26.5,26.5},At,17),
    Foods=[(yonder_item:new(Fid,raw_meat,100.0,0.2))#{tile_x=>26,tile_y=>26}||Fid<-[F1,F2]],seed(C,W,[Wild|Foods]),
    Queries=[begin Fed=yonder_animal:feed(Wild,At,1.0),A=maps:get(animal,Fed),
        Tamed=Fed#{animal=>A#{owner=>Owner,feed_at=>At,taming=>#{}}},
        request(W,[{Id,1,1},{FoodId,1,1}],[{put,yonder_animal_pg:row(Tamed)},{delete,FoodId}]) end||{Owner,FoodId}<-[{1,F1},{2,F2}]],
    Parent=self(),Opt=get(connection_options),
    [spawn_link(fun()->{ok,Conn}=epgsql:connect(Opt),R=yonder_pg:execute(Conn,{runtime,Epoch,Q}),epgsql:close(Conn),Parent!{tamed,Q,R} end)||Q<-Queries],
    Results=[receive {tamed,Q,R}->{Q,R} after 5000->error(taming_timeout) end||_<-Queries],
    [{Winner,{ok,Receipt,committed}}]=[{Q,R}||{Q,{ok,_,committed}=R}<-Results],
    [{_,{error,revision_conflict}}]=[{Q,R}||{Q,{error,_}=R}<-Results],
    {ok,Receipt,replayed}=yonder_pg:execute(C,{runtime,Epoch,Winner}),
    1=length([R||FoodId<-[F1,F2],{ok,#{deleted:=true}=R}<-[yonder_pg:execute(C,{get_entity,W,FoodId})]]),
    #{animal:=#{owner:=Owner}}=body(C,W,Id),true=lists:member(Owner,[1,2]),
    io:format("PASS competing taming ownership and food consumption commit atomically and replay once~n").

simultaneous_outage(C,W,Epoch)->
    [DadId|Ids]=allocate(C,animal,65),{Mums,Kids}=lists:split(32,Ids),At=erlang:system_time(millisecond),
    Dad=owned(yonder_animal:new(DadId,rabbit,{99.5,100.5},At,1),male),
    Pregnant=[begin Mom=owned(yonder_animal:new(Mid,rabbit,{100.5+K,100.5},At,Mid),female),
        {ok,_,Preg}=yonder_animal:breed(Dad,Mom,Kid,At,Kid),Preg end||{{Mid,Kid},K}<-lists:zip(lists:zip(Mums,Kids),lists:seq(0,31))],
    seed(C,W,[Dad|Pregnant]),Outage=At+7*86400000,
    [begin {ok,_}=work(C,W,Epoch,Outage) end||_<-lists:seq(1,32)],
    %% Every reserved child was born once before starvation killed it, even
    %% though the server returns after both delivery and death were due.
    [begin {ok,#{kind:=animal,deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}) end||Id<-[DadId|Ids]],
    {ok,_,[{Before}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W]),
    [begin {ok,_}=work(C,W,Epoch,Outage) end||_<-lists:seq(1,4)],
    {ok,_,[{Before}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W]),
    undefined=whereis(yonder_world),undefined=whereis(yonder_router),
    io:format("PASS 32 simultaneous births and seven-day outage settle chronologically without duplicate effects or regions~n").

new_feeder_without_activation(C,W,Epoch)->
    [Empty,Full,BadId,FoodId]=allocate(C,item,4),[Dog1,Dog2]=allocate(C,animal,2),At=erlang:system_time(millisecond),
    EF=(yonder_item:new(Empty,animal_feeder,100.0))#{tile_x=>150,tile_y=>150,ox=>0.5,oy=>0.5},seed(C,W,[EF]),
    Dogs=[begin I=yonder_animal:new(Id,dog,{150.6,150.5},At,Id),A=maps:get(animal,I),
        I#{animal=>A#{fed_until=>At-1000,last_at=>At-1000,feeder=>Fid}} end||{Id,Fid}<-[{Dog1,0},{Dog2,Empty}]],seed(C,W,Dogs),
    [begin {ok,_}=work(C,W,Epoch,erlang:system_time(millisecond)) end||_<-lists:seq(1,4)],
    Food=yonder_item:new(FoodId,raw_meat,100.0,0.4),
    Bad=(yonder_item:new(BadId,cooked_meat,100.0,0.4))#{last_decay_ms=>At-10*86400000},
    FF=(yonder_item:new(Full,animal_feeder,100.0))#{tile_x=>151,tile_y=>150,ox=>0.0,oy=>0.5,contents=>[Bad,Food]},seed(C,W,[FF]),
    mutate(C,W,[{Full,1,1},{BadId,0,0},{FoodId,0,0}],[{put,(yonder_animal_pg:row(F#{tile_x=>151,tile_y=>150}))#{container_id=>Full}}||F<-[Bad,Food]]),
    End=erlang:system_time(millisecond)+1,
    [begin {ok,_}=work(C,W,Epoch,End) end||_<-lists:seq(1,8)],
    [begin #{animal:=A}=body(C,W,Id),true=maps:get(fed_until,A)>End,Full=maps:get(feeder,A) end||Id<-[Dog1,Dog2]],
    {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,FoodId}),
    undefined=whereis(yonder_world),undefined=whereis(yonder_router),
    {ok,#{deleted:=false}}=yonder_pg:execute(C,{get_entity,W,BadId}),
    io:format("PASS new stocked feeder reaches nearby animals without region activation and bypasses empty feeders and spoiled food~n").

queued_feeder_chronology(C,W,Epoch)->
    [F1,F2,Food1,Food2]=allocate(C,item,4),[Id]=allocate(C,animal,1),Now=erlang:system_time(millisecond),Past=Now-86400000,
    FoodA=yonder_item:new(Food1,raw_meat,100.0,0.2),
    FoodB=(yonder_item:new(Food2,raw_meat,100.0,0.2))#{last_decay_ms=>Past},
    A=(yonder_item:new(F1,animal_feeder,100.0))#{tile_x=>170,tile_y=>170,ox=>0.5,oy=>0.5,contents=>[FoodA]},
    B=(yonder_item:new(F2,animal_feeder,100.0))#{tile_x=>180,tile_y=>180,ox=>0.5,oy=>0.5,contents=>[FoodB]},seed(C,W,[A,B]),
    mutate(C,W,[{F1,1,1},{F2,1,1},{Food1,0,0},{Food2,0,0}],
        [{put,(yonder_animal_pg:row(F#{tile_x=>X,tile_y=>X}))#{container_id=>Fid}}||{F,X,Fid}<-[{FoodA,170,F1},{FoodB,180,F2}]]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_animal_stock SET available_ms=$3 WHERE world_id=$1 AND entity_id=$2",[W,Food2,Past]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_animal_feed_events SET at_ms=$3 WHERE world_id=$1 AND feeder_id=$2",[W,F2,Past]),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_animal_feeders SET available_ms=$3 WHERE world_id=$1 AND entity_id=$2",[W,F2,Past-1]),
    I=yonder_animal:new(Id,dog,{180.5,180.5},Past-48*3600000,Id),IA=maps:get(animal,I),
    seed(C,W,[I#{animal=>IA#{health=>50.0,genes=>maps:map(fun(_,_) -> {0,0} end,maps:get(genes,IA)),fed_until=>Past-12*3600000,last_at=>Past-12*3600000}}]),
    %% F1 sorts first but F2's older food arrival must precede this death.
    {ok,_}=work(C,W,Epoch,Now),#{animal:=Fed}=body(C,W,Id),
    true=maps:get(health,Fed)>0,true=maps:get(fed_until,Fed)>Past,
    {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Food2}),
    io:format("PASS queued feeder arrival precedes a later death even before its fanout page runs~n").

priority_habitat(C,W,Epoch)->
    yonder_simulation_interest:with_scope(W,[{X,Y}||X<-lists:seq(11,13),Y<-lists:seq(11,13)],
        fun()->priority_habitat_scoped(C,W,Epoch) end).
priority_habitat_scoped(C,W,Epoch)->
    %% A player far from spawn/ocean-edge ordering must get habitat immediately.
    ets:new(yonder_player_replicas,[named_table,public,set]),
    ets:insert(yonder_player_replicas,{1,#{x=>400.5,y=>400.5}}),
    try
        {ok,_,[{Before}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animal_habitat_dirty WHERE world_id=$1",[W]),
        {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,erlang:system_time(millisecond)}}),
        {ok,_,[{After}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animal_habitat_dirty WHERE world_id=$1",[W]),
        4=Before-After,
        {ok,_,[{4}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animal_habitat WHERE world_id=$1 AND chunk_x BETWEEN 11 AND 13 AND chunk_y BETWEEN 11 AND 13",[W]),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animal_habitat WHERE world_id=$1 AND chunk_x=0 AND chunk_y=0",[W]),
        application:set_env(yonder,animals,#{spawn_budget=>2,density=>1000}),
        {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,erlang:system_time(millisecond)}}),
        {ok,_,[{N}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animals WHERE world_id=$1 AND tile_x BETWEEN 352 AND 447 AND tile_y BETWEEN 352 AND 447",[W]),
        true=N>0,true=N=<2,
        %% Current poses, not saved spawn, drive focus; multiple players rotate.
        ets:insert(yonder_player_replicas,[{1,#{x=>64.5,y=>64.5}},{2,#{x=>256.5,y=>256.5}}]),
        erase(animal_player_cursor),
        A=yonder_router:habitat_focus(),B=yonder_router:habitat_focus(),
        true=A=/=B,true=lists:member({2,2},A++B),true=lists:member({8,8},A++B),
        ets:delete_all_objects(yonder_player_replicas),
        []=yonder_router:habitat_focus(),
        undefined=whereis(yonder_world),undefined=whereis(yonder_router),
        io:format("PASS current-interest habitat preparation and local spawning without distant backfill or region activation~n")
    after ets:delete(yonder_player_replicas),erase(animal_player_cursor) end.

forest_spawning(C,W,Epoch)->
    Ids=lists:append([allocate(C,tree,100)||_<-lists:seq(1,3)]),
    [begin X=448+K rem 32,Y=448+K div 32,
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload) VALUES($1,$2,4,1,1,14,14,$3)",
            [W,Id,term_to_binary(#{id=>Id,tile_x=>X,tile_y=>Y})])
    end||{Id,K}<-lists:zip(Ids,lists:seq(0,299))],
    At=erlang:system_time(millisecond),
    {ok,_}=epgsql:equery(C,"UPDATE yonder_animal_habitat SET next_ms=$2 WHERE world_id=$1",[W,At+600000]),
    Before=count(C,W),
    %% A tree-containing tile is valid habitat, even in a densely wooded chunk.
    {ok,1}=epgsql:equery(C,"UPDATE yonder_animal_habitat SET next_ms=0,candidates=$2 WHERE world_id=$1 AND chunk_x=14 AND chunk_y=14",[W,<<448:16/little,448:16/little,1>>]),
    {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,At}}),OnTree=count(C,W),1=OnTree-Before,
    %% The animal now occupying it must still prevent a second spawn there.
    {ok,1}=epgsql:equery(C,"UPDATE yonder_animal_habitat SET next_ms=0 WHERE world_id=$1 AND chunk_x=14 AND chunk_y=14",[W]),
    {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,At}}),OnTree=count(C,W),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_animal_habitat SET next_ms=0,candidates=$2 WHERE world_id=$1 AND chunk_x=14 AND chunk_y=14",[W,<<479:16/little,479:16/little,1>>]),
    {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,At+1}}),
    After=count(C,W),2=After-Before,
    {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,At+2}}),After=count(C,W),
    {ok,_}=epgsql:equery(C,"UPDATE yonder_animal_habitat SET next_ms=0 WHERE world_id=$1",[W]),
    io:format("PASS dense forest tree-tile spawning, occupied-animal rejection and retry safety~n").

%% Sleep retains all effective times, including owned livestock. Wake processes
%% a bounded number of historical births/deaths; arriving late with food cannot
%% rescue an animal that starved before that food was available.
dormancy(C,W,Epoch)->
    Now=erlang:system_time(millisecond),Past=Now-7*86400000,
    [Mother,Child,Awake]=allocate(C,animal,3),[Fid,FoodId]=allocate(C,item,2),
    Baby=owned(yonder_animal:new(Child,horse,{500.5,500.5},Past+1000,Child),female),
    Mom0=owned(yonder_animal:new(Mother,horse,{500.5,500.5},Past,Mother),female),MA=maps:get(animal,Mom0),
    Mom=Mom0#{animal=>MA#{fed_until=>Past+2000,pregnancy=>#{due=>Past+1000,child=>Baby}}},
    Active0=owned(yonder_animal:new(Awake,dog,{450.5,500.5},Now-3*86400000,Awake),male),AA=maps:get(animal,Active0),
    Active=Active0#{animal=>AA#{fed_until=>Now-2*86400000}},
    Food=yonder_item:new(FoodId,wheat,100.0,0.2),
    Feeder=(yonder_item:new(Fid,animal_feeder,100.0))#{tile_x=>500,tile_y=>500,ox=>0.5,oy=>0.5,contents=>[Food]},
    seed(C,W,[Feeder]),
    mutate(C,W,[{Fid,1,1},{FoodId,0,0}],[{put,(yonder_animal_pg:row(Food#{tile_x=>500,tile_y=>500}))#{container_id=>Fid}}]),
    seed(C,W,[Mom,Active]),
    {ok,FoodRow}=yonder_pg:execute(C,{get_entity,W,FoodId}),
    {error,revision_conflict}=yonder_pg:execute(C,request(W,[yonder_animal_pg:lock(FoodRow)],[{delete,FoodId}])),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_animal_environment_events(world_id,tile_x,tile_y,at_ms,grazing,grazing_percent) VALUES($1,500,500,$2,false,0)",[W,Now-1000]),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_habitat_dirty(world_id,x,y) VALUES($1,15,15) ON CONFLICT DO NOTHING",[W]),
    Before=sleep_snapshot(C,W,Mother,Fid),
    %% A runtime wrapper with no router must have no implicit all-world fallback.
    {ok,_}=work(C,W,Epoch,Now),
    {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,Now}}),
    Before=sleep_snapshot(C,W,Mother,Fid),not_found=yonder_pg:execute(C,{get_entity,W,Child}),
    %% Thousands of earlier deadlines elsewhere cannot delay this active chunk.
    query_plan(C,W,Now,Mother,Fid),
    yonder_simulation_interest:with_scope(W,[{14,15}],fun()->
        [begin {ok,_}=work(C,W,Epoch,Now) end||_<-lists:seq(1,4)],
        {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Awake}),
        {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,Now}})
    end),
    Before=sleep_snapshot(C,W,Mother,Fid),
    yonder_simulation_interest:with_scope(W,[{15,15}],fun()->
        [begin {ok,_}=work(C,W,Epoch,Now) end||_<-lists:seq(1,8)],
        {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Mother}),
        {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Child}),
        {ok,#{deleted:=false}}=yonder_pg:execute(C,{get_entity,W,FoodId}),
        {ok,_,[{Count}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W]),
        [begin {ok,_}=work(C,W,Epoch,Now) end||_<-lists:seq(1,4)],
        {ok,_,[{Count}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1",[W])
    end),
    io:format("PASS animal sleep retains deadlines, feeder/pasture queues and habitat; wake settles owned births/deaths once and rejects late food~n").
sleep_snapshot(C,W,Id,Fid)->
    {ok,_,A}=epgsql:equery(C,"SELECT e.revision,e.payload,a.due_ms,a.settled_ms,a.wake_ms FROM yonder_entities e JOIN yonder_animals a ON a.world_id=e.world_id AND a.entity_id=e.id WHERE e.world_id=$1 AND e.id=$2",[W,Id]),
    {ok,_,F}=epgsql:equery(C,"SELECT at_ms,after_id FROM yonder_animal_feed_events WHERE world_id=$1 AND feeder_id=$2",[W,Fid]),
    {ok,_,E}=epgsql:equery(C,"SELECT at_ms,after_id,pending FROM yonder_animal_environment_events WHERE world_id=$1 AND tile_x=500 AND tile_y=500",[W]),
    {ok,_,H}=epgsql:equery(C,"SELECT x,y FROM yonder_animal_habitat_dirty WHERE world_id=$1 AND x=15 AND y=15",[W]),
    {A,F,E,H}.

%% Inspect the production query literals without widening the runtime API.
query_literal(Name)->
    {ok,{_,[{abstract_code,{raw_abstract_v1,Forms}}]}}=beam_lib:chunks(code:which(yonder_animal_pg),[abstract_code]),
    [{function,_,Name,0,[{clause,_,[],[],[{string,_,Sql}]}]}]=[F||{function,_,N,0,_}=F<-Forms,N=:=Name],Sql.
query_plan(C,W,Now,ExampleAnimal,ExampleFeeder)->
    AnimalIds=lists:append([allocate(C,animal,128)||_<-lists:seq(1,32)]),
    FeederIds=lists:append([allocate(C,item,128)||_<-lists:seq(1,32)]),
    %% Projection-only duplicates model large dormant history. Their payloads
    %% are never executed, and every row is removed after the query-plan check.
    {ok,4096}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload) SELECT $1,t.id,5,0,0,5,5,e.payload FROM unnest($2::bigint[]) t(id) CROSS JOIN yonder_entities e WHERE e.world_id=$1 AND e.id=$3",[W,AnimalIds,ExampleAnimal]),
    {ok,4096}=epgsql:equery(C,"INSERT INTO yonder_animals(world_id,entity_id,species,region_x,region_y,tile_x,tile_y,owner_id,due_ms,feeder_id,settled_ms) SELECT $1,t.id,4,0,0,170,170,0,0,0,0 FROM unnest($2::bigint[]) t(id)",[W,AnimalIds]),
    {ok,4096}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload) SELECT $1,t.id,2,0,0,5,5,e.payload FROM unnest($2::bigint[]) t(id) CROSS JOIN yonder_entities e WHERE e.world_id=$1 AND e.id=$3",[W,FeederIds,ExampleFeeder]),
    {ok,4096}=epgsql:equery(C,"INSERT INTO yonder_animal_feeders(world_id,entity_id,region_x,region_y,tile_x,tile_y,pos_x,pos_y,available_ms) SELECT $1,t.id,0,0,170,170,170.5,170.5,0 FROM unnest($2::bigint[]) t(id)",[W,FeederIds]),
    {ok,4096}=epgsql:equery(C,"INSERT INTO yonder_animal_feed_events(world_id,feeder_id,at_ms,after_id) SELECT $1,t.id,0,0 FROM unnest($2::bigint[]) t(id)",[W,FeederIds]),
    {ok,4096}=epgsql:equery(C,"INSERT INTO yonder_animal_environment_events(world_id,tile_x,tile_y,at_ms,grazing,grazing_percent) SELECT $1,170,170,t.at_ms,false,0 FROM generate_series(0,4095) t(at_ms)",[W]),
    [begin {ok,_,_}=epgsql:equery(C,"ANALYZE "++Table,[]) end||Table<-["yonder_entities","yonder_animals","yonder_animal_feeders","yonder_animal_feed_events","yonder_animal_environment_events"]],
    Plans=[begin {ok,_,Rows}=epgsql:equery(C,"EXPLAIN (ANALYZE,BUFFERS,FORMAT TEXT) "++query_literal(Name),Args),
        Plan=iolist_to_binary(lists:join(<<"\n">>,[Line||{Line}<-Rows])),
        nomatch=binary:match(Plan,<<"Seq Scan on yonder_animals">>),
        nomatch=binary:match(Plan,<<"Seq Scan on yonder_animal_feed_events">>),
        nomatch=binary:match(Plan,<<"Seq Scan on yonder_entities">>),
        nomatch=binary:match(Plan,<<"Seq Scan on yonder_animal_environment_events">>),
        nomatch=binary:match(Plan,<<"Index Scan using yonder_animals_due">>),
        Plan end||{Name,Args}<-[{scoped_due_sql,[W,Now,[14],[15],32]},{scoped_feeding_sql,[W,[14],[15]]},{scoped_environment_sql,[W,[14],[15],true,1]},
            {scoped_environment_sql,[W,[15],[15],true,1]}]],
    ok=file:write_file("/tmp/yonder-animal-dormancy-plans.txt",lists:join(<<"\n\n">>,Plans)),
    {ok,4096}=epgsql:equery(C,"DELETE FROM yonder_animal_environment_events WHERE world_id=$1 AND tile_x=170 AND tile_y=170 AND at_ms BETWEEN 0 AND 4095",[W]),
    {ok,4096}=epgsql:equery(C,"DELETE FROM yonder_animals WHERE world_id=$1 AND entity_id=ANY($2::bigint[])",[W,AnimalIds]),
    {ok,4096}=epgsql:equery(C,"DELETE FROM yonder_animal_feed_events WHERE world_id=$1 AND feeder_id=ANY($2::bigint[])",[W,FeederIds]),
    {ok,4096}=epgsql:equery(C,"DELETE FROM yonder_animal_feeders WHERE world_id=$1 AND entity_id=ANY($2::bigint[])",[W,FeederIds]),
    {ok,8192}=epgsql:equery(C,"DELETE FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[])",[W,AnimalIds++FeederIds]),
    io:format("PASS indexed animal/feeder/pasture interest queries ignore 4096 older dormant rows in each queue~n").


natural_cover_encounters(C)->
    {ok,W}=yonder_pg:execute(C,{create_world,<<"natural-wildlife">>,256,256,crypto:hash(sha256,<<"natural-wildlife">>)}),
    {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_imports(world_id,spawn_x,spawn_y,spawn_yaw,complete) VALUES($1,0,0,0,true)",[W]),
    Near=[{6,6},{6,5},{5,6},{5,5}],At=erlang:system_time(millisecond),
    [begin
        Material=case {X,Y} of {6,6}->8;{6,5}->9;{5,6}->6;{5,5}->18;_->17 end,
        Bin=binary:copy(<<10:32/little-signed,Material,0:32/little-signed>>,
            (32+case X of 7->1;_->0 end)*(32+case Y of 7->1;_->0 end)),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,$3,$4)",[W,X,Y,Bin]),
        %% A previous server marked these covers empty, with a future retry.
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_animal_habitat(world_id,chunk_x,chunk_y,suitable,grass,candidates,next_ms) VALUES($1,$2,$3,0,0,$4,$5)",
            [W,X,Y,<<>>,At+86400000])
    end||X<-lists:seq(0,7),Y<-lists:seq(0,7)],
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_habitat_dirty WHERE world_id=$1",[W]),
    Guards=allocate(C,animal,8),seed(C,W,[yonder_animal:new(Id,guard,{1.5,1.5},At,Id)||Id<-Guards]),
    PreviousAnimals=application:get_env(yonder,animals),PreviousSpecies=application:get_env(yonder,animal_species),
    application:set_env(yonder,animals,#{spawn_budget=>2}),
    application:set_env(yonder,animal_species,maps:from_list([{S,#{share=>case S of rabbit->100;_->0 end}}
        ||S<-[rabbit,deer,horse,dog,wolf,bear]])),
    try
        yonder_simulation_interest:with_scope(W,Near++[{0,0}],fun()->
            {ok,_}=yonder_pg:execute(C,{runtime,Epoch,{animal_maintenance,W,1,At}})
        end),
        {ok,_,Habitat}=epgsql:equery(C,"SELECT chunk_x,chunk_y,suitable FROM yonder_animal_habitat WHERE world_id=$1 AND model_version=1",[W]),
        4=length(Habitat),true=lists:all(fun({X,Y,1024})->lists:member({X,Y},Near);(_)->false end,Habitat),
        {ok,_,[{0,0}]}=epgsql:equery(C,"SELECT model_version,suitable FROM yonder_animal_habitat WHERE world_id=$1 AND chunk_x=0 AND chunk_y=0",[W]),
        {ok,_,Spawned}=epgsql:equery(C,"SELECT entity_id,tile_x/32,tile_y/32 FROM yonder_animals WHERE world_id=$1 AND species<>6",[W]),
        2=length(Spawned),true=lists:all(fun({_,X,Y})->lists:member({X,Y},lists:sublist(Near,2)) end,Spawned),
        [begin
            I=body(C,W,Id),#{type:=rabbit,animal:=#{grazing:=true,grazing_percent:=Percent}}=I,
            Percent=case {X,Y} of {6,6}->100;{6,5}->50 end
        end||{Id,X,Y}<-Spawned],
        %% Explicit offline preparation upgrades remaining old summaries too.
        ok=yonder_animal_pg:prepare_habitat(C,W),
        {ok,_,[{64}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animal_habitat WHERE world_id=$1 AND model_version=1 AND suitable=1024",[W]),
        {ok,_,[{2}]}=epgsql:equery(C,"SELECT population FROM yonder_animal_totals WHERE world_id=$1",[W]),
        io:format("PASS natural-cover habitat upgrade, nearest-first bounded encounters, guard-independent density, and meadow/heather grazing~n")
    after
        restore_env(animals,PreviousAnimals),restore_env(animal_species,PreviousSpecies)
    end.
restore_env(Key,undefined)->application:unset_env(yonder,Key);
restore_env(Key,{ok,Value})->application:set_env(yonder,Key,Value).

tack_persistence(C)->
    {ok,W}=yonder_pg:execute(C,{create_world,<<"horse-tack">>,32,32,crypto:hash(sha256,<<"horse-tack">>)}),
    {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_imports(world_id,spawn_x,spawn_y,spawn_yaw,complete) VALUES($1,1,1,0,true)",[W]),
    Snapshot=binary:copy(<<10:32/little-signed,0,0:32/little-signed>>,33*33),
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,0,0,$2)",[W,Snapshot]),
    Now=erlang:system_time(millisecond),[Aid]=allocate(C,animal,1),Tids=allocate(C,item,3),
    Tack=maps:from_list([{Type,(yonder_item:new(Id,Type,72.0))#{damage=>13,label=><<"Kept tack">>}}
        ||{Id,Type}<-lists:zip(Tids,[saddle,bridle,saddle_blanket])]),
    Horse=yonder_animal:new(Aid,horse,{10.5,10.5},Now,12),A=maps:get(animal,Horse),
    I=Horse#{animal=>A#{fed_until=>Now+1000},horse_tack=>Tack},
    ChildRows=[(yonder_animal_pg:row(T#{tile_x=>10,tile_y=>10}))#{container_id=>Aid,
        payload=>yonder_transfer_pg:item_payload(T)}||T<-maps:values(Tack)],
    mutate(C,W,[{Id,0,0}||Id<-[Aid|Tids]],[{put,yonder_animal_pg:row(I)}|[{put,R}||R<-ChildRows]]),
    yonder_simulation_interest:with_scope(W,[{0,0}],fun()->
        {ok,_}=work(C,W,Epoch,Now+1000),
        {ok,HR}=yonder_pg:execute(C,{get_entity,W,Aid}),
        #{item:=#{horse_tack_ids:=Refs},contents_order:=Order}=binary_to_term(maps:get(payload,HR),[safe]),
        Tids=lists:sort(maps:values(Refs)),Tids=lists:sort(Order),
        {ok,Bundle}=yonder_pg:execute(C,{object_bundle,W,1,0,0}),
        [Loaded]=[H||{item,#{id:=Id}=H}<-maps:get(surface,Bundle),Id=:=Aid],
        Tack=maps:get(horse_tack,Loaded),
        %% The first due job ends feeding; a later job settles natural death.
        Later=Now+1000+2*yonder_animal:cfg(starvation_ms),
        {ok,_}=work(C,W,Epoch,Later),
        {ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Aid}),
        [begin
            {ok,#{deleted:=false,container_id:=null}=TR}=yonder_pg:execute(C,{get_entity,W,Id}),
            #{item:=Dropped}=binary_to_term(maps:get(payload,TR),[safe]),
            13=maps:get(damage,Dropped),72.0=maps:get(quality,Dropped),<<"Kept tack">>=maps:get(label,Dropped),
            10=maps:get(tile_x,Dropped),10=maps:get(tile_y,Dropped)
        end||Id<-Tids],
        {ok,_}=work(C,W,Epoch,Later),
        {ok,_,[{3}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[]) AND NOT deleted AND container_id IS NULL",[W,Tids]),
        io:format("PASS fitted tack survives dormant hydration and releases original identities exactly once on death~n")
    end).
