-module(yonder_rappel_path).
-export([trace/2,min_angle/0]).

%% The deployed polyline is authoritative and computed only when placing a
%% rope. XY uses tiles (4 m); Z includes the ordinary player body offset.
-define(LENGTH,20.0).
-define(STEP,0.25).
-define(LIP,3.0).
-define(SAMPLES,256).
-define(EPS,1.0e-8).
-define(CHORD_ERROR,0.004).

%% Rope support is useful on gentler ground than unaided climbing. Keep its
%% minimum independent of the walking/climbing locomotion thresholds.
min_angle()->
    case application:get_env(yonder,rappel_min_angle,15.0) of
        A when is_number(A),A>0,A<90->float(A);
        _->15.0
    end.

trace(W,{X,Y,_}=Start)->
    ensure(inside(W,X,Y),<<"Anchor the rope inside the map">>),
    ensure(dry(Start),<<"Anchor the rope above the water">>),
    Entry=grade(min_angle()),
    {_,_,G}=gradient(W,Start),
    Approach=case G>Entry+?EPS of
        true->[Start];
        false->lip(W,Start,Entry,1,G)
    end,
    Path=follow(W,lists:last(Approach),Entry,?LENGTH-path_length(Approach),
        ?SAMPLES-length(Approach),lists:reverse(Approach)),
    ensure(element(3,Start)-element(3,lists:last(Path))>=1.0,
        <<"Anchor the rope near a downhill slope with at least a metre of descent">>),
    Path.

%% A flat anchor can be slightly behind the lip. Search a fixed local stencil
%% nearest-first, then validate its short approach against the actual surface.
%% There is no world/map scan and no terrain work in the client renderer.
lip(_,_,Entry,Ring,Max) when Ring*?STEP>?LIP->
    case Max=<Entry+?EPS of
        true->fail(iolist_to_binary(io_lib:format(
            "This slope is too gentle (nearby slope up to ~B degrees); rope lines need a slope steeper than ~ts degrees",
            [round(math:atan(Max)*180/math:pi()),angle_text(min_angle())])));
        false->fail(<<"Anchor the rope above the downhill slope, within 3 metres of its upper edge">>)
    end;
lip(W,{X,Y,_}=Start,Entry,Ring,Max)->
    %% The outward nudge samples the far side of exact west/south cell seams,
    %% just as east/north samples do. Refine a newly found slope back to its lip
    %% before charging the approach budget, rather than overshooting the edge.
    R=Ring*?STEP/4+?EPS,
    Samples=[{N,P,G}||N<-lists:seq(0,31),A<-[N*math:pi()/16],
        Nx<-[X+R*math:cos(A)],Ny<-[Y+R*math:sin(A)],inside(W,Nx,Ny),
        P<-[point(W,Nx,Ny)],G<-[element(3,gradient(W,P))]],
    NextMax=lists:foldl(fun({_,_,G},Acc)->max(G,Acc) end,Max,Samples),
    {Gx,Gy,_}=gradient(W,Start),
    Candidates=lists:sort([{distance(Start,P),element(3,P),N,P}||{N,End,G}<-Samples,
        G>Entry+?EPS,dry(End),
        Gx*(element(1,End)-X)+Gy*(element(2,End)-Y)=< ?EPS,
        P<-[lip_edge(W,Start,End,Entry,Ring)],dry(P)]),
    case first_approach(W,Start,Candidates) of
        none->lip(W,Start,Entry,Ring+1,NextMax);
        Path->Path
    end.

lip_edge(W,{X,Y,_},End={Ex,Ey,_},Entry,Ring)->
    T=(Ring-1)/Ring,Before=point(W,X+(Ex-X)*T,Y+(Ey-Y)*T),
    case element(3,gradient(W,Before))>Entry+?EPS of
        true->End;
        false->
            {Px,Py,_}=slope_edge(W,Before,End,Entry,20),
            D=math:sqrt((Ex-X)*(Ex-X)+(Ey-Y)*(Ey-Y)),
            %% Stay a few microns inside the eligible face. Otherwise endpoint
            %% tolerances can finish the approach on the flat side of the seam.
            Nx=Px+(Ex-X)/D*0.000001,Ny=Py+(Ey-Y)/D*0.000001,
            case inside(W,Nx,Ny) of true->point(W,Nx,Ny);false->End end
    end.
slope_edge(_,_,After,_,0)->After;
slope_edge(W,{X,Y,_}=Before,{Nx,Ny,_}=After,Entry,N)->
    Mid=point(W,(X+Nx)/2,(Y+Ny)/2),
    case element(3,gradient(W,Mid))>Entry+?EPS of
        true->slope_edge(W,Before,Mid,Entry,N-1);
        false->slope_edge(W,Mid,After,Entry,N-1)
    end.

first_approach(_,_,[])->none;
first_approach(W,Start,[{_,_,_,End}|Rest])->
    case approach(W,Start,End,?LIP,?SAMPLES,[Start]) of
        none->first_approach(W,Start,Rest);
        Path->Path
    end.

