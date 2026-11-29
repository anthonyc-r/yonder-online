-module(yonder_ecology_pg).
-export([read/4, work/4, mutate/8, tree_update/3, tree_remove/3, surface/4, surface_context/4, cycle/5]).
-export([tree_notices/2,tree_read/3,tree_ack/3,tree_counts/4,lock_changes/3]).
-export([weather/4,weather_region/4]).
-export([mine_update/3,mine_remove/3]).
-export([action_cell/6]).
-export([traffic/7]).
-export([import_trees/4]).
-ifdef(TEST).
-export([import_tree_pages/3,tree_maturity/1]).
-endif.

traffic(C,W,X,Y,Mask,At,Now)->
    lock_pages(C,W,[{X,Y}]),
    case page(C,W,X,Y,"FOR UPDATE") of
        none->{ok,#{traffic=>true,changed=>0,input_bytes=>0}};
        #{state:=State}=P->
            Edits=[{I,Cell#{maintained=>max(At,maps:get(maintained,Cell))}}
                || I<-lists:seq(0,1023),Mask band (1 bsl I)=/=0,
                   Cell<-[yonder_ecology:cell(State,I)],maps:get(use,Cell,0)=:=1,
                   At>maps:get(maintained,Cell)],
            case Edits of []->ok;_->
                Next=lists:foldl(fun({I,Cell},S)->yonder_ecology:edit(S,I,Cell) end,State,Edits),
                _=save(C,W,X,Y,P,Next,Edits),
                wake(C,W,X,Y,yonder_ecology:candidates([I||{I,_}<-Edits]),Now)
            end,
            {ok,#{traffic=>true,changed=>length(Edits),input_bytes=>41896}}
    end.

%% Foreground work reads one cell, not a decoded page or neighbouring entities.
%% Its revision travels with the resulting player mutation. Weather is one
%% compact regional summary and falls back to baseline during downtime.
action_cell(C,W,X,Y,I,Now)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT revision,substring(baseline FROM $4::integer*8+1 FOR 8),"
        " substring(state FROM $4::integer*24+1 FOR 24),get_byte(protected,$4::integer/8)"
        " FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,I]),
    case Rows of
        []->not_found;
        [{Revision,B,Cell,Protected}]->
            <<_Sub,_Geo,Moisture,Drainage,_Salt,_Cover,_Flags,_Fertility>>=B,
            WeatherWet=case weather_region(C,W,X*32+I rem 32,Y*32+I div 32) of
                {ok,Summary} when is_binary(Summary)->
                    case yonder_ecology_weather:moisture(Summary,Now,Moisture,Drainage) of
                        {ok,M}->M;_->Moisture end;
                _->Moisture end,
            Wet=liquid_moisture(C,W,X,Y,I,Moisture,Drainage,WeatherWet),
            {ok,#{chunk=>{X,Y},index=>I,revision=>Revision,baseline=>binary:copy(B),
                cell=>yonder_ecology:cell(Cell,0),protected=>Protected band (1 bsl (I rem 8))=/=0,
                moisture=>Wet,at=>Now}}
    end.

%% One bounded world row, serialized by the same short background transaction
%% limits as succession. Duplicate/reordered samples cannot renew exposure.
weather(C,W,Origin,Observed)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT e.weather,e.weather_origin,e.weather_origin_epoch,w.runtime_epoch"
        " FROM yonder_ecology_worlds e JOIN yonder_worlds w ON w.id=e.world_id"
        " WHERE e.world_id=$1 FOR UPDATE OF e",[W]),
    case Rows of
        []->{ok,#{weather=>legacy,input_bytes=>0}};
        [{Old,StoredBase,StoredEpoch,Epoch}]->
            <<1,8,0:16,At:32/little,_:3072/binary>>=Observed,
            PreviousAt=case Old of null->0;<<1,8,0:16,OldAt:32/little,_/binary>>->OldAt end,
            case At=<PreviousAt of
                true->{ok,#{weather=>Old,input_bytes=>9272}};
                false->
                    Base=case {StoredEpoch,StoredBase} of
                        {Epoch,<<1,8,0:16,Origin:32/little,_:3072/binary>>}->StoredBase;
                        _ when Origin<PreviousAt->throw({weather_rebase,Old});
                        _->weather_result(yonder_ecology_weather:baseline_grid(case Old of null->none;_->Old end,Origin))
                    end,
                    Grid=weather_result(yonder_ecology_weather:merge_grid(Base,Observed)),
                    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_worlds SET weather=$2,weather_origin=$3,weather_origin_epoch=$4 WHERE world_id=$1",
                        [W,Grid,Base,Epoch]),
                    {ok,#{weather=>Grid,input_bytes=>9272}}
            end
    end.
weather_result({ok,Value})->Value;
weather_result({error,Reason})->throw(Reason).

%% Foreground actions read only their coarse region; no height page changes.
weather_region(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT e.weather,w.width,w.height FROM yonder_ecology_worlds e"
        " JOIN yonder_worlds w ON w.id=e.world_id WHERE e.world_id=$1",[W]),
    case Rows of
        []->not_found;
        [{null,_,_}]->{ok,baseline};
        [{Grid,Width,Height}]->yonder_ecology_weather:region(Grid,Width,Height,X,Y)
    end.

%% All entry points execute inside the caller's world/runtime-fenced transaction.
%% No activation, terrain cache, neighbouring objects or world scan is involved.
read(C,W,X,Y)->
    case page(C,W,X,Y,"") of none->not_found;P->{ok,P} end.
surface(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT surface_revision,surface,baseline FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y]),
    case Rows of []->not_found;[{R,S,B}]->{ok,surface_packet(R,S,B)} end.
surface_packet(R,S,B)-><<1,0,R:64/little,S/binary,"SP",(yonder_ecology:springs(B))/binary>>.

surface_context(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT surface_revision,surface,baseline FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y]),
    case Rows of []->not_found;[{R,S,B}]->
        {ok,#{packet=>surface_packet(R,S,B),environment=>yonder_habitat:environment(B)}} end.

tree_notices(C,W)->
    {ok,_,Rows}=yonder_ecology_query:cached(C,tree_notices,"SELECT entity_id,revision,x,y FROM yonder_ecology_tree_notices"
        " WHERE world_id=$1 AND (x,y)=(SELECT x,y FROM yonder_ecology_tree_notices"
        " WHERE world_id=$1 ORDER BY x,y,entity_id LIMIT 1) ORDER BY entity_id LIMIT 2",[W]),Rows.
tree_read(C,W,Notices)->
    Ids=[Id||{Id,_,_,_}<-Notices],
    {ok,_,Rows}=epgsql:equery(C,"SELECT id,revision,owner_epoch,chunk_x,chunk_y,deleted,"
        " CASE WHEN octet_length(payload)<=1024 THEN payload ELSE NULL END"
        " FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[]) AND kind=4 ORDER BY id LIMIT 2",[W,Ids]),
    case length(Rows)=:=length(Ids) of true->ok;false->throw(ecology_tree_missing) end,
    Decoded=[begin
        case Payload of null->throw(ecology_tree_payload_budget);_->ok end,
        #{id=>Id,kind=>tree,revision=>R,owner_epoch=>E,chunk_x=>X,chunk_y=>Y,region_x=>X div 8,region_y=>Y div 8,
            deleted=>Deleted,container_id=>null,spatial_key=>null,buried=>false,payload_version=>1,payload=>Payload}
    end||{Id,R,E,X,Y,Deleted,Payload}<-Rows],
    [{_,_,X,Y}|_]=Notices,{ok,Counts}=tree_counts(C,W,X,Y),
    {ok,#{tree_rows=>Decoded,tree_counts=>Counts,input_bytes=>256+lists:sum([byte_size(maps:get(payload,R))+1024||R<-Decoded])}}.
%% Four indexed spatial totals, never a decoded neighbouring object collection.
tree_counts(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT p.occupancy_revision,"
        " count(t.cell) FILTER(WHERE t.cell%32<16 AND t.cell/32<16),"
        " count(t.cell) FILTER(WHERE t.cell%32>=16 AND t.cell/32<16),"
        " count(t.cell) FILTER(WHERE t.cell%32<16 AND t.cell/32>=16),"
        " count(t.cell) FILTER(WHERE t.cell%32>=16 AND t.cell/32>=16)"
        " FROM yonder_ecology_pages p LEFT JOIN yonder_ecology_tree_cells t"
        " ON t.world_id=p.world_id AND t.x=p.x AND t.y=p.y"
        " WHERE p.world_id=$1 AND p.x=$2 AND p.y=$3 GROUP BY p.occupancy_revision",[W,X,Y]),
    case Rows of []->not_found;[{R,A,B,D,E}]->{ok,{R,{A,B,D,E}}} end.
tree_ack(_,_,[])->ok;
tree_ack(C,W,Notices) when length(Notices)=<2->
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_tree_notices n USING unnest($2::bigint[],$3::bigint[]) a(id,revision)"
        " WHERE n.world_id=$1 AND n.entity_id=a.id AND n.revision=a.revision",
        [W,[Id||{Id,_,_,_}<-Notices],[R||{_,R,_,_}<-Notices]]),ok.
notice_trees(C,W,X,Y,Revisions)->
    {ok,N}=epgsql:equery(C,"INSERT INTO yonder_ecology_tree_notices(world_id,entity_id,x,y,revision)"
        " SELECT $1,t.id,$2,$3,t.revision FROM unnest($4::bigint[],$5::bigint[]) t(id,revision)"
        " ON CONFLICT(world_id,entity_id) DO UPDATE SET revision=EXCLUDED.revision",
        [W,X,Y,[Id||{Id,_}<-Revisions],[R||{_,R}<-Revisions]]),
    true=N=:=length(Revisions),ok.
cycle(C,W,G,Now,Ack)->cycle(C,W,G,Now,Ack,yonder_simulation_interest:scope(W,ecology)).
cycle(C,W,G,Now,Ack,Scope)->
    {SurfaceAck,TreeAck}=case Ack of #{surface:=SA,trees:=TA}->{SA,TA};_->{Ack,[]} end,
    tree_ack(C,W,TreeAck),
    case SurfaceAck of none->ok;{X,Y,R}->
        {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_notices WHERE world_id=$1 AND x=$2 AND y=$3 AND revision=$4",[W,X,Y,R]) end,
    Pending=tree_notices(C,W),
    {ok,Result}=case Pending of []->work(C,W,G,Now,Scope);_->{ok,idle} end,
    %% Publication is durable work too. Retain its first enqueue time while
    %% coalescing revisions, including when spatial succession is caught up.
    %% One bounded read returns the outgoing notices and three indexed age
    %% heads. No extra driver round trips while the transaction holds locks.
    {ok,_,Tail}=yonder_ecology_query:cached(C,surface_notices,[scope_cte(Scope,2),"trees AS ("
        " SELECT entity_id,revision,x,y FROM yonder_ecology_tree_notices WHERE world_id=$1"
        " AND (x,y)=(SELECT x,y FROM yonder_ecology_tree_notices WHERE world_id=$1 ORDER BY x,y,entity_id LIMIT 1)"
        " ORDER BY entity_id LIMIT 2), surface AS ("
        " SELECT x,y,revision,packet FROM yonder_ecology_notices WHERE world_id=$1 ORDER BY x,y LIMIT 1), age AS ("
        " SELECT min(oldest_minute) AS oldest FROM ("
        " (",oldest_due_sql(Scope),") UNION ALL"
        " (SELECT oldest_minute FROM yonder_ecology_notices WHERE world_id=$1 ORDER BY oldest_minute LIMIT 1) UNION ALL"
        " (SELECT oldest_minute FROM yonder_ecology_tree_notices WHERE world_id=$1 ORDER BY oldest_minute LIMIT 1)) pending)"
        " SELECT t.entity_id,t.revision,t.x,t.y,s.x,s.y,s.revision,s.packet,a.oldest"
        " FROM age a LEFT JOIN trees t ON true LEFT JOIN surface s ON true ORDER BY t.entity_id"],scope_params([W],Scope)),
    [{_,_,_,_,Sx,Sy,Sr,Packet,Oldest}|_]=Tail,
    Notices=case Sx of null->[];_->[{Sx,Sy,Sr,Packet}] end,
    TreeNotices=[{Id,R,Tx,Ty}||{Id,R,Tx,Ty,_,_,_,_,_}<-Tail,Id=/=null],
    {ok,#{result=>Result,notices=>Notices,tree_notices=>TreeNotices,oldest_due=>case Oldest of null->none;_->Oldest end}}.


%% The caller owns the live-interest projection and its runtime fence. These
%% arrays contain only that bounded projection, never the visited-page set.
scope_cte(all,_)->"WITH ";
scope_cte(Keys,At) when is_list(Keys)->
    ["WITH interested AS MATERIALIZED (SELECT DISTINCT x,y FROM unnest($",integer_to_list(At),
        "::integer[],$",integer_to_list(At+1),"::integer[]) k(x,y)), "].
scope_params(Parameters,all)->Parameters;
scope_params(Parameters,Keys)->Parameters++[[X||{X,_}<-Keys],[Y||{_,Y}<-Keys]].
due_head_sql(all)->"SELECT * FROM yonder_ecology_due WHERE world_id=$1 AND due_minute<=$2 ORDER BY due_minute,x,y LIMIT 1";
due_head_sql(_)->
    "SELECT d.* FROM interested i CROSS JOIN LATERAL (SELECT * FROM yonder_ecology_due"
    " WHERE world_id=$1 AND x=i.x AND y=i.y AND due_minute<=$2 LIMIT 1) d"
    " ORDER BY d.due_minute,d.x,d.y LIMIT 1".
oldest_due_sql(all)->"SELECT oldest_minute FROM yonder_ecology_due WHERE world_id=$1 ORDER BY oldest_minute LIMIT 1";
oldest_due_sql(_)->
    "SELECT min(d.oldest_minute) AS oldest_minute FROM interested i CROSS JOIN LATERAL"
    " (SELECT oldest_minute FROM yonder_ecology_due WHERE world_id=$1 AND x=i.x AND y=i.y LIMIT 1) d".

page(C,W,X,Y,Lock)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT revision,baseline,state,protected,borders,tree_capacity,occupancy_revision,trees,tree_borders,natural_trees,surface_revision,grazers"
        " FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3 "++Lock,[W,X,Y]),
    case Rows of []->none;[{R,B,S,P,E,Cap,O,T,TB,N,SR,Grazers}]->
        #{revision=>R,surface_revision=>SR,baseline=>B,state=>S,protected=>P,borders=>E,tree_capacity=>Cap,occupancy_revision=>O,trees=>T,tree_borders=>TB,natural_trees=>N,grazers=>Grazers} end.

%% Scope is the current bounded set of interested chunks. Begin with those
%% keys and perform one primary-key lookup per key: an older dormant due head
%% must never force a scan over all previously visited chunks.
work(C,W,G,Now)->work(C,W,G,Now,yonder_simulation_interest:scope(W,ecology)).
work(C,W,G,Now,Scope)->
    try work_scoped(C,W,G,Now,Scope)
    catch throw:ecology_inactive->{ok,idle} end.
work_scoped(C,W,G,Now,Scope)->
    {ok,_,Rows}=yonder_ecology_query:cached(C,due_head,[scope_cte(Scope,3),
        "head AS MATERIALIZED (",due_head_sql(Scope),")"
        " SELECT d.x,d.y,w.generation_seed,p.revision,p.baseline,p.state,p.protected,p.borders,"
        "p.tree_capacity,p.occupancy_revision,p.trees,p.tree_borders,p.natural_trees,p.surface_revision,p.grazers,"
        "d.candidates,d.cursor,d.next_minute,d.oldest_minute FROM head d"
        " JOIN yonder_ecology_worlds w ON w.world_id=d.world_id"
        " JOIN yonder_ecology_pages p ON p.world_id=d.world_id AND p.x=d.x AND p.y=d.y"],scope_params([W,Now],Scope)),
    case Rows of
        []->{ok,idle};
        [{X,Y,Seed,Revision,Baseline,State,Protected,Borders,Capacity,Occupancy,Trees0,TreeBorders,Natural,SurfaceRevision,Grazers,
          Mask,Cursor,Next,Oldest}]->
            P=#{revision=>Revision,baseline=>Baseline,state=>State,protected=>Protected,borders=>Borders,
                tree_capacity=>Capacity,occupancy_revision=>Occupancy,trees=>Trees0,tree_borders=>TreeBorders,
                natural_trees=>Natural,surface_revision=>SurfaceRevision,grazers=>Grazers},
            Due=[{Mask,Cursor,Next,Oldest}],
                Work=#{mask=>Mask,cursor=>Cursor,next_due=>optional(Next)},
                {Result,Trees}=yonder_db_pool:ecology_evaluate(fun()->
                    Ground=yonder_ecology:advance(maps:get(baseline,P),maps:get(state,P),Work,
                        maps:get(protected,P),maps:get(borders,P),Now,60,{Trees0,TreeBorders,Grazers}),
                    End=case maps:get(cursor,Ground) of 0->1024;N->N end,
                    {Ground,yonder_ecology_trees:advance(P,Mask,Cursor,End,Now,{Seed,X,Y})}
                end),
                Births=maps:get(births,Trees),
                MatureRows=maturation_rows(C,W,X,Y,maps:get(maturations,Trees),Now),
                %% Read optimistically, then acquire entity/region/object locks
                %% before page locks, matching every foreground transaction.
                Validate=fun()->
                    %% Scope selection is optimistic. A disconnect or handoff
                    %% can remove the last subscriber while this job evaluates.
                    case yonder_simulation_interest:active(W,X,Y) of
                        true->ok;false->throw(ecology_inactive)
                    end,
                    lock_pages(C,W,neighbours([{X,Y}])),
                    {ok,_,Locked}=yonder_ecology_query:cached(C,due_fence,"SELECT p.revision,p.occupancy_revision,d.candidates,d.cursor,d.next_minute,d.oldest_minute"
                        " FROM yonder_ecology_pages p JOIN yonder_ecology_due d"
                        " ON d.world_id=p.world_id AND d.x=p.x AND d.y=p.y"
                        " WHERE p.world_id=$1 AND p.x=$2 AND p.y=$3 AND d.due_minute<=$4 FOR UPDATE OF p,d",[W,X,Y,Now]),
                    case Locked=:=[{Revision,Occupancy,Mask,Cursor,Next,Oldest}] of
                        true->true;false->throw(revision_conflict) end
                end,
                with_density_retry(C,W,X,Y,P,Due,Now,Births=/=[] orelse MatureRows=/=[],fun()->
                _Resources=case {Births,MatureRows} of
                    {[],[]}->true=Validate(),[];
                    _->
                        {ok,_,Serials}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence') FROM generate_series(1,$1::integer)",[length(Births)]),
                        IDs=[yonder_identity:entity(tree,N)||{N}<-Serials],
                        Writes=[{put,yonder_ecology_trees:row(Id,{X,Y},B,Seed,Now,case binary:at(maps:get(baseline,P),element(1,B)*8+5) of 19->1;20->2;21->3;_->0 end)}||{Id,B}<-lists:zip(IDs,Births)]++
                            [{put,R}||{_,R}<-MatureRows],
                        Rs=yonder_pg:ecology_trees_apply(C,W,G,[{Id,0,0}||Id<-IDs]++[E||{E,_}<-MatureRows],Writes,Validate),
                        establish_cells(C,W,X,Y,IDs,Births,maps:get(trees,Trees),Now),
                        notice_trees(C,W,X,Y,[{Id,1}||Id<-IDs]++[{Id,R+1}||{{Id,R,_},_}<-MatureRows]),
                        Rs
                end,
                {ShadeCells,_}=yonder_ecology:affected([I||{I,_,_}<-Births]++maps:get(maturations,Trees)),
                TreeDue=case ShadeCells of []->maps:get(due,Trees);_->earliest(Now,maps:get(due,Trees)) end,
                TreeMask=yonder_ecology:candidates(maps:get(wake,Trees)++ShadeCells),
                M=yonder_ecology:merge(maps:get(mask,Result),TreeMask),
                R1=case maps:get(cursor,Result) of
                    0->Result#{mask=>M,due=>earliest(maps:get(due,Result),TreeDue)};
                    _->Result#{mask=>M,next_due=>earliest(maps:get(next_due,Result),TreeDue)} end,
                save_work(C,W,X,Y,R1,Oldest,Now),
                [tree_edges(C,W,X,Y,I,element(1,yonder_ecology_trees:cell(maps:get(trees,Trees),I)),Now)
                    ||I<-maps:get(maturations,Trees)],
                case maps:get(trees,Trees)=:=maps:get(trees,P) of true->ok;false->
                    {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$4,natural_trees=natural_trees+$5,"
                        " occupancy_revision=occupancy_revision+1 WHERE world_id=$1 AND x=$2 AND y=$3",
                        [W,X,Y,maps:get(trees,Trees),length(Births)]) end,
                Edits=maps:get(edits,Result),
                Transitions=length([I||{I,Cell}<-Edits,
                    maps:get(cover,Cell)=/=maps:get(cover,yonder_ecology:cell(maps:get(state,P),I))]),
                R=maps:get(revision,P),
                Packet=case Edits of []->none;_->save(C,W,X,Y,P,maps:get(state,Result),Edits) end,
                wake_edges(C,W,X,Y,maps:get(edges,Result),maps:get(state,Result),Now),
                {ok,#{chunk=>{X,Y},revision=>R+case Edits of []->0;_->1 end,
                    packet=>Packet,changed=>length(Edits)+length(Births)+length(maps:get(attempts,Trees)),
                    births=>length(Births),growth_updates=>length(MatureRows),
                    maturations=>length([ok||{_,MR}<-MatureRows,
                        maps:get(stage,yonder_tree_payload:decode(maps:get(payload,MR)))=:=3]),
                    transitions=>Transitions,evaluated=>maps:get(evaluated,Result),
                    input_bytes=>40+maps:get(input_bytes,Result)+8192+512+128+(length(Births)+length(MatureRows))*8192+
                        lists:sum([byte_size(maps:get(payload,MR))+256||{_,MR}<-MatureRows]),oldest_due=>Oldest}}
                end)
    end.

