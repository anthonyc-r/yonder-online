-module(yonder_expansion_storage).
-export([update/3,remove/3,chunks/1,claims/1,decode/1]).
%% Called inside the existing economic transaction, after all entity locks.
update(C,W,#{kind:=animal}=R) -> yonder_animal_pg:update(C,W,R);
update(C,W,#{kind:=tree}=R)->yonder_ecology_pg:tree_update(C,W,R);
update(_C,_W,#{kind:=player}) -> ok;
update(C,W,#{id:=Id,kind:=Kind}=Row) ->
 ok=yonder_vessel_pg:update(C,W,Row),
 ok=yonder_animal_pg:update(C,W,Row),
 Payload=decode(maps:get(payload,Row)),
 I=case {Kind,Payload,maps:get(container_id,Row,null)} of {item,#{item:=Body},null}->Body;{wall,#{edge:=Edge},null}->#{edge=>Edge};_->#{} end,
 ok=yonder_quarry_pg:structure(C,W,I#{id=>Id}),
 ok=yonder_ecology_pg:mine_update(C,W,I#{id=>Id}),
 Slots=claims(I)++yonder_trap:claims(I),Chunks=case maps:is_key(rappel,I) orelse maps:is_key(vessel,I) orelse maps:is_key(tiles,I) orelse maps:is_key(edge,I) of true->chunks(I);false->[] end,
 Interval=schedule_interval(I),
 %% These projections are independent under the already-held entity lock.
 %% Keep cleanup atomic while avoiding three driver/server round trips for
 %% ordinary inventory mutations. New claims/footprints are inserted afterward.
 {ok,_,[{1}]}=yonder_pg_query:cached(C,expansion_cleanup,
  "WITH claims AS (DELETE FROM yonder_construction_claims WHERE world_id=$1 AND entity_id=$2 AND NOT(slot=ANY($3::text[]))),"
  " footprints AS (DELETE FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=$2),"
  " lifecycle AS (DELETE FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20 AND $4::boolean) SELECT 1",
  [W,Id,Slots,Interval=:=0]),
 lists:foreach(fun(S)->
  {ok,_}=epgsql:equery(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,$2,$3) ON CONFLICT(world_id,slot) DO NOTHING",[W,S,Id]),
  {ok,_,[{Id}]}=epgsql:equery(C,"SELECT entity_id FROM yonder_construction_claims WHERE world_id=$1 AND slot=$2",[W,S])
 end,Slots),
 lists:foreach(fun({X,Y})->{ok,_}=epgsql:equery(C,"INSERT INTO yonder_object_footprints(world_id,entity_id,x,y) VALUES($1,$2,$3,$4)",[W,Id,X,Y]) end,Chunks),schedule(C,W,Id,Interval,maps:get(revision,Row,0)+1),ok.
remove(C,W,Id) ->
 case yonder_identity:kind(Id) of tree->yonder_ecology_pg:tree_remove(C,W,Id);_->ok end,
 %% Keep the member deletion ahead of its vessel cascade; all other
 %% projections are independent and remain inside the caller's transaction.
 {ok,_,[{1}]}=yonder_pg_query:cached(C,entity_projection_cleanup,
  "WITH printed AS (DELETE FROM yonder_print_source WHERE world_id=$1 AND press_id=$2),"
  " members AS (DELETE FROM yonder_vessel_members WHERE world_id=$1 AND entity_id=$2 RETURNING 1),"
  " vessels AS (DELETE FROM yonder_vessels WHERE world_id=$1 AND entity_id=$2 AND (SELECT count(*) FROM members)>=0),"
  " animals AS (DELETE FROM yonder_animals WHERE world_id=$1 AND entity_id=$2),"
  " feeders AS (DELETE FROM yonder_animal_feeders WHERE world_id=$1 AND entity_id=$2),"
  " lifecycle AS (DELETE FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20),"
  " claims AS (DELETE FROM yonder_construction_claims WHERE world_id=$1 AND entity_id=$2),"
  " footprints AS (DELETE FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=$2) SELECT 1",[W,Id]),ok.

claims(#{rappel:=_,tile_x:=X,tile_y:=Y})->
 [iolist_to_binary(io_lib:format("rappel:~B:~B",[X,Y]))];
claims(#{vessel:=_}=I) ->
 M=yonder_map:tile_metres(),lists:usort([iolist_to_binary(io_lib:format("vessel:~B:~B",[floor(X/M),floor(Y/M)]))||{X,Y}<-yonder_vessel:footprint(I)]);
claims(#{type:=mine_section}=I) -> yonder_mining:claims(I);
claims(#{tiles:=Tiles,sections:=Sections}) -> lists:sort([key({tile,X,Y})||{X,Y}<-Tiles]++[key(E)||E<-maps:keys(Sections)]);
claims(#{edge:=E}) -> [key(E)];
claims(#{slot:={surface,{X,Y}}}) -> [iolist_to_binary(io_lib:format("surface:~B:~B",[X,Y]))];
claims(_) -> [].
key({tile,X,Y}) -> iolist_to_binary(io_lib:format("building:~B:~B",[X,Y]));
key({A,X,Y}) -> iolist_to_binary(io_lib:format("wall:~s:~B:~B",[A,X,Y])).
chunks(#{rappel:=#{path:=Path}})->lists:usort([{floor(X) div 32,floor(Y) div 32}||{X,Y,_}<-Path]);
chunks(#{vessel:=_}=I) ->
 M=yonder_map:tile_metres(),lists:usort([{floor(X/M) div 32,floor(Y/M) div 32}||{X,Y}<-yonder_vessel:footprint(I)]);
chunks(#{tiles:=Ts}=I) -> lists:usort([{X div 32,Y div 32}||{X,Y}<-Ts]++lists:append([chunks(#{edge=>E})||E<-maps:keys(maps:get(sections,I,#{}))]));
chunks(#{edge:={h,X,Y}}) -> lists:usort([{X div 32,T div 32}||T<-[max(0,Y-1),Y]]);
chunks(#{edge:={v,X,Y}}) -> lists:usort([{T div 32,Y div 32}||T<-[max(0,X-1),X]]);
chunks(#{tile_x:=X,tile_y:=Y}) -> [{X div 32,Y div 32}];
chunks(_) -> [].

schedule_interval(I) ->
    Ordinary=case yonder_trap:needs_job(I) of true->60000;false->schedule_other(I) end,
    case yonder_surface:light_interval(I,erlang:system_time(millisecond)) of
        0->Ordinary;Ms when Ordinary=:=0->Ms;Ms->min(Ms,Ordinary) end.
schedule_other(I) ->
    case I of
        #{vessel:=#{heat_due:=Due}}->max(1,Due-erlang:system_time(millisecond));
        #{apparel_batch:=#{ready:=true}}->0;
        #{apparel_batch:=#{due:=Due}}->max(1,Due-erlang:system_time(millisecond));
        #{garden:=_}->Now=erlang:system_time(millisecond),case yonder_gardening:next_due(I,Now) of 0->0;Due->max(1,Due-Now) end;
        #{compost_due:=Due}->max(0,Due-erlang:system_time(millisecond));
        #{type:=mine_section,mining:=#{status:=open}=Mine}->
            At=yonder_mining:collapse_at(I),
            Now=erlang:system_time(millisecond),Warn=At-yonder_mining_config:get(collapse_warning_ms),
            Worn=maps:get(support_until,Mine,0)-yonder_mining_config:get(support_warning_ms),
            Future=[T-Now||T<-[Warn,Worn],T>Now],
            case {At,Future} of {0,[]}->0;{_,[]}->max(1,min(30000,At-Now));{_,_}->lists:min(Future) end;
        _->case {maps:get(lit,I,false) orelse maps:get(render_temperature,I,maps:get(temperature,I,20.0))>20.0,maps:get(crop_damage,I,100.0)<100} of
        {true,_}->30000;{_,true}->3600000;
        _->case yonder_primitive:needs_decay_job(I) of true->3600000;false->0 end end
    end.

schedule(C,W,Id,Interval,Revision) ->
    case Interval of
        0->ok;
        _->{ok,_}=epgsql:equery(C,"INSERT INTO yonder_lifecycle_jobs(world_id,entity_id,kind,due_at,revision,payload)"
            " VALUES($1,$2,20,clock_timestamp()+($3::double precision*interval '1 millisecond'),$4,$5)"
            " ON CONFLICT(world_id,entity_id,kind) DO UPDATE SET due_at=EXCLUDED.due_at,revision=EXCLUDED.revision",[W,Id,Interval,Revision,<<>>])
    end,ok.

%% Entity storage also serves opaque non-gameplay payloads.
decode(Payload) -> try binary_to_term(Payload,[safe]) catch error:badarg->#{} end.
