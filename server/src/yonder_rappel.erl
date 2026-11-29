-module(yonder_rappel).
-export([actions/3,plan/7,label/1,chance/1,in_reach/3,travel/4,step/4,
         valid_line/3,render/1,describe/1,length/1]).
-compile({no_auto_import,[length/1]}).

%% Positions use tile XY and metre Z, like ordinary locomotion. A kilogram of
%% rope makes one 20 m line; only a successful placement consumes it.
-define(LENGTH,20.0).
-define(SPEED,0.5).

label(1980)-><<"Establish rope line">>;
label(1984)-><<"Climb up">>;label(1985)-><<"Climb down">>;
label(1986)-><<"Recover rope">>.
chance(Skill)->min(95.0,50.0+max(0.0,Skill-1.0)*45.0/99.0).

actions(W,P,{tile,_,_}=T)->case yonder_player:selected_item(P) of
    {ok,#{type:=rope}}->case surface(P) andalso yonder_context:can_examine(W,P,T) of
        true->[{1980,label(1980)}];false->[] end;
    _->[] end;
actions(W,P,{item,Id})->case maps:get(Id,maps:get(items,W,#{}),none) of
    #{rappel:=#{path:=Path}}=I->case in_reach(W,P,I) of
        true->{At,_,Reach}=nearest(position(W,P),Path),Total=length(Path),
            [{A,label(A)}||{A,Available}<-[{1984,Reach=<2.5 andalso At>0.1},
                {1985,Reach=<2.5 andalso At<Total-0.1},
                {1986,recoverable(W,P,Path)}],Available];
        false->[] end;
    _->[] end;
actions(_,_,_)->[].

plan(W,P,1980,{tile,X,Y}=T,Now,Alloc,Roll)->try
    ensure(surface(P),<<"Set rappel lines on the surface">>),
    ensure(grounded(W,P),<<"Hold onto the ground before establishing the rope">>),
    ensure(yonder_context:can_examine(W,P,T),<<"Move within reach of the anchor tile">>),
    Rope=case yonder_player:selected_item(P) of
        {ok,#{type:=rope}=R}->R;_->fail(<<"Activate rope first">>) end,
    Used=yonder_expansion:consume(P,maps:get(id,Rope),1.0),
    %% Tile targeting has no sub-tile click position. Use the nearest point to
    %% the player, so a steep tile's centre does not put its anchor out of reach.
    Ax=max(X+0.000001,min(X+1-0.000001,maps:get(x,P))),
    Ay=max(Y+0.000001,min(Y+1-0.000001,maps:get(y,P))),
    Start=point(W,Ax,Ay),
    ensure(distance(position(W,P),Start)=<3.0,<<"Move within 3 metres of the anchor">>),
    Path=yonder_rappel_path:trace(W,Start),
    ensure(clear_route(W,P,Path),<<"The rappel line is blocked by terrain, a wall or tree">>),
    ensure(not lists:any(fun
        (#{rappel:=#{path:=[First|_]},tile_x:=X0,tile_y:=Y0})->
            (X0=:=X andalso Y0=:=Y) orelse distance(Start,First)<0.5;
        (_)->false end,maps:values(maps:get(items,W,#{}))),<<"A rappel line is already anchored here">>),
    Skills=maps:get(skills,P,#{}),Skill=maps:get(climbing,Skills,1.0),
    Success=case Roll of validate->true;success->true;fail->false;roll->rand:uniform()*100=<chance(Skill) end,
    Consumed=case Success of true->Used;false->yonder_expansion:damage_attempted_materials(P,Used) end,
    After=case Roll of validate->Consumed;_->yonder_mind:gain(Consumed#{skills=>Skills#{climbing=>yonder_craft:tick_skill(Skill)}}) end,
    Base=(yonder_economy:plan(P,After,[]))#{expansion=>true,now=>Now},
    {Plan,Text}=case Success of
        false->{Base,<<"You fail to secure the rappel line; the rope is damaged. Try again.">>};
        true->I=(maps:merge(yonder_item:new(Alloc(),rappel_line,maps:get(quality,Rope),1.0),
                maps:with([damage,decay_state,material],Rope)))#{
            fixed=>true,tile_x=>X,tile_y=>Y,ox=>Ax-X,oy=>Ay-Y,last_decay_ms=>Now,
            rappel=>#{path=>Path,length=>?LENGTH}},
            {Base#{expected_ground=>[{maps:get(id,I),absent}],ground=>[{put,I}],events=>[{spawn,I}]},
                <<"You secure a rope line downhill. Right-click the rope to climb up, climb down or recover it.">>}
    end,
    {ok,Plan#{messages=>[{inventory,After},{skills,After},{log,Text}]}}
    catch throw:{expansion,E}->{error,E} end;
plan(W,P,1986,{item,Id},Now,_Alloc,_Roll)->try
    I=case maps:get(Id,maps:get(items,W,#{}),none) of
        #{rappel:=#{path:=[_,_|_]}}=Line->Line;
        _->fail(<<"Choose a deployed rope line">>) end,
    Path=maps:get(path,maps:get(rappel,I)),
    ensure(grounded(W,P),<<"Get a firm footing before recovering the rope">>),
    ensure(recovery_in_reach(W,P,Path),<<"Move within reach of the rope">>),
    {_,Attachment,_}=recovery_point(W,P,Path),
    ensure(clear_route(W,P,distinct_points([position(W,P),Attachment])),<<"The route to the rope is blocked">>),
    Live=case yonder_item:settle(I,Now) of {ok,L}->L;_->fail(<<"The rope has decayed">>) end,
    Rope=(maps:without([rappel,fixed],yonder_item:strip_world(Live)))#{type=>rope},
    ensure(yonder_player:item_by_id(P,Id)=:=none,<<"Item identity conflict">>),
    After=yonder_player:add_item(P,Rope),
    {ok,(yonder_economy:plan(P,After,[{inventory,After},{log,<<"You recover the rope.">>}]))#{
        expansion=>true,now=>Now,expected_ground=>[{Id,I}],ground=>[{delete,Id}],events=>[{remove,I}]}}
    catch throw:{expansion,E}->{error,E} end;
plan(_,_,_,_,_,_,_)->{error,<<"Choose a tile to establish a rope line or an existing line to recover">>}.

%% Offer both directions from the middle of a line, with genuine 3D reach.
in_reach(W,P,#{rappel:=#{path:=Path}})->
    surface(P) andalso recovery_in_reach(W,P,Path);
in_reach(_,_,_)->false.
travel(W,P,A,{item,Id}) when A=:=1984;A=:=1985->try
    ensure(surface(P),<<"Climb a surface rappel line">>),
    ensure(not lists:member(yonder_locomotion:mode(P),[falling,diving]),<<"Get a firm grip before climbing the rope">>),
    I=maps:get(Id,maps:get(items,W,#{}),#{}),
    ensure(in_reach(W,P,I),<<"Move within reach of the rappel line">>),
    Path=maps:get(path,maps:get(rappel,I)),
    ensure(valid_line(W,P,#{id=>Id,line=>Path}),<<"The rappel line or terrain has changed">>),
    Here=position(W,P),{At,Closest,_}=nearest(Here,Path),
    Route0=case A of 1984->lists:reverse(prefix(Path,At));1985->suffix(Path,At) end,
    Route=distinct_points(case distance(Here,Closest)>0.01 of true->[Here|Route0];false->Route0 end),
    Len=length(Route),ensure(Len>0.1,<<"You are already at that end of the line">>),
    ensure(clear_route(W,P,Route),<<"The route to the rope is blocked">>),
    Keys=support_keys(lists:usort(route_cells(Route)++route_cells(Path))),
    {ok,#{id=>Id,line=>Path,path=>Route,length=>Len,duration=>ceil(Len/?SPEED*1000),
        stamina_scale=>case A of 1985->0.05;1984->0.25 end,
        support_keys=>Keys,support=>support(W,P,Keys)}}
    catch throw:{expansion,E}->{error,E} end;
travel(_,_,_,_)->{error,<<"Choose a rappel line">>}.

%% Called only by the server motion clock. Client movement cannot accelerate
%% the climb. The busy job owns traversal, so ordinary cancellation releases it.
step(W,P,Travel,ElapsedMs)->
    ensure(line_exists(W,Travel),<<"The rappel line is no longer safe to climb">>),
    Path=maps:get(path,Travel),At=min(maps:get(length,Travel),max(0.0,ElapsedMs/1000*?SPEED)),
    {X,Y,Z}=along(Path,At),Busy=maps:get(busy,P),
    Old=case maps:find(rappel_distance,Busy) of
        {ok,D}->D;error->element(1,nearest(position(W,P),Path)) end,
    Stamp=support(W,P,maps:get(support_keys,Travel)),
    Previous=maps:get(rappel_support,Busy,maps:get(support,Travel)),
    %% Unchanged local terrain/obstacles reuse the placement route. Edits only
    %% revalidate this active line; idle ropes have no simulation or timer.
    case Stamp=:=Previous of
        true->ok;
        false->ensure(valid_line(W,P,Travel),<<"The rappel line is no longer safe to climb">>),
            Remaining=distinct_points([position(W,P)|suffix(Path,max(0.0,min(Old,At)))]),
            ensure(clear_route(W,P,Remaining),<<"The route to the rope is blocked">>) end,
    %% Check just the swept section on ordinary ticks, including any approach.
    Swept=distinct_points([position(W,P)|prefix(suffix(Path,min(Old,At)),max(0.0,At-Old))]),
    ensure(clear_route(W,P,Swept),<<"The route to the rope is blocked">>),
    Seconds=max(0.0,At-Old)/?SPEED,
    Skill=maps:get(climbing,maps:get(skills,P,#{}),1.0),
    C=yonder_condition:consume_stamina(maps:get(condition,P),
        yonder_locomotion:drain(Skill)*maps:get(stamina_scale,Travel,0.25)*Seconds),
    Next=P#{x=>X,y=>Y,condition=>C,busy=>Busy#{rappel_distance=>At,rappel_support=>Stamp},
        climb_seconds=>maps:get(climb_seconds,P,0.0)+Seconds,
        locomotion=>#{mode=>climbing,z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0},locomotion_events=>[]},
    case At>=maps:get(length,Travel) andalso stable(W,Next) of
        true->Next#{locomotion=>(maps:get(locomotion,Next))#{mode=>walking}};
        false->Next end.

valid_line(W,P,#{id:=Id,line:=Path})->
    case maps:get(Id,maps:get(items,W,#{}),none) of
        #{rappel:=#{path:=Path}}=I->yonder_item:damage(I)<100 andalso
            lists:all(fun({X,Y,Z})->abs(element(3,point(W,X,Y))-Z)<0.15 end,Path) andalso clear_path(W,P,Path);
        _->false end.

line_exists(W,#{id:=Id,line:=Path})->case maps:get(Id,maps:get(items,W,#{}),none) of
    #{rappel:=#{path:=Path}}=I->yonder_item:damage(I)<100;
    _->false end.

render(#{rappel:=#{path:=[{X,Y,Z}|_]=Path}})->
    [{rappel_line,(Ax-X)*4,Az-Z+0.04,(Ay-Y)*4,1.0,Az-Bz,
        math:sqrt((Bx-Ax)*(Bx-Ax)+(By-Ay)*(By-Ay))*4,math:atan2(Ax-Bx,Ay-By),0.78,0.64,0.40}
        ||{{Ax,Ay,Az},{Bx,By,Bz}}<-pairs(Path)].
describe(#{rappel:=_})-><<" A 20 metre rope, deployed downhill until gentle ground or its full length. Right-click near the rope to Climb up, Climb down or Recover rope while holding your footing.">>;
describe(_)->[].

surface(P)->maps:get(mine_cell,P,0)=:=0 andalso maps:get(ship_id,P,0)=:=0.
position(W,P)->{maps:get(x,P),maps:get(y,P),yonder_player:z(P,maps:get(corners,W),maps:get(width,W),maps:get(height,W))}.
point(W,X,Y)->
    ensure(X>=0 andalso Y>=0 andalso X<maps:get(width,W) andalso Y<maps:get(height,W),<<"The rope would leave the map">>),
    {X,Y,yonder_map:height_at(maps:get(corners,W),X,Y,maps:get(width,W),maps:get(height,W))+yonder_map:body_offset()}.
clear_path(W,P,Path)->
    Edges=edge_keys(route_cells(Path)),
    Walls=maps:merge(maps:merge(maps:with(Edges,maps:get(walls,W,#{})),
        maps:with(Edges,maps:get(expansion_walls,W,#{}))),
        yonder_lock:denied_edges(maps:with(Edges,doors(W)),P)),
    lists:all(fun({{X,Y,_},{Nx,Ny,_}})->
        Wall=yonder_collision:move(Walls,{X,Y},{Nx,Ny}),
        {Cx,Cy}=yonder_collision:trees(maps:get(tree_at,W,#{}),maps:get(trees,W,#{}),{X,Y},Wall),
        abs(Cx-Nx)+abs(Cy-Ny)<0.00001 end,pairs(Path)).

recoverable(W,P,Path)->grounded(W,P) andalso recovery_in_reach(W,P,Path).
recovery_in_reach(W,P,Path)->element(3,recovery_point(W,P,Path))=<2.5.
%% Terrain edits invalidate climbing, but must not strand the rope forever
%% underground. Its fixed anchor XY remains recoverable at today's surface.
recovery_point(W,P,[{X,Y,_}|_]=Path)->
    Here=position(W,P),Nearest={_,_,D}=nearest(Here,Path),Anchor=point(W,X,Y),
    case distance(Here,Anchor)<D of
        true->{0.0,Anchor,distance(Here,Anchor)};false->Nearest end.
%% Ground contact permits establishing or recovering a rope on a climbing
%% slope without pretending the slope is safe for ordinary walking.
grounded(W,P)->
    case surface(P) andalso not lists:member(yonder_locomotion:mode(P),[falling,diving]) of
        false->false;
        true->S=yonder_locomotion:sample(maps:get(corners,W),maps:get(x,P),maps:get(y,P),maps:get(width,W),maps:get(height,W)),
            Z=maps:get(z,S),
            Z>=yonder_map:body_offset() andalso abs(element(3,position(W,P))-Z)=<0.2
    end.
stable(W,P)->
    Mode=yonder_locomotion:mode(P),
    case surface(P) andalso not lists:member(Mode,[falling,diving]) of
        false->false;
        true->S=yonder_locomotion:sample(maps:get(corners,W),maps:get(x,P),maps:get(y,P),maps:get(width,W),maps:get(height,W)),
            Grade=math:sqrt(math:pow(maps:get(gx,S),2)+math:pow(maps:get(gy,S),2)),
            Threshold=yonder_locomotion:cfg(case Mode of climbing->exit_angle;_->walk_angle end),
            maps:get(z,S)>=yonder_map:body_offset() andalso
                math:atan(Grade)*180/math:pi()<Threshold andalso
                abs(element(3,position(W,P))-maps:get(z,S))=<0.2 end.

%% Dependencies cover only cells touched by the rope and its attachment route.
%% Lookups do not fold all terrain, items, players or door locks each tick.
route_cells(Path)->lists:usort([{floor(X),floor(Y)}||{X,Y,_}<-sample_route(Path)]).
edge_keys(Cells)->lists:usort(lists:append([
    [{v,X,Y},{v,X+1,Y},{h,X,Y},{h,X,Y+1},
     {v,X,Y-1},{v,X,Y+1},{v,X+1,Y-1},{v,X+1,Y+1},
     {h,X-1,Y},{h,X+1,Y},{h,X-1,Y+1},{h,X+1,Y+1}]||{X,Y}<-Cells])).
doors(W)->case maps:find(locked_doors,W) of
    {ok,D}->D;error->yonder_lock:door_locks(maps:get(items,W,#{})) end.
support_keys(Cells)->
    {Cells,edge_keys(Cells),lists:usort([{X+Dx,Y+Dy}||{X,Y}<-Cells,Dx<-[-1,0,1],Dy<-[-1,0,1]])}.
support(W,P,{Cells,Edges,TreeCells})->
    Corners=maps:get(corners,W),
    Trees=maps:get(trees,W,#{}),At=maps:get(tree_at,W,#{}),
    {[{C,yonder_terrain:heights(X,Y,Corners)}||{X,Y}=C<-Cells],
     maps:with(Edges,maps:get(walls,W,#{})),maps:with(Edges,maps:get(expansion_walls,W,#{})),
     yonder_lock:denied_edges(maps:with(Edges,doors(W)),P),
     [{C,maps:get(Id,Trees,none)}||C<-TreeCells,{ok,Id}<-[maps:find(C,At)]]}.
%% The approach can be longer than an authored rope segment and cross several
%% terrain cells. Sample it as well as the remaining line: checking endpoints
%% alone can cut through a ridge or jump over a newly placed tree.
clear_route(W,P,Path)->
    Samples=sample_route(Path),
    lists:all(fun({X,Y,Z})->Z+0.01>=element(3,point(W,X,Y)) end,Samples)
        andalso clear_path(W,P,Samples).
sample_route([A,B|Rest])->
    Steps=max(1,ceil(distance(A,B)/0.1)),
    [lerp(A,B,N/Steps)||N<-lists:seq(0,Steps-1)]++sample_route([B|Rest]);
sample_route(Path)->Path.
pairs([A,B|Rest])->[{A,B}|pairs([B|Rest])];pairs(_)->[].
distinct_points([A,B|Rest])->case distance(A,B)<0.000001 of
    true->distinct_points([A|Rest]);false->[A|distinct_points([B|Rest])] end;
distinct_points(Path)->Path.
distance({X,Y,Z},{Nx,Ny,Nz})->math:sqrt(16*((Nx-X)*(Nx-X)+(Ny-Y)*(Ny-Y))+(Nz-Z)*(Nz-Z)).
length(Path)->lists:sum([distance(A,B)||{A,B}<-pairs(Path)]).
lerp({X,Y,Z},{Nx,Ny,Nz},T)->{X+(Nx-X)*T,Y+(Ny-Y)*T,Z+(Nz-Z)*T}.
along([A,B|Rest],D)->L=distance(A,B),case D=<L of true->lerp(A,B,D/L);false->along([B|Rest],D-L) end;
along([A],_)->A.
prefix([A,B|Rest],D)->L=distance(A,B),case D<L of true->[A,lerp(A,B,D/L)];false->[A|prefix([B|Rest],D-L)] end;
prefix([A],_)->[A].
suffix([A,B|Rest],D)->L=distance(A,B),case D<L of true->[lerp(A,B,D/L),B|Rest];false->suffix([B|Rest],D-L) end;
suffix([A],_)->[A].
nearest(P,[A|_]=Path)->
    {Best,_}=lists:foldl(fun({V={X,Y,Z},N={Nx,Ny,Nz}},{Current,At})->
        {Px,Py,Pz}=P,L=distance(V,N),
        T=max(0.0,min(1.0,(16*((Px-X)*(Nx-X)+(Py-Y)*(Ny-Y))+(Pz-Z)*(Nz-Z))/(L*L))),
        Q=lerp(V,N,T),D=distance(P,Q),
        {case D<element(3,Current) of true->{At+L*T,Q,D};false->Current end,At+L}
    end,{{0.0,A,distance(P,A)},0.0},pairs(Path)),Best.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
