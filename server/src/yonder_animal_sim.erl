-module(yonder_animal_sim).
-export([new/0,put/2,remove/2,slice/3,step/4,route/4,can_attack_player/3,attack_clear/3,travel/4]).
new()->ets:new(?MODULE,[ordered_set]).
put(undefined,_)->ok;
put(T,#{id:=Id,animal:=_})->ets:insert(T,{Id}),ok;
put(T,#{id:=Id,type:=handcart,cart_puller:=Owner}) when Owner>0->ets:insert(T,{Id}),ok;
put(T,#{id:=Id,type:=handcart})->ets:delete(T,Id),ok;
put(_,_) -> ok.
remove(undefined,_)->ok;
remove(T,Id)->ets:delete(T,Id),ok.
slice(T,After,Limit)->take(T,After,min(Limit,ets:info(T,size)),[]).
take(_,After,0,Acc)->{lists:reverse(Acc),After};
take(T,After,N,Acc)->
    Next=case After of '$end_of_table'->ets:first(T);_->case ets:next(T,After) of '$end_of_table'->ets:first(T);I->I end end,
    case Next of '$end_of_table'->{lists:reverse(Acc),Next};_->take(T,Next,N-1,[Next|Acc]) end.
step(W,I,Players,Now)->
    A=maps:get(animal,I),Interval=yonder_animal:cfg(ai_ms),Last=maps:get(ai_at,A,Now-Interval),
    WindupDue=case maps:get(pursuit,A,#{}) of #{phase:=windup,due:=Due}->Now>=Due;_->false end,
    case (Players=:=[] andalso maps:get(type,I)=/=guard) orelse (Now-Last<Interval andalso not WindupDue) orelse yonder_animal:next_due(I)=<Now of
        true->none;
        false->
            {Settled,[]}=yonder_animal:advance(I,Now),
            Runtime=case get(yonder_store_pg) of #{runtime_epoch:=Epoch}->Epoch;_->0 end,
            Base=yonder_pursuit:runtime(yonder_animal_actions:environment(W,Settled,Now),Runtime),
            Near=yonder_animal_actions:near(W,yonder_animal:position(I),12.0),
            {Intent,Target}=case yonder_animal_handling:sim(Base,Players,Now) of
                {Handled,HandlingTarget}->{Handled,HandlingTarget};
                none->case yonder_animal:hostile(I) orelse maps:get(phase,maps:get(pursuit,maps:get(animal,Base),#{}),idle)=/=idle of
                true->yonder_pursuit:step(W,Base,Players,Near,Now);
                false->{Base,target(I,Players)} end end,
            act(W,I,Intent,Target,Now,min(500,Now-Last)/1000.0)
    end.
target(I,Players)->
    A=maps:get(animal,I),
    case maps:get(command,A) of follow->case [P||P<-Players,maps:get(id,P)=:=maps:get(owner,A)] of
        [P|_]->{follow,{maps:get(x,P),maps:get(y,P)}};[]->stay end;
        _->case maps:get(owner,A) of 0->wander;_->stay end end.
distance({X,Y},{NX,NY})->(X-NX)*(X-NX)+(Y-NY)*(Y-NY).
act(W,Old,#{animal:=A}=I,{ridden,P},Now,_Dt)->
    New=yonder_animal:locate(I,{maps:get(x,P),maps:get(y,P)}),
    {move,Old,yonder_animal_actions:environment(W,New#{animal=>A#{ai_at=>Now,yaw=>maps:get(yaw,P,0.0)}},Now)};
act(_W,Old,#{animal:=A}=I,{miss,Kind,T},Now,_Dt)->
    {miss,Old,I#{animal=>A#{attack_at=>Now,ai_at=>Now}},Kind,T};
act(_W,Old,#{animal:=A}=I,{impact,Kind,T},Now,_Dt)->
    yonder_metrics:observe(combat_animal_deadline,max(0,Now-maps:get(due,maps:get(pursuit,maps:get(animal,Old),#{}),Now))*1000),
    Hit=maps:get(attack,yonder_animal:spec(maps:get(type,I)))*yonder_animal:modifier(I,attack),
    {attack,Old,I#{animal=>A#{attack_at=>Now,ai_at=>Now}},Kind,T,Hit};
act(W,Old,I,{pursuit_move,Pos},Now,Dt)->
    case distance(yonder_animal:position(I),Pos)>0.0025 of
        true->{move,Old,move(W,I,Pos,Now,Dt)};false->act(W,Old,I,stay,Now,Dt) end;
act(W,Old,I,{patrol_move,Pos},Now,Dt)->
    %% Patrol at a human walking pace; pursuit and deployments keep their speed.
    WalkScale=1.4/maps:get(speed,yonder_animal:spec(maps:get(type,I))),
    act(W,Old,I,{pursuit_move,Pos},Now,Dt*WalkScale);
act(W,Old,I,{follow,Pos},Now,Dt)->
    case distance(yonder_animal:position(I),Pos)>1.0 of true->{move,Old,move(W,I,Pos,Now,Dt)};false->act(W,Old,I,stay,Now,Dt) end;
act(#{animal_pressure:=true},_,_,wander,_,_)->none;
act(W,Old,I,wander,Now,Dt)->
    {X,Y}=yonder_animal:position(I),R=erlang:phash2({maps:get(id,I),Now div yonder_animal:cfg(wander_ms)},628)/100,
    {move,Old,move(W,I,{X+math:sin(R),Y+math:cos(R)},Now,Dt*0.25)};
act(_,Old,#{animal:=A}=I,_,Now,_)->
    New=I#{animal=>A#{ai_at=>Now}},
    case maps:without([last_at,ai_at],maps:get(animal,Old))=:=maps:without([last_at,ai_at],maps:get(animal,New)) of true->none;false->{move,Old,New} end.
move(W,#{animal:=A}=I,{TX,TY},Now,Dt)->
    {X,Y}=yonder_animal:position(I),
    Cached=maps:get(route,A,none),
    {Way,RouteUntil}=case Cached of
        #{way:=PreviousWay,until:=Until} when Until>Now ->
            Waypoint=case distance({X,Y},PreviousWay)>0.01 of true->PreviousWay;false->{TX,TY} end,
            case walkable(W,{X,Y},probe({X,Y},Waypoint)) of
                true->yonder_metrics:add(animal_path_cache_hits),{Waypoint,Until};
                false->{route(W,{X,Y},{TX,TY},32),Now+round(yonder_combat:cfg(repath_ms))} end;
        _->{route(W,{X,Y},{TX,TY},32),Now+round(yonder_combat:cfg(repath_ms))} end,
    {WayX,WayY}=Way,
    DX=WayX-X,DY=WayY-Y,Len=math:sqrt(DX*DX+DY*DY),
    Speed=yonder_trap:speed(maps:get(animal,I),Now)*maps:get(speed,yonder_animal:spec(maps:get(type,I)))*yonder_animal:modifier(I,speed)/yonder_map:tile_metres(),
    Sample=yonder_locomotion:sample(maps:get(corners,W),X,Y,maps:get(width,W),maps:get(height,W)),
    Grade=(maps:get(gx,Sample)*DX+maps:get(gy,Sample)*DY)/max(0.001,Len),
    Footing=yonder_terrain_traits:movement(maps:get(surface,Sample,0),Grade),
    Scale=min(1.0,Speed*Footing*Dt/max(0.001,Len)),
    Dest={max(0.1,min(maps:get(width,W)-0.1,X+DX*Scale)),max(0.1,min(maps:get(height,W)-0.1,Y+DY*Scale))},
    Next=walk(W,{X,Y},Dest),
    {NX,NY}=Next,C=maps:get(corners,W),
    Heights=[yonder_map:corner_height(yonder_terrain:get({Cx,Cy},C))||
        {Cx,Cy}<-[{floor(NX),floor(NY)},{floor(NX)+1,floor(NY)},{floor(NX),floor(NY)+1},{floor(NX)+1,floor(NY)+1}]],
    Dry=(lists:min(Heights)>=yonder_map:water_height() orelse supporting_ice(NX,NY)) andalso lists:max(Heights)-lists:min(Heights)=<20,
    New=yonder_animal:locate(I,case Dry of true->Next;false->{X,Y} end),
    yonder_animal_actions:environment(W,New#{animal=>A#{ai_at=>Now,yaw=>math:atan2(DX,DY),route=>#{goal=>{TX,TY},way=>{WayX,WayY},until=>RouteUntil}}},Now).

%% Best-first local search is invoked only when the next metre of travel is
%% blocked. Its frontier and expansion count are independent of map dimensions.
route(W,From,{TX,TY}=Goal,Budget) when Budget>0,Budget=<64->
    yonder_metrics:add(animal_path_replans),
    {X,Y}=From,DX=TX-X,DY=TY-Y,D=math:sqrt(DX*DX+DY*DY),
    S=min(1.0,0.5/max(0.001,D)),Probe={X+DX*S,Y+DY*S},
    case walkable(W,From,Probe) of true->Goal;false->
        search(W,Goal,[{distance(From,Goal),0,From,From}],#{},Budget,{distance(From,Goal),From}) end.
search(_,_,[],_,_,{_,Best})->Best;
search(_,_,_,_,0,{_,Best})->Best;
search(W,Goal,[{_,Depth,{X,Y}=Pos,First}|Rest],Seen,N,{BestD,BestFirst}=Best)->
    Key={round(X*2),round(Y*2)},
    case maps:is_key(Key,Seen) of true->search(W,Goal,Rest,Seen,N,Best);false->
        yonder_metrics:add(animal_path_expansions),
        D=distance(Pos,Goal),NextBest=case D<BestD of true->{D,First};false->{BestD,BestFirst} end,
        case D<0.25 of true->First;false->
            Candidates=[{distance(To,Goal)+0.03*(Depth+1),Depth+1,To,case Depth of 0->To;_->First end}
                ||{Dx,Dy}<-[{0.5,0.0},{-0.5,0.0},{0.0,0.5},{0.0,-0.5},{0.5,0.5},{0.5,-0.5},{-0.5,0.5},{-0.5,-0.5}],
                To<-[{X+Dx,Y+Dy}],not maps:is_key({round((X+Dx)*2),round((Y+Dy)*2)},Seen),walkable(W,Pos,To)],
            search(W,Goal,lists:sublist(lists:sort(Rest++Candidates),128),Seen#{Key=>true},N-1,NextBest)
        end
    end.
walkable(W,From,{NX,NY}=To)->
    try
        In=NX>=0 andalso NY>=0 andalso NX<maps:get(width,W) andalso NY<maps:get(height,W),
        Walls=maps:merge(maps:get(walls,W),maps:get(expansion_walls,W,#{})),
        %% Wildlife ignores trunks; only structural barriers and terrain block it.
        Clear=In andalso yonder_map:in_range(yonder_collision:move(Walls,From,To),To,0.001),
        Clear andalso begin C=maps:get(corners,W),
            H=[yonder_map:corner_height(yonder_terrain:get({Cx,Cy},C))||Cx<-[floor(NX),floor(NX)+1],Cy<-[floor(NY),floor(NY)+1]],
            (lists:min(H)>=yonder_map:water_height() orelse supporting_ice(NX,NY)) andalso lists:max(H)-lists:min(H)=<20 end
    catch throw:{terrain_missing,_}->false end.

walk(W,{X,Y}=From,{NX,NY})->
    N=max(1,ceil(max(abs(NX-X),abs(NY-Y))/0.1)),
    walk_steps(W,From,{(NX-X)/N,(NY-Y)/N},min(N,32)).
walk_steps(_,Pos,_,0)->Pos;
walk_steps(W,{X,Y}=From,{DX,DY}=Delta,N)->
    To={X+DX,Y+DY},case walkable(W,From,To) of
        true->walk_steps(W,To,Delta,N-1);false->From end.

%% Recheck the owner's current player state before constructing a wound commit;
%% a public spatial replica may predate the player's latest move or mine entry.
can_attack_player(W,I,P)->
    From=yonder_animal:position(I),To={maps:get(x,P),maps:get(y,P)},
    Pursuit=maps:get(pursuit,maps:get(animal,I),#{}),
    SameLife=case maps:find(target_life,Pursuit) of error->true;{ok,Life}->Life=:=maps:get(combat_life,P,0) end,
    SameLife andalso maps:get(mine_cell,P,0)=:=0 andalso
        yonder_combat:player_clear(W,I,P,yonder_combat:cfg(animal_reach_m)) andalso
        attack_clear(W,From,To).

%% Melee follows the same structural and terrain barriers as pursuit. The
%% bounded segment walk cannot grant a hit through water or an impassable slope.
attack_clear(W,From,To)->yonder_map:in_range(walk(W,From,To),To,0.01).

probe({X,Y},{TX,TY})->D=math:sqrt((TX-X)*(TX-X)+(TY-Y)*(TY-Y)),S=min(1.0,0.25/max(0.001,D)),{X+(TX-X)*S,Y+(TY-Y)*S}.

%% Background travel shares the exact routing/collision implementation used by
%% observed movement. Elapsed time is capped: restarts never teleport guards.
travel(W,#{animal:=A}=I,Pos,Now)->
    Last=maps:get(ai_at,A,Now-250),
    case Now-Last<100 of true->none;false->
      move(W,I#{animal=>A#{pursuit=>#{phase=>idle},last_at=>Now}},Pos,Now,min(1000,Now-Last)/1000.0) end.

%% Route land animals only over ice that safely supports a large adult.
supporting_ice(X,Y)->yonder_environment:holds(maps:get(ice,yonder_environment_cache:cell(X,Y)),800,0.0).