establish_cells(_,_,_,_,[],[],_,_)->ok;
establish_cells(C,W,X,Y,Ids,Births,Summary,Now)->
    %% Entity, object and ecology revision locks are held. Both inserts are
    %% transactional and bounded by the same two-birth admission limit.
    %% The event's unique identity rejects replay before any output can commit.
    {ok,N}=epgsql:equery(C,"WITH events AS ("
        " INSERT INTO yonder_ecology_establishments(world_id,x,y,cell,event_minute,entity_id)"
        " SELECT $1,$2,$3,t.parent,t.at,t.id FROM unnest($4::bigint[],$5::integer[],$6::bigint[]) t(id,parent,at)"
        " RETURNING entity_id) INSERT INTO yonder_ecology_tree_cells(world_id,entity_id,x,y,cell,is_natural)"
        " SELECT $1,t.id,$2,$3,t.cell,true FROM unnest($4::bigint[],$7::integer[]) t(id,cell)"
        " JOIN events e ON e.entity_id=t.id",
        [W,X,Y,Ids,[P||{_,P,_}<-Births],[At||{_,_,At}<-Births],[I||{I,_,_}<-Births]]),
    true=N=:=length(Births),
    [tree_edges(C,W,X,Y,I,element(1,yonder_ecology_trees:cell(Summary,I)),Now)||{I,_,_}<-Births],ok.

