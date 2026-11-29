-module(yonder_death).
-export([plan/6]).

%% The owner supplies a reserved identity, poses and times. This plan can be
%% retried without creating a second corpse or rerunning condition transitions.
plan(Player,Id,{Tx,Ty,Ox,Oy},{X,Y},NowMs,NowUs) ->
    Corpse0 = (yonder_item:pause_decay(yonder_item:make_corpse(Id,maps:get(username,Player),maps:get(inventory,Player),NowMs),NowMs))#{
        tile_x=>Tx,tile_y=>Ty,ox=>Ox,oy=>Oy,death_spawn=>true},
    Corpse=yonder_mining:locate(Corpse0,Player),
    Cond = yonder_condition:respawn(maps:get(condition,Player,yonder_condition:new())),
    Settled=yonder_playtime:settle(Player,NowUs div 1000),
    Floor=respawn_floor(Player),
    Life = maps:merge(#{version=>1,x=>X,y=>Y,yaw=>maps:get(yaw,Player),playtime_ms=>maps:get(playtime_ms,Settled),condition=>yonder_condition:to_store(Cond),climb_seconds=>maps:get(climb_seconds,Player,0.0),swim_seconds=>maps:get(swim_seconds,Player,0.0),strength_effort=>maps:get(strength_effort,Player,0.0)},Floor),
    After = maps:merge((maps:without([open_surface,open_surface_pose,ship_id,ship_local,ship_input,ship_input_at,awaiting_respawn,respawn_confirmed,respawn_mode,death_cause,death_info,pending_death,death_retry_us,combat,combat_input_seq,swim_vertical,swimming_moving,locomotion,locomotion_events,locomotion_sent],Settled))#{inventory=>[],selected=>none,selected_water=>none,equipment=>yonder_equipment:empty(),
        condition=>Cond#{last_condition_us=>NowUs},x=>X,y=>Y,last_move_us=>NowUs,
        busy=>none,condition_timer=>none,open_container=>none,life_state=>Life},Floor),
    Plan = (yonder_economy:plan(Player,After,[]))#{expected_ground=>[{Id,absent}],ground=>[{put,Corpse}],
        lifecycle=>{death,Id}},
    {Plan,After,Corpse}.

%% Protection changes only the destination. All belongings still go into the
%% ordinary corpse, including when the destination is a mine floor.
respawn_floor(#{respawn_mode:=body,awaiting_respawn:=true,
        death_info:=#{remaining_ms:=Remaining}}=Player) when is_integer(Remaining),Remaining>0,Remaining=<86400000 ->
    #{mine_cell=>maps:get(mine_cell,Player,0),floor_z=>maps:get(floor_z,Player,0.0)};
respawn_floor(#{respawn_mode:=body})->error(invalid_body_respawn);
respawn_floor(_)->#{mine_cell=>0,floor_z=>0.0}.
