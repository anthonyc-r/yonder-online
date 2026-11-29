-module(yonder_terrain).
-export([new/2,install/4,get/2,get/3,heights/3,put/3,remove/2,has/2,keys/1,bytes/1,packed/1,habitat/3,habitat_page/3]).

%% Canonical packed pages replace one Erlang term per world corner. The map is
%% immutable: an economic plan can edit a preview without changing live terrain.
new(W,H)->#{terrain_pages=>#{},width=>W,height=>H,bytes=>0}.
install(#{terrain_pages:=Pages,bytes:=Bytes}=State,X,Y,#{snapshot:=Snapshot,overlays:=Overlay}=Chunk) ->
    Packed=packed(#{snapshot=>Snapshot,overlays=>Overlay}),
    Hs=maps:get(habitat_pages,State,#{}),
    State#{habitat_pages=>Hs#{{X,Y}=>maps:get(habitat,Chunk,<<0:2048>>)},terrain_pages=>Pages#{{X,Y}=>Packed},bytes=>Bytes+byte_size(Packed)+256-byte_size(maps:get({X,Y},Hs,<<>>))-byte_size(maps:get({X,Y},Pages,<<>>))}.
packed(#{snapshot:=Snapshot,overlays:=[]})->Snapshot;
packed(#{snapshot:=Snapshot,overlays:=Overlay})->
    Edits=maps:from_list([{I,B} || {I,_,B}<-Overlay]),
    iolist_to_binary([maps:get(I,Edits,binary:part(Snapshot,I*9,9)) || I<-lists:seq(0,byte_size(Snapshot) div 9-1)]).

get(XY,#{terrain_pages:=Pages,width:=W,height:=H}) ->
    {X,Y}=XY,{Cx,Cy,I}=yonder_ymap_stream:owner(W,H,X,Y),
    case maps:find({Cx,Cy},Pages) of
        error->throw({terrain_missing,{Cx,Cy}});
        {ok,Packed}-> <<Height:32/little-signed,M:8,Rock:32/little-signed>>=binary:part(Packed,I*9,9),
            {Height,yonder:material_from_id(M),Rock}
    end;
get(XY,Map)->maps:get(XY,Map).
get(XY,#{terrain_pages:=_}=State,_Default)->get(XY,State);
get(XY,Map,Default)->maps:get(XY,Map,Default).

%% Most height samples lie inside one page. Read the four elevations together
%% without four owner lookups or decoding unused material/rock fields. Seams
%% retain canonical ownership, including the extra corner at the world edge.
heights(X,Y,#{terrain_pages:=Pages,width:=W,height:=H}=State)
  when X>=0,Y>=0,X<W,Y<H,X rem 32<31,Y rem 32<31 ->
    Cx=X div 32,Cy=Y div 32,
    %% Interior samples do not need the general corner-owner/edge machinery.
    %% The final page retains its extra outside corner, including tiny maps.
    Cw=case Cx=:=(W-1) div 32 of true->W-Cx*32+1;false->32 end,
    case maps:find({Cx,Cy},Pages) of
        {ok,Packed}->Top=((Y rem 32)*Cw+X rem 32)*9,Bottom=Top+Cw*9,
            <<_:Top/binary,H00:32/little-signed,_:5/binary,H10:32/little-signed,_/binary>>=Packed,
            <<_:Bottom/binary,H01:32/little-signed,_:5/binary,H11:32/little-signed,_/binary>>=Packed,
            {H00,H10,H01,H11};
        error->corner_heights(X,Y,State)
    end;
heights(X,Y,#{terrain_pages:=Pages,width:=W,height:=H}=State)->
    {Cx,Cy,I}=yonder_ymap_stream:owner(W,H,X,Y),
    {Cw,Ch}=yonder_ymap_stream:extent(W,H,{Cx,Cy}),
    case X-Cx*32+1<Cw andalso Y-Cy*32+1<Ch of
        true->
            Packed=case maps:find({Cx,Cy},Pages) of
                {ok,B}->B;error->throw({terrain_missing,{Cx,Cy}}) end,
            Top=I*9,Bottom=(I+Cw)*9,
            <<_:Top/binary,H00:32/little-signed,_:5/binary,H10:32/little-signed,_/binary>>=Packed,
            <<_:Bottom/binary,H01:32/little-signed,_:5/binary,H11:32/little-signed,_/binary>>=Packed,
            {H00,H10,H01,H11};
        false->corner_heights(X,Y,State)
    end;
heights(X,Y,Map)->corner_heights(X,Y,Map).
corner_heights(X,Y,State)->
    {yonder_map:corner_height(get({X,Y},State)),yonder_map:corner_height(get({X+1,Y},State)),
     yonder_map:corner_height(get({X,Y+1},State)),yonder_map:corner_height(get({X+1,Y+1},State))}.

put({X,Y},Value,#{terrain_pages:=Pages,width:=W,height:=H}=State) ->
    {Cx,Cy,I}=yonder_ymap_stream:owner(W,H,X,Y),Packed=maps:get({Cx,Cy},Pages),
    {Height,Material,Rock}=Value,M=yonder:material_id(Material),Offset=I*9,
    <<Before:Offset/binary,_:9/binary,After/binary>>=Packed,
    State#{terrain_pages=>Pages#{{Cx,Cy}=><<Before/binary,Height:32/little-signed,M:8,Rock:32/little-signed,After/binary>>}};
put(XY,Value,Map)->Map#{XY=>Value}.
remove(#{terrain_pages:=Pages,bytes:=Bytes}=State,Keys)->
    Removed=lists:sum([byte_size(maps:get(K,Pages,<<>>))+byte_size(maps:get(K,maps:get(habitat_pages,State,#{}),<<>>)) || K<-Keys]),
    State#{habitat_pages=>maps:without(Keys,maps:get(habitat_pages,State,#{})),terrain_pages=>maps:without(Keys,Pages),bytes=>Bytes-Removed}.
has(#{terrain_pages:=Pages},Key)->maps:is_key(Key,Pages).
keys(#{terrain_pages:=Pages})->maps:keys(Pages).
bytes(#{bytes:=Bytes})->Bytes.

%% Fixed 32x32 pages: four two-bit classifications per byte, low bits first.
habitat_page(State,X,Y)->maps:get({X,Y},maps:get(habitat_pages,State,#{}),<<0:2048>>).
habitat(State,X,Y)->
    B=habitat_page(State,X div 32,Y div 32),I=(Y rem 32)*32+X rem 32,
    (binary:at(B,I div 4) bsr ((I rem 4)*2)) band 3.
