-module(yonder_vessel).
%% Pure vessel geometry and balance. Coordinates passed to this module are metres.
-export([types/0,spec/1,is_vessel/1,new/5,requirements/1,next_requirement/1,
         stage/1,ready/1,base_z/1,local_to_world/3,world_to_local/3,deck_height/3,deck_move/5,
         footprint/1,sweep/3,swept_tiles/2,hold_capacities/1,cargo_weight/1,wind/3,
         sail_factor/2,step/5,stop/1,set_mode/2,describe/1,render/1]).

types()->[rowboat,small_sailing_boat,caravel,carrack,galleon].
is_vessel(#{vessel:=_})->true;
is_vessel(T) when is_atom(T)->lists:member(T,types());
is_vessel(_)->false.
spec(T)->
    Base=case T of
        rowboat->#{planks=>100,people=>2,animals=>0,slots=>20,kg=>250.0,ribs=>10,masts=>0,sails=>0,rope=>5.0,speed=>3.0,draft=>0.4,length=>4.5,beam=>1.6,deck=>0.35,accel=>0.8,turn=>0.7,difficulty=>10};
        small_sailing_boat->#{planks=>250,people=>4,animals=>0,slots=>40,kg=>750.0,ribs=>20,masts=>1,sails=>1,rope=>15.0,speed=>4.0,draft=>0.7,length=>7.0,beam=>2.5,deck=>0.5,accel=>0.5,turn=>0.5,difficulty=>20};
        caravel->#{planks=>600,people=>8,animals=>2,slots=>120,kg=>3000.0,ribs=>40,masts=>2,sails=>3,rope=>40.0,speed=>6.0,draft=>1.5,length=>18.0,beam=>5.0,deck=>1.85,accel=>0.3,turn=>0.22,difficulty=>40};
        carrack->#{planks=>1000,people=>16,animals=>8,slots=>360,kg=>12000.0,ribs=>70,masts=>3,sails=>6,rope=>100.0,speed=>4.0,draft=>2.5,length=>26.0,beam=>8.0,deck=>2.1,accel=>0.15,turn=>0.12,difficulty=>55};
        galleon->#{planks=>1400,people=>24,animals=>6,slots=>240,kg=>8000.0,ribs=>100,masts=>4,sails=>8,rope=>120.0,speed=>5.0,draft=>3.0,length=>32.0,beam=>8.0,deck=>2.2,accel=>0.18,turn=>0.14,difficulty=>65}
    end,
    Defaults=Base#{type=>T,walkable=>maps:get(people,Base)>4,rowing=>maps:get(people,Base)=<4,
          no_go=>case T of carrack->60.0;galleon->60.0;_->45.0 end},
    maps:merge(Defaults,maps:get(T,application:get_env(yonder,vessel_specs,#{}),#{})).
new(Id,T,{X,Y},Yaw,Now)->
    M=yonder_map:tile_metres(),
    (yonder_item:new(Id,T,1.0))#{fixed=>true,tile_x=>floor(X/M),tile_y=>floor(Y/M),
        ox=>X/M-floor(X/M),oy=>Y/M-floor(Y/M),floor_z=>yonder_map:height_to_m(yonder_map:water_height()),
        last_decay_ms=>Now,vessel=>#{x=>X,y=>Y,yaw=>Yaw,speed=>0.0,throttle=>0.0,
          anchored=>true,mode=>case T of rowboat->rowing;_->sailing end,helm=>0,
          launched=>false,remaining=>requirements(T),passengers=>#{},animals=>#{},holds=>[],loose=>#{},revision=>0}}.
requirements(T)->
    S=spec(T),
    [{hull_rib,maps:get(ribs,S)},{planking,maps:get(planks,S)}]++
    [{K,N}||{K,N}<-[{oar,case maps:get(rowing,S) of true->2;false->0 end},
        {rudder,case T of rowboat->0;_->1 end},{mast,maps:get(masts,S)},
        {rope,round(maps:get(rope,S)/0.5)},{sail,maps:get(sails,S)}],N>0].
next_requirement(#{vessel:=V})->case [{T,N}||{T,N}<-maps:get(remaining,V),N>0] of []->none;[H|_]->H end.
stage(I)->case next_requirement(I) of
    {hull_rib,_}->framework;{planking,_}->planking;{K,_} when K=:=oar;K=:=rudder->fittings;
    {_,_}->rigging;none->complete end.
ready(#{vessel:=V}=I)->maps:get(launched,V,false) andalso yonder_item:damage(I)<100;
ready(_)->false.
base_z(I)->maps:get(floor_z,I,yonder_map:height_to_m(yonder_map:water_height())).
local_to_world(#{vessel:=V},X,Y)->
    A=maps:get(yaw,V),{maps:get(x,V)+X*math:cos(A)+Y*math:sin(A),maps:get(y,V)-X*math:sin(A)+Y*math:cos(A)}.
world_to_local(#{vessel:=V},X,Y)->
    A=maps:get(yaw,V),DX=X-maps:get(x,V),DY=Y-maps:get(y,V),
    {DX*math:cos(A)-DY*math:sin(A),DX*math:sin(A)+DY*math:cos(A)}.
%% Reviewed exterior platforms, central stairs, mast clearance and inset rails.
deck_height(#{type:=T},X,Y) when T=:=caravel;T=:=carrack;T=:=galleon->
    yonder_vessel_geometry:height(T,X,Y);
deck_height(#{type:=T},X,Y)->
    S=spec(T),case abs(X)=<maps:get(beam,S)/2-0.25 andalso abs(Y)=<maps:get(length,S)/2-0.4 of
        true->{ok,maps:get(deck,S)};false->outside end.
%% Walk in the hull's local frame. Bound work and sweep past thin obstacles.
deck_move(I,X,Y,ToX,ToY)->
    Distance=hypot(ToX-X,ToY-Y),Scale=case Distance>0.5 of true->0.5/Distance;false->1.0 end,
    Steps=max(1,ceil(min(Distance,0.5)/0.1)),DX=(ToX-X)*Scale/Steps,DY=(ToY-Y)*Scale/Steps,
    lists:foldl(fun(_,{PX,PY})->
        Z=deck_height(I,PX,PY),
        Valid=fun({NX,NY})->case {Z,deck_height(I,NX,NY)} of
            {_,outside}->false;{{ok,H},{ok,NH}}->abs(NH-H)=<0.3;_ ->true end end,
        case [Q||Q<-[{PX+DX,PY+DY},{PX+DX,PY},{PX,PY+DY}],Valid(Q)] of
            [Next|_]->Next;[]->{PX,PY} end
    end,{X,Y},lists:seq(1,Steps)).
%% Dense bounded lattice includes interior: checking just corners misses shoals.
footprint(#{type:=T}=I)->
    S=spec(T),B=maps:get(beam,S),L=maps:get(length,S),NX=ceil(B/0.5),NY=ceil(L/0.5),
    [local_to_world(I,-B/2+B*X/NX,-L/2+L*Y/NY)||X<-lists:seq(0,NX),Y<-lists:seq(0,NY)].
sweep(Old,New,Clear)->
    S=spec(maps:get(type,Old)),
    case sweep_poses(Old,New) of
        false->false;
        Poses->lists:all(fun(I)->lists:all(fun({X,Y})->Clear(X,Y,maps:get(draft,S)) end,
            footprint(I)) end,Poses)
    end.
swept_tiles(Old,New)->
    case sweep_poses(Old,New) of
        false->[];
        Poses->M=yonder_map:tile_metres(),
            lists:usort([{floor(X/M),floor(Y/M)}||I<-Poses,{X,Y}<-footprint(I)])
    end.
sweep_poses(Old,New)->
    A=maps:get(vessel,Old),B=maps:get(vessel,New),S=spec(maps:get(type,Old)),
    DY=angle(maps:get(yaw,B)-maps:get(yaw,A)),
    Travel=hypot(maps:get(x,B)-maps:get(x,A),maps:get(y,B)-maps:get(y,A))+abs(DY)*maps:get(length,S)/2,
    N=max(1,ceil(Travel/0.25)),
    case N=<64 of false->false;true->[begin F=K/N,
        V=B#{x=>lerp(maps:get(x,A),maps:get(x,B),F),y=>lerp(maps:get(y,A),maps:get(y,B),F),yaw=>maps:get(yaw,A)+DY*F},
        New#{vessel=>V}
    end||K<-lists:seq(1,N)] end.
hold_capacities(T)->N=maps:get(slots,spec(T)),[min(60,N-I)||I<-lists:seq(0,N-1,60)].
cargo_weight(#{vessel:=V})->maps:get(cargo_kg,V,0.0)+maps:get(animal_kg,V,0.0).
%% A deterministic eastward breeze is present even outside weather fronts.
wind(Climate,X,Y)->W=yonder_climate:sample(Climate,X/yonder_map:tile_metres(),Y/yonder_map:tile_metres()),
    WX=1.0+maps:get(wx,W),WY=maps:get(wy,W),Mag=hypot(WX,WY),
    case Mag<1.0 of true->#{x=>1.0,y=>0.0};false->#{x=>WX,y=>WY} end.
sail_factor(T,Angle)->
    S=spec(T),NoGo=maps:get(no_go,S)*math:pi()/180,A=abs(angle(Angle)),
    %% Angle is measured from the upwind heading; 0 is into the wind.
    case A=<NoGo of true->0.0;false->min(1.0,(A-NoGo)/0.45)*(0.8+0.2*math:sin(A)) end.
step(#{vessel:=V}=I,Input,Wind,Dt0,Clear)->
    Dt=max(0.0,min(0.1,Dt0)),S=spec(maps:get(type,I)),
    case ready(I) andalso not maps:get(anchored,V) of
        false->stop(I);
        true->
            Controls=case maps:get(helm,V)>0 of true->Input;false->#{} end,
            F=clamp(maps:get(forward,Controls,0),-1.0,1.0),R=clamp(maps:get(strafe,Controls,0),-1.0,1.0),
            Mode=maps:get(mode,V),Th=clamp(maps:get(throttle,V)+F*Dt,0.0,1.0),
            Yaw=maps:get(yaw,V),Load=min(1.0,cargo_weight(I)/maps:get(kg,S)),
            Eff=case Mode of
                rowing->case maps:get(rowing,S) of true->min(1.0,maps:get(rowers,Input,0)*0.65)*maps:get(effort,Input,1.0);false->0.0 end;
                sailing->WX=maps:get(x,Wind),WY=maps:get(y,Wind),Up=math:atan2(-WX,-WY),
                    sail_factor(maps:get(type,I),Yaw-Up)*min(1.0,0.35+hypot(WX,WY)*0.15)
            end,
            Max=case Mode of rowing->min(3.0,maps:get(speed,S));_->maps:get(speed,S) end,
            Target=Th*Max*Eff*(1.0-0.3*Load),Speed0=maps:get(speed,V),
            Acc=maps:get(accel,S)*(1.0-0.5*Load),Speed=Speed0+clamp(Target-Speed0,-Acc*2*Dt,Acc*Dt),
            NYaw=angle(Yaw+R*maps:get(turn,S)*min(1.0,Speed)*Dt),
            N=I#{vessel=>V#{speed=>Speed,throttle=>Th,yaw=>NYaw,x=>maps:get(x,V)+math:sin(NYaw)*Speed*Dt,y=>maps:get(y,V)+math:cos(NYaw)*Speed*Dt}},
            case sweep(I,N,Clear) of true->locate(N#{floor_z=>yonder_map:height_to_m(yonder_map:water_height())});false->I#{vessel=>V#{speed=>0.0,throttle=>Th}} end
    end.
%% Stopping motion never changes the rig or the selected propulsion setting.
stop(#{vessel:=V}=I)->I#{vessel=>V#{speed=>0.0}}.
set_mode(#{vessel:=V}=I,Mode) when Mode=:=sailing;Mode=:=rowing->
    %% The wire throttle is the active setting. Save it before changing modes;
    %% older boats without separate settings inherit their current throttle.
    Key=setting_key(maps:get(mode,V)),Saved=V#{Key=>maps:get(throttle,V)},
    I#{vessel=>Saved#{mode=>Mode,throttle=>maps:get(setting_key(Mode),Saved,0.0)}}.
setting_key(sailing)->sail_trim;
setting_key(rowing)->rowing_effort.
locate(#{vessel:=V}=I)->M=yonder_map:tile_metres(),X=maps:get(x,V)/M,Y=maps:get(y,V)/M,
    I#{tile_x=>floor(X),tile_y=>floor(Y),ox=>X-floor(X),oy=>Y-floor(Y)}.
angle(A)->math:atan2(math:sin(A),math:cos(A)).
clamp(V,A,B)->max(A,min(B,V)).
lerp(A,B,F)->A+(B-A)*F.
describe(#{type:=T,vessel:=V}=I)->
    S=spec(T),Rows=case maps:get(launched,V) of true->[];false->
        [io_lib:format("~B x ~s remaining.\n",[N,case K of
            planking->"plank + two large nails";rope->"0.5 kg rope";_->yonder:item_name(K) end])
            ||{K,N}<-maps:get(remaining,V),N>0] end,
    iolist_to_binary([io_lib:format("\n~s | ~s\nPassengers ~B/~B, animals ~B/~B. Cargo ~.1f/~.1f kg.\n",
        [yonder:item_name(T),stage(I),map_size(maps:get(passengers,V)),maps:get(people,S),map_size(maps:get(animals,V)),maps:get(animals,S),float(cargo_weight(I)),maps:get(kg,S)]),Rows]);
describe(_)-><<>>.
render(#{type:=T,vessel:=V}=I)->
    Type=case stage(I) of framework->list_to_existing_atom(atom_to_list(T)++"_frame");_->T end,
    [{Type,0.0,0.0,0.0,1.0,1.0,1.0,maps:get(yaw,V),1.0,1.0,1.0}]++
    [begin {X,Y}=local_to_world(I,maps:get(x,A),maps:get(y,A)),
        {maps:get(type,C),X-maps:get(x,V),maps:get(z,A),Y-maps:get(y,V),1.0,1.0,1.0,maps:get(yaw,V),1.0,1.0,1.0}
    end||C<-yonder_item:contents(I),{ok,A}<-[maps:find(ship_local,C)]].

hypot(X,Y)->math:sqrt(X*X+Y*Y).
