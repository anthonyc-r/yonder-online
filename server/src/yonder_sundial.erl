-module(yonder_sundial).
-export([actions/3,start/3,plan/5]).

%% A sundial is read on demand. It uses the same climate clock as the client,
%% including debug offsets, and introduces no timer beyond the action bar.
actions(W,P,T)->try current(W,P,T,erlang:system_time(millisecond)),
    [{1951,<<"Read sundial">>}]
    catch throw:{sundial,_}->[] end.

start(W,P,T)->try
    Now=erlang:system_time(millisecond),I=current(W,P,T,Now),
    _=reading(W,I,Now),{ok,signature(T,I)}
    catch throw:{sundial,E}->{error,E} end.

plan(W,P,T,Sig,Now)->try
    I=current(W,P,T,Now),
    ensure(signature(T,I)=:=Sig,<<"The sundial moved or changed">>),
    Text=reading(W,I,Now),Id=maps:get(id,I),
    Stored=maps:get(Id,maps:get(stored_items,W,#{}),maps:get(Id,maps:get(items,W))),
    %% read_ground locks the source without moving or rewriting it. Adding it
    %% to expected_ground alone would instead describe an item deletion.
    {ok,(yonder_economy:plan(P,P,[{log,Text}]))#{expansion=>true,now=>Now,
        read_ground=>[{Id,Stored}],text=>Text}}
    catch throw:{sundial,E}->{error,E} end.

current(W,P,{item,Id},Now)->
    ensure(not maps:get(pending_death,P,false) andalso not maps:get(awaiting_respawn,P,false) andalso
        not yonder_condition:is_dead(maps:get(condition,P,yonder_condition:new())),<<"You cannot read the sundial now">>),
    Old=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(is_map(Old),<<"That sundial is no longer there">>),
    ensure(maps:get(type,Old,none)=:=sundial andalso maps:get(ship_id,Old,0)=:=0,
        <<"Choose a placed sundial">>),
    ensure(yonder_context:item_in_reach(W,P,Old),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,Old),<<"You need a matching key">>),
    I=case yonder_item:advance(Old,Now) of
        {ok,Fresh}->Fresh;_->fail(<<"The sundial has decayed">>) end,
    ensure(maps:get(type,I,none)=:=sundial andalso yonder_item:damage(I)<100,
        <<"Choose an intact sundial">>),I;
current(_,_,_,_)->fail(<<"Choose a placed sundial">>).

signature(T,I)->{T,maps:get(type,I),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id,yaw],I)}.

reading(W,I,Now)->
    ensure(maps:get(mine_cell,I,0)=:=0,<<"The sundial needs sunlight above ground">>),
    X=maps:get(tile_x,I)+maps:get(ox,I,0.5),Y=maps:get(tile_y,I)+maps:get(oy,I,0.5),
    ensure(not roofed(W,X,Y),<<"The roof keeps sunlight off the sundial">>),
    C0=maps:get(climate,W,none),ensure(is_map(C0),<<"The sunlight cannot be read right now">>),
    C=yonder_climate:at(C0,Now),{climate,Clock}=yonder_climate:msg(C),
    Hour=24*maps:get(time_of_day_ms,Clock)/maps:get(day_length_ms,Clock),
    ensure(Hour>6.0 andalso Hour<18.0,<<"There is not enough sunlight to read the sundial">>),
    Elevation=yonder_map:height_at(maps:get(corners,W,#{}),X,Y,maps:get(width,W),maps:get(height,W)),
    Weather=yonder_climate:sample(C,X,Y,Elevation),
    ensure(maps:get(rain,Weather)+maps:get(snow,Weather)<0.55 andalso maps:get(fog,Weather)<0.55,
        <<"The weather obscures the sundial's shadow">>),
    iolist_to_binary(io_lib:format("The sundial's shadow suggests about ~2..0B:00.",[round(Hour)])).

roofed(W,X,Y)->
    %% Buildings are indexed in every chunk covered by their tiles. Inspect
    %% only the dial's chunk, never the full world's item map.
    Ids=maps:keys(maps:get({floor(X) div 32,floor(Y) div 32},maps:get(items_by_chunk,W,#{}),#{})),
    lists:any(fun(Id)->case maps:get(Id,maps:get(items,W,#{}),none) of
        #{roofs:=Roofs}=Building->case {maps:get(mine_cell,Building,0),maps:get({floor(X),floor(Y)},Roofs,none)} of
            {0,#{progress:=N}=Roof}->N>=maps:get(required,Roof,10) andalso maps:get(damage,Roof,0)<100;
            _->false end;
        _->false end end,Ids).

ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({sundial,E}).
