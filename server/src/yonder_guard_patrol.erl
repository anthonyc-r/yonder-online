-module(yonder_guard_patrol).
-export([goal/3,spawn/3,separate/3]).

%% The former four shared corners stacked the fifth guard on the first.
%% Give every member (including reinforcements) its own place on the circuit.
goal(I,H,Now)->
    Id=maps:get(id,I),
    Incoming=[maps:get(id,D)||D<-yonder_civic_service:children(deployment,maps:get(id,H)),
        maps:get(phase,D)=:=defending,maps:get(target_kind,D)=:=maps:get(kind,H)],
    Ids=lists:usort([Id|maps:get(guards,H,[])++Incoming]),
    Slot=length([Other||Other<-Ids,Other<Id]),
    Angle=2*math:pi()*Slot/max(4,length(Ids))+(Now div 60000)*math:pi()/2,
    Radius=min(8,maps:get(radius,H)/2),
    {maps:get(x,H)+Radius*math:cos(Angle),maps:get(y,H)+Radius*math:sin(Angle)}.

%% Ten service slots must not recycle four spawn points. Try the preferred
%% slot first, then the remaining positions, including a spare outer ring.
spawn(H,N,Living)->
    Points=[begin Angle=2*math:pi()*((N-1+Step) rem 10)/10,
        {maps:get(x,H)+R*math:cos(Angle),maps:get(y,H)+R*math:sin(Angle)} end
        ||R<-[1.5,2.0],Step<-lists:seq(0,9)],
    case [P||P<-Points,not lists:any(fun(I)->distance(P,yonder_animal:position(I))<0.0625 end,Living)] of
        [Free|_]->Free;[]->hd(Points) end.

%% Local steering separates existing overlaps and keeps crossing patrols
%% from walking through one another. Wall/terrain routing still validates
%% the returned short goal; combat movement is deliberately unaffected.
separate(I,Goal,Neighbours)->
    Id=maps:get(id,I),From=yonder_animal:position(I),
    Close=[J||J<-Neighbours,maps:get(type,J)=:=guard,maps:get(id,J)=/=Id,
        yonder_animal:alive(J),distance(From,yonder_animal:position(J))<0.04],
    case Close of []->Goal;_->
        {X,Y}=From,
        {DX,DY}=lists:foldl(fun(J,{SX,SY})->
            {JX,JY}=yonder_animal:position(J),D=math:sqrt(distance(From,{JX,JY})),
            {UX,UY}=case D<0.0001 of
                true->case Id<maps:get(id,J) of true->{1.0,0.0};false->{-1.0,0.0} end;
                false->{(X-JX)/D,(Y-JY)/D} end,
            {SX+UX*(0.25-D),SY+UY*(0.25-D)}
        end,{0.0,0.0},Close),
        case DX*DX+DY*DY<0.000001 of true->Goal;false->{X+DX,Y+DY} end
    end.

distance({X,Y},{A,B})->(X-A)*(X-A)+(Y-B)*(Y-B).
