-module(yonder_rappel_path_tests).
-include_lib("eunit/include/eunit.hrl").

world(F)->world(16,16,F).
world(Width,Height,F)->#{width=>Width,height=>Height,corners=>maps:from_list(
    [{{X,Y},{round(F(X,Y)*10),grass,0}}||X<-lists:seq(0,Width),Y<-lists:seq(0,Height)])}.
point(W,X,Y)->{X,Y,yonder_map:height_at(maps:get(corners,W),X,Y,
    maps:get(width,W),maps:get(height,W))+yonder_map:body_offset()}.
trace(W,X,Y)->yonder_rappel_path:trace(W,point(W,X,Y)).
near(A,B)->?assert(abs(A-B)<0.00001).
pairs([A,B|Rest])->[{A,B}|pairs([B|Rest])];pairs(_)->[].
distance({X,Y,Z},{Nx,Ny,Nz})->math:sqrt(16*((Nx-X)*(Nx-X)+(Ny-Y)*(Ny-Y))+(Nz-Z)*(Nz-Z)).
length_m(Path)->lists:sum([distance(A,B)||{A,B}<-pairs(Path)]).

check_geometry(W,Path)->
    ?assert(length(Path)=<256),
    ?assert(length_m(Path)=<20.000001),
    ?assert(element(3,hd(Path))-element(3,lists:last(Path))>=1.0),
    lists:foreach(fun({{X,Y,Z}=A,{Nx,Ny,Nz}=B})->
        ?assert(distance(A,B)>0.0000009),
        ?assert(Nz=<Z+0.000001),
        lists:foreach(fun(T)->
            Sx=X+(Nx-X)*T,Sy=Y+(Ny-Y)*T,Sz=Z+(Nz-Z)*T,
            ?assert(Sx>=0 andalso Sy>=0 andalso Sx<maps:get(width,W) andalso Sy<maps:get(height,W)),
            ?assert(Sz>=0.05-0.000001),
            Ground=element(3,point(W,Sx,Sy)),
            ?assert(abs(Ground-Sz)<0.01)
        end,[0.0,0.1,0.25,0.5,0.75,0.9,1.0])
    end,pairs(Path)).

all_compass_directions_are_automatic_test()->
    lists:foreach(fun({Dx,Dy})->
        W=world(fun(X,Y)->100-8*(Dx*(X-8.5)+Dy*(Y-8.5)) end),
        Path=trace(W,8.5,8.5),check_geometry(W,Path),near(20,length_m(Path)),
        {Ex,Ey,_}=lists:last(Path),
        ?assert((Ex-8.5)*Dx+(Ey-8.5)*Dy>0),
        near(0,(Ex-8.5)*Dy-(Ey-8.5)*Dx)
    end,[{1,0},{-1,0},{0,1},{0,-1},{1,1},{1,-1},{-1,1},{-1,-1}]).

bilinear_gradient_turns_with_the_face_test()->
    W=world(fun(X,Y)->400-12*X-4*Y+0.8*X*Y end),
    Path=trace(W,3.25,4.25),check_geometry(W,Path),near(20,length_m(Path)),
    [A,B|_]=Path,[Z,Y|_]=lists:reverse(Path),
    {Ax,Ay,_}=A,{Bx,By,_}=B,{Yx,Yy,_}=Y,{Zx,Zy,_}=Z,
    First=math:atan2(By-Ay,Bx-Ax),Last=math:atan2(Zy-Yy,Zx-Yx),
    ?assert(abs(First-Last)>0.1),
    ?assertEqual(Path,trace(W,3.25,4.25)).

curved_surface_chords_remain_above_terrain_tolerance_test()->
    W=world(fun(X,Y)->1000-200*(X-8)*(Y-8) end),
    Path=trace(W,8.02,8.02),check_geometry(W,Path),near(20,length_m(Path)).

flat_anchor_reaches_the_lip_in_every_direction_test()->
    lists:foreach(fun({Dx,Dy})->
        W=world(fun(X,Y)->100-8*max(0,Dx*(X-8.5)+Dy*(Y-8.5)-0.5) end),
        Path=trace(W,8.5,8.5),check_geometry(W,Path),
        ?assert(element(3,lists:nth(2,Path))=<100.05),
        ?assert(element(3,lists:last(Path))<99.05)
    end,[{1,0},{-1,0},{0,1},{0,-1}]).

short_cliff_stops_when_walking_becomes_possible_test()->
    W=world(fun(X,_)->100-8*min(1,max(0,X-8)) end),
    Path=trace(W,8.5,8.5),check_geometry(W,Path),
    {X,_,Z}=lists:last(Path),near(9,X),near(92.05,Z),
    ?assert(length_m(Path)<4.5).

uphill_after_a_short_descent_does_not_reject_the_rope_test()->
    W=world(fun(X,_)->92+8*abs(X-9) end),
    Path=trace(W,8.5,8.5),check_geometry(W,Path),
    {X,_,_}=lists:last(Path),?assert(abs(9-X)<0.001),
    ?assert(length_m(Path)<4.5).

