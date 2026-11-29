-module(yonder_animal_pg).
-export([ration_contents/6,publish/3,notify/3,update/3,remove/3,row/1,lock/1,work/4,maintenance/4,migrate/1,habitat/4,prepare_habitat/2,terrain_events/3,reconcile/4,guard_feeders/4,load_tack/3]).

row(I)->
    X=maps:get(tile_x,I),Y=maps:get(tile_y,I),
    #{id=>maps:get(id,I),kind=>yonder_identity:kind(maps:get(id,I)),owner_epoch=>1,container_id=>null,
      region_x=>X div 256,region_y=>Y div 256,chunk_x=>X div 32,chunk_y=>Y div 32,
      payload_version=>1,payload=>yonder_transfer_pg:item_payload(I)}.
lock(#{id:=Id,revision:=R,owner_epoch:=E})->{Id,R,E}.
update(C,W,#{kind:=animal,payload:=P,id:=Id})->
    #{item:=Body}=binary_to_term(P,[safe]),I=Body#{id=>Id},#{animal:=A,type:=S}=I,
    true=yonder_animal:alive(I),
    X=maps:get(tile_x,I),Y=maps:get(tile_y,I),
    %% Active writes cannot overtake an unprocessed habitat transition.
    {ok,_,Blocked}=epgsql:equery(C,"SELECT 1 FROM yonder_animals a WHERE a.world_id=$1 AND a.entity_id=$2 AND ((a.wake_ms>a.settled_ms AND a.wake_ms<$3) OR EXISTS(SELECT 1 FROM yonder_animal_environment_events e WHERE e.world_id=a.world_id AND e.tile_x=a.tile_x AND e.tile_y=a.tile_y AND e.at_ms>a.settled_ms AND e.at_ms<$3) OR EXISTS(SELECT 1 FROM yonder_animal_feed_events f WHERE f.world_id=a.world_id AND f.feeder_id=a.feeder_id AND f.at_ms>a.settled_ms AND f.at_ms<$3)) LIMIT 1",[W,Id,maps:get(last_at,A)]),
    case Blocked=:=[] orelse maps:get(ship_id,I,0)>0 of true->ok;false->throw(revision_conflict) end,
    {ok,_,Previous}=epgsql:equery(C,"SELECT feeder_id FROM yonder_animals WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    Fid=maps:get(feeder,A,0),Last=maps:get(last_at,A),
    Due=case Fid>0 andalso Previous=/=[{Fid}] andalso maps:get(fed_until,A)=<Last of
        true->min(Last,yonder_animal:next_due(I));false->yonder_animal:next_due(I) end,
    Species=yonder_animal:species_id(S),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animals(world_id,entity_id,species,region_x,region_y,tile_x,tile_y,owner_id,due_ms,feeder_id,settled_ms)"
        " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) ON CONFLICT(world_id,entity_id) DO UPDATE SET"
        " species=EXCLUDED.species,region_x=EXCLUDED.region_x,region_y=EXCLUDED.region_y,tile_x=EXCLUDED.tile_x,"
        " tile_y=EXCLUDED.tile_y,owner_id=EXCLUDED.owner_id,feeder_id=EXCLUDED.feeder_id,settled_ms=EXCLUDED.settled_ms,due_ms=least(EXCLUDED.due_ms,yonder_animals.wake_ms)",
        [W,Id,Species,X div 256,Y div 256,X,Y,maps:get(owner,A),Due,Fid,Last]),ok;
update(C,W,#{kind:=item,id:=Id,payload:=Payload}=R)->
    case {maps:get(container_id,R,null),yonder_expansion_storage:decode(Payload)} of
        {_,#{item:=#{type:=animal_feeder}=F}}->
            {X,Y}=case maps:get(ship_id,F,0) of
                0->yonder_animal:position(F);
                _->{maps:get(chunk_x,R)*32+0.5,maps:get(chunk_y,R)*32+0.5} end,Tx=floor(X),Ty=floor(Y),
            {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_feeders VALUES($1,$2,$3,$4,$5,$6,$7,$8,yonder_animal_effective_ms())"
                " ON CONFLICT(world_id,entity_id) DO UPDATE SET region_x=EXCLUDED.region_x,region_y=EXCLUDED.region_y,"
                " tile_x=EXCLUDED.tile_x,tile_y=EXCLUDED.tile_y,pos_x=EXCLUDED.pos_x,pos_y=EXCLUDED.pos_y,"
                " available_ms=CASE WHEN (yonder_animal_feeders.pos_x,yonder_animal_feeders.pos_y) IS DISTINCT FROM"
                " (EXCLUDED.pos_x,EXCLUDED.pos_y) THEN EXCLUDED.available_ms ELSE yonder_animal_feeders.available_ms END",
                [W,Id,Tx div 256,Ty div 256,Tx,Ty,X,Y]),ok;
        _->ok
    end;
update(_,_,_)->ok.
remove(C,W,Id)->
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animals WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_feeders WHERE world_id=$1 AND entity_id=$2",[W,Id]),ok.

%% Invoked inside a runtime-fenced transaction. Advisory transaction leases
%% avoid claiming the metadata row before the canonical sorted entity locks.
work(C,W,G,Now)->
    case yonder_simulation_interest:scope(W,animals) of
        all->work_all(C,W,G,Now);
        Keys->work_scoped(C,W,G,Now,Keys)
    end.
work_all(C,W,G,Now)->
    feeding_events(C,W),
    environment_events(C,W),
    {ok,_,Due}=epgsql:equery(C,"SELECT entity_id FROM yonder_animals WHERE world_id=$1 AND due_ms<=$2"
        " ORDER BY due_ms,entity_id LIMIT $3",[W,Now,yonder_animal:cfg(jobs_budget)]),
    Changed=lists:append([case lease(C,W,Id) of true->settle(C,W,G,Id,Now);false->[] end||{Id}<-Due]),
    clean_environment(C,W),
    publish(C,W,Changed).

%% Habitat preparation and replenishment have their own bounded work class.
%% Lifecycle settlement above never reads terrain or activates a world worker.
maintenance(C,W,G,Now)->
    case yonder_simulation_interest:scope(W,animal_habitat) of
        all->maintenance_all(C,W,G,Now);
        Keys->maintenance_scoped(C,W,G,Now,Keys)
    end.
maintenance_all(C,W,G,Now)->
    Focus=yonder_router:habitat_focus(),
    Budget=yonder_animal:cfg(habitat_budget),
    Local=local_habitat_work(C,W,Focus,Budget-1),
    [habitat(C,W,X,Y)||{X,Y}<-Local],
    %% Explicit offline maintenance also upgrades older prepared summaries.
    Dirty=global_habitat_work(C,W,Budget-length(Local)),
    [habitat(C,W,X,Y)||{X,Y}<-Dirty],aggregate(C,W),
    publish(C,W,replenish(C,W,G,Now,Focus)).

%% Runtime jobs inspect only current player interest. Deadlines and historical
%% feeding/pasture events remain durable while asleep; returning processes the
%% same ordered events through the existing bounded lifecycle transaction.
work_scoped(C,W,_G,_Now,[])->publish(C,W,[]);
work_scoped(C,W,G,Now,Keys)->
    feeding_events_scoped(C,W,Keys),
    environment_events_scoped(C,W,Keys,true),
    {Xs,Ys}=lists:unzip(Keys),Budget=yonder_animal:cfg(jobs_budget),
    %% Materialize spatial roots before probing the lifecycle primary key.
    %% Otherwise ORDER BY due_ms LIMIT can make PostgreSQL walk the global due
    %% queue and reject millions of dormant animals before finding this window.
    {ok,_,Due}=epgsql:equery(C,scoped_due_sql(),[W,Now,Xs,Ys,Budget]),
    Changed=lists:append([case interested_entity(C,W,Id) andalso lease(C,W,Id) of
        true->settle(C,W,G,Id,Now);false->[] end||{Id}<-Due]),
    environment_events_scoped(C,W,Keys,false),
    publish(C,W,Changed).

scoped_due_sql()->
    "WITH keys AS MATERIALIZED (SELECT x,y FROM unnest($3::integer[],$4::integer[]) k(x,y)),"
    " ground AS MATERIALIZED (SELECT e.id FROM keys k CROSS JOIN LATERAL ("
    " SELECT id FROM yonder_entities WHERE world_id=$1 AND chunk_x=k.x AND chunk_y=k.y"
    " AND kind=5 AND container_id IS NULL AND NOT deleted AND NOT buried OFFSET 0) e),"
    " ships AS MATERIALIZED (SELECT e.id FROM keys k CROSS JOIN LATERAL ("
    " SELECT id FROM yonder_entities WHERE world_id=$1 AND chunk_x=k.x AND chunk_y=k.y"
    " AND kind=2 AND container_id IS NULL AND NOT deleted AND NOT buried OFFSET 0) e),"
    " members AS MATERIALIZED (SELECT m.entity_id AS id FROM ships s CROSS JOIN LATERAL ("
    " SELECT entity_id FROM yonder_vessel_members WHERE world_id=$1 AND vessel_id=s.id AND kind=1 OFFSET 0) m),"
    " roots AS MATERIALIZED (SELECT id FROM ground UNION SELECT id FROM members)"
    " SELECT a.entity_id FROM roots r CROSS JOIN LATERAL ("
    " SELECT entity_id,due_ms FROM yonder_animals WHERE world_id=$1 AND entity_id=r.id AND due_ms<=$2 OFFSET 0) a"
    " ORDER BY a.due_ms,a.entity_id LIMIT $5".

interested_entity(C,W,Id)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT coalesce(root.chunk_x,e.chunk_x),coalesce(root.chunk_y,e.chunk_y)"
        " FROM yonder_entities e LEFT JOIN yonder_entities root ON root.world_id=e.world_id AND root.id=e.container_id"
        " WHERE e.world_id=$1 AND e.id=$2 AND NOT e.deleted",[W,Id]),
    case Rows of [{X,Y}]->yonder_simulation_interest:active(W,X,Y);[]->false end.

maintenance_scoped(C,W,_G,_Now,[])->publish(C,W,[]);
maintenance_scoped(C,W,G,Now,Keys)->
    {Xs,Ys}=lists:unzip(Keys),Budget=yonder_animal:cfg(habitat_budget),
    Dirty=local_habitat_work(C,W,Keys,Budget),
    [habitat(C,W,X,Y)||{X,Y}<-Dirty,yonder_simulation_interest:active(W,X,Y)],
    %% Regional spawn density is checked by spawn_chunk. A global population
    %% total must not make distant dormant habitat part of the active workload.
    Pressure=case whereis(yonder_router) of undefined->false;_->yonder_router:pressure() end,
    Limit=case Pressure of true->0;false->yonder_animal:cfg(spawn_budget) end,
    {ok,_,Candidates}=epgsql:equery(C,"WITH candidates AS MATERIALIZED ("
        " SELECT h.*,k.ordinal FROM unnest($3::integer[],$4::integer[]) WITH ORDINALITY k(x,y,ordinal) CROSS JOIN LATERAL ("
        " SELECT chunk_x,chunk_y,candidates,next_ms FROM yonder_animal_habitat h"
        " WHERE world_id=$1 AND chunk_x=k.x AND chunk_y=k.y AND suitable>0 AND model_version=1 AND next_ms<=$2"
        " AND NOT EXISTS(SELECT 1 FROM yonder_animal_habitat_dirty d"
        " WHERE d.world_id=$1 AND d.x=k.x AND d.y=k.y) LIMIT 1) h)"
        " SELECT chunk_x,chunk_y,candidates FROM candidates ORDER BY next_ms,ordinal LIMIT $5",[W,Now,Xs,Ys,Limit]),
    Changes=lists:append([spawn_chunk(C,W,G,X,Y,Bin,Now)||{X,Y,Bin}<-Candidates,yonder_simulation_interest:active(W,X,Y)]),
    publish(C,W,Changes).

%% Keep the caller's sampled-player priority order. Both terrain edits and
%% version upgrades spend the same bounded habitat preparation budget.
local_habitat_work(C,W,Keys,Limit)->
    {Xs,Ys}=lists:unzip(Keys),
    {ok,_,Rows}=epgsql:equery(C,"SELECT k.x,k.y FROM unnest($2::integer[],$3::integer[])"
        " WITH ORDINALITY k(x,y,ordinal) WHERE EXISTS(SELECT 1 FROM yonder_animal_habitat_dirty d"
        " WHERE d.world_id=$1 AND d.x=k.x AND d.y=k.y) OR EXISTS(SELECT 1 FROM yonder_animal_habitat h"
        " WHERE h.world_id=$1 AND h.chunk_x=k.x AND h.chunk_y=k.y AND h.model_version<1)"
        " ORDER BY k.ordinal LIMIT $4",[W,Xs,Ys,Limit]),Rows.
global_habitat_work(C,W,Limit)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT x,y FROM ("
        " (SELECT x,y FROM yonder_animal_habitat_dirty WHERE world_id=$1 ORDER BY x,y LIMIT $2) UNION"
        " (SELECT chunk_x,chunk_y FROM yonder_animal_habitat WHERE world_id=$1 AND model_version<1"
        " ORDER BY chunk_x,chunk_y LIMIT $2)) d"
        " ORDER BY x,y LIMIT $2",[W,Limit]),Rows.

feeding_events_scoped(C,W,Keys)->
    {Xs,Ys}=lists:unzip(Keys),
    {ok,_,Events}=epgsql:equery(C,scoped_feeding_sql(),[W,Xs,Ys]),
    feeding_events_rows(C,W,[E||{Id,_,_}=E<-Events,interested_entity(C,W,Id)]).

scoped_feeding_sql()->
    "WITH keys AS MATERIALIZED (SELECT x,y FROM unnest($2::integer[],$3::integer[]) k(x,y)),"
    " ground AS MATERIALIZED (SELECT f.entity_id AS id FROM keys k CROSS JOIN LATERAL ("
    " SELECT entity_id FROM yonder_animal_feeders WHERE world_id=$1 AND tile_x/32=k.x AND tile_y/32=k.y OFFSET 0) f"
    " CROSS JOIN LATERAL (SELECT id FROM yonder_entities WHERE world_id=$1 AND id=f.entity_id"
    " AND container_id IS NULL AND NOT deleted OFFSET 0) e),"
    " ships AS MATERIALIZED (SELECT e.id FROM keys k CROSS JOIN LATERAL ("
    " SELECT id FROM yonder_entities WHERE world_id=$1 AND chunk_x=k.x AND chunk_y=k.y"
    " AND kind=2 AND container_id IS NULL AND NOT deleted AND NOT buried OFFSET 0) e),"
    " cargo AS MATERIALIZED (SELECT e.id FROM ships s CROSS JOIN LATERAL ("
    " SELECT id FROM yonder_entities WHERE world_id=$1 AND container_id=s.id AND NOT deleted OFFSET 0) e),"
    " roots AS MATERIALIZED (SELECT id FROM ground UNION SELECT id FROM cargo),"
    " candidates AS MATERIALIZED (SELECT e.feeder_id FROM roots r CROSS JOIN LATERAL ("
    " SELECT feeder_id FROM yonder_animal_feed_events WHERE world_id=$1 AND feeder_id=r.id OFFSET 0) e"
    " ORDER BY e.feeder_id LIMIT 1)"
    " SELECT e.feeder_id,e.at_ms,e.after_id FROM candidates c JOIN yonder_animal_feed_events e ON e.feeder_id=c.feeder_id"
    " WHERE e.world_id=$1 ORDER BY e.feeder_id FOR UPDATE OF e SKIP LOCKED".

environment_events_scoped(C,W,Keys,Pending)->
    {Xs,Ys}=lists:unzip(Keys),Limit=case Pending of true->1;false->16 end,
    {ok,_,Rows}=epgsql:equery(C,scoped_environment_sql(),[W,Xs,Ys,Pending,Limit]),
    Active=[R||{X,Y,_,_}=R<-Rows,yonder_simulation_interest:active(W,X div 32,Y div 32)],
    case Pending of true->environment_events_rows(C,W,Active);
        false->clean_environment_rows(C,W,[{X,Y,At}||{X,Y,At,_}<-Active]) end.
scoped_environment_sql()->
    "WITH selected AS MATERIALIZED (SELECT e.tile_x,e.tile_y,e.at_ms FROM unnest($2::integer[],$3::integer[]) k(x,y)"
    " CROSS JOIN LATERAL (SELECT tile_x,tile_y,at_ms FROM yonder_animal_environment_events e"
    " WHERE e.world_id=$1 AND e.tile_x/32=k.x AND e.tile_y/32=k.y AND e.pending=$4"
    " ORDER BY e.at_ms,e.tile_x,e.tile_y LIMIT $5) e ORDER BY e.at_ms,e.tile_x,e.tile_y LIMIT $5)"
    " SELECT e.tile_x,e.tile_y,e.at_ms,e.after_id FROM selected s CROSS JOIN LATERAL ("
    " SELECT tile_x,tile_y,at_ms,after_id FROM yonder_animal_environment_events"
    " WHERE world_id=$1 AND tile_x=s.tile_x AND tile_y=s.tile_y AND at_ms=s.at_ms AND pending=$4"
    " LIMIT 1 FOR UPDATE SKIP LOCKED) e ORDER BY e.at_ms,e.tile_x,e.tile_y".

notify(C,W,Changed)->
    Resources=lists:usort(Changed),
    [begin {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_notices(world_id,resource) VALUES($1,$2) ON CONFLICT(world_id,resource) DO UPDATE SET revision=nextval('yonder_animal_notice_sequence')",[W,term_to_binary(R,[deterministic])]) end||R<-Resources],ok.
publish(C,W,Changed)->
    notify(C,W,Changed),
    {ok,_,Notices}=epgsql:equery(C,"SELECT resource,revision FROM yonder_animal_notices WHERE world_id=$1 ORDER BY resource LIMIT 256",[W]),
    {ok,Notices}.
lease(C,W,Id)->
    {ok,_,[{Yes}]}=epgsql:equery(C,"SELECT pg_try_advisory_xact_lock(hashtext($1),$2::integer)",[W,Id rem 2147483647]),Yes.
settle(C,W,G,Id,Now)->
    case yonder_pg:execute(C,{get_entity,W,Id}) of
        {ok,#{deleted:=false}=R}->
            #{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),I=Body#{id=>Id},
            case maps:get(ship_id,I,0) of
                0->settle_ground(C,W,G,R,I,Now);
                _->yonder_vessel_animal_pg:settle(C,W,G,R,I,Now)
            end;
        _->[]
    end.
settle_ground(C,W,G,R,#{id:=Id}=Stored,Now)->
            {I,TackRows}=load_tack(C,W,Stored),
            %% Settle at the event's effective time, not scheduler receipt time.
            {ok,_,[{Due}]}=epgsql:equery(C,"SELECT due_ms FROM yonder_animals WHERE world_id=$1 AND entity_id=$2",[W,Id]),
            Last=maps:get(last_at,maps:get(animal,I)),
            {ok,_,Environment}=epgsql:equery(C,"SELECT at_ms,CASE WHEN grazing THEN grazing_percent ELSE 0 END FROM yonder_animal_environment_events WHERE world_id=$1 AND tile_x=$2 AND tile_y=$3 AND at_ms>$4 ORDER BY at_ms LIMIT 1",[W,maps:get(tile_x,I),maps:get(tile_y,I),Last]),
            %% A different feeder's fanout may run first. A queued, earlier
            %% ration must still precede this animal's later starvation/death.
            {Xs,Ys}=neighbour_tiles(maps:get(tile_x,I),maps:get(tile_y,I)),
            {ok,_,[{StockAt}]}=epgsql:equery(C,"SELECT min(e.at_ms) FROM unnest($2::integer[],$3::integer[]) t(x,y)"
                " JOIN yonder_animal_feeders f ON f.world_id=$1 AND f.region_x=t.x/256 AND f.region_y=t.y/256 AND f.tile_x=t.x AND f.tile_y=t.y"
                " JOIN yonder_animal_feed_events e ON e.world_id=f.world_id AND e.feeder_id=f.entity_id WHERE e.at_ms>=$4",[W,Xs,Ys,Last]),
            {ok,_,FeederIds}=epgsql:equery(C,"SELECT f.entity_id FROM unnest($2::integer[],$3::integer[]) t(x,y)"
                " JOIN yonder_animal_feeders f ON f.world_id=$1 AND f.region_x=t.x/256 AND f.region_y=t.y/256 AND f.tile_x=t.x AND f.tile_y=t.y"
                " ORDER BY f.entity_id LIMIT 16",[W,Xs,Ys]),
            SourceLocks=[lock(FR)||{Fid}<-FeederIds,{ok,#{deleted:=false}=FR}<-[yonder_pg:execute(C,{get_entity,W,Fid})]],
            FoodDue=case StockAt of null->Due;_->min(Due,StockAt) end,
            EventDue=case Environment of [{T,_}]->min(T,FoodDue);[]->FoodDue end,
            At=max(Last,min(Now,EventDue)),
            {Before,Children}=yonder_animal:advance(I,At),
            Settled=case Environment of [{At,Grass}]->pasture(Before,Grass,At);_->Before end,
            {Next,FoodLocks,FoodWrites}=case yonder_animal:alive(Settled) of
                true->ration(C,W,Settled,At);false->{Settled,[],[]} end,
            {AnimalWrites,NewItems}=case yonder_animal:alive(Next) of
                true->{[{put,(row(Next))#{owner_epoch=>maps:get(owner_epoch,R)}}],Children};
                false->{[{delete,Id}], [yonder_animal:carcass(I,allocate(C,item),At)|Children]}
            end,
            NewLocks=[{maps:get(id,N),0,0}||N<-NewItems],
            Dropped=case yonder_animal:alive(Next) of true->[];false->yonder_animal_care:released(I,At) end,
            TackLocks=[lock(maps:get(maps:get(id,T),TackRows))||T<-Dropped],
            TackWrites=[begin
                OldTack=maps:get(maps:get(id,T),TackRows),NewTack=row(T),
                Epoch=maps:get(owner_epoch,OldTack)+case maps:with([region_x,region_y],OldTack)=:=
                    maps:with([region_x,region_y],NewTack) of true->0;false->1 end,
                {put,NewTack#{owner_epoch=>Epoch}}
            end||T<-Dropped],
            Writes=AnimalWrites++[{put,row(N)}||N<-NewItems]++FoodWrites++TackWrites,
            Locks=lists:ukeysort(1,[lock(R)|SourceLocks++NewLocks++FoodLocks++TackLocks]),
            Resources=yonder_pg:animal_apply(C,W,G,Locks,Writes,fun()->
                validate_sources(C,W,I,Last,Environment,Due,StockAt),true end),
            {ok,_}=epgsql:equery(C,"UPDATE yonder_animals SET wake_ms=NULL,due_ms=$4 WHERE world_id=$1 AND entity_id=$2 AND wake_ms<=$3",[W,Id,At,yonder_animal:next_due(Next)]),
            Resources.

allocate(C,K)->{ok,[Id]}=yonder_pg:execute(C,{allocate,K,1}),Id.

%% Fitted tack has its own canonical rows. The bounded three-item attachment
%% set is hydrated before rewriting an animal payload, including dormant jobs.
load_tack(C,W,I)->
    Refs=maps:get(horse_tack_ids,I,#{}),true=map_size(Refs)=<3,
    Rows=maps:from_list([begin
        {ok,#{deleted:=false,container_id:=Parent}=R}=yonder_pg:execute(C,{get_entity,W,Id}),
        true=Parent=:=maps:get(id,I),{Id,R}
    end||Id<-maps:values(Refs)]),
    Children=[begin #{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),Body#{id=>Id} end||{Id,R}<-maps:to_list(Rows)],
    {case map_size(Refs) of 0->I;_->yonder_lock:restore(I,Children) end,Rows}.

%% Feeding relationships are selected by collision-checked active simulation.
%% A stored ration is consumed once and covers an interval while dormant.
ration(C,W,#{animal:=A}=I,At)->
    case yonder_grazing:supply(I)<1.0 andalso maps:get(fed_until,A)=<At of
        false->{I,[],[]};
        true->
            {Xs,Ys}=neighbour_tiles(maps:get(tile_x,I),maps:get(tile_y,I)),
            {ok,_,Rows}=epgsql:equery(C,"SELECT f.entity_id FROM unnest($2::integer[],$3::integer[]) t(x,y)"
                " JOIN yonder_animal_feeders f ON f.world_id=$1 AND f.region_x=t.x/256 AND f.region_y=t.y/256"
                " AND f.tile_x=t.x AND f.tile_y=t.y WHERE f.available_ms<=$4 ORDER BY f.entity_id LIMIT 16",[W,Xs,Ys,At]),
            ration_candidates(C,W,I,At,[Id||{Id}<-Rows])
    end.
ration_candidates(_,_,I,_,[])->{I,[],[]};
ration_candidates(C,W,#{animal:=A}=I,At,[Fid|Rest])->
    Result=case yonder_pg:execute(C,{get_entity,W,Fid}) of
        {ok,#{deleted:=false,container_id:=null}=FR}->
            #{item:=FB}=binary_to_term(maps:get(payload,FR),[safe]),F=FB#{id=>Fid},
            case maps:get(type,F)=:=animal_feeder andalso yonder_map:in_range(yonder_animal:position(I),yonder_animal:position(F),1.0) of
                true->{Clear,AccessLocks}=feeder_access(C,W,I,F),
                    case Clear of false->none;true->
                        Linked=I#{animal=>A#{feeder=>Fid}},
                        case ration_contents(C,W,Linked,At,FR,F) of
                            {_,_,[]}->none;
                            {Fed,Locks,Writes}->{Fed,AccessLocks++Locks,Writes}
                        end
                    end;
                false->none
            end;
        _->none
    end,
    case Result of none->ration_candidates(C,W,I,At,Rest);_->Result end.

ration_contents(C,W,I,At,FR,F)->
    Fid=maps:get(id,FR),
    {ok,_,Rows}=epgsql:equery(C,"SELECT e.id,e.payload,e.revision,e.owner_epoch FROM yonder_entities e LEFT JOIN yonder_animal_stock s ON s.world_id=e.world_id AND s.entity_id=e.id"
        " WHERE e.world_id=$1 AND e.container_id=$2 AND NOT e.deleted AND coalesce(s.available_ms,0)<=$3 ORDER BY e.id LIMIT 60",[W,Fid,At]),
    Foods=[{Id,Fresh,Rev,Epoch}||{Id,P,Rev,Epoch}<-Rows,#{item:=FoodBody}<-[binary_to_term(P,[safe])],Food<-[FoodBody#{id=>Id}],
        yonder_animal:food(maps:get(type,I),maps:get(type,Food)),yonder_item:weight(Food)>=0.2,
        yonder_item:last_decay_ms(Food)=<At,{ok,#{type:=T}=Fresh}<-[yonder_item:settle_at(Food,At,F)],
        T=:=maps:get(type,Food),yonder_item:weight(Fresh)>=0.2],
    case Foods of
        []->{I,[],[]};
        [{Id,Food,Rev,Epoch}|_]->
            %% Check perishability at the effective feeding time.
            case yonder_item:settle_at(Food,At,F) of
                {ok,#{type:=T}=Fresh} when T=:=map_get(type,Food),map_get(weight,Fresh)>=0.2->
                    Left=yonder_item:weight(Fresh)-0.2,
                    Order=maps:get(contents_order,binary_to_term(maps:get(payload,FR),[safe]),[]),
                    Body=binary_to_term(maps:get(payload,FR),[safe]),
                    case Left<yonder_item:min_weight(Fresh) of
                        true->
                            Updated=Body#{contents_order=>lists:delete(Id,Order)},
                            {yonder_animal:feed(I,At,1.0),[lock(FR),{Id,Rev,Epoch}],
                                [{delete,Id},{put,FR#{payload=>term_to_binary(Updated,[deterministic])}}]};
                        false->
                            {ok,CR}=yonder_pg:execute(C,{get_entity,W,Id}),
                            {yonder_animal:feed(I,At,1.0),[lock(FR),{Id,Rev,Epoch}],
                                [{put,CR#{payload=>yonder_transfer_pg:item_payload(Fresh#{weight=>Left})}},
                                 {put,FR}]}
                    end;
                _->{I,[],[]}
            end
    end.

%% One chunk and its east/north seam, never the entire map.
habitat(C,W,X,Y)->
    {ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
    Corners=lists:foldl(fun({Cx,Cy},Cs)->case yonder_pg_terrain:get(C,W,Cx,Cy) of
        {ok,V}->yonder_terrain:install(Cs,Cx,Cy,V#{snapshot=>yonder_terrain:packed(V),overlays=>[]});_->Cs end
    end,yonder_terrain:new(Width,Height),[{Cx,Cy}||Cx<-[X,X+1],Cy<-[Y,Y+1],Cx*32<Width,Cy*32<Height]),
    Tiles=[{Tx,Ty}||Tx<-lists:seq(X*32,min(Width-1,X*32+31)),Ty<-lists:seq(Y*32,min(Height-1,Y*32+31)),
        dry(Corners,Tx,Ty)],
    Grass=length([{Tx,Ty}||{Tx,Ty}<-Tiles,yonder_grazing:percent(yonder_map:face_material(Corners,Tx,Ty))>0]),
    Samples=lists:sublist(lists:sort(fun(A,B)->erlang:phash2(A)<erlang:phash2(B) end,Tiles),64),
    Packed= << <<Tx:16/little,Ty:16/little,(case yonder_grazing:percent(yonder_map:face_material(Corners,Tx,Ty))>0 of true->1;false->0 end):8>> || {Tx,Ty}<-Samples >>,
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_habitat(world_id,chunk_x,chunk_y,suitable,grass,candidates,revision,model_version)"
        " VALUES($1,$2,$3,$4,$5,$6,1,1) ON CONFLICT(world_id,chunk_x,chunk_y) DO UPDATE SET"
        " suitable=EXCLUDED.suitable,grass=EXCLUDED.grass,candidates=EXCLUDED.candidates,revision=yonder_animal_habitat.revision+1,"
        " model_version=1,next_ms=CASE WHEN yonder_animal_habitat.model_version<1 THEN 0 ELSE yonder_animal_habitat.next_ms END",
        [W,X,Y,length(Tiles),Grass,Packed]),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_habitat_dirty WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y]),ok.
dry(Cs,X,Y)->
    H=[yonder_map:corner_height(yonder_terrain:get({Tx,Ty},Cs))||Tx<-[X,X+1],Ty<-[Y,Y+1]],
    lists:min(H)>=yonder_map:water_height() andalso lists:max(H)-lists:min(H)=<20
        andalso yonder_terrain_traits:wildlife(yonder_map:face_material(Cs,X,Y)).
replenish(C,W,G,Now,Focus)->
    {ok,_,[{Total,Area}]}=epgsql:equery(C,"SELECT coalesce(sum(population),0)::bigint,coalesce(sum(suitable),0)::bigint FROM yonder_animal_totals WHERE world_id=$1",[W]),
    Pressure=case whereis(yonder_router) of undefined->false;_->yonder_router:pressure() end,
    Limit=case not Pressure andalso Total<0.9*Area*16*yonder_animal:cfg(density)/1000000 of true->yonder_animal:cfg(spawn_budget);false->0 end,
    {Xs,Ys}=lists:unzip(Focus),
    {ok,_,Local}=epgsql:equery(C,"SELECT h.chunk_x,h.chunk_y,h.candidates FROM"
        " unnest($4::integer[],$5::integer[]) t(x,y) JOIN yonder_animal_habitat h"
        " ON h.world_id=$1 AND h.chunk_x=t.x AND h.chunk_y=t.y"
        " WHERE h.suitable>0 AND h.model_version=1 AND h.next_ms<=$2 AND NOT EXISTS(SELECT 1 FROM yonder_animal_habitat_dirty d"
        " WHERE d.world_id=$1 AND d.x=h.chunk_x AND d.y=h.chunk_y)"
        " ORDER BY h.next_ms,h.chunk_x,h.chunk_y LIMIT $3",[W,Now,max(0,Limit-1),Xs,Ys]),
    LocalChanges=lists:append([spawn_chunk(C,W,G,X,Y,Bin,Now)||{X,Y,Bin}<-Local]),
    {ok,_,Rows}=epgsql:equery(C,"SELECT chunk_x,chunk_y,candidates FROM yonder_animal_habitat"
        " WHERE world_id=$1 AND suitable>0 AND model_version=1 AND next_ms<=$2 AND NOT EXISTS(SELECT 1 FROM yonder_animal_habitat_dirty d WHERE d.world_id=$1 AND d.x=chunk_x AND d.y=chunk_y) ORDER BY next_ms,chunk_x,chunk_y LIMIT $3",
        [W,Now,Limit-length(Local)]),
    LocalChanges++lists:append([spawn_chunk(C,W,G,X,Y,Bin,Now)||{X,Y,Bin}<-Rows]).

spawn_chunk(C,W,G,X,Y,Bin,Now)->
    {ok,_}=epgsql:equery(C,"UPDATE yonder_animal_habitat SET next_ms=$4 WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3",[W,X,Y,Now+yonder_animal:cfg(spawn_interval_ms)]),
    Rx=X div 8,Ry=Y div 8,
    {ok,_,[{Area}]}=epgsql:equery(C,"SELECT coalesce(sum(suitable),0)::bigint FROM yonder_animal_habitat"
        " WHERE world_id=$1 AND chunk_x BETWEEN $2 AND $2+7 AND chunk_y BETWEEN $3 AND $3+7",[W,Rx*8,Ry*8]),
    {ok,_,Counts}=epgsql:equery(C,"SELECT species,population FROM yonder_animal_population WHERE world_id=$1 AND region_x=$2 AND region_y=$3 AND species<>6",[W,Rx,Ry]),
    Target=Area*16*yonder_animal:cfg(density)/1000000,
    case lists:sum([N||{_,N}<-Counts])<Target*0.9 andalso byte_size(Bin)>0 of
        false->[];
        true->
            %% Check all existing bounded samples against nearby players first.
            %% A single hidden point should not waste an otherwise safe chunk.
            Candidates=spawn_candidates(Bin,spawn_players(X,Y)),
            case Candidates of []->[];_->
                K=1+erlang:phash2({Now,X,Y},length(Candidates)),Pos=lists:nth(K,Candidates),
                {PX,PY}=Pos,{ok,Terrain}=yonder_pg_terrain:get(C,W,X,Y),
                TI=(floor(PY) rem 32)*maps:get(width,Terrain)+(floor(PX) rem 32),
                Tile=case lists:keyfind(TI,1,maps:get(overlays,Terrain)) of {_,_,TB}->TB;false->binary:part(maps:get(snapshot,Terrain),TI*9,9) end,
                <<_:32,Material,_/binary>>=Tile,
                {ok,_,[{Sx,Sy}]}=epgsql:equery(C,"SELECT spawn_x,spawn_y FROM yonder_world_imports WHERE world_id=$1",[W]),
                Allowed=spawn_allowed(Material,Pos,{Sx,Sy}),
                case yonder_animal:spawn_species(Target,Counts,Allowed,{W,Now,X,Y,Pos}) of
                    none->[];
                    S->case spawn_safe(C,W,Pos,S) of
                        false->[];
                        true->Id=allocate(C,animal),
                            I=pasture(yonder_animal:new(Id,S,Pos,Now,{W,Id}),yonder_grazing:percent(Material),Now),
                            yonder_pg:animal_apply(C,W,G,[{Id,0,0}],[{put,row(I)}],fun()->spawn_safe(C,W,Pos,S) end)
                    end
                end
            end
    end.
spawn_players(X,Y)->
    case whereis(yonder_router) of
        undefined->[];
        _->Boot=yonder_router:boot(),
            yonder_router:nearby(X*32+16,Y*32+16,maps:get(width,Boot),maps:get(height,Boot),
                spawn_player_radius())
    end.
%% Broad-phase lookup obeys the spatial index's 64-tile bound. At larger
%% configured safety distances, spawn_safe still checks the full exact radius
%% around the selected point before and after taking the entity locks.
spawn_player_radius()->min(64.0,yonder_animal:cfg(spawn_safety_m)/4+math:sqrt(512)).
spawn_candidates(Bin,Players)->
    Safety=yonder_animal:cfg(spawn_safety_m)/4,
    [{Tx+0.5,Ty+0.5}||<<Tx:16/little,Ty:16/little,_Grass:8>><=Bin,
        not lists:any(fun(#{x:=PX,y:=PY})->yonder_map:in_range({Tx+0.5,Ty+0.5},{PX,PY},Safety) end,Players)].
spawn_allowed(Material,Pos,Spawn)->
    Kinds=case Material of 19->[reindeer];20->[camel];21->[tapir];_->[rabbit,deer,horse,dog,wolf,bear] end,
    case yonder_map:in_range(Pos,Spawn,yonder_animal:cfg(predator_spawn_safety_m)/4) of
        true->Kinds--[wolf,bear];false->Kinds end.

spawn_safe(C,W,{X,Y}=Pos,S)->
    {ok,_,[{Sx,Sy}]}=epgsql:equery(C,"SELECT spawn_x,spawn_y FROM yonder_world_imports WHERE world_id=$1",[W]),
    Pred=lists:member(S,[wolf,bear]),
    SafeSpawn=not Pred orelse not yonder_map:in_range(Pos,{Sx,Sy},yonder_animal:cfg(predator_spawn_safety_m)/4),
    Players=case whereis(yonder_router) of undefined->[];_->yonder_router:nearby(X,Y,maps:get(width,yonder_router:boot()),maps:get(height,yonder_router:boot()),yonder_animal:cfg(spawn_safety_m)/4) end,
    {ok,_,Claims}=epgsql:equery(C,"SELECT 1 FROM yonder_construction_claims WHERE world_id=$1 AND slot=$2 LIMIT 1",[W,iolist_to_binary(io_lib:format("building:~B:~B",[trunc(X),trunc(Y)]))]),
    {ok,_,Dirty}=epgsql:equery(C,"SELECT 1 FROM yonder_animal_habitat_dirty WHERE world_id=$1 AND x=$2 AND y=$3",[W,trunc(X) div 32,trunc(Y) div 32]),
    %% Reject occupied tiles; recheck after the canonical object lock is held.
    %% Trees share habitat tiles with wildlife; do not fetch their payloads or
    %% charge them against the spawn occupancy budget. Movement still checks
    %% nearby trunks. Bound rows and bytes for other surface occupants.
    {ok,_,Objects}=epgsql:equery(C,"SELECT id,octet_length(payload) FROM yonder_entities WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3"
        " AND NOT deleted AND NOT buried AND container_id IS NULL AND kind NOT IN (1,4) LIMIT 2049",[W,trunc(X) div 32,trunc(Y) div 32]),
    WithinBudget=length(Objects)=<2048 andalso lists:sum([Size||{_,Size}<-Objects])=<1048576,
    case SafeSpawn andalso Claims=:=[] andalso Dirty=:=[] andalso Players=:=[] andalso WithinBudget of
        false->false;
        true->
            {ok,_,Occupied}=epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[])",[W,[Id||{Id,_}<-Objects]]),
            lists:all(fun({Payload})->
                P=yonder_expansion_storage:decode(Payload),Obj=maps:get(item,P,P),
                not lists:member({trunc(X),trunc(Y)},maps:get(tiles,Obj,[])) andalso
                    {maps:get(tile_x,Obj,-1),maps:get(tile_y,Obj,-1)}=/={trunc(X),trunc(Y)}
            end,Occupied)
    end.


migrate(C)->migrate(C,<<"00000000-0000-0000-0000-000000000000">>,0).
migrate(C,World,After)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT world_id::text,id,payload,revision,owner_epoch FROM yonder_entities"
        " WHERE kind=2 AND NOT deleted AND container_id IS NULL AND (world_id,id)>($1::uuid,$2)"
        " ORDER BY world_id,id LIMIT 128",[World,After]),
    lists:foreach(fun({W,Id,Payload,Rev,Epoch})->
        case yonder_expansion_storage:decode(Payload) of
            #{item:=#{type:=S}=Old} when S=:=rabbit;S=:=deer->
                NewId=allocate(C,animal),Now=erlang:system_time(millisecond),
                I=yonder_animal:new(NewId,S,yonder_animal:position(Old),Now,{W,Id}),
                {ok,_,[{G}]}=epgsql:equery(C,"SELECT generation FROM yonder_worlds WHERE id=$1",[W]),
                _=yonder_pg:animal_apply(C,W,G,[{Id,Rev,Epoch},{NewId,0,0}],[{delete,Id},{put,row(I)}]);
            _->ok
        end
    end,Rows),
    case Rows of []->ok;_-> {W,Id,_,_,_}=lists:last(Rows),migrate(C,W,Id) end.

aggregate(C,W)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT x,y FROM yonder_animal_totals_dirty WHERE world_id=$1 ORDER BY x,y LIMIT 1",[W]),
    [begin
        {ok,_,[{Population}]}=epgsql:equery(C,"SELECT coalesce(sum(population),0)::bigint FROM yonder_animal_population WHERE world_id=$1 AND region_x BETWEEN $2 AND $2+15 AND region_y BETWEEN $3 AND $3+15 AND species<>6",[W,X*16,Y*16]),
        {ok,_,[{Area}]}=epgsql:equery(C,"SELECT coalesce(sum(suitable),0)::bigint FROM yonder_animal_habitat WHERE world_id=$1 AND chunk_x BETWEEN $2 AND $2+127 AND chunk_y BETWEEN $3 AND $3+127",[W,X*128,Y*128]),
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_totals VALUES($1,$2,$3,$4,$5) ON CONFLICT(world_id,x,y) DO UPDATE SET population=EXCLUDED.population,suitable=EXCLUDED.suitable",[W,X,Y,Population,Area]),
        {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_totals_dirty WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y])
    end||{X,Y}<-Rows],ok.
prepare_habitat(C,W)->
    Rows=global_habitat_work(C,W,1),
    case Rows of []->ok;[{X,Y}]->
        ok=epgsql:with_transaction(C,fun(_)->habitat(C,W,X,Y),aggregate(C,W) end),prepare_habitat(C,W) end.

feeding_events(C,W)->
    {ok,_,Events}=epgsql:equery(C,"SELECT feeder_id,at_ms,after_id FROM yonder_animal_feed_events WHERE world_id=$1 ORDER BY feeder_id LIMIT 1 FOR UPDATE SKIP LOCKED",[W]),
    feeding_events_rows(C,W,Events).
feeding_events_rows(C,W,Events)->
    [begin
        {ok,_,Position}=epgsql:equery(C,"SELECT tile_x,tile_y FROM yonder_animal_feeders WHERE world_id=$1 AND entity_id=$2",[W,Fid]),
        {Xs,Ys}=case Position of [{X,Y}]->neighbour_tiles(X,Y);[]->{[],[]} end,
        {ok,_,Ids}=epgsql:equery(C,"(SELECT entity_id FROM yonder_animals WHERE world_id=$1 AND feeder_id=$2 AND entity_id>$3 ORDER BY entity_id LIMIT $4)"
            " UNION (SELECT a.entity_id FROM unnest($5::integer[],$6::integer[]) t(x,y) JOIN yonder_animals a"
            " ON a.world_id=$1 AND a.region_x=t.x/256 AND a.region_y=t.y/256 AND a.tile_x=t.x AND a.tile_y=t.y"
            " WHERE a.entity_id>$3 ORDER BY a.entity_id LIMIT $4) ORDER BY entity_id LIMIT $4",[W,Fid,After,yonder_animal:cfg(jobs_budget),Xs,Ys]),
        [begin {ok,_}=epgsql:equery(C,"UPDATE yonder_animals SET wake_ms=least(wake_ms,$3),due_ms=least(due_ms,$3) WHERE world_id=$1 AND entity_id=$2",[W,Id,At]) end||{Id}<-Ids],
        case Ids of []->{ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_feed_events WHERE world_id=$1 AND feeder_id=$2",[W,Fid]);
            _->{Last}=lists:last(Ids),{ok,_}=epgsql:equery(C,"UPDATE yonder_animal_feed_events SET after_id=$3 WHERE world_id=$1 AND feeder_id=$2",[W,Fid,Last]) end
    end||{Fid,At,After}<-Events],ok.

pasture(I,Grass,At)->yonder_grazing:pasture(I,Grass,At).

%% Terrain edits capture habitat facts while the foreground transaction owns
%% the terrain locks. Dormant workers consume these facts without terrain loads.
terrain_events(_,_,[])->ok;
terrain_events(C,W,Changes)->
    {ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
    Affected=lists:usort(lists:append([begin {Cw,_}=yonder_ymap_stream:extent(Width,Height,{X,Y}),
        [{Tx,Ty}||{Index,_}<-Edits,Dx<-[-1,0],Dy<-[-1,0],Tx<-[X*32+Index rem Cw+Dx],Ty<-[Y*32+Index div Cw+Dy],Tx>=0,Ty>=0,Tx<Width,Ty<Height]
        end||{terrain,X,Y,_,Edits}<-Changes])),
    {ok,_,Tiles}=epgsql:equery(C,"SELECT DISTINCT t.x,t.y FROM unnest($2::integer[],$3::integer[]) t(x,y) JOIN yonder_animals a ON a.world_id=$1 AND a.region_x=t.x/256 AND a.region_y=t.y/256 AND a.tile_x=t.x AND a.tile_y=t.y",[W,[X||{X,_}<-Affected],[Y||{_,Y}<-Affected]]),
    Keys=lists:usort([{(X+Dx) div 32,(Y+Dy) div 32}||{X,Y}<-Tiles,Dx<-[0,1],Dy<-[0,1],X+Dx<Width,Y+Dy<Height]),
    Cs=lists:foldl(fun({X,Y},Acc)->{ok,V}=yonder_pg_terrain:get(C,W,X,Y),
        yonder_terrain:install(Acc,X,Y,V#{snapshot=>yonder_terrain:packed(V),overlays=>[]}) end,yonder_terrain:new(Width,Height),Keys),
    {ok,_,Surfaces}=epgsql:equery(C,"SELECT t.x,t.y,get_byte(p.surface,(t.y%32)*32+t.x%32)"
        " FROM unnest($2::integer[],$3::integer[]) t(x,y) JOIN yonder_ecology_pages p"
        " ON p.world_id=$1 AND p.x=t.x/32 AND p.y=t.y/32",
        [W,[X||{X,_}<-Tiles],[Y||{_,Y}<-Tiles]]),
    Ecology=maps:from_list([{{X,Y},Surface}||{X,Y,Surface}<-Surfaces]),
    At=erlang:system_time(millisecond),
    [begin
        Percent=yonder_grazing:percent(maps:get({X,Y},Ecology,yonder_map:face_material(Cs,X,Y))),
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_environment_events(world_id,tile_x,tile_y,at_ms,grazing,grazing_percent) VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(world_id,tile_x,tile_y,at_ms) DO UPDATE SET grazing=EXCLUDED.grazing,grazing_percent=EXCLUDED.grazing_percent",[W,X,Y,At,Percent>0,Percent])
    end||{X,Y}<-Tiles],ok.

environment_events(C,W)->
    {ok,_,Events}=epgsql:equery(C,"SELECT tile_x,tile_y,at_ms,after_id FROM yonder_animal_environment_events WHERE world_id=$1 AND pending ORDER BY at_ms,tile_x,tile_y LIMIT 1 FOR UPDATE SKIP LOCKED",[W]),
    environment_events_rows(C,W,Events).
environment_events_rows(C,W,Events)->
    [begin
        {ok,_,Ids}=epgsql:equery(C,"SELECT entity_id FROM yonder_animals WHERE world_id=$1 AND region_x=$2 AND region_y=$3 AND tile_x=$4 AND tile_y=$5 AND entity_id>$6 AND settled_ms<$7 ORDER BY entity_id LIMIT $8",[W,X div 256,Y div 256,X,Y,After,At,yonder_animal:cfg(jobs_budget)]),
        [begin {ok,_}=epgsql:equery(C,"UPDATE yonder_animals SET wake_ms=least(wake_ms,$3),due_ms=least(due_ms,$3) WHERE world_id=$1 AND entity_id=$2",[W,Id,At]) end||{Id}<-Ids],
        case Ids of []->{ok,_}=epgsql:equery(C,"UPDATE yonder_animal_environment_events SET pending=false WHERE world_id=$1 AND tile_x=$2 AND tile_y=$3 AND at_ms=$4",[W,X,Y,At]);
            _->{Id}=lists:last(Ids),{ok,_}=epgsql:equery(C,"UPDATE yonder_animal_environment_events SET after_id=$5 WHERE world_id=$1 AND tile_x=$2 AND tile_y=$3 AND at_ms=$4",[W,X,Y,At,Id]) end
    end||{X,Y,At,After}<-Events],ok.

clean_environment(C,W)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT tile_x,tile_y,at_ms FROM yonder_animal_environment_events WHERE world_id=$1 AND NOT pending ORDER BY tile_x,tile_y,at_ms LIMIT 16",[W]),
    clean_environment_rows(C,W,Rows).
clean_environment_rows(C,W,Rows)->
    [begin {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_environment_events e WHERE world_id=$1 AND tile_x=$2 AND tile_y=$3 AND at_ms=$4 AND NOT EXISTS(SELECT 1 FROM yonder_animals a WHERE a.world_id=$1 AND a.region_x=$5 AND a.region_y=$6 AND a.tile_x=$2 AND a.tile_y=$3 AND a.settled_ms<$4)",[W,X,Y,At,X div 256,Y div 256]) end||{X,Y,At}<-Rows],ok.

%% Operator repair is paged by region/species; never count the whole world in
%% the runtime loop. Lock counters before counting to serialize concurrent deltas.
reconcile(C,W,{Rx,Ry,S},Limit) when Limit>0,Limit=<16->
    {ok,_,Keys}=epgsql:equery(C,"SELECT region_x,region_y,species FROM yonder_animal_population WHERE world_id=$1 AND (region_x,region_y,species)>($2,$3,$4) ORDER BY region_x,region_y,species LIMIT $5",[W,Rx,Ry,S,Limit]),
    [begin
        {ok,_,[_]}=epgsql:equery(C,"SELECT population FROM yonder_animal_population WHERE world_id=$1 AND region_x=$2 AND region_y=$3 AND species=$4 FOR UPDATE",[W,X,Y,Species]),
        {ok,_,[{N}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animals WHERE world_id=$1 AND region_x=$2 AND region_y=$3 AND species=$4",[W,X,Y,Species]),
        {ok,_}=epgsql:equery(C,"UPDATE yonder_animal_population SET population=$5 WHERE world_id=$1 AND region_x=$2 AND region_y=$3 AND species=$4",[W,X,Y,Species,N])
    end||{X,Y,Species}<-Keys],case Keys of []->done;_->lists:last(Keys) end.

feeder_access(C,W,I,F)->
    {X,Y}=yonder_animal:position(I),{FX,FY}=yonder_animal:position(F),
    Keys=lists:usort([iolist_to_binary(io_lib:format("wall:~s:~B:~B",[Axis,Tx,Ty]))||
        Tx<-lists:seq(floor(min(X,FX)),ceil(max(X,FX))),Ty<-lists:seq(floor(min(Y,FY)),ceil(max(Y,FY))),Axis<-[h,v]]),
    {ok,_,Ids}=epgsql:equery(C,"SELECT DISTINCT entity_id FROM yonder_construction_claims WHERE world_id=$1 AND slot=ANY($2::text[])",[W,Keys]),
    Rows=[R||{Id}<-Ids,{ok,#{deleted:=false}=R}<-[yonder_pg:execute(C,{get_entity,W,Id})]],
    Walls=maps:from_list([{maps:get(edge,yonder_expansion_storage:decode(maps:get(payload,R))),true}||#{kind:=wall}=R<-Rows]),
    Items=maps:from_list([{maps:get(id,R),maps:get(item,yonder_expansion_storage:decode(maps:get(payload,R)),#{})}||#{kind:=item}=R<-Rows]),
    All=maps:merge(Walls,yonder_expansion:blocked_edges(Items)),
    {yonder_map:in_range(yonder_collision:move(All,{X,Y},{FX,FY}),{FX,FY},0.01),[lock(R)||R<-Rows]}.

%% Foreground container changes cannot remove/reuse food that should already
%% have been consumed. Let the bounded background queue settle first, then the
%% original economic command revalidates its ordinary entity revisions.
guard_feeders(C,W,Locks,Changes)->
    Ids=lists:usort(maps:keys(Locks)++[P||{_,_,P}<-maps:values(Locks),P=/=null]++
        [P||{put,R}<-Changes,P<-[maps:get(container_id,R,null)],P=/=null]),
    At=erlang:system_time(millisecond),
    {ok,_,Pending}=epgsql:equery(C,"SELECT 1 FROM yonder_animals WHERE world_id=$1 AND feeder_id=ANY($2::bigint[]) AND due_ms<=$3 LIMIT 1",[W,Ids,At]),
    {ok,_,Stock}=epgsql:equery(C,"SELECT 1 FROM yonder_animal_feed_events WHERE world_id=$1 AND feeder_id=ANY($2::bigint[]) LIMIT 1",[W,Ids]),
    {ok,_,NearbyPending}=epgsql:equery(C,"SELECT 1 FROM yonder_animals a WHERE a.world_id=$1 AND a.entity_id=ANY($2::bigint[]) AND "++pending_stock_sql()++" LIMIT 1",[W,Ids]),
    {ok,_,NearbyDue}=epgsql:equery(C,"SELECT 1 FROM yonder_animal_feeders f JOIN yonder_animals a ON a.world_id=f.world_id"
        " AND a.region_x BETWEEN greatest(0,f.tile_x-1)/256 AND (f.tile_x+1)/256"
        " AND a.region_y BETWEEN greatest(0,f.tile_y-1)/256 AND (f.tile_y+1)/256"
        " AND a.tile_x BETWEEN f.tile_x-1 AND f.tile_x+1 AND a.tile_y BETWEEN f.tile_y-1 AND f.tile_y+1"
        " WHERE f.world_id=$1 AND f.entity_id=ANY($2::bigint[]) AND a.due_ms<=$3 LIMIT 1",[W,Ids,At]),
    case Pending=:=[] andalso Stock=:=[] andalso NearbyPending=:=[] andalso NearbyDue=:=[] of true->ok;false->throw(revision_conflict) end,
    Old=[R||{delete,Id}<-Changes,{ok,R}<-[yonder_pg:execute(C,{get_entity,W,Id})]],
    Bodies=[maps:get(item,B,B)||R<-Old++[R||{put,R}<-Changes],B<-[yonder_expansion_storage:decode(maps:get(payload,R))],is_map(B)],
    Edges=lists:usort(lists:append([case maps:find(edge,B) of {ok,E}->[E];error->maps:keys(maps:get(sections,B,#{})) end||B<-Bodies])),
    Tiles=lists:usort(lists:append([[{Tx,Ty}||Tx<-lists:seq(max(0,X-1),X+1),Ty<-lists:seq(max(0,Y-1),Y+1)]||{_,X,Y}<-Edges])),
    case Tiles of []->ok;_->
        {ok,_,Due}=epgsql:equery(C,"SELECT 1 FROM unnest($2::integer[],$3::integer[]) t(x,y) JOIN yonder_animals a ON a.world_id=$1 AND a.region_x=t.x/256 AND a.region_y=t.y/256 AND a.tile_x=t.x AND a.tile_y=t.y WHERE (a.due_ms<=$4 OR "++pending_stock_sql()++") LIMIT 1",[W,[X||{X,_}<-Tiles],[Y||{_,Y}<-Tiles],At]),
        case Due of []->ok;_->throw(revision_conflict) end end.

neighbour_tiles(X,Y)->
    Tiles=[{Tx,Ty}||Tx<-lists:seq(max(0,X-1),X+1),Ty<-lists:seq(max(0,Y-1),Y+1)],
    {[Tx||{Tx,_}<-Tiles],[Ty||{_,Ty}<-Tiles]}.
pending_stock_sql()->
    "EXISTS(SELECT 1 FROM yonder_animal_feeders f JOIN yonder_animal_feed_events e"
    " ON e.world_id=f.world_id AND e.feeder_id=f.entity_id WHERE f.world_id=a.world_id"
    " AND f.region_x BETWEEN greatest(0,a.tile_x-1)/256 AND (a.tile_x+1)/256"
    " AND f.region_y BETWEEN greatest(0,a.tile_y-1)/256 AND (a.tile_y+1)/256"
    " AND f.tile_x BETWEEN a.tile_x-1 AND a.tile_x+1 AND f.tile_y BETWEEN a.tile_y-1 AND a.tile_y+1)".

%% Lock only terrain metadata, never terrain payloads or regional processes.
%% This fences a concurrent pasture edit before any irreversible death/birth.
validate_sources(C,W,I,Last,Expected,Due,StockAt)->
    X=maps:get(tile_x,I),Y=maps:get(tile_y,I),
    Keys=lists:usort([{Tx div 32,Ty div 32}||Tx<-[X,X+1],Ty<-[Y,Y+1]]),
    {ok,_,_}=epgsql:equery(C,"SELECT x,y FROM yonder_chunks WHERE world_id=$1 AND (x,y) IN"
        " (SELECT * FROM unnest($2::integer[],$3::integer[])) ORDER BY x,y FOR SHARE",[W,[Cx||{Cx,_}<-Keys],[Cy||{_,Cy}<-Keys]]),
    {ok,_,_}=epgsql:equery(C,"SELECT x,y FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3 FOR SHARE",[W,X div 32,Y div 32]),
    {ok,_,Current}=epgsql:equery(C,"SELECT at_ms,CASE WHEN grazing THEN grazing_percent ELSE 0 END FROM yonder_animal_environment_events"
        " WHERE world_id=$1 AND tile_x=$2 AND tile_y=$3 AND at_ms>$4 ORDER BY at_ms LIMIT 1",[W,X,Y,Last]),
    {ok,_,[{CurrentDue}]}=epgsql:equery(C,"SELECT due_ms FROM yonder_animals WHERE world_id=$1 AND entity_id=$2",[W,maps:get(id,I)]),
    {Xs,Ys}=neighbour_tiles(X,Y),
    {ok,_,[{CurrentStock}]}=epgsql:equery(C,"SELECT min(e.at_ms) FROM unnest($2::integer[],$3::integer[]) t(x,y)"
        " JOIN yonder_animal_feeders f ON f.world_id=$1 AND f.region_x=t.x/256 AND f.region_y=t.y/256 AND f.tile_x=t.x AND f.tile_y=t.y"
        " JOIN yonder_animal_feed_events e ON e.world_id=f.world_id AND e.feeder_id=f.entity_id WHERE e.at_ms>=$4",[W,Xs,Ys,Last]),
    case Current=:=Expected andalso CurrentDue=:=Due andalso CurrentStock=:=StockAt of
        true->ok;false->throw(revision_conflict) end.


-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
natural_cover_habitat_and_safety_test()->
    lists:foreach(fun(Material)->
        Corners=maps:from_list([{{X,Y},{10,Material,0}}||X<-[0,1],Y<-[0,1]]),
        ?assert(dry(Corners,0,0)),
        ?assertNot(dry(Corners#{{0,0}=>{-1,Material,0}},0,0)),
        ?assertNot(dry(Corners#{{0,0}=>{40,Material,0}},0,0))
    end,[forest_floor,wildflower_meadow,heather_moor,spring_ground,fertile_silt,mossy_ground]),
    [?assertNot(yonder_terrain_traits:wildlife(M))||M<-[rock,limestone_outcrop,slate_outcrop,salt_crust,scree]],
    Packed= <<0:16/little,0:16/little,1,31:16/little,31:16/little,1>>,
    ?assertEqual([{31.5,31.5}],spawn_candidates(Packed,[#{x=>0.5,y=>0.5}])),
    ?assertEqual([],spawn_candidates(Packed,[#{x=>16.0,y=>16.0}])),
    ?assertEqual([rabbit,deer,horse,dog],spawn_allowed(8,{10.5,10.5},{0,0})),
    ?assertEqual([rabbit,deer,horse,dog,wolf,bear],spawn_allowed(6,{100.5,100.5},{0,0})),
    ?assertEqual([reindeer],spawn_allowed(19,{100.5,100.5},{0,0})).

maximum_spawn_safety_obeys_spatial_query_bound_test()->
    Previous=application:get_env(yonder,animals),
    Cells=ets:new(yonder_player_cells,[named_table,bag]),
    try
        application:set_env(yonder,animals,#{spawn_safety_m=>256}),
        ?assertEqual(64.0,spawn_player_radius()),
        ?assertEqual([],yonder_router:nearby(16.0,16.0,256,256,spawn_player_radius())),
        Packed= <<63:16/little,0:16/little,1,65:16/little,0:16/little,1>>,
        ?assertEqual([{65.5,0.5}],spawn_candidates(Packed,[#{x=>0.5,y=>0.5}]))
    after ets:delete(Cells),case Previous of undefined->application:unset_env(yonder,animals);{ok,Value}->application:set_env(yonder,animals,Value) end end.
-endif.
