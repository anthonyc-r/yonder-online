-module(yonder_rappel_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
id(N)->yonder_identity:entity(item,N).
rope(N,Kg)->yonder_item:new(id(N),rope,80.0,Kg).
player()->(yonder_player:new(<<"rope climber">>,{31.5,31.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>[rope(1,2.5),rope(3,1.0)],selected=>0}.
world(Dx,Dy)->#{width=>64,height=>64,walls=>#{},items=>#{},trees=>#{},tree_at=>#{},
    corners=>maps:from_list([{{X,Y},{round(1000-80*(Dx*(X-31.5)+Dy*(Y-31.5))),grass,0}}
        ||X<-lists:seq(0,64),Y<-lists:seq(0,64)])}.
place(W,P,A,Roll)->yonder_expansion:plan(W,P,A,{tile,31,31},now_ms(),fun()->id(2) end,Roll).
line(W)->{ok,Plan}=place(W,player(),1980,success),[{put,I}]=maps:get(ground,Plan),I.
bending_world()->(world(1,0))#{corners=>maps:from_list([{{X,Y},
    {round(case X=<32 of true->1000-80*(X-31.5);false->960-10*(X-32) end),grass,0}}
    ||X<-lists:seq(0,64),Y<-lists:seq(0,64)])}.
with_line(W,I)->W#{items=>#{maps:get(id,I)=>I}}.
at(P,{X,Y,Z})->P#{x=>X,y=>Y,locomotion=>#{mode=>climbing,z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0}}.
pos(P)->{maps:get(x,P),maps:get(y,P),maps:get(z,maps:get(locomotion,P))}.
path(I)->maps:get(path,maps:get(rappel,I)).
near(A,B)->?assert(abs(A-B)<0.00001).
same_pos({X,Y,Z},{Nx,Ny,Nz})->near(X,Nx),near(Y,Ny),near(Z,Nz).
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
standing(P,Point)->Q=at(P,Point),Q#{locomotion=>(maps:get(locomotion,Q))#{mode=>walking}}.
on_surface(W,X,Y)->at(player(),{X,Y,yonder_map:height_at(maps:get(corners,W),X,Y,
    maps:get(width,W),maps:get(height,W))+yonder_map:body_offset()}).
recover(W,P,I)->yonder_expansion:plan(W,P,1986,{item,maps:get(id,I)},now_ms(),fun()->id(4) end,success).
legacy_line(W)->
    I=line(W),Run=(20.0-math:sqrt(20.0))/math:sqrt(17.0),
    Points=[{31.5,31.5,100.05},{32.0,31.5,96.05},{32+Run,31.5,96.05-Run}],
    I#{rappel=>#{path=>Points,direction=>1,length=>20.0}}.