approach(_,_,_,_,0,_)->none;
approach(W,{X,Y,_}=At,{Ex,Ey,_}=End,Left,N,Acc)->
    D=math:sqrt((Ex-X)*(Ex-X)+(Ey-Y)*(Ey-Y)),
    case D<?EPS of
        true->lists:reverse(Acc);
        false->
            Dir={(Ex-X)/D,(Ey-Y)/D},
            {_,_,G}=gradient(W,At),
            Step=min(D,?STEP/(4*math:sqrt(1+G*G))),
            case next(W,At,Dir,Step,Left) of
                stop->none;
                {B,Used}->approach(W,B,End,Left-Used,N-1,[B|Acc])
            end
    end.

follow(_,_,_,Left,_,Acc) when Left<0.000001->lists:reverse(Acc);
follow(_,_,_,_,0,Acc)->lists:reverse(Acc);
follow(W,At,Exit,Left,N,Acc)->
    {Gx,Gy,G}=gradient(W,At),
    case G<Exit of
        true->lists:reverse(Acc);
        false->
            Dir={-Gx/G,-Gy/G},
            Step=?STEP/(4*math:sqrt(1+G*G)),
            case next(W,At,Dir,Step,Left) of
                stop->lists:reverse(Acc);
                {B,Used}->follow(W,B,Exit,Left-Used,N-1,[B|Acc])
            end
    end.

%% Split at cell boundaries so a chord never cuts across a change of slope.
%% A tiny crossing offset selects the outgoing cell on both west/south and
%% east/north crossings, including flat land at the bottom of a cliff.
next(W,{X,Y,_}=A,{Dx,Dy},Step,Left)->
    Width=maps:get(width,W),Height=maps:get(height,W),
    case (X=< ?EPS andalso Dx<0) orelse (X>=Width-2*?EPS andalso Dx>0)
        orelse (Y=< ?EPS andalso Dy<0) orelse (Y>=Height-2*?EPS andalso Dy>0) of
        true->stop;
        false->
            D=min(Step,min(boundary(X,Dx),boundary(Y,Dy))),
            Nx=max(0.0,min(Width-?EPS,X+Dx*D)),
            Ny=max(0.0,min(Height-?EPS,Y+Dy*D)),
            refine(W,A,point(W,Nx,Ny),Left,18)
    end.

refine(_,_,_,_,0)->stop;
refine(W,{X,Y,Z}=A,{Nx,Ny,Nz}=B,Left,N)->
    Len=distance(A,B),
    Mid=point(W,(X+Nx)/2,(Y+Ny)/2),
    Error=abs(element(3,Mid)-(Z+Nz)/2),
    case Len<0.000001 of
        true->stop;
        false when Error>?CHORD_ERROR; Nz>Z+0.000001->
            refine(W,A,Mid,Left,N-1);
        false->
            End=case dry(B) of true->B;false->shore(W,A,B,24) end,
            Limited=case distance(A,End)>Left of
                true->limit(W,A,End,Left,24);
                false->End
            end,
            Used=distance(A,Limited),
            case Used<0.000001 of true->stop;false->{Limited,Used} end
    end.

%% Both clipping operations resample surface height: interpolating Z on a
%% curved face can put the endpoint underground and fail traversal validation.
shore(W,A,B,N)->bisect(W,A,B,fun(P)->dry(P) end,N).
limit(W,A,B,Left,N)->bisect(W,A,B,fun(P)->distance(A,P)=<Left end,N).
bisect(_,A,_,_,0)->A;
bisect(W,{X,Y,_}=A,{Nx,Ny,_}=B,Accept,N)->
    Mid=point(W,(X+Nx)/2,(Y+Ny)/2),
    case Accept(Mid) of
        true->bisect(W,Mid,B,Accept,N-1);
        false->bisect(W,A,Mid,Accept,N-1)
    end.

boundary(_,D) when abs(D)<?EPS->1.0e30;
boundary(X,D) when D>0->(math:floor(X)+1-X)/D+?EPS;
boundary(X,D)->(math:ceil(X)-1-X)/D+?EPS.

gradient(W,{X,Y,_})->
    {Tx,Ty}=yonder_map:tile_of(X,Y,maps:get(width,W),maps:get(height,W)),
    U=X-Tx,V=Y-Ty,{A,B,C,D}=yonder_terrain:heights(Tx,Ty,maps:get(corners,W)),
    Gx=((B-A)*(1-V)+(D-C)*V)*0.025,
    Gy=((C-A)*(1-U)+(D-B)*U)*0.025,
    {Gx,Gy,math:sqrt(Gx*Gx+Gy*Gy)}.
point(W,X,Y)->{X,Y,yonder_map:height_at(maps:get(corners,W),X,Y,
    maps:get(width,W),maps:get(height,W))+yonder_map:body_offset()}.
inside(W,X,Y)->X>=0 andalso Y>=0 andalso X<maps:get(width,W) andalso Y<maps:get(height,W).
dry({_,_,Z})->Z>=yonder_map:height_to_m(yonder_map:water_height())+yonder_map:body_offset().
grade(Angle)->math:tan(Angle*math:pi()/180).
angle_text(Angle) when Angle==round(Angle)->integer_to_list(round(Angle));
angle_text(Angle)->io_lib:format("~.1f",[Angle]).
distance({X,Y,Z},{Nx,Ny,Nz})->math:sqrt(16*((Nx-X)*(Nx-X)+(Ny-Y)*(Ny-Y))+(Nz-Z)*(Nz-Z)).
path_length([A,B|Rest])->distance(A,B)+path_length([B|Rest]);
path_length(_)->0.0.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