stops_at_map_boundary_and_water_test()->
    Edge=world(2,4,fun(X,_)->100-8*X end),
    EdgePath=trace(Edge,1.5,1.5),check_geometry(Edge,EdgePath),
    {EdgeX,_,_}=lists:last(EdgePath),?assert(EdgeX<2),?assert(EdgeX>1.99),
    Diagonal=world(2,4,fun(X,Y)->100-8*X-8*Y end),
    DiagonalPath=trace(Diagonal,1.5,1.5),check_geometry(Diagonal,DiagonalPath),
    {Dx,Dy,_}=lists:last(DiagonalPath),near(Dx,Dy),?assert(Dy<2.001),
    Water=world(fun(X,_)->72-8*X end),
    WetPath=trace(Water,8.5,8.5),check_geometry(Water,WetPath),
    {_,_,Z}=lists:last(WetPath),?assert(Z>=0.05),?assert(Z<0.050001).

no_cliff_or_unreachable_lip_is_rejected_test()->
    [?assertThrow({expansion,_},trace(W,8.5,8.5))||W<-[
        world(fun(_,_)->100 end),
        world(fun(X,_)->100-X end),
        world(fun(X,_)->100-8*max(0,X-10) end),
        world(fun(_,_)->-1 end)]],
    Tiny=world(fun(X,_)->100-8*min(1,max(0,X-8)) end),
    ?assertThrow({expansion,_},trace(Tiny,8.99,8.5)),
    ?assertThrow({expansion,_},yonder_rappel_path:trace(Tiny,{-1.0,8.5,100.05})).

gentler_thirty_two_and_twenty_degree_slopes_support_rope_test()->
    with_minimum(15.0,fun()->
        lists:foreach(fun(Degrees)->
            Grade=math:tan(Degrees*math:pi()/180),
            W=world(fun(X,_)->100-4*Grade*X end),
            Path=trace(W,8.5,8.5),check_geometry(W,Path),near(20,length_m(Path))
        end,[32,20])
    end).

gentle_slope_error_reports_nearby_grade_and_rope_minimum_test()->
    W=world(fun(X,_)->100-0.7*X end),
    with_minimum(15.0,fun()->
        Error=trace_error(W,8.5,8.5),
        ?assertNotEqual(nomatch,binary:match(Error,<<"too gentle">>)),
        ?assertNotEqual(nomatch,binary:match(Error,<<"up to 10 degrees">>)),
        ?assertNotEqual(nomatch,binary:match(Error,<<"steeper than 15 degrees">>))
    end),
    with_minimum(22.5,fun()->
        Error=trace_error(W,8.5,8.5),
        ?assertNotEqual(nomatch,binary:match(Error,<<"steeper than 22.5 degrees">>))
    end).

uphill_approach_error_identifies_anchor_side_instead_of_gentle_terrain_test()->
    W=world(fun(X,_)->case X=<9 of true->100+(X-9);false->100-8*(X-9) end end),
    Error=trace_error(W,8.5,8.5),
    ?assertNotEqual(nomatch,binary:match(Error,<<"above the downhill slope">>)),
    ?assertEqual(nomatch,binary:match(Error,<<"too gentle">>)).

lip_budget_is_symmetric_at_steep_cell_boundaries_test()->
    %% The lip is 2.793 m along the approach. Charging the next 0.25 m radial
    %% probe on the steep face instead used to reject only west/south routes.
    with_minimum(45.0,fun()->
        lists:foreach(fun({Dx,Dy})->
            W=world(fun(X,Y)->
                D=Dx*(X-8.5)+Dy*(Y-8.5),
                100-3.9*min(D,0.5)-8*max(0,D-0.5)
            end),
            Path=trace(W,8.5,8.5),check_geometry(W,Path),near(20,length_m(Path)),
            {Ex,Ey,_}=lists:last(Path),near(0,(Ex-8.5)*Dy-(Ey-8.5)*Dx)
        end,[{1,0},{-1,0},{0,1},{0,-1}])
    end).

locomotion_thresholds_do_not_change_rope_minimum_test()->
    Old=get({yonder_condition,config}),
    try
        put({yonder_condition,config},#{locomotion_walk_angle=>65.0,locomotion_exit_angle=>60.0}),
        W=world(fun(X,_)->100-6*X end),
        with_minimum(15.0,fun()->
            Path=trace(W,8.5,8.5),check_geometry(W,Path),
            put({yonder_condition,config},#{locomotion_walk_angle=>35.0,locomotion_exit_angle=>30.0}),
            ?assertEqual(Path,trace(W,8.5,8.5))
        end),
        with_minimum(65.0,fun()->?assertThrow({expansion,_},trace(W,8.5,8.5)) end)
    after
        case Old of undefined->erase({yonder_condition,config});_->put({yonder_condition,config},Old) end
    end.

rope_stops_at_its_own_gentle_threshold_test()->
    W=world(fun(X,_)->100-2*min(X,9)-0.7*max(0,X-9) end),
    Path=trace(W,8.5,8.5),check_geometry(W,Path),
    {Ex,_,_}=lists:last(Path),near(9,Ex).

invalid_rope_minimum_uses_default_test()->
    [with_minimum(Value,fun()->near(15.0,yonder_rappel_path:min_angle()) end)
        ||Value<-[0,-1,90,120,invalid]],
    with_minimum(25,fun()->near(25.0,yonder_rappel_path:min_angle()) end).

with_minimum(Value,Fun)->
    Old=application:get_env(yonder,rappel_min_angle),
    try application:set_env(yonder,rappel_min_angle,Value),Fun()
    after case Old of undefined->application:unset_env(yonder,rappel_min_angle);
        {ok,Previous}->application:set_env(yonder,rappel_min_angle,Previous) end end.

trace_error(W,X,Y)->
    try trace(W,X,Y) of _->error(expected_rope_rejection)
    catch throw:{expansion,Error}->Error end.
