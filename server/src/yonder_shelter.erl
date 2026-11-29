-module(yonder_shelter).
-export([covers/3]).

%% Free-standing foraged shelter. Coordinates and yaw match its render part;
%% callers pass nearby items, so coverage never scans the world's object map.
covers(#{type:=lean_to,tile_x:=TX,tile_y:=TY}=I,X,Y)->
    DX=(X-TX-maps:get(ox,I,0.5))*4,DY=(Y-TY-maps:get(oy,I,0.5))*4,
    A=maps:get(yaw,I,0.0),C=math:cos(A),S=math:sin(A),
    maps:get(mine_cell,I,0)=:=0 andalso maps:get(ship_id,I,0)=:=0 andalso
        yonder_item:damage(I)<100 andalso
        abs(C*DX-S*DY)=<1.45 andalso abs(S*DX+C*DY)=<1.25;
covers(_,_,_)->false.