%% Object admission is independent of a habitat's generated carrying capacity.
%% A full settlement must not pin the global queue to one impossible birth.
%% Roll back all attempted entity/page changes, then postpone only this chunk.
%% Its candidate mask, seed identity and original lateness remain durable.
with_density_retry(_C,_W,_X,_Y,_P,_Due,_Now,false,Fun)->Fun();
with_density_retry(C,W,X,Y,P,[{Mask,Cursor,Next,Oldest}],Now,true,Fun)->
    {ok,[],[]}=epgsql:squery(C,"SAVEPOINT ecology_capacity"),
    try
        Result=Fun(),
        {ok,[],[]}=epgsql:squery(C,"RELEASE SAVEPOINT ecology_capacity"),Result
    catch throw:ecology_inactive->
        %% Object admission touches its revision before the final ecology
        %% fence. Losing interest must roll back those pre-validation writes,
        %% not merely turn the outer work result into idle.
        {ok,[],[]}=epgsql:squery(C,"ROLLBACK TO SAVEPOINT ecology_capacity"),
        {ok,[],[]}=epgsql:squery(C,"RELEASE SAVEPOINT ecology_capacity"),
        {ok,idle};
    throw:object_density_budget->
        {ok,[],[]}=epgsql:squery(C,"ROLLBACK TO SAVEPOINT ecology_capacity"),
        {ok,[],[]}=epgsql:squery(C,"RELEASE SAVEPOINT ecology_capacity"),
        %% A concurrent player edit can replace this candidate set while the
        %% savepoint locks are released. Never postpone that replacement work,
        %% or a chunk which lost its last interested player during evaluation.
        case yonder_simulation_interest:active(W,X,Y) of
            false->{ok,idle};
            true->
        {ok,_}=epgsql:equery(C,"UPDATE yonder_ecology_due d SET due_minute=$4"
            " WHERE d.world_id=$1 AND d.x=$2 AND d.y=$3 AND d.due_minute<$4"
            " AND d.candidates=$5 AND d.cursor=$6 AND d.next_minute IS NOT DISTINCT FROM $7::bigint"
            " AND d.oldest_minute=$8 AND EXISTS(SELECT 1 FROM yonder_ecology_pages p"
            " WHERE p.world_id=d.world_id AND p.x=d.x AND p.y=d.y"
            " AND p.revision=$9 AND p.occupancy_revision=$10)",
            [W,X,Y,Now+1,Mask,Cursor,Next,Oldest,maps:get(revision,P),maps:get(occupancy_revision,P)]),
        {ok,#{deferred=>object_density_budget,chunk=>{X,Y}}}
        end
    end.
maturation_rows(_,_,_,_,[],_)->[];
maturation_rows(C,W,X,Y,Cells,Now)->
    %% Only two indexed tree identities, never a neighbouring entity collection.
    %% The tree payload schema is small; reject unexpected oversized rows before
    %% decoding so corrupt state cannot defeat the per-job input bound.
    {ok,_,Rows}=epgsql:equery(C,"SELECT e.id,e.revision,e.owner_epoch,"
        " CASE WHEN octet_length(e.payload)<=1024 THEN e.payload ELSE NULL END"
        " FROM yonder_ecology_tree_cells t JOIN yonder_entities e ON e.world_id=t.world_id AND e.id=t.entity_id"
        " WHERE t.world_id=$1 AND t.x=$2 AND t.y=$3 AND t.cell=ANY($4::integer[]) AND NOT e.deleted LIMIT 2",[W,X,Y,Cells]),
    [begin
        case Payload of null->throw(ecology_tree_payload_budget);_->ok end,
        Old=yonder_tree_payload:decode(Payload),New=yonder_ecology_trees:mature(Old,Now*60000),
        {{Id,R,Epoch},#{id=>Id,kind=>tree,owner_epoch=>Epoch,container_id=>null,region_x=>X div 8,region_y=>Y div 8,
            chunk_x=>X,chunk_y=>Y,payload_version=>1,payload=>term_to_binary(New,[deterministic])}}
    end||{Id,R,Epoch,Payload}<-Rows].

