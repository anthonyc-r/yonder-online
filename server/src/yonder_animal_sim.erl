-module(yonder_animal_sim).
-export([new/0,put/2,remove/2,slice/3,step/4,route/4,can_attack_player/3]).
new()->ets:new(?MODULE,[ordered_set]).
put(undefined,_)->ok;
put(T,#{id:=Id,animal:=_})->ets:insert(T,{Id}),ok;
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
    case Players=:=[] orelse Now-Last<Interval orelse yonder_animal:next_due(I)=<Now of
        true->none;
        false->
            {Settled,[]}=yonder_animal:advance(I,Now),
            Base=yonder_animal_actions:environment(W,Settled,Now),
            Near=yonder_animal_actions:near(W,yonder_animal:position(I),12.0),
            Target=target(I,Players,Near,Now),
            act(W,I,Base,Target,Now,min(1000,Now-Last)/1000.0)
    end.
target(I,Players,Near,Now)->
    Pos=yonder_animal:position(I),A=maps:get(animal,I),
    case yonder_animal:hostile(I) of
        true->
            Prey=[{distance(Pos,yonder_animal:position(N)),{animal,N}}||N<-Near,maps:is_key(animal,N),
                maps:get(id,N)=/=maps:get(id,I),not yonder_animal:hostile(N),yonder_animal:alive(N)],
            Ps=[{distance(Pos,{maps:get(x,P),maps:get(y,P)}),{player,P}}||P<-Players,maps:get(mine_cell,P,0)=:=0],
            closest(Prey++Ps);
        false->
            Threats=[{distance(Pos,yonder_animal:position(N)),{flee,yonder_animal:position(N)}}||N<-Near,yonder_animal:hostile(N)],
            Wild=case maps:get(owner,A) of 0->[{distance(Pos,{maps:get(x,P),maps:get(y,P)}),{flee,{maps:get(x,P),maps:get(y,P)}}}||P<-Players];_->[] end,
            Attacker=case maps:get(threat,A,none) of
                {Position,Until} when Until>Now->[{distance(Pos,Position),{flee,Position}}];_->[] end,
            Danger=[D||{Dist,_}=D<-Threats++Wild++Attacker,Dist<9.0],
            case closest(Danger) of
                none->case maps:get(command,A) of follow->case [P||P<-Players,maps:get(id,P)=:=maps:get(owner,A)] of
                    [P|_]->{follow,{maps:get(x,P),maps:get(y,P)}};[]->stay end;_->case maps:get(owner,A) of 0->wander;_->stay end end;
                T->T end
    end.
closest([])->none;closest(L)->{_,T}=lists:min(L),T.
distance({X,Y},{NX,NY})->(X-NX)*(X-NX)+(Y-NY)*(Y-NY).
act(W,Old,I,{Kind,T},Now,Dt) when Kind=:=animal;Kind=:=player->
    Pos=case Kind of animal->yonder_animal:position(T);player->{maps:get(x,T),maps:get(y,T)} end,
    A=maps:get(animal,I),From=yonder_animal:position(I),
    Clear=yonder_map:in_range(yonder_collision:trees(maps:get(tree_at,W),maps:get(trees,W),From,
        yonder_collision:move(maps:merge(maps:get(walls,W),maps:get(expansion_walls,W)),From,Pos)),Pos,0.01),
    case distance(From,Pos)=<0.5625 andalso Clear andalso Now-maps:get(attack_at,A)>=yonder_animal:cfg(attack_ms) of
        true->Hit=maps:get(attack,yonder_animal:spec(maps:get(type,I)))*yonder_animal:modifier(I,attack),
            New=I#{animal=>A#{attack_at=>Now,ai_at=>Now}},
            {attack,Old,New,Kind,T,Hit};
        false->{move,Old,move(W,I,Pos,Now,Dt)}
    end;
act(W,Old,I,{flee,{TX,TY}},Now,Dt)->
    {X,Y}=yonder_animal:position(I),{move,Old,move(W,I,{X+(X-TX),Y+(Y-TY)},Now,Dt)};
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
    {WayX,WayY}=route(W,{X,Y},{TX,TY},32),
    DX=WayX-X,DY=WayY-Y,Len=math:sqrt(DX*DX+DY*DY),
    Speed=maps:get(speed,yonder_animal:spec(maps:get(type,I)))*yonder_animal:modifier(I,speed)/yonder_map:tile_metres(),
    Scale=min(1.0,Speed*Dt/max(0.001,Len)),
    Dest={max(0.1,min(maps:get(width,W)-0.1,X+DX*Scale)),max(0.1,min(maps:get(height,W)-0.1,Y+DY*Scale))},
    Next=walk(W,{X,Y},Dest),
    {NX,NY}=Next,C=maps:get(corners,W),
    Heights=[yonder_map:corner_height(yonder_terrain:get({Cx,Cy},C))||
        {Cx,Cy}<-[{floor(NX),floor(NY)},{floor(NX)+1,floor(NY)},{floor(NX),floor(NY)+1},{floor(NX)+1,floor(NY)+1}]],
    Dry=lists:min(Heights)>=yonder_map:water_height() andalso lists:max(Heights)-lists:min(Heights)=<20,
    New=yonder_animal:locate(I,case Dry of true->Next;false->{X,Y} end),
    yonder_animal_actions:environment(W,New#{animal=>A#{ai_at=>Now,yaw=>math:atan2(DX,DY)}},Now).

%% Best-first local search is invoked only when the next metre of travel is
%% blocked. Its frontier and expansion count are independent of map dimensions.
route(W,From,{TX,TY}=Goal,Budget) when Budget>0,Budget=<64->
    {X,Y}=From,DX=TX-X,DY=TY-Y,D=math:sqrt(DX*DX+DY*DY),
    S=min(1.0,0.5/max(0.001,D)),Probe={X+DX*S,Y+DY*S},
    case walkable(W,From,Probe) of true->Goal;false->
        search(W,Goal,[{distance(From,Goal),0,From,From}],#{},Budget,{distance(From,Goal),From}) end.
search(_,_,[],_,_,{_,Best})->Best;
search(_,_,_,_,0,{_,Best})->Best;
search(W,Goal,[{_,Depth,{X,Y}=Pos,First}|Rest],Seen,N,{BestD,BestFirst}=Best)->
    Key={round(X*2),round(Y*2)},
    case maps:is_key(Key,Seen) of true->search(W,Goal,Rest,Seen,N,Best);false->
        D=distance(Pos,Goal),NextBest=case D<BestD of true->{D,First};false->{BestD,BestFirst} end,
        case D<0.25 of true->First;false->
            Candidates=[{distance(To,Goal)+0.03*(Depth+1),Depth+1,To,case Depth of 0->To;_->First end}
                ||{Dx,Dy}<-[{0.5,0.0},{-0.5,0.0},{0.0,0.5},{0.0,-0.5},{0.5,0.5},{0.5,-0.5},{-0.5,0.5},{-0.5,-0.5}],
                To<-[{X+Dx,Y+Dy}],not maps:is_key({round((X+Dx)*2),round((Y+Dy)*2)},Seen),walkable(W,Pos,To)],
            search(W,Goal,lists:sublist(lists:sort(Rest++Candidates),128),Seen#{Key=>true},N-1,NextBest)
        end
    end.
walkable(W,{X,Y}=From,{NX,NY}=To)->
    try
        In=NX>=0 andalso NY>=0 andalso NX<maps:get(width,W) andalso NY<maps:get(height,W),
        Walls=maps:merge(maps:get(walls,W),maps:get(expansion_walls,W,#{})),
        Clear=In andalso yonder_map:in_range(yonder_collision:trees(maps:get(tree_at,W),maps:get(trees,W),From,
            yonder_collision:move(Walls,{X,Y},To)),To,0.001),
        Clear andalso begin C=maps:get(corners,W),
            H=[yonder_map:corner_height(yonder_terrain:get({Cx,Cy},C))||Cx<-[floor(NX),floor(NX)+1],Cy<-[floor(NY),floor(NY)+1]],
            lists:min(H)>=yonder_map:water_height() andalso lists:max(H)-lists:min(H)=<20 end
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
    Walls=maps:merge(maps:get(walls,W),maps:get(expansion_walls,W,#{})),
    maps:get(mine_cell,P,0)=:=0 andalso yonder_map:in_range(From,To,0.75) andalso
        yonder_map:in_range(yonder_collision:trees(maps:get(tree_at,W),maps:get(trees,W),From,
            yonder_collision:move(Walls,From,To)),To,0.01).
