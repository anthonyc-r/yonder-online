-module(yonder_quarry).
-export([check/3,plan/5,footprint/3,lower/1,protect/3,material/1]).

%% The physical quarry prototype uses the existing rock item and corner units.
%% No independent inventory or tool write may escape the returned terrain plan.
check(W,P,T)->case prepare(W,P,T) of {ok,_}->ok;Error->Error end.
plan(W,P,T,Now,Allocate)->
    case prepare(W,P,T) of
        {error,_}=Error->Error;
        {ok,#{corner:=XY,before:=Before,after_corner:=After,tool:=Tool}=Q}->
            Skills=maps:get(skills,P),Skill=maps:get(mining,Skills,1.0),
            Quality=yonder_craft:roll_quality(Skill,yonder_craft:effective_ql(Tool)),
            Type=material(element(2,Before)),
            PX=maps:get(x,P),PY=maps:get(y,P),
            Material=yonder_mining:locate((yonder_item:new(Allocate(),Type,Quality,20.0))#{
                tile_x=>floor(PX),tile_y=>floor(PY),ox=>PX-floor(PX),oy=>PY-floor(PY)},P),
            {ok,Wear,P2}=yonder_player:apply_damage_id(P,maps:get(id,Tool),0.5),
            Next=P2#{skills=>Skills#{mining=>yonder_craft:tick_skill(Skill)}},
            Text=iolist_to_binary(["You quarry 20 kg of ",yonder:item_name(Type)," onto the ground at your feet. ",Wear]),
            Plan=yonder_economy:terrain(yonder_economy:plan(P,Next,
                [{inventory,Next},{skills,Next},{log,Text}]),XY,Before,After),
            {ok,Plan#{ground=>[{put,Material}],expected_ground=>[{maps:get(id,Material),absent}],
                events=>[{spawn,Material}],quarry=>maps:without([tool],Q),settled_at=>Now}}
    end.

prepare(W,P,{tile,X,Y}) when is_integer(X),is_integer(Y)->
    try
        ensure(maps:get(mine_cell,P,0)=:=0,<<"Quarry on the surface">>),
        Tool=case yonder_player:selected_item(P) of
            {ok,#{type:=T}=I} when T=:=pickaxe;T=:=metal_pickaxe->I;
            _->fail(<<"Activate a pickaxe first">>) end,
        ensure(yonder_item:damage(Tool)<100,<<"The pickaxe has broken">>),
        Width=maps:get(width,W),Height=maps:get(height,W),
        ensure(yonder_map:tile_in_map(X,Y,Width,Height),<<"World boundary">>),
        ensure(yonder_map:tile_reach(maps:get(x,P),maps:get(y,P),X,Y,Width,Height),<<"Too far to quarry">>),
        XY=yonder_map:tile_nearest_corner(maps:get(x,P),maps:get(y,P),X,Y),
        Before=yonder_terrain:get(XY,maps:get(corners,W)),
        After=case lower(Before) of {ok,V}->V;{error,E}->fail(E) end,
        Tiles=footprint(XY,Width,Height),
        maps:foreach(fun(_,I)->protect(I,Tiles,element(3,After)) end,maps:get(items,W,#{})),
        {ok,#{corner=>XY,tiles=>Tiles,before=>Before,after_corner=>After,tool=>Tool}}
    catch throw:{quarry,Reason}->{error,Reason} end;
prepare(_,_,_)->{error,<<"Choose an exposed rock tile">>}.

%% Choose the nearest corner once; never skip a blocked corner for another.
%% Lower both exposed surface and bedrock by one existing 10 cm step.
lower({H,M,H}) when is_integer(H),H>0,(M=:=rock orelse M=:=limestone_outcrop orelse M=:=slate_outcrop) ->
    Next=H-yonder_map:height_step(),
    case Next>=yonder_map:water_height() of
        true->{ok,{Next,M,Next}};
        false->{error,<<"You have reached water level">>} end;
lower({H,M,H}) when H=<0,(M=:=rock orelse M=:=limestone_outcrop orelse M=:=slate_outcrop)->{error,<<"You have reached water level">>};
lower(_)->{error,<<"Remove the soil above the rock first">>}.

footprint({X,Y},Width,Height)->
    [{Tx,Ty}||Tx<-[X-1,X],Ty<-[Y-1,Y],Tx>=0,Ty>=0,Tx<Width,Ty<Height].
protect(#{tiles:=Occupied},Tiles,_)->
    ensure(not lists:any(fun(T)->lists:member(T,Occupied) end,Tiles),<<"A building protects this ground">>);
protect(#{type:=mine_section,tile_x:=X,tile_y:=Y,mining:=M},Tiles,Rock)->
    case lists:member({X,Y},Tiles) of
        false->ok;
        true->
            ensure(not maps:get(entrance,M,false),<<"A mine opening protects this ground">>),
            Ceiling=maps:get(floor,M)+max(0,maps:get(rise,M,0))+4,
            ensure(yonder_map:height_to_m(Rock)>=Ceiling,<<"Not enough rock above the mine ceiling">>)
    end;
protect(_,_,_)->ok.
ensure(true,_)->ok;
ensure(false,E)->fail(E).
fail(E)->throw({quarry,E}).

material(rock)->rock;
material(limestone_outcrop)->limestone;
material(slate_outcrop)->slate.