automatic_placement_uses_normal_timer_and_twenty_metre_lines_test()->
    P=player(),T={tile,31,31},
    near(50.0,yonder_rappel:chance(1.0)),near(95.0,yonder_rappel:chance(100.0)),
    lists:foreach(fun({Dx,Dy})->
        W=world(Dx,Dy),A=1980,
        ?assertEqual(10000,yonder_context:duration_ms(A,P)),
        ?assertEqual(0,yonder_expansion:group(A)),
        ?assertEqual(<<"Establish rope line">>,yonder_expansion:label(A)),
        ?assertEqual([{A,<<"Establish rope line">>}],yonder_rappel:actions(W,P,T)),
        ?assert(lists:keymember(A,1,yonder_expansion:actions(W,P,T))),
        ?assertEqual([],yonder_rappel:actions(W,P#{selected=>none},T)),
        ?assertEqual(ok,yonder_expansion:check(W,P,A,T)),
        {ok,Plan}=place(W,P,A,success),[{put,I}]=maps:get(ground,Plan),
        ?assertEqual(rappel_line,maps:get(type,I)),?assert(maps:get(fixed,I)),
        ?assertEqual(539,yonder:item_type_id(rappel_line)),
        [{X,Y,Z}|_]=Points=path(I),{Ex,Ey,Ez}=lists:last(Points),
        same_pos({31.5,31.5,100.05},{X,Y,Z}),near(20.0,yonder_rappel:length(Points)),
        ?assert(Z>Ez),near(0.0,(Ex-X)*Dy-(Ey-Y)*Dx),
        ?assert((Ex-X)*Dx+(Ey-Y)*Dy>0),
        %% Unit rope extends along client +Z; WorldView applies -Yaw about Y.
        Parts=yonder_rappel:render(I),
        lists:foreach(fun({{Start,End},{rappel_line,Ox,Oy,Oz,1.0,Drop,Run,Yaw,_,_,_}})->
            Origin={X+Ox/4,Y+Oz/4,Z+Oy-0.04},same_pos(Start,Origin),
            {Sx,Sy,Sz}=Origin,
            same_pos(End,{Sx-Run*math:sin(Yaw)/4,Sy-Run*math:cos(Yaw)/4,Sz-Drop})
        end,lists:zip(lists:zip(lists:sublist(Points,length(Points)-1),tl(Points)),Parts))
    end,[{0,1},{1,0},{0,-1},{-1,0},{1,1},{1,-1},{-1,1},{-1,-1}]).

placement_near_tile_edge_anchors_within_reach_instead_of_at_hidden_centre_test()->
    W=world(math:sqrt(3)/2,0),P=on_surface(W,31.95,31.5),
    Centre=pos(on_surface(W,31.5,31.5)),
    %% On a sixty-degree face, the tile centre can be more than three metres
    %% away even though the selected ground is directly beneath the player.
    ?assert(yonder_rappel:length([pos(P),Centre])>3.0),
    {ok,Plan}=place(W,P,1980,success),[{put,I}]=maps:get(ground,Plan),
    same_pos(pos(P),hd(path(I))),near(0.95,maps:get(ox,I)),near(0.5,maps:get(oy,I)),
    ?assertEqual(31,maps:get(tile_x,I)),?assertEqual(31,maps:get(tile_y,I)).

adjacent_tile_uses_nearest_reachable_anchor_and_keeps_distance_limit_test()->
    W=world(1,0),
    lists:foreach(fun({Px,Py,Ax,Ay})->
        P=on_surface(W,Px,Py),{ok,Plan}=place(W,P,1980,success),
        [{put,I}]=maps:get(ground,Plan),Start={X,Y,Z}=hd(path(I)),
        ?assert(X>31.0 andalso X<32.0),?assert(Y>31.0 andalso Y<32.0),
        near(Ax,X),near(Ay,Y),near(X-31,maps:get(ox,I)),near(Y-31,maps:get(oy,I)),
        near(element(3,pos(on_surface(W,X,Y))),Z),
        ?assert(yonder_rappel:length([pos(P),Start])=<3.0)
    end,[{30.95,31.5,31.000001,31.5},{32.05,31.5,31.999999,31.5},
         {31.5,30.95,31.5,31.000001},{31.5,32.05,31.5,31.999999}]),
    Far=on_surface(W,30.5,31.5),
    ?assert(yonder_context:can_examine(W,Far,{tile,31,31})),
    ?assert(yonder_rappel:length([pos(Far),pos(on_surface(W,31.000001,31.5))])>3.0),
    ?assertMatch({error,_},place(W,Far,1980,success)).

placement_rejects_second_anchor_anywhere_in_same_tile_test()->
    W0=world(1,0),P=on_surface(W0,31.1,31.5),
    {ok,Plan}=place(W0,P,1980,success),[{put,I}]=maps:get(ground,Plan),
    Other=on_surface(W0,31.8,31.5),
    ?assert(yonder_rappel:length([pos(P),pos(Other)])>0.5),
    ?assertMatch({error,_},place(with_line(W0,I),Other,1980,success)).

placement_supports_downhill_walking_slopes_above_rope_minimum_test()->
    %% This 26.6-degree face is ordinary walking terrain but useful for a rope.
    W=world(0.25,0),P=player(),
    {ok,Plan}=place(W,P,1980,success),[{put,I}]=maps:get(ground,Plan),
    near(20.0,yonder_rappel:length(path(I))),
    ?assertEqual(walking,yonder_locomotion:mode(P)),
    ?assertEqual(45.0,yonder_locomotion:cfg(walk_angle)),
    ?assertEqual(40.0,yonder_locomotion:cfg(exit_angle)),
    %% An eleven-degree hillside is still below the independent rope minimum.
    ?assertMatch({error,_},place(world(0.1,0),P,1980,success)).

offset_anchor_renders_along_its_route_and_recovers_from_either_end_test()->
    W0=world(0.25,0),P=standing(player(),pos(on_surface(W0,31.75,31.6))),
    {ok,Placed}=place(W0,P,1980,success),[{put,I}]=maps:get(ground,Placed),
    X=maps:get(tile_x,I)+maps:get(ox,I),Y=maps:get(tile_y,I)+maps:get(oy,I),
    BaseZ=yonder_map:height_at(maps:get(corners,W0),X,Y,64,64),
    Segments=lists:zip(lists:sublist(path(I),length(path(I))-1),tl(path(I))),
    lists:foreach(fun({{{Ax,Ay,Az},{Bx,By,Bz}},
        {rappel_line,Ox,Oy,Oz,1.0,Drop,Run,Yaw,_,_,_}})->
        near(Ax,X+Ox/4),near(Ay,Y+Oz/4),
        near(Az-yonder_map:body_offset()+0.04,BaseZ+Oy),
        same_pos({Bx,By,Bz},{Ax-Run*math:sin(Yaw)/4,Ay-Run*math:cos(Yaw)/4,Az-Drop})
    end,lists:zip(Segments,yonder_rappel:render(I))),
    W=with_line(W0,I),
    lists:foreach(fun(End)->
        Here=standing(maps:get(player,Placed),End),
        ?assert(lists:keymember(1986,1,yonder_rappel:actions(W,Here,{item,maps:get(id,I)}))),
        {ok,Recovered}=recover(W,Here,I),
        near(mass(Here)+1.0,mass(maps:get(player,Recovered))),
        ?assertEqual([{delete,maps:get(id,I)}],maps:get(ground,Recovered))
    end,[hd(path(I)),lists:last(path(I))]).

placement_while_climbing_requires_ground_contact_not_walkable_slope_test()->
    W=world(1,0),P=on_surface(W,31.5,31.5),
    S=yonder_locomotion:sample(maps:get(corners,W),31.5,31.5,64,64),
    ?assert(math:atan(abs(maps:get(gx,S)))*180/math:pi()>yonder_locomotion:cfg(walk_angle)),
    ?assertEqual(climbing,yonder_locomotion:mode(P)),
    {ok,Plan}=place(W,P,1980,success),
    [{put,I}]=maps:get(ground,Plan),same_pos(pos(P),hd(path(I))),
    near(mass(P)-1.0,mass(maps:get(player,Plan))),
    L=maps:get(locomotion,P),
    lists:foreach(fun(Bad)->
        ?assertEqual({error,<<"Hold onto the ground before establishing the rope">>},
            place(W,Bad,1980,success))
    end,[P#{locomotion=>L#{mode=>falling}},P#{locomotion=>L#{mode=>diving}},
        P#{locomotion=>L#{z=>maps:get(z,L)+0.3}}]).

placement_consumption_failure_and_validation_test()->
    W=world(1,0),P=player(),
    {ok,Plan}=place(W,P,1980,success),After=maps:get(player,Plan),
    near(mass(P)-1.0,mass(After)),
    {ok,Rope}=yonder_player:item_by_id(After,id(1)),near(1.5,yonder_item:weight(Rope)),
    {ok,Spare}=yonder_player:item_by_id(After,id(3)),near(0.0,exact_damage(Spare)),
    ?assert(maps:get(climbing,maps:get(skills,After))>1.0),
    {ok,Failed}=place(W,P,1980,fail),Retry=maps:get(player,Failed),
    ?assertEqual([],maps:get(ground,Failed)),near(mass(P),mass(Retry)),
    {ok,Damaged}=yonder_player:item_by_id(Retry,id(1)),?assert(exact_damage(Damaged)>0),
    {ok,Unused}=yonder_player:item_by_id(Retry,id(3)),near(0.0,exact_damage(Unused)),
    ?assertMatch({ok,_},place(W,Retry,1980,success)),
    {error,Missing}=place(W,P#{inventory=>[rope(1,0.5)]},1980,success),
    ?assertNotEqual(nomatch,binary:match(Missing,<<"rope">>)),
    ?assertNotEqual(nomatch,binary:match(Missing,<<"1.000 kg">>)),
    ?assertMatch({error,_},place(W,P#{selected=>none},1980,success)),
    ?assertMatch({error,_},place(W,P#{mine_cell=>1},1980,success)),
    ?assertMatch({error,_},place(W,P#{ship_id=>1},1980,success)),
    ?assertMatch({error,_},place(world(0,0),P,1980,success)),
    ?assertMatch({error,_},place(W,P,1981,success)),
    ?assertMatch({error,_},place(W,P,1982,success)),
    ?assertMatch({error,_},place(W,P,1983,success)),
    ?assertMatch({error,_},place(W,P#{x=>28.5},1980,success)),
    I=line(W),?assertMatch({error,_},place(with_line(W,I),P,1980,success)).

lower_end_and_middle_have_three_dimensional_reach_test()->
    W0=world(1,0),I=line(W0),W=with_line(W0,I),T={item,id(2)},
    P=player(),Top=at(P,hd(path(I))),Bottom=at(P,lists:last(path(I))),
    ?assert(maps:get(x,Bottom)-maps:get(x,Top)>2.0),
    ?assert(yonder_context:can_examine(W,Bottom,T)),
    ?assertEqual([{1984,<<"Climb up">>},{1986,<<"Recover rope">>}],yonder_rappel:actions(W,Bottom,T)),
    ?assertEqual([{1985,<<"Climb down">>},{1986,<<"Recover rope">>}],yonder_rappel:actions(W,Top,T)),
    ?assertMatch({ok,_},yonder_rappel:travel(W,Bottom,1984,T)),
    Middle=at(P,lists:nth(40,path(I))),
    ?assertEqual([1984,1985,1986],[A||{A,_}<-yonder_rappel:actions(W,Middle,T)]),
    {X,Y,Z}=pos(Bottom),Above=at(P,{X,Y,Z+10.0}),
    ?assertNot(yonder_rappel:in_reach(W,Above,I)),
    ?assertMatch({error,_},yonder_rappel:travel(W,Above,1984,T)),
    Falling=Bottom#{locomotion=>(maps:get(locomotion,Bottom))#{mode=>falling}},
    ?assertMatch({error,_},yonder_rappel:travel(W,Falling,1984,T)),
    ?assertMatch({error,_},yonder_rappel:travel(W,Top,1984,T)),
    ?assertMatch({error,_},yonder_rappel:travel(W,Bottom,1985,T)).

travel_tracks_polyline_both_directions_and_charges_only_new_distance_test()->
    W0=world(1,0),I=line(W0),W=with_line(W0,I),T={item,id(2)},
    lists:foreach(fun({A,Start,End,Stamina})->
        P=at(player(),Start),{ok,Travel}=yonder_rappel:travel(W,P,A,T),
        near(20.0,maps:get(length,Travel)),?assert(abs(maps:get(duration,Travel)-40000)=<1),
        Begin=P#{busy=>#{}},Half=yonder_rappel:step(W,Begin,Travel,20000),
        near(10.0,yonder_rappel:length([Start,pos(Half)])),
        near(20.0,maps:get(climb_seconds,Half)),
        ?assertEqual(climbing,yonder_locomotion:mode(Half)),
        Again=yonder_rappel:step(W,Half,Travel,20000),
        ?assertEqual(maps:get(condition,Half),maps:get(condition,Again)),
        near(maps:get(climb_seconds,Half),maps:get(climb_seconds,Again)),
        %% Completion may clear transient busy metadata, but must not charge
        %% the distance already covered by the motion clock a second time.
        Finish=yonder_rappel:step(W,Half#{busy=>#{}},Travel,40000),
        same_pos(End,pos(Finish)),near(40.0,maps:get(climb_seconds,Finish)),
        near(Stamina,maps:get(stamina,maps:get(condition,Finish)))
    end,[{1985,hd(path(I)),lists:last(path(I)),98.0},{1984,lists:last(path(I)),hd(path(I)),90.0}]).

travel_from_exact_polyline_vertex_has_no_duplicate_segments_test()->
    W0=world(1,0),I=line(W0),W=with_line(W0,I),P=at(player(),lists:nth(6,path(I))),
    lists:foreach(fun(A)->
        {ok,Travel}=yonder_rappel:travel(W,P,A,{item,id(2)}),
        Points=maps:get(path,Travel),
        ?assertEqual(length(Points),length(lists:usort(Points))),
        End=yonder_rappel:step(W,P#{busy=>#{}},Travel,maps:get(duration,Travel)),
        same_pos(lists:last(Points),pos(End))
    end,[1984,1985]).

travel_stops_on_walkable_ground_and_can_return_to_anchor_test()->
    W0=bending_world(),
    I=line(W0),W=with_line(W0,I),P=at(player(),hd(path(I))),
    {ok,Travel}=yonder_rappel:travel(W,P,1985,{item,id(2)}),
    %% The first half-tile drops four metres. The rope ends where the face
    %% becomes walkable, instead of spending the remaining rope across it.
    ?assert(maps:get(length,Travel)>4.0),?assert(maps:get(length,Travel)<6.0),
    Moved=yonder_rappel:step(W,P#{busy=>#{}},Travel,maps:get(duration,Travel)),
    same_pos(lists:last(path(I)),pos(Moved)),
    ?assertEqual(walking,yonder_locomotion:mode(Moved)),
    {X,Y,Z}=pos(Moved),
    ?assert(X>=32.0),?assert(X=<32.125),near(31.5,Y),
    near(yonder_map:height_at(maps:get(corners,W),X,Y,64,64)+yonder_map:body_offset(),Z),
    {ok,Up}=yonder_rappel:travel(W,Moved,1984,{item,id(2)}),
    Returned=yonder_rappel:step(W,Moved#{busy=>#{}},Up,maps:get(duration,Up)),
    same_pos(hd(path(I)),pos(Returned)).

obstacles_and_changed_terrain_invalidate_placement_and_travel_test()->
    W0=world(1,0),P=player(),I=line(W0),W=with_line(W0,I),
    Wall=W0#{walls=>#{{v,32,31}=>#{}}},
    Tree=W0#{tree_at=>#{{32,31}=>7},trees=>#{7=>#{tile_x=>32,tile_y=>31,ox=>0.1,oy=>0.5,scale=>128}}},
    [?assertMatch({error,_},place(Blocked,P,1980,success))||Blocked<-[Wall,Tree]],
    Top=at(P,hd(path(I))),{ok,Travel}=yonder_rappel:travel(W,Top,1985,{item,id(2)}),
    Corners=maps:get(corners,W),{H,Type,Seed}=maps:get({32,31},Corners),
    Changed=W#{corners=>Corners#{{32,31}=>{H+100,Type,Seed}}},
    Broken=with_line(W,I#{damage=>100}),
    lists:foreach(fun(Bad)->
        ?assertNot(yonder_rappel:valid_line(Bad,Top,Travel)),
        ?assertMatch({error,_},yonder_rappel:travel(Bad,Top,1985,{item,id(2)})),
        ?assertThrow({expansion,_},yonder_rappel:step(Bad,Top#{busy=>#{}},Travel,1000))
    end,[with_line(Wall,I),with_line(Tree,I),Changed,Broken,W#{items=>#{}}]).

unrelated_terrain_and_obstacle_changes_do_not_interrupt_travel_test()->
    W0=world(1,0),I=line(W0),W=with_line(W0,I),P=at(player(),hd(path(I))),
    {ok,Travel}=yonder_rappel:travel(W,P,1985,{item,id(2)}),
    Corners=maps:get(corners,W),{H,Type,Seed}=maps:get({45,45},Corners),
    Elsewhere=W#{corners=>Corners#{{45,45}=>{H+100,Type,Seed}},
        walls=>#{{v,45,45}=>#{}},tree_at=>#{{45,45}=>7},
        trees=>#{7=>#{tile_x=>45,tile_y=>45,ox=>0.5,oy=>0.5,scale=>128}}},
    ?assert(yonder_rappel:valid_line(Elsewhere,P,Travel)),
    Before=P#{busy=>#{}},Expected=yonder_rappel:step(W,Before,Travel,10000),
    Actual=yonder_rappel:step(Elsewhere,Before,Travel,10000),
    same_pos(pos(Expected),pos(Actual)),
    ?assertEqual(maps:get(condition,Expected),maps:get(condition,Actual)).

approach_route_rechecks_new_walls_and_trees_test()->
    W0=world(1,0),I=line(W0),W=with_line(W0,I),T={item,id(2)},
    P=at(player(),{31.5,30.95,100.05}),
    {ok,Travel}=yonder_rappel:travel(W,P,1985,T),
    Wall=W#{walls=>#{{h,31,31}=>#{}}},
    %% The trunk is between the approach endpoints, outside the line itself.
    Tree=W#{tree_at=>#{{31,31}=>7},trees=>#{7=>#{tile_x=>31,tile_y=>31,
        ox=>0.5,oy=>0.18,scale=>128}}},
    lists:foreach(fun(Blocked)->
        ?assert(yonder_rappel:valid_line(Blocked,P,Travel)),
        ?assertMatch({error,_},yonder_rappel:travel(Blocked,P,1985,T)),
        ?assertThrow({expansion,_},yonder_rappel:step(Blocked,P#{busy=>#{}},Travel,2000))
    end,[Wall,Tree]),
    Safe=yonder_rappel:step(W,P#{busy=>#{}},Travel,2000),near(31.2,maps:get(y,Safe)),
    %% Completed approach sections need not stay open behind the climber.
    OnLine=yonder_rappel:step(W,P#{busy=>#{}},Travel,5000),
    ?assertMatch(#{x:=_},yonder_rappel:step(Wall,OnLine,Travel,6000)).

approach_route_cannot_cut_through_terrain_test()->
    W0=world(1,0),I=line(W0),W=with_line(W0,I),T={item,id(2)},
    %% A ridge at Y=31 rises above the chord from the player to the anchor,
    %% while opposite changes at Y=32 leave the rope at Y=31.5 untouched.
    Corners=maps:map(fun({_X,Y},{H,M,S})->
        {H+case Y of 31->10;32->-10;_->0 end,M,S} end,maps:get(corners,W)),
    Ridge=W#{corners=>Corners},P=at(player(),{31.5,30.95,101.0}),
    near(101.0,yonder_map:height_at(Corners,31.5,30.95,64,64)+yonder_map:body_offset()),
    {ok,Travel}=yonder_rappel:travel(W,P,1985,T),
    ?assert(yonder_rappel:valid_line(Ridge,P,Travel)),
    ?assertMatch({error,_},yonder_rappel:travel(Ridge,P,1985,T)),
    ?assertThrow({expansion,_},yonder_rappel:step(Ridge,P#{busy=>#{}},Travel,1000)).

recovery_returns_rope_without_restoring_quality_or_damage_test()->
    W0=bending_world(),P0=player(),
    Source=(rope(1,2.5))#{quality=>77.0,damage=>23,decay_state=>{23,23.25}},
    P=P0#{inventory=>[Source,rope(3,1.0)]},
    {ok,Placed}=place(W0,P,1980,success),[{put,I}]=maps:get(ground,Placed),
    near(77.0,maps:get(quality,I)),near(23.25,exact_damage(I)),
    Before=standing(maps:get(player,Placed),lists:last(path(I))),W=with_line(W0,I),
    ?assertEqual(5000,yonder_context:duration_ms(1986,Before)),
    ?assertEqual(0,yonder_expansion:group(1986)),
    ?assertEqual(<<"Recover rope">>,yonder_expansion:label(1986)),
    ?assert(lists:keymember(1986,1,yonder_rappel:actions(W,Before,{item,maps:get(id,I)}))),
    {ok,Recovered}=recover(W,Before,I),After=maps:get(player,Recovered),
    near(mass(Before)+1.0,mass(After)),near(mass(P),mass(After)),
    ?assertEqual([{delete,maps:get(id,I)}],maps:get(ground,Recovered)),
    ?assertEqual([{maps:get(id,I),I}],maps:get(expected_ground,Recovered)),
    Reused=[R||R<-maps:get(inventory,After),maps:get(quality,R)=:=77.0],
    near(2.5,lists:sum([yonder_item:weight(R)||R<-Reused])),
    lists:foreach(fun(R)->
        ?assertEqual(rope,maps:get(type,R)),near(23.25,exact_damage(R)),
        ?assertNot(maps:is_key(rappel,R)),?assertNot(maps:get(fixed,R,false))
    end,Reused).

recovery_requires_ground_contact_within_reach_of_the_line_test()->
    W0=bending_world(),I=legacy_line(W0),W=with_line(W0,I),P=player(),
    End=lists:last(path(I)),{Ex,Ey,Ez}=End,
    lists:foreach(fun(Bad)->
        ?assertMatch({error,_},recover(W,Bad,I)),
        ?assertNot(lists:keymember(1986,1,yonder_rappel:actions(W,Bad,{item,maps:get(id,I)})))
    end,[
        standing(P,{Ex,Ey+1.0,Ez}),
        %% Walking mode alone must not permit recovery above or below ground.
        standing(P,{Ex,Ey,Ez+0.3}),
        standing(P,{Ex,Ey,Ez-0.3}),
        (standing(P,End))#{locomotion=>#{mode=>falling,z=>Ez}},
        (standing(P,End))#{locomotion=>#{mode=>diving,z=>Ez}},
        (standing(P,End))#{mine_cell=>1},
        (standing(P,End))#{ship_id=>1}
    ]),
    ?assertMatch({ok,_},recover(W,standing(P,End),I)).

recovery_is_available_along_the_whole_rope_including_climbing_slopes_test()->
    lists:foreach(fun(Grade)->
        W0=world(Grade,0),I=line(W0),W=with_line(W0,I),Points=path(I),
        Middle=lists:nth(length(Points) div 2,Points),P=on_surface(W0,element(1,Middle),element(2,Middle)+0.1),
        ?assert(yonder_rappel:length([pos(P),hd(Points)])>2.5),
        ?assert(yonder_rappel:length([pos(P),lists:last(Points)])>2.5),
        ?assert(lists:keymember(1986,1,yonder_rappel:actions(W,P,{item,maps:get(id,I)}))),
        {ok,Recovered}=recover(W,P,I),
        ?assertEqual([{delete,maps:get(id,I)}],maps:get(ground,Recovered)),
        near(mass(P)+1.0,mass(maps:get(player,Recovered))),
        %% Recovery must validate the approach to the nearest segment too.
        {Px,_,Pz}=pos(P),BeyondWall=at(P,{Px,32.1,Pz}),
        Blocked=W#{walls=>#{{h,floor(Px),32}=>#{}}},
        ?assertMatch({ok,_},recover(W,BeyondWall,I)),
        ?assertMatch({error,_},recover(Blocked,BeyondWall,I))
    end,[0.25,1.0]).

completed_twenty_metre_descent_can_recover_on_a_climbing_slope_test()->
    %% Forty-three degrees retains climbing mode after rope travel, even
    %% though a walking player would not enter climbing until forty-five.
    W0=world(math:tan(43*math:pi()/180)/2,0),I=line(W0),W=with_line(W0,I),
    P=at(player(),hd(path(I))),T={item,maps:get(id,I)},
    {ok,Travel}=yonder_rappel:travel(W,P,1985,T),
    near(20.0,maps:get(length,Travel)),
    End=(yonder_rappel:step(W,P#{busy=>#{}},Travel,maps:get(duration,Travel)))#{busy=>none},
    ?assertEqual(climbing,yonder_locomotion:mode(End)),
    same_pos(lists:last(path(I)),pos(End)),
    ?assertEqual([{1984,<<"Climb up">>},{1986,<<"Recover rope">>}],yonder_rappel:actions(W,End,T)),
    {ok,Recovered}=recover(W,End,I),
    ?assertEqual([{delete,maps:get(id,I)}],maps:get(ground,Recovered)),
    near(mass(End)+1.0,mass(maps:get(player,Recovered))),
    ?assertEqual(climbing,yonder_locomotion:mode(maps:get(player,Recovered))),
    ?assertMatch({ok,_},recover(W,P,I)).

changed_terrain_allows_recovery_at_current_surface_anchor_test()->
    W0=bending_world(),I=line(W0),Corners0=maps:get(corners,W0),
    %% Flattening the anchor raises the visible attachment four metres above
    %% its original route. The obsolete line must be recoverable from here.
    Corners=lists:foldl(fun(Key,Acc)->Acc#{Key=>{1040,grass,0}} end,Corners0,
        [{31,31},{32,31},{31,32},{32,32}]),
    W=with_line(W0#{corners=>Corners},I),T={item,maps:get(id,I)},
    P=standing(player(),{31.5,31.5,104.05}),
    ?assert(yonder_context:can_examine(W,P,T)),
    ?assertEqual([{1986,<<"Recover rope">>}],yonder_rappel:actions(W,P,T)),
    ?assertMatch({error,_},yonder_rappel:travel(W,P,1985,T)),
    {ok,Recovered}=recover(W,P,I),
    ?assertEqual([{delete,maps:get(id,I)}],maps:get(ground,Recovered)),
    near(mass(P)+1.0,mass(maps:get(player,Recovered))).

persisted_cardinal_line_still_supports_travel_and_recovery_test()->
    W0=bending_world(),I=legacy_line(W0),
    #{item:=Payload}=binary_to_term(yonder_transfer_pg:item_payload(I),[safe]),
    Saved=Payload#{id=>maps:get(id,I)},
    ?assertEqual(1,maps:get(direction,maps:get(rappel,Saved))),
    ?assertEqual(path(I),path(Saved)),near(20.0,yonder_rappel:length(path(Saved))),
    W=with_line(W0,Saved),P=at(player(),hd(path(Saved))),
    {ok,Travel}=yonder_rappel:travel(W,P,1985,{item,maps:get(id,Saved)}),
    End=yonder_rappel:step(W,P#{busy=>#{}},Travel,maps:get(duration,Travel)),
    same_pos(lists:last(path(Saved)),pos(End)),
    ?assertEqual(walking,yonder_locomotion:mode(End)),
    ?assertMatch({ok,_},recover(W,End,Saved)).

rope_payload_footprint_and_segment_render_roundtrip_test()->
    W=world(1,0),I=line(W),
    ?assertEqual([{0,0},{1,0}],yonder_expansion_storage:chunks(I)),
    #{item:=Saved}=binary_to_term(yonder_transfer_pg:item_payload(I),[safe]),
    ?assertEqual(path(I),path(Saved)),
    ?assertEqual(yonder_expansion_storage:chunks(I),yonder_expansion_storage:chunks(Saved)),
    Parts=yonder_expansion:render(I,now_ms()),
    ?assertEqual(length(path(I))-1,length(Parts)),
    near(20.0,lists:sum([math:sqrt(Drop*Drop+Run*Run)||{rappel_line,_,_,_,1.0,Drop,Run,_,_,_,_}<-Parts])),
    ?assert(lists:all(fun({rappel_line,_,_,_,_,Drop,Run,Yaw,_,_,_})->
        Drop>0 andalso Run>0 andalso abs(Yaw+math:pi()/2)<0.00001 end,Parts)),
    ?assertNotEqual(nomatch,binary:match(yonder_rappel:describe(I),<<"20 metre">>)),
    ?assertMatch({error,_},yonder_transfer:take_ground(with_line(W,I),player(),I)).
