-module(yonder_expansion_storage).
-export([update/3,remove/3,chunks/1,claims/1,decode/1]).
%% Called inside the existing economic transaction, after all entity locks.
update(C,W,#{kind:=animal}=R) -> yonder_animal_pg:update(C,W,R);
update(_C,_W,#{kind:=Kind}) when Kind=:=player;Kind=:=tree -> ok;
update(C,W,#{id:=Id,kind:=Kind}=Row) ->
 ok=yonder_vessel_pg:update(C,W,Row),
 ok=yonder_animal_pg:update(C,W,Row),
 Payload=decode(maps:get(payload,Row)),
 I=case {Kind,Payload,maps:get(container_id,Row,null)} of {item,#{item:=Body},null}->Body;{wall,#{edge:=Edge},null}->#{edge=>Edge};_->#{} end,
 Slots=claims(I),Chunks=case maps:is_key(vessel,I) orelse maps:is_key(tiles,I) orelse maps:is_key(edge,I) of true->chunks(I);false->[] end,
 {ok,_}=epgsql:equery(C,"DELETE FROM yonder_construction_claims WHERE world_id=$1 AND entity_id=$2 AND NOT(slot=ANY($3::text[]))",[W,Id,Slots]),
 lists:foreach(fun(S)->
  {ok,_}=epgsql:equery(C,"INSERT INTO yonder_construction_claims(world_id,slot,entity_id) VALUES($1,$2,$3) ON CONFLICT(world_id,slot) DO NOTHING",[W,S,Id]),
  {ok,_,[{Id}]}=epgsql:equery(C,"SELECT entity_id FROM yonder_construction_claims WHERE world_id=$1 AND slot=$2",[W,S])
 end,Slots),
 {ok,_}=epgsql:equery(C,"DELETE FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=$2",[W,Id]),
 lists:foreach(fun({X,Y})->{ok,_}=epgsql:equery(C,"INSERT INTO yonder_object_footprints(world_id,entity_id,x,y) VALUES($1,$2,$3,$4)",[W,Id,X,Y]) end,Chunks),schedule(C,W,Id,I,maps:get(revision,Row,0)+1),ok.
remove(C,W,Id) ->
 {ok,_}=epgsql:equery(C,"DELETE FROM yonder_print_source WHERE world_id=$1 AND press_id=$2",[W,Id]),
 yonder_vessel_pg:remove(C,W,Id),
 yonder_animal_pg:remove(C,W,Id),
 {ok,_}=epgsql:equery(C,"DELETE FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20",[W,Id]),
 {ok,_}=epgsql:equery(C,"DELETE FROM yonder_construction_claims WHERE world_id=$1 AND entity_id=$2",[W,Id]),
 {ok,_}=epgsql:equery(C,"DELETE FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=$2",[W,Id]),ok.
claims(#{vessel:=_}=I) ->
 M=yonder_map:tile_metres(),lists:usort([iolist_to_binary(io_lib:format("vessel:~B:~B",[floor(X/M),floor(Y/M)]))||{X,Y}<-yonder_vessel:footprint(I)]);
claims(#{type:=mine_section}=I) -> yonder_mining:claims(I);
claims(#{tiles:=Tiles,sections:=Sections}) -> lists:sort([key({tile,X,Y})||{X,Y}<-Tiles]++[key(E)||E<-maps:keys(Sections)]);
claims(#{edge:=E}) -> [key(E)];
claims(#{slot:={surface,{X,Y}}}) -> [iolist_to_binary(io_lib:format("surface:~B:~B",[X,Y]))];
claims(_) -> [].
key({tile,X,Y}) -> iolist_to_binary(io_lib:format("building:~B:~B",[X,Y]));
key({A,X,Y}) -> iolist_to_binary(io_lib:format("wall:~s:~B:~B",[A,X,Y])).
chunks(#{vessel:=_}=I) ->
 M=yonder_map:tile_metres(),lists:usort([{floor(X/M) div 32,floor(Y/M) div 32}||{X,Y}<-yonder_vessel:footprint(I)]);
chunks(#{tiles:=Ts}=I) -> lists:usort([{X div 32,Y div 32}||{X,Y}<-Ts]++lists:append([chunks(#{edge=>E})||E<-maps:keys(maps:get(sections,I,#{}))]));
chunks(#{edge:={h,X,Y}}) -> lists:usort([{X div 32,T div 32}||T<-[max(0,Y-1),Y]]);
chunks(#{edge:={v,X,Y}}) -> lists:usort([{T div 32,Y div 32}||T<-[max(0,X-1),X]]);
chunks(#{tile_x:=X,tile_y:=Y}) -> [{X div 32,Y div 32}];
chunks(_) -> [].

schedule(C,W,Id,I,Revision) ->
    Interval=case I of
        #{apparel_batch:=#{ready:=true}}->0;
        #{apparel_batch:=#{due:=Due}}->max(1,Due-erlang:system_time(millisecond));
        #{garden:=_}->Now=erlang:system_time(millisecond),case yonder_gardening:next_due(I,Now) of 0->0;Due->max(1,Due-Now) end;
        #{compost_due:=Due}->max(0,Due-erlang:system_time(millisecond));
        #{type:=mine_section,mining:=#{status:=open,collapse_at:=At}=Mine}->
            Now=erlang:system_time(millisecond),Warn=At-yonder_mining_config:get(collapse_warning_ms),
            Worn=maps:get(support_until,Mine,0)-yonder_mining_config:get(support_warning_ms),
            Future=[T-Now||T<-[Warn,Worn],T>Now],
            case Future of []->max(1,min(30000,At-Now));_->lists:min(Future) end;
        _->case {maps:get(lit,I,false) orelse maps:get(render_temperature,I,maps:get(temperature,I,20.0))>20.0,maps:get(crop_damage,I,100.0)<100} of
        {true,_}->30000;{_,true}->3600000;_->0 end
    end,
    case Interval of
        0->{ok,_}=epgsql:equery(C,"DELETE FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20",[W,Id]);
        _->{ok,_}=epgsql:equery(C,"INSERT INTO yonder_lifecycle_jobs(world_id,entity_id,kind,due_at,revision,payload)"
            " VALUES($1,$2,20,clock_timestamp()+($3::double precision*interval '1 millisecond'),$4,$5)"
            " ON CONFLICT(world_id,entity_id,kind) DO UPDATE SET due_at=EXCLUDED.due_at,revision=EXCLUDED.revision",[W,Id,Interval,Revision,<<>>])
    end,ok.

%% Entity storage also serves opaque non-gameplay payloads.
decode(Payload) -> try binary_to_term(Payload,[safe]) catch error:badarg->#{} end.
