-module(yonder_locomotion).
-export([step/7, sample/5, mode/1, active/1, cfg/1, drain/1, damage/1, validate/1, message/1, speed_scale/1, unstable/1, submerged/1, swimming_efficiency/1]).

%% XY is in tiles, Z and velocity in metres. Sampling/collision are supplied by
%% the region: the integrator neither reads storage nor publishes side effects.
mode(P) -> maps:get(mode,maps:get(locomotion,P,#{}),walking).
active(P) -> mode(P) =/= walking.
unstable(P) -> lists:member(mode(P),[climbing,falling]).
submerged(P) -> mode(P)=:=diving andalso maps:get(z,maps:get(locomotion,P,#{}),0.05)< -0.30.
%% Linear endurance: level 1 retains the old cost; level 100 costs one twentieth.
swimming_efficiency(Skill) when is_number(Skill) -> 1.0+19.0*(max(1.0,min(100.0,Skill))-1.0)/99.0;
swimming_efficiency(_) -> 1.0.
%% Debug travel is separate from burden and persisted character attributes.
speed_scale(P) -> yonder_strength:speed(P)*maps:get(debug_speed,P,1.0)*yonder_cart:speed(P).
cfg(Key) ->
    {Env,Default}=case Key of
        slow_angle->{locomotion_slow_angle,10.0};walk_angle->{locomotion_walk_angle,45.0};
        exit_angle->{locomotion_exit_angle,40.0};climb_speed->{locomotion_climb_speed,0.5};
        novice_drain->{locomotion_novice_drain,5.0};expert_drain->{locomotion_expert_drain,2.5};
        gravity->{locomotion_gravity,9.81};safe_drop->{locomotion_safe_drop,3.0};
        lethal_drop->{locomotion_lethal_drop,15.0};skill_seconds->{locomotion_skill_seconds,10.0} end,
    Value=case get({yonder_condition,config}) of
        undefined->application:get_env(yonder,Env,Default);Config->maps:get(Env,Config,Default) end,
    case is_number(Value) andalso Value>0 of true->float(Value);false->Default end.

drain(Skill) -> yonder_condition:cfg(vitals_depletion_scale)*
    (cfg(novice_drain)+(cfg(expert_drain)-cfg(novice_drain))*max(0.0,min(1.0,(Skill-1.0)/99.0))).
damage(Drop) -> max(0.0,min(100.0,100.0*(Drop-cfg(safe_drop))/(cfg(lethal_drop)-cfg(safe_drop)))).
angle(G) -> math:atan(G)*180.0/math:pi().
sample(Corners,X,Y,W,H) ->
    {Tx,Ty}=yonder_map:tile_of(X,Y,W,H),U=max(0.0,min(1.0,X-Tx)),V=max(0.0,min(1.0,Y-Ty)),
    {A,B,C,D}=yonder_terrain:heights(Tx,Ty,Corners),
    Surface=yonder_ecology_cache:footing(Tx,Ty,Corners),
    Raw=case {A,B,C,D} of
        {A,A,A,A}->Ground=A*0.1,
            #{surface=>Surface,flat=>true,z=>Ground+0.05,gx=>0.0,gy=>0.0,swimming=>-Ground>=1.0};
        _->Scale=0.1/yonder_map:tile_metres(),
            Ground=((A*(1-U)+B*U)*(1-V)+(C*(1-U)+D*U)*V)*0.1,
            Z=Ground+yonder_map:body_offset(),
            #{surface=>Surface,flat=>false,z=>Z,gx=>((B-A)*(1-V)+(D-C)*V)*Scale,gy=>((C-A)*(1-U)+(D-B)*U)*Scale,
              swimming=>yonder_map:height_to_m(yonder_map:water_height())-Ground>=yonder_map:swim_depth()}
    end,
    #{ice:=Ice}=yonder_environment_cache:cell(X,Y),
    case Ice>=20 andalso maps:get(z,Raw)<0.05 of
        true->Raw#{z=>0.05,flat=>true,gx=>0.0,gy=>0.0,swimming=>false};false->Raw end.


step(P,Yaw,Fwd,Strafe,Dt,Sample,Collide) ->
    N=max(1.0,math:sqrt(Fwd*Fwd+Strafe*Strafe)),
    Dir={(math:sin(Yaw)*Fwd+math:cos(Yaw)*Strafe)/N,
         (math:cos(Yaw)*Fwd-math:sin(Yaw)*Strafe)/N},
    L=case maps:find(locomotion,P) of {ok,Saved}->Saved;error->
        S=Sample(maps:get(x,P),maps:get(y,P)),
        Z=case maps:get(swimming,S) of true->0.05;false->maps:get(z,S) end,
        #{mode=>walking,z=>Z,vx=>0.0,vy=>0.0,vz=>0.0,peak=>Z} end,
    integrate(P#{locomotion=>limit_velocity(L),locomotion_events=>[],swim_horizontal_scale=>N},Dir,max(0.0,min(0.1,Dt)),Sample,Collide).
integrate(P,Dir,Dt,Sample,Collide) ->
    %% Spatial as well as temporal bound: fast falls cannot skip narrow terrain.
    Limit=case mode(P) of falling->
        L=maps:get(locomotion,P),V=math:sqrt(math:pow(maps:get(vx,L),2)+math:pow(maps:get(vy,L),2)),
        min(0.01,0.25/max(1.0,V));_->0.1 end,
    H=min(Dt,Limit),
    P1=substep(P,Dir,H,Sample,Collide),
    case Dt-H>1.0e-8 of true->integrate(P1,Dir,Dt-H,Sample,Collide);false->P1 end.
substep(P,Dir,Dt,Sample,Collide) ->
    X=maps:get(x,P),Y=maps:get(y,P),
    case maps:get(mine_cell,P,0)=:=0 of true->yonder_environment_cache:load_player(P,X,Y);false->ok end,
    S=Sample(X,Y),L=maps:get(locomotion,P),
    case maps:get(swimming,S) andalso mode(P)=/=falling of
        true->swim(P,Dir,Dt,S,Sample,Collide);
        false->case maps:get(flat,S,false) andalso mode(P)=:=walking andalso
            maps:get(z,L)=<maps:get(z,S)+0.20 of
            true->flat_walk(P,Dir,Dt,S,Sample,Collide);
            false->surface_step(P,Dir,Dt,S,Sample,Collide) end end.

%% Swimming uses the same bounded motion clock and collisions as walking.
%% Body Z is kept above the seabed and below the surface, including on slopes.
swim(P,{RawDx,RawDy},Dt,S,Sample,Collide) ->
    H=maps:get(swim_horizontal_scale,P,1.0),Dx=RawDx*H,Dy=RawDy*H,
    X=maps:get(x,P),Y=maps:get(y,P),L=maps:get(locomotion,P),C=maps:get(condition,P),
    Z=max(swim_floor(S),min(0.05,maps:get(z,L))),
    Vertical=max(-1.0,min(1.0,maps:get(swim_vertical,P,0.0))),
    Exhausted=maps:get(stamina,C)=<0.0,
    V=case Exhausted of true->max(0.0,Vertical);false->Vertical end,
    N=max(1.0,math:sqrt(Dx*Dx+Dy*Dy+V*V)),
    Speed=2*yonder_condition:move_speed(C)*speed_scale(P),
    {CX,CY}=Collide({X,Y},{X+Dx*Speed*Dt/(4*N),Y+Dy*Speed*Dt/(4*N)}),
    Candidate=Sample(CX,CY),
    %% A submerged swimmer cannot tunnel into a rising bank or climb a cliff
    %% just because the candidate tile is shallower. Rise before crossing it.
    Blocked=Z< -0.15 andalso maps:get(z,Candidate)>Z+0.20,
    {NX,NY,NS}=case Blocked of true->{X,Y,S};false->{CX,CY,Candidate} end,
    case maps:get(swimming,NS) of
        false->P#{x=>NX,y=>NY,locomotion=>L#{mode=>walking,z=>maps:get(z,NS),peak=>maps:get(z,NS),vx=>0.0,vy=>0.0,vz=>0.0}};
        true->Vz=case Exhausted andalso Z<0.05 of true->max(0.6,V*Speed/N);false->V*Speed/N end,
            NZ=max(swim_floor(NS),min(0.05,Z+Vz*Dt)),
            Mode=case NZ<0.04 of true->diving;false->walking end,
            NextZ=case Mode of walking->0.05;diving->NZ end,
            Moved=abs(NX-X)+abs(NY-Y)+abs(NextZ-Z)>1.0e-8,
            Skill=maps:get(swimming,maps:get(skills,P,#{}),1.0),
            Earn=case Moved andalso Skill<100.0 andalso not Exhausted andalso
                (abs(Dx)+abs(Dy)+abs(Vertical)>1.0e-8) of true->Dt;false->0.0 end,
            P#{x=>NX,y=>NY,swim_seconds=>maps:get(swim_seconds,P,0.0)+Earn,
               locomotion=>L#{mode=>Mode,z=>NextZ,peak=>NextZ,vx=>0.0,vy=>0.0,vz=>0.0}}
    end.
%% The prone swimming pose extends half a metre below the body origin.
swim_floor(S) -> min(0.05,maps:get(z,S)+0.50).
surface_step(P,Dir,Dt,S,Sample,Collide) ->
    L=maps:get(locomotion,P),
    Steep=angle(math:sqrt(maps:get(gx,S)*maps:get(gx,S)+maps:get(gy,S)*maps:get(gy,S))),
    Mode=case mode(P) of
        falling->falling;
        _->case maps:get(z,L)>maps:get(z,S)+0.20 andalso not maps:get(swimming,S) of
            true->falling;
            false->case maps:get(swimming,S) of true->walking;false->
                case {mode(P),Steep>cfg(walk_angle),Steep>=cfg(exit_angle)} of
                    {_,true,_}->climbing;{climbing,_,true}->climbing;_->walking end end end end,
    P0=case Mode=:=falling andalso mode(P)=/=falling of true->begin_fall(P);false->P#{locomotion=>L#{mode=>Mode}} end,
    case Mode of
        falling when Dt>0.01->integrate(P0,Dir,Dt,Sample,Collide);
        falling->fall(P0,Dt,S,Sample,Collide);
        _->walk(P0,Dir,Dt,S,Sample,Collide)
    end.
%% A constant-height cell needs no trigonometry, climbing configuration, or
%% second terrain lookup. Tile crossings still inspect the destination before
%% committing movement, so this cannot bypass a cliff or a newly edited slope.
flat_walk(P,{Dx,Dy}=Dir,Dt,S,Sample,Collide) ->
    X=maps:get(x,P),Y=maps:get(y,P),Speed=2*yonder_condition:move_speed(maps:get(condition,P))*speed_scale(P)/4*
        case maps:get(swimming,S) of true->1.0;false->yonder_terrain_traits:movement(maps:get(surface,S,0),0.0) end,
    {NX,NY}=Collide({X,Y},{X+Dx*Speed*Dt,Y+Dy*Speed*Dt}),
    NS=case floor(X)=:=floor(NX) andalso floor(Y)=:=floor(NY) of true->S;false->Sample(NX,NY) end,
    case maps:get(flat,NS,false) andalso maps:get(z,NS)=:=maps:get(z,S) of
        false->surface_step(P,Dir,Dt,S,Sample,Collide);
        true->L=maps:get(locomotion,P),Z=case maps:get(swimming,NS) of true->0.05;false->maps:get(z,NS) end,
            P#{x=>NX,y=>NY,locomotion=>L#{z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0}}
    end.

walk(P,{Dx,Dy},Dt,S,Sample,Collide) ->
    Climbing=mode(P)=:=climbing,C=maps:get(condition,P),
    Skill=maps:get(climbing,maps:get(skills,P,#{}),1.0),
    Rate=case Climbing andalso abs(Dx)+abs(Dy)>1.0e-8 of true->drain(Skill);false->0.0 end,
    Stamina=maps:get(stamina,C),
    case Climbing andalso Stamina=<0.0 of
        true->integrate(begin_fall(P),{0.0,0.0},Dt,Sample,Collide);
        false->
            T=case Rate>0.0 of true->min(Dt,Stamina/Rate);false->Dt end,
            Grade=maps:get(gx,S)*Dx+maps:get(gy,S)*Dy,
            Speed=case Climbing of
                true->cfg(climb_speed)*speed_scale(P)/math:sqrt(1+Grade*Grade);
                false->2*yonder_condition:move_speed(C)*speed_scale(P)*
                    case maps:get(swimming,S) of true->1.0;false->yonder_terrain_traits:movement(maps:get(surface,S,0),Grade) end*max(0.25,1-0.75*max(0.0,angle(Grade)-cfg(slow_angle))/(cfg(walk_angle)-cfg(slow_angle))) end,
            X=maps:get(x,P),Y=maps:get(y,P),Tile=yonder_map:tile_metres(),
            {NX,NY}=Collide({X,Y},{X+Dx*Speed*T/Tile,Y+Dy*Speed*T/Tile}),
            NS=Sample(NX,NY),L=maps:get(locomotion,P),
            %% Walking cannot step an entire tick onto steep ground at full speed.
            NewSteep=angle(math:sqrt(math:pow(maps:get(gx,NS),2)+math:pow(maps:get(gy,NS),2))),
            Enter=not Climbing andalso not maps:get(swimming,NS) andalso NewSteep>cfg(walk_angle),
            case Enter of
                true->walk(P#{locomotion=>L#{mode=>climbing}},{Dx,Dy},Dt,NS,Sample,Collide);
                false->
                    Moved=abs(NX-X)+abs(NY-Y)>1.0e-8,
                    %% Holding position, including a blocked step, costs no
                    %% climbing stamina and cannot train the climbing skill.
                    C1=case Climbing andalso Moved of true->yonder_condition:consume_stamina(C,Rate*T);false->C end,
                    Earn=case Climbing andalso Skill<100.0 andalso Moved of true->T;false->0.0 end,
                    Z=case maps:get(swimming,NS) of true->0.05;false->maps:get(z,NS) end,
                    P1=P#{x=>NX,y=>NY,condition=>C1,climb_seconds=>maps:get(climb_seconds,P,0.0)+Earn,
                        locomotion=>L#{z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0}},
                    case Climbing andalso maps:get(stamina,C1)=<1.0e-8 of
                        true->integrate(begin_fall(P1#{condition=>C1#{stamina=>0.0}}),{0.0,0.0},max(0.0,Dt-T),Sample,Collide);false->P1 end
            end
    end.
begin_fall(P) ->
    L=maps:get(locomotion,P),Events=maps:get(locomotion_events,P,[]),
    Origin=case mode(P)=:=climbing andalso maps:get(stamina,maps:get(condition,P))=<1.0e-8 of
        true->climbing_exhaustion;false->fall end,
    P#{locomotion=>L#{mode=>falling,peak=>maps:get(z,L),fall_origin=>Origin},
       locomotion_events=>case mode(P) of climbing->[grip_lost|Events];_->Events end}.
fall(P,Dt,S,Sample,Collide) ->
    L=maps:get(locomotion,P),X=maps:get(x,P),Y=maps:get(y,P),
    Z=maps:get(z,L),Gx=maps:get(gx,S),Gy=maps:get(gy,S),G=cfg(gravity),
    {Vx,Vy,Vz}=case Z=<maps:get(z,S)+0.002 andalso not maps:get(swimming,S) of
        true->
            %% Project velocity/gravity onto the contact plane. No friction on
            %% unwalkable ground: loss of grip must actually move the player.
            Dot=(maps:get(vz,L)-Gx*maps:get(vx,L)-Gy*maps:get(vy,L))/(1+Gx*Gx+Gy*Gy),
            Ax=-G*Gx/(1+Gx*Gx+Gy*Gy),Ay=-G*Gy/(1+Gx*Gx+Gy*Gy),
            VX=maps:get(vx,L)+Dot*Gx+Ax*Dt,VY=maps:get(vy,L)+Dot*Gy+Ay*Dt,
            {VX,VY,Gx*VX+Gy*VY};
        false->{maps:get(vx,L),maps:get(vy,L),maps:get(vz,L)-G*Dt}
    end,
    Velocity=limit_velocity(#{vx=>Vx,vy=>Vy,vz=>Vz}),
    CVx=maps:get(vx,Velocity),CVy=maps:get(vy,Velocity),CVz=maps:get(vz,Velocity),
    {NX,NY}=Collide({X,Y},{X+CVx*Dt/4,Y+CVy*Dt/4}),NS=Sample(NX,NY),
    NZ=Z+CVz*Dt,Floor=maps:get(z,NS),Water=maps:get(swimming,NS),
    Land=NZ=<case Water of true->0.05;false->Floor+0.002 end,
    Walkable=angle(math:sqrt(math:pow(maps:get(gx,NS),2)+math:pow(maps:get(gy,NS),2)))=<cfg(walk_angle),
    Peak=max(maps:get(peak,L),Z),
    NextZ=case Land of true->case Water of true->0.05;false->Floor end;false->NZ end,
    P1=P#{x=>NX,y=>NY,locomotion=>L#{z=>NextZ,peak=>Peak,
        vx=>case abs(NX-X)<1.0e-10 of true->0.0;false->CVx end,
        vy=>case abs(NY-Y)<1.0e-10 of true->0.0;false->CVy end,vz=>CVz}},
    case Land andalso (Water orelse Walkable) of
        false->P1;
        true->
            Damage=case Water of true->0.0;false->damage(Peak-NextZ) end,
            C=lists:foldl(fun(Part,Acc)->{_,Hurt}=yonder_condition:apply_damage(Acc,Part,Damage/3,#{type=>wound}),Hurt end,
                maps:get(condition,P1),[left_leg,right_leg,torso]),
            Landed=P1#{condition=>C,locomotion=>(maps:remove(fall_origin,L))#{mode=>walking,z=>NextZ,peak=>NextZ,vx=>0.0,vy=>0.0,vz=>0.0},
                locomotion_events=>case Damage>0 of true->[{landed,Damage}|maps:get(locomotion_events,P1,[])];false->maps:get(locomotion_events,P1,[]) end},
            case Damage>0 andalso not yonder_condition:is_dead(maps:get(condition,P1)) of
                true->yonder_death_reason:record(Landed,maps:get(fall_origin,L,fall),<<>>);false->Landed end
    end.
%% Terminal velocity also bounds collision work: at most 25 spatial substeps
%% per capped 100 ms tick, even after restoring a very high airborne checkpoint.
limit_velocity(#{vx:=X,vy:=Y,vz:=Z}=L) ->
    Speed2=X*X+Y*Y+Z*Z,
    case Speed2>3600 of
        true->Scale=60/math:sqrt(Speed2),L#{vx=>X*Scale,vy=>Y*Scale,vz=>Z*Scale};
        false->L end.

validate(#{mode:=Mode}=L) when Mode=:=walking;Mode=:=climbing;Mode=:=falling;Mode=:=diving ->
    true=lists:all(fun(K)->V=maps:get(K,L),is_number(V) andalso abs(V)<1.0e6 end,[z,vx,vy,vz,peak]),
    Base=maps:with([mode,z,vx,vy,vz,peak],L),
    case maps:find(fall_origin,L) of
        {ok,Origin} when Mode=:=falling,Origin=:=fall;Mode=:=falling,Origin=:=climbing_exhaustion->Base#{fall_origin=>Origin};
        _->Base end.
message(#{mount:=#{id:=Id}}=P) when Id>0 ->
    Speed=yonder_animal_handling:speed(P),
    {locomotion,walking,Speed,cfg(slow_angle),cfg(walk_angle),cfg(exit_angle),0.0,Speed};
message(P) ->
    {locomotion,mode(P),2*yonder_condition:cfg(max_move_speed)*speed_scale(P)*maps:get(storm_speed,maps:get(condition,P,#{}),1.0),
     cfg(slow_angle),cfg(walk_angle),cfg(exit_angle),cfg(climb_speed)*speed_scale(P),2*yonder_condition:cfg(exhausted_move_speed)*speed_scale(P)*maps:get(storm_speed,maps:get(condition,P,#{}),1.0)}.
