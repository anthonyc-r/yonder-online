-module(yonder_animal_handling).
-export([actions/3,plan/5,mount_id/1,speed/1,normalize/1,refresh/2,sim/3,step/8,replica/1]).

mount_id(P)->maps:get(id,maps:get(mount,P,#{}),0).
replica(P)->maps:with([mount,animal_lead],normalize(P)).
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>0} end.
peaceful(I)->not yonder_animal:hostile(I) andalso maps:get(phase,maps:get(pursuit,maps:get(animal,I),#{}),idle)=:=idle.
allowed(P,I)->Owner=maps:get(owner,maps:get(animal,I)),Owner=:=0 orelse Owner=:=maps:get(entity_id,P).
leader(P,I)->maps:get(leader,maps:get(animal,I),0)=:=maps:get(entity_id,P) andalso
    maps:get(animal,maps:get(animal_lead,normalize(P),#{}),0)=:=maps:get(id,I).
free(I)->maps:get(rider,maps:get(animal,I),0)=:=0 andalso maps:get(leader,maps:get(animal,I),0)=:=0.
rideable(P,I,Now)->maps:get(type,I)=:=horse andalso yonder_animal:adult(I,Now) andalso peaceful(I) andalso
    allowed(P,I) andalso maps:get(rider,maps:get(animal,I),0)=:=0 andalso
    (leader(P,I) orelse (maps:get(owner,maps:get(animal,I))=:=maps:get(entity_id,P) andalso maps:get(leader,maps:get(animal,I),0)=:=0)).
ready(P)->mount_id(P)=:=0 andalso maps:get(mine_cell,P,0)=:=0 andalso
    maps:get(ship_id,P,0)=:=0 andalso yonder_locomotion:mode(P)=:=walking andalso yonder_rest:mode(P)=:=standing.
actions(W,P,I)->
    case yonder_animal:alive(I) andalso maps:get(ship_id,I,0)=:=0 andalso maps:get(type,I)=/=guard of false->[];true->
        (case leader(P,I) of true->[{745,<<"Stop leading">>}];false->[] end)++
        (case maps:get(type,selected(P))=:=rope andalso yonder_item:damage(selected(P))<100 andalso allowed(P,I) andalso peaceful(I) andalso free(I)
            andalso map_size(maps:get(animal_lead,normalize(P),#{}))=:=0 andalso ready(P)
            andalso lead_in_reach(W,P,I) andalso clear(W,P,I) of true->[{744,<<"Lead">>}];false->[] end)++
        (case ready(P) andalso rideable(P,I,erlang:system_time(millisecond)) of true->[{746,<<"Ride">>}];false->[] end)++
        (case mount_id(P)=:=maps:get(id,I) of true->[{747,<<"Dismount">>}];false->[] end)
    end.
plan(W,P,Act,I,Now)->
    try
        A=maps:get(animal,I),Id=maps:get(id,I),Owner=maps:get(entity_id,P),
        ensure(yonder_animal:alive(I),<<"The animal has died">>),
        ensure(maps:get(ship_id,I,0)=:=0,<<"Unload the animal before leading or riding it">>),
        ensure(yonder_animal:next_due(I)>Now,<<"Animal lifecycle is settling; try again shortly">>),
        ensure((Act=:=747 andalso mount_id(P)=:=Id) orelse (Act=:=745 andalso leader(P,I)) orelse yonder_context:item_in_reach(W,P,I),<<"Too far away or on another floor">>),
        {Settled,[]}=yonder_animal:advance(I,Now),SA=maps:get(animal,Settled),
        {After,Next,Text}=case Act of
            744->
                ensure(lead_in_reach(W,P,I),<<"Move within 2 metres of the animal to lead it">>),
                Rope=selected(P),ensure(maps:get(type,Rope)=:=rope,<<"Activate a rope first">>),
                ensure(yonder_item:damage(Rope)<100,<<"This rope is unusable">>),
                ensure(ready(P),<<"Stand on the surface before leading">>),
                ensure(allowed(P,I),<<"This animal belongs to someone else">>),
                ensure(peaceful(I),<<"Only a peaceful animal can be led">>),
                ensure(free(I),<<"This animal is already being led or ridden">>),
                ensure(clear(W,P,I),<<"A barrier separates you from the animal">>),
                ensure(map_size(maps:get(animal_lead,normalize(P),#{}))=:=0,<<"Stop leading your other animal first">>),
                {P#{animal_lead=>#{animal=>Id,rope=>maps:get(id,Rope)}},
                 Settled#{animal=>SA#{leader=>Owner,lead_rope=>maps:get(id,Rope),handler_seen_at=>Now,command=>stay}},<<"You begin leading the animal.">>};
            745->
                ensure(leader(P,I),<<"You are not leading this animal">>),
                {P#{animal_lead=>#{}},release(Settled),<<"You stop leading the animal.">>};
            746->
                ensure(ready(P),<<"Stand on the surface before riding">>),
                ensure(rideable(P,I,Now),<<"You can ride an adult horse you lead or own">>),
                ensure(map_size(maps:get(animal_lead,normalize(P),#{}))=:=0 orelse leader(P,I),<<"Stop leading your other animal before riding">>),
                {X,Y}=yonder_animal:position(I),
                Sample=yonder_locomotion:sample(maps:get(corners,W),X,Y,maps:get(width,W),maps:get(height,W)),
                PlayerSample=yonder_locomotion:sample(maps:get(corners,W),maps:get(x,P),maps:get(y,P),maps:get(width,W),maps:get(height,W)),
                ensure(dry(Sample) andalso dry(PlayerSample),<<"Stand with the horse on dry, gentle ground before riding">>),
                ensure(clear(W,P,I),<<"A barrier separates you from the horse">>),
                Mines=maps:get(mine_tiles,W,#{}),
                ensure(not maps:is_key({floor(X),floor(Y)},Mines) andalso not maps:is_key({floor(maps:get(x,P)),floor(maps:get(y,P))},Mines),<<"Move away from the mine entrance before riding">>),
                Horse=yonder_animal:locate(release(Settled),{maps:get(x,P),maps:get(y,P)}),HA=maps:get(animal,Horse),
                M=#{id=>Id,speed=>maps:get(speed,yonder_animal:spec(horse))*yonder_animal:modifier(I,speed)},
                {P#{mount=>M,animal_lead=>#{}},Horse#{animal=>HA#{rider=>Owner,handler_seen_at=>Now}},<<"You mount the horse.">>};
            747->
                ensure(mount_id(P)=:=Id andalso maps:get(rider,A,0)=:=Owner,<<"You are not riding this horse">>),
                Horse=yonder_animal:locate(release(Settled),{maps:get(x,P),maps:get(y,P)}),
                {P#{mount=>#{}},Horse,<<"You dismount.">>}
        end,
        B=yonder_economy:plan(P,After,[{log,Text}]),
        {ok,B#{animal_handling=>true,expansion=>true,read_ground=>[],expected_ground=>[{Id,I}],ground=>[{put,Next}],events=>[{spawn,Next}]}}
    catch throw:{handling,E}->{error,E} end.
%% Tying a rope requires close contact with the animal, not just its 4m tile.
lead_in_reach(W,P,I)->
    yonder_map:in_range({maps:get(x,P),maps:get(y,P)},yonder_animal:position(I),2.0/yonder_map:tile_metres()) andalso
    yonder_context:item_in_reach(W,P,I).
clear(W,P,I)->yonder_animal_sim:attack_clear(W,yonder_animal:position(I),{maps:get(x,P),maps:get(y,P)}).
ensure(true,_)->ok;ensure(false,E)->throw({handling,E}).
release(#{animal:=A}=I)->I#{animal=>(maps:without([leader,lead_rope,rider,handler_seen_at,route],A))#{command=>stay}}.

%% Activation is deliberately irrelevant after tying the rope. Every inventory
%% mutation normalizes this relation, so drops, trades, storage and destruction
%% release it; selecting a different tool does not.
normalize(P)->
    Unavailable=maps:get(leaving,P,false) orelse maps:get(pending_death,P,false) orelse
        maps:get(ship_id,P,0)/=0 orelse maps:get(mine_cell,P,0)/=0 orelse yonder_rest:mode(P)=/=standing,
    Lead=maps:get(animal_lead,P,#{}),
    HasRope=case maps:find(rope,Lead) of
        {ok,R}->case yonder_player:item_by_id(P,R) of {ok,#{type:=rope}=I}->yonder_item:damage(I)<100;_->false end;
        error->false end,
    P1=case maps:is_key(animal_lead,P) andalso (Unavailable orelse not HasRope) of true->P#{animal_lead=>#{}};false->P end,
    case maps:is_key(mount,P1) andalso Unavailable of true->P1#{mount=>#{}};false->P1 end.
refresh(W,P)->
    P1=normalize(P),
    lists:foldl(fun({Key,Id},Acc)->case maps:get(Id,maps:get(items,W),unknown) of
        #{animal:=A}=I->Valid=yonder_animal:alive(I) andalso case Key of mount->maps:get(rider,A,0)=:=maps:get(entity_id,P);
            animal_lead->maps:get(leader,A,0)=:=maps:get(entity_id,P) end,
            case {Valid,Key} of
                {true,mount}->M=maps:get(mount,Acc),Acc#{mount=>M#{speed=>maps:get(speed,yonder_animal:spec(horse))*yonder_animal:modifier(I,speed)}};
                {true,_}->Acc;{false,_}->Acc#{Key=>#{}} end;
        unknown->Acc;
        _->Acc#{Key=>#{}} end end,P1,[{mount,mount_id(P1)},{animal_lead,maps:get(animal,maps:get(animal_lead,P1,#{}),0)}]).

sim(I,Players,Now)->
    A=maps:get(animal,I),Rider=maps:get(rider,A,0),Leader=maps:get(leader,A,0),
    case {Rider,Leader} of
        {0,0}->none;
        _->Id=case Rider of 0->Leader;_->Rider end,
            Matches=[P||P<-Players,maps:get(id,P)=:=Id,not maps:get(leaving,P,false),not maps:get(pending_death,P,false),
                maps:get(mine_cell,P,0)=:=0,maps:get(ship_id,P,0)=:=0],
            case Matches of
                [P|_]->Valid=peaceful(I) andalso case Rider of
                    0->L=maps:get(animal_lead,P,#{}),maps:get(animal,L,0)=:=maps:get(id,I) andalso maps:get(rope,L,0)=:=maps:get(lead_rope,A,0);
                    _->mount_id(P)=:=maps:get(id,I) end,
                    case Valid of true->{I#{animal=>A#{handler_seen_at=>Now}},case Rider of 0->{follow,{maps:get(x,P),maps:get(y,P)}};_->{ridden,P} end};false->{release(I),stay} end;
                _->case Now-maps:get(handler_seen_at,A,0)<10000 of
                    true->{I,stay};false->{release(I),stay} end
            end
    end.

speed(P)->maps:get(speed,maps:get(mount,P,#{}),0.0)*yonder_locomotion:speed_scale(P)*maps:get(storm_speed,maps:get(condition,P,#{}),1.0).
dry(S)->not maps:get(swimming,S) andalso maps:get(z,S)>=0.0499 andalso maps:get(gx,S)*maps:get(gx,S)+maps:get(gy,S)*maps:get(gy,S)=<0.25.
step(P,Yaw,Fwd,Strafe,Dt,Sample,Collide,MineAt)->
    N=max(1.0,math:sqrt(Fwd*Fwd+Strafe*Strafe)),
    DX=(math:sin(Yaw)*Fwd+math:cos(Yaw)*Strafe)/N,DY=(math:cos(Yaw)*Fwd-math:sin(Yaw)*Strafe)/N,
    X=maps:get(x,P),Y=maps:get(y,P),S=Sample(X,Y),Grade=maps:get(gx,S)*DX+maps:get(gy,S)*DY,
    Slow=max(0.25,1-0.75*max(0.0,math:atan(Grade)*180/math:pi()-yonder_locomotion:cfg(slow_angle))/(yonder_locomotion:cfg(walk_angle)-yonder_locomotion:cfg(slow_angle))),
    V=speed(P)*yonder_terrain_traits:movement(maps:get(surface,S,0),Grade)*Slow,
    {NX,NY}=Collide({X,Y},{X+DX*V*max(0.0,min(0.1,Dt))/4,Y+DY*V*max(0.0,min(0.1,Dt))/4}),
    Steps=max(1,ceil(max(abs(NX-X),abs(NY-Y))*4/0.25)),
    Good=lists:all(fun(K)->SX=X+(NX-X)*K/Steps,SY=Y+(NY-Y)*K/Steps,
        dry(Sample(SX,SY)) andalso not MineAt(SX,SY) end,lists:seq(0,Steps)),
    case Good of false->P;true->Z=maps:get(z,Sample(NX,NY)),
        P#{x=>NX,y=>NY,locomotion=>#{mode=>walking,z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0}} end.
