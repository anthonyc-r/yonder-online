-module(yonder_terrain).
-export([new/2,install/4,get/2,get/3,put/3,remove/2,has/2,keys/1,bytes/1,packed/1]).

%% Canonical packed pages replace one Erlang term per world corner. The map is
%% immutable: an economic plan can edit a preview without changing live terrain.
new(W,H)->#{terrain_pages=>#{},width=>W,height=>H,bytes=>0}.
install(#{terrain_pages:=Pages,bytes:=Bytes}=State,X,Y,#{snapshot:=Snapshot,overlays:=Overlay}) ->
    Packed=packed(#{snapshot=>Snapshot,overlays=>Overlay}),
    State#{terrain_pages=>Pages#{{X,Y}=>Packed},bytes=>Bytes+byte_size(Packed)-byte_size(maps:get({X,Y},Pages,<<>>))}.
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
put({X,Y},Value,#{terrain_pages:=Pages,width:=W,height:=H}=State) ->
    {Cx,Cy,I}=yonder_ymap_stream:owner(W,H,X,Y),Packed=maps:get({Cx,Cy},Pages),
    {Height,Material,Rock}=Value,M=yonder:material_id(Material),Offset=I*9,
    <<Before:Offset/binary,_:9/binary,After/binary>>=Packed,
    State#{terrain_pages=>Pages#{{Cx,Cy}=><<Before/binary,Height:32/little-signed,M:8,Rock:32/little-signed,After/binary>>}};
put(XY,Value,Map)->Map#{XY=>Value}.
remove(#{terrain_pages:=Pages,bytes:=Bytes}=State,Keys)->
    Removed=lists:sum([byte_size(maps:get(K,Pages,<<>>)) || K<-Keys]),
    State#{terrain_pages=>maps:without(Keys,Pages),bytes=>Bytes-Removed}.
has(#{terrain_pages:=Pages},Key)->maps:is_key(Key,Pages).
keys(#{terrain_pages:=Pages})->maps:keys(Pages).
bytes(#{bytes:=Bytes})->Bytes.
