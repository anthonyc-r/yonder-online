-module(yonder_death).
-export([plan/6]).

%% The owner supplies a reserved identity, poses and times. This plan can be
%% retried without creating a second corpse or rerunning condition transitions.
plan(Player,Id,{Tx,Ty,Ox,Oy},{X,Y},NowMs,NowUs) ->
    Corpse0 = (yonder_item:make_corpse(Id,maps:get(username,Player),maps:get(inventory,Player),NowMs))#{
        tile_x=>Tx,tile_y=>Ty,ox=>Ox,oy=>Oy,death_spawn=>true},
    Corpse=yonder_mining:locate(Corpse0,Player),
    Cond = yonder_condition:respawn(maps:get(condition,Player,yonder_condition:new())),
    Life = #{version=>1,x=>X,y=>Y,yaw=>maps:get(yaw,Player),condition=>yonder_condition:to_store(Cond),climb_seconds=>maps:get(climb_seconds,Player,0.0),strength_effort=>maps:get(strength_effort,Player,0.0)},
    After = (maps:without([ship_id,ship_local,ship_input,ship_input_at,awaiting_respawn,respawn_confirmed,pending_death,death_retry_us,combat,combat_input_seq,locomotion,locomotion_events,locomotion_sent],Player))#{inventory=>[],selected=>none,equipment=>yonder_equipment:empty(),mine_cell=>0,floor_z=>0.0,
        condition=>Cond#{last_condition_us=>NowUs},x=>X,y=>Y,last_move_us=>NowUs,
        busy=>none,condition_timer=>none,open_container=>none,life_state=>Life},
    Plan = (yonder_economy:plan(Player,After,[]))#{expected_ground=>[{Id,absent}],ground=>[{put,Corpse}],
        lifecycle=>{death,Id}},
    {Plan,After,Corpse}.
