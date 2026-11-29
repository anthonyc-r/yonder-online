-module(yonder_thermal).
-export([context/5,context/6]).

%% The caller supplies only nearby chunk items. Heat never scans the world.
context(P,Climate,Items,Walls,Elevation)->context(P,Climate,Items,Walls,Elevation,erlang:system_time(millisecond)).
context(P,Climate,Items,Walls,Elevation,Now)->
    X=maps:get(x,P),Y=maps:get(y,P),Mine=maps:get(mine_cell,P,0),
    Roof=Mine=:=0 andalso lists:any(fun(I)->
        yonder_shelter:covers(I,X,Y) orelse
        case maps:get(mine_cell,I,0)=:=Mine andalso maps:get({floor(X),floor(Y)},maps:get(roofs,I,#{}),none) of
            #{progress:=N}=S->N>=maps:get(required,S,10) andalso maps:get(damage,S,0)<100;
            _->false end end,Items),
    Weather=case Mine of 0->yonder_climate:sample(Climate,X,Y,Elevation);_->#{rain=>0.0,snow=>0.0,wind=>0.0} end,
    Air0=yonder_climate:ambient_temperature(Climate,X,Y)-max(0.0,Elevation)*0.015,
    Air=case Mine of 0->max(0.0,Air0+case Roof of true->maps:get(wind,Weather)*2.4;false->0 end);
        _->yonder_mining_config:get(underground_ambient) end,
    Heat=lists:foldl(fun(I,Best)->
        case lists:member(maps:get(type,I,none),[campfire,furnace,brick_oven,stone_hearth]) andalso
             maps:get(lit,I,false) andalso maps:get(fuel_ms,I,0)>max(0,Now-maps:get(heat_tick,I,Now)) andalso maps:get(mine_cell,I,0)=:=Mine of
            false->Best;
            true->FX=maps:get(tile_x,I,0)+maps:get(ox,I,0.5),FY=maps:get(tile_y,I,0)+maps:get(oy,I,0.5),
                D=math:sqrt((FX-X)*(FX-X)+(FY-Y)*(FY-Y))*4,
                case D<8 andalso clear(Walls,{FX,FY},{X,Y}) of
                    true->max(Best,30.0*(1-D/8));false->Best end
        end end,0.0,Items++lists:flatmap(fun yonder_vessel_deck:heat_sources/1,Items)),
    #{ambient=>Air,insulation=>yonder_equipment:insulation(P),warmth=>Heat,
      water_temperature=>max(0.0,min(60.0,(case Mine of 0->Air0;_->Air end)-5.0)),
      rain=>case Roof of true->0.0;false->maps:get(rain,Weather) end,
      snow=>case Roof of true->0.0;false->maps:get(snow,Weather) end,sheltered=>Roof}.
clear(W,A,{X,Y}=B)->{NX,NY}=yonder_collision:move(W,A,B),abs(X-NX)+abs(Y-NY)<0.01.
