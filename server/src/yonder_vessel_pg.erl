-module(yonder_vessel_pg).
-export([update/3,remove/3,location/3]).
%% Projection is part of the canonical entity mutation transaction. Unique
%% membership and berth keys fence simultaneous boarding on different ships.
update(C,W,#{id:=Id,kind:=item,payload:=Payload,revision:=Revision}=R)->
    case yonder_expansion_storage:decode(Payload) of
        #{item:=#{vessel:=V}}->
            {ok,_}=epgsql:equery(C,"INSERT INTO yonder_vessels(world_id,entity_id,region_x,region_y,pos_x,pos_y,yaw,launched,helm_id,revision) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) ON CONFLICT(world_id,entity_id) DO UPDATE SET region_x=EXCLUDED.region_x,region_y=EXCLUDED.region_y,pos_x=EXCLUDED.pos_x,pos_y=EXCLUDED.pos_y,yaw=EXCLUDED.yaw,launched=EXCLUDED.launched,helm_id=EXCLUDED.helm_id,revision=EXCLUDED.revision",
                [W,Id,maps:get(region_x,R),maps:get(region_y,R),maps:get(x,V),maps:get(y,V),maps:get(yaw,V),maps:get(launched,V),maps:get(helm,V),Revision+1]),
            Rows=[{E,0,A}||{E,A}<-maps:to_list(maps:get(passengers,V,#{}))]++[{E,1,A}||{E,A}<-maps:to_list(maps:get(animals,V,#{}))]++
                [{E,case maps:get(death,A,false) of true->3;false->2 end,A}||{E,A}<-maps:to_list(maps:get(loose,V,#{}))],
            Ids=[E||{E,_,_}<-Rows],
            {ok,_}=epgsql:equery(C,"DELETE FROM yonder_vessel_members WHERE world_id=$1 AND vessel_id=$2 AND NOT(entity_id=ANY($3::bigint[]))",[W,Id,Ids]),
            lists:foreach(fun({E,K,A})->
                {ok,_}=epgsql:equery(C,"INSERT INTO yonder_vessel_members(world_id,entity_id,vessel_id,kind,berth,local_x,local_y,local_z) VALUES($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT(world_id,entity_id) DO UPDATE SET local_x=EXCLUDED.local_x,local_y=EXCLUDED.local_y,local_z=EXCLUDED.local_z WHERE yonder_vessel_members.vessel_id=EXCLUDED.vessel_id AND yonder_vessel_members.kind=EXCLUDED.kind AND yonder_vessel_members.berth=EXCLUDED.berth",
                    [W,E,Id,K,maps:get(slot,A),maps:get(x,A),maps:get(y,A),maps:get(z,A)]),
                {ok,_,[{Id,K}]}=epgsql:equery(C,"SELECT vessel_id,kind FROM yonder_vessel_members WHERE world_id=$1 AND entity_id=$2",[W,E])
            end,Rows),ok;
        _->ok
    end;
update(_,_,_)->ok.
remove(C,W,Id)->
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_vessel_members WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    {ok,_}=epgsql:equery(C,"DELETE FROM yonder_vessels WHERE world_id=$1 AND entity_id=$2",[W,Id]),ok.

%% Resolve offline passengers through the ship root, rather than their old world checkpoint.
location(C,W,Id)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT v.entity_id,v.pos_x,v.pos_y,v.yaw,m.local_x,m.local_y,m.local_z,m.berth,v.region_x,v.region_y,e.payload FROM yonder_vessel_members m JOIN yonder_vessels v ON v.world_id=m.world_id AND v.entity_id=m.vessel_id JOIN yonder_entities e ON e.world_id=v.world_id AND e.id=v.entity_id WHERE m.world_id=$1 AND m.entity_id=$2 AND m.kind=0",[W,Id]),
    case Rows of
        [{Ship,X,Y,Yaw,LX,LY,LZ,Slot,RX,RY,Payload}]->
            #{item:=Hull}=yonder_expansion_storage:decode(Payload),
            M=yonder_map:tile_metres(),Z=yonder_vessel:base_z(Hull)+LZ,
            #{ship_id=>Ship,ship_region=>{RX,RY},ship_local=>#{x=>LX,y=>LY,z=>LZ,slot=>Slot,rowing=>false},
              x=>(X+LX*math:cos(Yaw)+LY*math:sin(Yaw))/M,
              y=>(Y-LX*math:sin(Yaw)+LY*math:cos(Yaw))/M,z=>Z,mine_cell=>0,
              locomotion=>#{mode=>walking,z=>Z,vx=>0.0,vy=>0.0,vz=>0.0,peak=>0.0}};
        []->#{}
    end.