earliest(none,B)->B;
earliest(A,none)->A;
earliest(A,B)->min(A,B).

%% Entity/object locks come first, then the complete ecological footprint in
%% canonical order. Adjacent simultaneous foreground clears/fellings cannot
%% take page A then B in the opposite order to a neighbour's transaction.
lock_changes(C,W,Changes)->
    AnimalIds=[Id||Change<-Changes,Id<-[case Change of {put,R}->maps:get(id,R);{delete,I}->I;_->0 end],
        Id>0,yonder_identity:kind(Id)=:=animal],
    OldAnimals=case AnimalIds of []->[];_->
        {ok,_,As}=epgsql:equery(C,"SELECT tile_x/32,tile_y/32 FROM yonder_animals WHERE world_id=$1 AND entity_id=ANY($2::bigint[])",[W,AnimalIds]),As end,
    NewAnimals=[{maps:get(chunk_x,R),maps:get(chunk_y,R)}||{put,#{kind:=animal}=R}<-Changes],
    TreeIds=[Id||Change<-Changes,Id<-[case Change of {put,R}->maps:get(id,R);{delete,I}->I;_->0 end],
        Id>0,yonder_identity:kind(Id)=:=tree],
    OldTrees=case TreeIds of []->[];_->
        {ok,_,Ts}=epgsql:equery(C,"SELECT x,y FROM yonder_ecology_tree_cells WHERE world_id=$1 AND entity_id=ANY($2::bigint[])",[W,TreeIds]),Ts end,
    NewTrees=[{maps:get(chunk_x,R),maps:get(chunk_y,R)}||{put,#{kind:=tree}=R}<-Changes],
    Ecology=[{X,Y}||{ecology,X,Y,_,_,_,_}<-Changes],
    Buildings=[{maps:get(id,R),maps:get(tiles,I)}||{put,#{kind:=item}=R}<-Changes,
        #{item:=I}<-[yonder_expansion_storage:decode(maps:get(payload,R))],maps:is_key(tiles,I)],
    Removed=[Id||{delete,Id}<-Changes,yonder_identity:kind(Id)=:=item],
    Mines=[{maps:get(id,R),I}||{put,#{kind:=item}=R}<-Changes,
        #{item:=#{type:=mine_section}=I}<-[yonder_expansion_storage:decode(maps:get(payload,R))]],
    NewMines=[{maps:get(tile_x,I) div 32,maps:get(tile_y,I) div 32}||{_,#{mining:=#{entrance:=true}}=I}<-Mines],
    ClaimIds=Removed++[Id||{Id,_}<-Buildings++Mines],
    Previous=case ClaimIds of []->[];_->
        {ok,_,Pages}=epgsql:equery(C,"SELECT split_part(slot,':',2)::integer/32,split_part(slot,':',3)::integer/32"
            " FROM yonder_construction_claims WHERE world_id=$1 AND entity_id=ANY($2::bigint[]) AND slot LIKE 'building:%'"
            " UNION SELECT x,y FROM yonder_ecology_mine_cells WHERE world_id=$1 AND entity_id=ANY($2::bigint[])",[W,ClaimIds]),Pages end,
    NewBuildings=[{X div 32,Y div 32}||{_,Tiles}<-Buildings,{X,Y}<-Tiles],
    Surfaces=[{X div 32,Y div 32}||{put,#{kind:=item}=R}<-Changes,
        #{item:=#{slot:={surface,{X,Y}}}}<-[yonder_expansion_storage:decode(maps:get(payload,R))]],
    lock_pages(C,W,neighbours(Ecology++OldTrees++NewTrees)++Previous++NewBuildings++NewMines++Surfaces++OldAnimals++NewAnimals).
neighbours(Keys)->lists:usort([{X+Dx,Y+Dy}||{X,Y}<-Keys,{Dx,Dy}<-[{0,0},{-1,0},{1,0},{0,-1},{0,1}],X+Dx>=0,Y+Dy>=0]).
lock_pages(_,_,[])->ok;
lock_pages(C,W,Keys0)->
    Keys=lists:usort(Keys0),
    {ok,_,_}=yonder_ecology_query:cached(C,page_locks,"SELECT p.x,p.y FROM yonder_ecology_pages p JOIN unnest($2::integer[],$3::integer[]) k(x,y)"
        " ON p.x=k.x AND p.y=k.y WHERE p.world_id=$1 ORDER BY p.x,p.y FOR UPDATE OF p",
        [W,[X||{X,_}<-Keys],[Y||{_,Y}<-Keys]]),ok.

%% Hooks run in ordinary durable entity transactions. Only opt-in pages are
%% touched; existing worlds acquire no ecological records or conversion work.
mine_update(C,W,#{id:=Id,type:=mine_section,tile_x:=X,tile_y:=Y,mining:=#{entrance:=true}})->
    Cx=X div 32,Cy=Y div 32,I=(Y rem 32)*32+X rem 32,
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_mine_cells WHERE world_id=$1 AND entity_id=$2 AND (x,y,cell)<>($3,$4,$5)",[W,Id,Cx,Cy,I]),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_ecology_mine_cells(world_id,entity_id,x,y,cell)"
        " SELECT $1,$2,$3,$4,$5 WHERE EXISTS(SELECT 1 FROM yonder_ecology_pages WHERE world_id=$1 AND x=$3 AND y=$4)"
        " ON CONFLICT(world_id,entity_id) DO NOTHING",[W,Id,Cx,Cy,I]),ok;
mine_update(C,W,#{id:=Id,type:=mine_section})->mine_remove(C,W,Id);
mine_update(_,_,_)->ok.
mine_remove(C,W,Id)->
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_mine_cells WHERE world_id=$1 AND entity_id=$2",[W,Id]),ok.
tree_update(C,W,#{id:=Id,payload:=Payload})->
    T=yonder_tree_payload:decode(Payload),X=maps:get(tile_x,T),Y=maps:get(tile_y,T),
    Cx=X div 32,Cy=Y div 32,I=(Y rem 32)*32+X rem 32,
    case tree_page(C,W,Cx,Cy) of
        none->ok;
        P->
            Natural=maps:get(natural,T,false),
            {ok,_,Old}=epgsql:equery(C,"SELECT cell FROM yonder_ecology_tree_cells WHERE world_id=$1 AND entity_id=$2",[W,Id]),
            Added=case Old of [] when Natural->1;_->0 end,
            case maps:get(natural_trees,P)+Added=<maps:get(tree_capacity,P) of true->ok;false->throw(object_density_budget) end,
            {ok,_}=epgsql:equery(C,"INSERT INTO yonder_ecology_tree_cells VALUES($1,$2,$3,$4,$5,$6)"
                " ON CONFLICT(world_id,entity_id) DO NOTHING",[W,Id,Cx,Cy,I,Natural]),
            Now=erlang:system_time(second) div 60,
            M=tree_maturity(T),
            {PreviousM,PreviousAttempt}=yonder_ecology_trees:cell(maps:get(trees,P),I),
            %% A generated mature pine starts its first monthly attempt clock
            %% on registration; UTC epoch zero must not mean immediately due.
            Attempt=case {PreviousM,M} of {0,1}->Now;_->PreviousAttempt end,
            Summary=yonder_ecology_trees:put(maps:get(trees,P),I,M,Attempt),
            {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$4,natural_trees=natural_trees+$5,"
                " occupancy_revision=occupancy_revision+1 WHERE world_id=$1 AND x=$2 AND y=$3",[W,Cx,Cy,Summary,Added]),
            %% Foreground registration must wake the first visible growth
            %% stage, not leave a seedling unchanged until full maturity.
            Due=case M>1 andalso M<16#ffffffff andalso Attempt<M of
                true->yonder_ecology_trees:growth_due(M,Attempt);
                false->M end,
            {ShadeCells,_}=yonder_ecology:affected([I]),
            wake(C,W,Cx,Cy,yonder_ecology:candidates(ShadeCells),case M=:=PreviousM of true->max(Now,Due);false->Now end),
            tree_edges(C,W,Cx,Cy,I,M,Now),ok
    end.

%% Fresh-world import only, inside the caller's transaction. A bounded entity
%% batch registers all occupancy and border summaries in three SQL calls rather
%% than reading and rewriting the same 8KB page for every individual tree.
%% Duplicate IDs/cells fail the transaction; normal live changes use tree_update.
import_trees(_,_,[],_)->ok;
import_trees(C,W,Rows,Now) when length(Rows)=<1024,Now>0,Now<16#100000000->
    Trees=[begin
        T=yonder_tree_payload:decode(Payload),Tx=maps:get(tile_x,T),Ty=maps:get(tile_y,T),
        {Id,Tx div 32,Ty div 32,(Ty rem 32)*32+Tx rem 32,maps:get(natural,T,false),tree_maturity(T)}
    end||#{id:=Id,payload:=Payload}<-Rows],
    Keys=lists:usort([{X,Y}||{_,X,Y,_,_,_}<-Trees]++
        [{Nx,Ny}||{_,X,Y,I,_,M}<-Trees,{Nx,Ny,_,_,_}<-import_tree_edges(X,Y,I,M),Nx>=0,Ny>=0]),
    {ok,_,PageRows}=epgsql:equery(C,"SELECT p.x,p.y,p.trees,p.tree_borders,p.tree_capacity,p.natural_trees"
        " FROM yonder_ecology_pages p JOIN unnest($2::integer[],$3::integer[]) k(x,y) ON p.x=k.x AND p.y=k.y"
        " WHERE p.world_id=$1 ORDER BY p.x,p.y FOR UPDATE OF p",[W,[X||{X,_}<-Keys],[Y||{_,Y}<-Keys]]),
    Pages=maps:from_list([{{X,Y},#{trees=>T,tree_borders=>B,tree_capacity=>Cap,natural_trees=>N}}
        ||{X,Y,T,B,Cap,N}<-PageRows]),
    Present=[T||{_,X,Y,_,_,_}=T<-Trees,maps:is_key({X,Y},Pages)],
    Updates=import_tree_pages(Present,Pages,Now),
    case Updates of []->ok;_->
        {ok,Count}=epgsql:equery(C,"INSERT INTO yonder_ecology_tree_cells(world_id,entity_id,x,y,cell,is_natural)"
            " SELECT $1,t.id,t.x,t.y,t.cell,t.is_natural FROM"
            " unnest($2::bigint[],$3::integer[],$4::integer[],$5::smallint[],$6::boolean[]) t(id,x,y,cell,is_natural)",
            [W,[Id||{Id,_,_,_,_,_}<-Present],[X||{_,X,_,_,_,_}<-Present],[Y||{_,_,Y,_,_,_}<-Present],
             [I||{_,_,_,I,_,_}<-Present],[N||{_,_,_,_,N,_}<-Present]]),
        true=Count=:=length(Present),
        Xs=[X||{X,_,_,_,_,_}<-Updates],Ys=[Y||{_,Y,_,_,_,_}<-Updates],
        {ok,Changed}=epgsql:equery(C,"UPDATE yonder_ecology_pages p SET trees=t.trees,tree_borders=t.borders,"
            " natural_trees=p.natural_trees+t.added,occupancy_revision=p.occupancy_revision+1 FROM"
            " unnest($2::integer[],$3::integer[],$4::bytea[],$5::bytea[],$6::integer[]) t(x,y,trees,borders,added)"
            " WHERE p.world_id=$1 AND p.x=t.x AND p.y=t.y",[W,Xs,Ys,
             [T||{_,_,T,_,_,_}<-Updates],[B||{_,_,_,B,_,_}<-Updates],[N||{_,_,_,_,N,_}<-Updates]]),
        true=Changed=:=length(Updates),
        %% All valid cells are already due at Now when fresh pages are created.
        %% Import cannot run simulation before publication, so shading and border
        %% changes need no additional due-queue write here.
        ok
    end.

tree_maturity(T)->
    case maps:get(type,T,0)>3 orelse yonder_wood:is_stump(T) of
        true->16#ffffffff;
        false->case maps:get(planted_ms,T,0) of 0->1;At->At div 60000+172800 end
    end.

import_tree_pages(Trees,Pages,Now)->
    Changed=lists:foldl(fun({_,X,Y,I,Natural,M},Acc)->
        Key={X,Y},P=maps:get(Key,Acc),Edits=maps:get(import_cells,P,#{}),
        {PreviousM,PreviousAttempt}=yonder_ecology_trees:cell(maps:get(trees,P),I),
        case PreviousM=:=0 andalso not maps:is_key(I,Edits) of true->ok;false->throw(ecology_import_occupied) end,
        Added=maps:get(import_natural,P,0)+case Natural of true->1;false->0 end,
        case maps:get(natural_trees,P)+Added=<maps:get(tree_capacity,P) of true->ok;false->throw(object_density_budget) end,
        Attempt=case M of 1->Now;_->PreviousAttempt end,
        {Shade,_}=yonder_ecology:affected([I]),
        Next=P#{import_cells=>Edits#{I=><<M:32/little,Attempt:32/little>>},import_natural=>Added,
            import_wake=>Shade++maps:get(import_wake,P,[])},
        lists:foldl(fun({Nx,Ny,B,Cell,Value},A)->case maps:find({Nx,Ny},A) of
            error->A;
            {ok,Neighbour}->Borders=maps:get(import_borders,Neighbour,#{}),
                A#{{Nx,Ny}=>Neighbour#{import_borders=>Borders#{B=><<Value:32/little>>},
                    import_wake=>[Cell|maps:get(import_wake,Neighbour,[])]}}
        end end,Acc#{Key=>Next},import_tree_edges(X,Y,I,M))
    end,Pages,Trees),
    [{X,Y,import_summary(maps:get(trees,P),maps:get(import_cells,P,#{}),8),
        import_summary(maps:get(tree_borders,P),maps:get(import_borders,P,#{}),4),
        maps:get(import_natural,P,0),yonder_ecology:candidates(lists:usort(maps:get(import_wake,P)))}
        ||{{X,Y},P}<-lists:sort(maps:to_list(Changed)),maps:is_key(import_wake,P)].

import_summary(Bin,Edits,Size)->
    iolist_to_binary([case maps:find(I,Edits) of {ok,V}->V;error->binary:part(Bin,I*Size,Size) end
        ||I<-lists:seq(0,byte_size(Bin) div Size-1)]).
import_tree_edges(X,Y,I,M)->
    Tx=I rem 32,Ty=I div 32,
    [E||{Yes,E}<-[{Ty=:=0,{X,Y-1,64+Tx,992+Tx,M}},
        {Tx=:=31,{X+1,Y,96+Ty,Ty*32,M}},{Ty=:=31,{X,Y+1,Tx,Tx,M}},
        {Tx=:=0,{X-1,Y,32+Ty,Ty*32+31,M}}],Yes].

tree_remove(C,W,Id)->
    {ok,_,_,Rows}=epgsql:equery(C,"DELETE FROM yonder_ecology_tree_cells WHERE world_id=$1 AND entity_id=$2 RETURNING x,y,cell,is_natural",[W,Id]),
    [begin
        P=tree_page(C,W,X,Y),Now=erlang:system_time(second) div 60,
        {_,PreviousAttempt}=yonder_ecology_trees:cell(maps:get(trees,P),I),
        %% Clearing begins a fresh establishment interval. Resetting this to
        %% zero can reuse a border cell's original event identity forever.
        Summary=yonder_ecology_trees:put(maps:get(trees,P),I,0,max(Now,PreviousAttempt)),
        {ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET trees=$4,natural_trees=natural_trees-$5,"
            " occupancy_revision=occupancy_revision+1 WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Summary,case N of true->1;false->0 end]),
        wake(C,W,X,Y,binary:copy(<<255>>,128),Now),tree_edges(C,W,X,Y,I,0,Now)
    end||{X,Y,I,N}<-Rows],ok.

tree_edges(C,W,X,Y,I,M,Now)->
    Tx=I rem 32,Ty=I div 32,
    Edges=[E||{Yes,E}<-[{Ty=:=0,{X,Y-1,64+Tx,992+Tx}},
        {Tx=:=31,{X+1,Y,96+Ty,Ty*32}},{Ty=:=31,{X,Y+1,Tx,Tx}},
        {Tx=:=0,{X-1,Y,32+Ty,Ty*32+31}}],Yes],
    [begin
        {ok,_}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET occupancy_revision=occupancy_revision+1,"
            " tree_borders=overlay(tree_borders placing $5::bytea from $4::integer for 4)"
            " WHERE world_id=$1 AND x=$2 AND y=$3",[W,Nx,Ny,B*4+1,<<M:32/little>>]),
        wake(C,W,Nx,Ny,yonder_ecology:candidates([Cell]),Now)
    end||{Nx,Ny,B,Cell}<-lists:sort(Edges)],ok.

tree_page(C,W,X,Y)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT trees,tree_capacity,natural_trees FROM yonder_ecology_pages"
        " WHERE world_id=$1 AND x=$2 AND y=$3 FOR UPDATE",[W,X,Y]),
    case Rows of []->none;[{Trees,Cap,N}]->#{trees=>Trees,tree_capacity=>Cap,natural_trees=>N} end.

mutate(C,W,X,Y,{plant,I,Cover},[],Now,_Due)->
    lock_pages(C,W,neighbours([{X,Y}])),
    case page(C,W,X,Y,"FOR UPDATE") of
        none->throw(ecology_not_generated);
        #{revision:=Revision,state:=State,protected:=Protected,baseline:=Baseline,trees:=Trees}->
            case yonder_ecology:member(I,Protected) orelse element(1,yonder_ecology_trees:cell(Trees,I))/=0 of
                true->throw(habitat_protected);false->ok end,
            Slot=iolist_to_binary(io_lib:format("surface:~B:~B",[X*32+I rem 32,Y*32+I div 32])),
            {ok,_,Claims}=epgsql:equery(C,"SELECT entity_id FROM yonder_construction_claims WHERE world_id=$1 AND slot=$2",[W,Slot]),
            case Claims of []->ok;_->throw(habitat_protected) end,
            Next=yonder_habitat_planting:establish(yonder_ecology:cell(State,I),Cover,binary:part(Baseline,I*8,8),Now),
            mutate(C,W,X,Y,Revision,[{I,Next}],Now,Now+43200)
    end;
mutate(C,W,X,Y,{harvest,I,Cover},[],Now,_Due)->
    lock_pages(C,W,neighbours([{X,Y}])),
    case page(C,W,X,Y,"FOR UPDATE") of
        none->throw(ecology_not_generated);
        #{revision:=Revision,state:=State,protected:=Protected,baseline:=Baseline}->
            case yonder_ecology:member(I,Protected) of true->throw(habitat_protected);false->ok end,
            Cell=yonder_ecology:cell(State,I),
            Next=yonder_habitat:harvest(Cell,Cover,Now),
            case Cover of 14->
                B=binary:at(Baseline,I*8+2),D=binary:at(Baseline,I*8+3),
                Wet=case weather_region(C,W,X*32+I rem 32,Y*32+I div 32) of
                    {ok,Summary} when is_binary(Summary)->
                        {ok,M}=yonder_ecology_weather:moisture(Summary,Now,B,D),
                        {ok,Weather}=yonder_ecology_weather:decode(Summary),
                        M>150 orelse (Now-maps:get(at,Weather)=<2 andalso maps:get(rain,Weather)>0);
                    _->B>150 end,
                case Wet of true->throw(salt_wet);false->ok end;
                _->ok end,
            mutate(C,W,X,Y,Revision,[{I,Next}],Now,maps:get(harvest_due,Next))
    end;
mutate(C,W,X,Y,Expected,Edits,Now,Due)->
    lock_pages(C,W,neighbours([{X,Y}])),
    case page(C,W,X,Y,"FOR UPDATE") of
        #{revision:=Expected,state:=State}=P->
            Next=lists:foldl(fun({I,Changes},S)->yonder_ecology:edit(S,I,Changes) end,State,Edits),
            true=yonder_ecology:valid(Next),
            Packet=save(C,W,X,Y,P,Next,[{I,yonder_ecology:cell(Next,I)}||{I,_}<-Edits]),
            CoverChanges=[I||{I,_}<-Edits,maps:get(cover,yonder_ecology:cell(State,I))=/=maps:get(cover,yonder_ecology:cell(Next,I))],
            {Neighbours,Edges}=yonder_ecology:affected(CoverChanges),
            wake(C,W,X,Y,yonder_ecology:candidates(lists:usort([I||{I,_}<-Edits]++Neighbours)),
                case CoverChanges of []->Due;_->min(Now,Due) end),
            wake_edges(C,W,X,Y,Edges,Next,Now),
            {ok,#{revision=>Expected+1,packet=>Packet}};
        none->throw(ecology_not_generated);
        _->throw(revision_conflict)
    end.

save(C,W,X,Y,#{revision:=R,surface_revision:=SR,state:=Old},State,Edits)->
    Visible=[{I,Cell}||{I,Cell}<-Edits,surface_cell(Cell)=/=surface_cell(yonder_ecology:cell(Old,I))],
    yonder_grazing:events(C,W,X,Y,Old,Visible),
    %% Harvest deadlines, fertility and establishment clocks still fence player
    %% transactions, but do not change the visual revision or emit a packet.
    %% The next visible delta therefore has no artificial gap for clients.
    case Visible of
        []->{ok,1}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET revision=revision+1,state=$5"
            " WHERE world_id=$1 AND x=$2 AND y=$3 AND revision=$4",[W,X,Y,R,State]),none;
        _->
    Packet=yonder_ecology:delta(SR,SR+1,Visible),
    %% If another unacknowledged delta exists, coalesce to a bounded surface-only
    %% snapshot. That also covers publication loss and unordered notifications.
    {ok,1}=epgsql:equery(C,"WITH changed AS (UPDATE yonder_ecology_pages"
        " SET revision=revision+1,surface_revision=surface_revision+1,state=$5,surface=$6"
        " WHERE world_id=$1 AND x=$2 AND y=$3 AND revision=$4 RETURNING world_id,x,y,surface_revision)"
        " INSERT INTO yonder_ecology_notices(world_id,x,y,revision,packet)"
        " SELECT world_id,x,y,surface_revision,$7 FROM changed ON CONFLICT(world_id,x,y) DO UPDATE"
        " SET revision=EXCLUDED.revision,packet=$8",
        [W,X,Y,R,State,yonder_ecology:surface(State),Packet,yonder_ecology:snapshot(SR+1,State)]),Packet
    end.
surface_cell(Cell)->yonder_ecology:surface_cell(Cell).
save_work(C,W,X,Y,#{mask:=Mask,due:=Due,cursor:=Cursor,next_due:=Next},Oldest,Now)->
    case Mask=:=yonder_ecology:candidates() of
        true->{ok,_}=epgsql:equery(C,"DELETE FROM yonder_ecology_due WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y]);
        false->
            true=is_integer(Due),
            %% A completed sweep can still defer already-due tree candidates
            %% because of the per-job limit. Keep their original lateness until
            %% all remaining work has a genuinely future deadline.
            Age=case Cursor=:=0 andalso Due>Now of true->Due;false->Oldest end,
            {ok,1}=yonder_ecology_query:cached(C,due_update,"UPDATE yonder_ecology_due SET candidates=$4,cursor=$5,due_minute=$6,"
                " next_minute=$7,oldest_minute=$8 WHERE world_id=$1 AND x=$2 AND y=$3",
                [W,X,Y,Mask,Cursor,Due,nullable(Next),Age])
    end,ok.
wake(C,W,X,Y,Mask,Due)->
    %% The fixed bytea OR is performed server-side; neighbouring pages need not
    %% be decoded. INSERT ... SELECT makes missing/legacy pages a no-op.
    {ok,_}=yonder_ecology_query:cached(C,wake,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)"
        " SELECT world_id,x,y,$4,$4,$5 FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=$3"
        " ON CONFLICT(world_id,x,y) DO UPDATE SET cursor=0,next_minute=NULL,"
        " due_minute=least(yonder_ecology_due.due_minute,EXCLUDED.due_minute),"
        " oldest_minute=least(yonder_ecology_due.oldest_minute,EXCLUDED.oldest_minute),"
        " candidates=(SELECT decode(string_agg(lpad(to_hex(get_byte(yonder_ecology_due.candidates,i)"
        " | get_byte(EXCLUDED.candidates,i)),2,'0'),'' ORDER BY i),'hex') FROM generate_series(0,127) i)",
        [W,X,Y,Due,Mask]),ok.
wake_edges(C,W,X,Y,Edges,State,Now)->
    Groups=lists:foldl(fun({Side,I},A)->
        {Key,J,Border,Source}=case Side of
            north->{{X,Y-1},992+I,64+I,I};east->{{X+1,Y},I*32,96+I,I*32+31};
            south->{{X,Y+1},I,I,992+I};west->{{X-1,Y},I*32+31,32+I,I*32} end,
        Cover=maps:get(cover,yonder_ecology:cell(State,Source)),
        A#{Key=>[{J,Border,Cover}|maps:get(Key,A,[])]}
    end,#{},Edges),
    [begin
        %% Update at most four 128-byte border summaries entirely in storage.
        %% Baseline and physical terrain remain untouched, including heights.
        {ok,_}=epgsql:equery(C,"UPDATE yonder_ecology_pages SET occupancy_revision=occupancy_revision+1,borders=(SELECT decode(string_agg("
            " lpad(to_hex(coalesce(($5::integer[])[array_position($4::integer[],i)],get_byte(borders,i))),2,'0'),'' ORDER BY i),'hex')"
            " FROM generate_series(0,127) i) WHERE world_id=$1 AND x=$2 AND y=$3",
            [W,Nx,Ny,[B||{_,B,_}<-Entries],[V||{_,_,V}<-Entries]]),
        wake(C,W,Nx,Ny,yonder_ecology:candidates([I||{I,_,_}<-Entries]),Now)
    end||{{Nx,Ny},Entries}<-lists:sort(maps:to_list(Groups))],ok.
optional(null)->none;
optional(N)->N.
nullable(none)->null;
nullable(N)->N.

%% Read one bounded reservoir alongside a foreground ecological action. Existing
%% worlds retain their authored baseline; only the seasonal offset is applied.
liquid_moisture(C,W,X,Y,I,Base,Drain,Fallback)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT substring(moisture FROM $4::integer*2+1 FOR 2) FROM yonder_environment_pages WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,I]),
    case Rows of [{B}]->yonder_environment:moisture(B,0,Base,Drain);_->Fallback end.
