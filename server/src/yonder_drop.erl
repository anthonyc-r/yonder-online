-module(yonder_drop).
-export([plan/6,plan/7]).

%% Compose all drops before storage admission. Each step sees prior tentative
%% terrain/container changes, while the final plan retains original revisions.
plan(W,P,Ids,Pose,Now,Alloc)->plan(W,P,Ids,Pose,Now,Alloc,normal).
plan(W,P,Ids,Pose,Now,Alloc,Mode) when Mode=:=normal;Mode=:=pile ->try
    ensure(is_list(Ids) andalso length(Ids)>0 andalso length(Ids)=<60,
        <<"Select between 1 and 60 items to drop together">>),
    ensure(length(Ids)=:=length(lists:usort(Ids)),<<"An item was selected more than once">>),
    [ensure(yonder_player:item_by_id(P,Id)=/=none,<<"A selected item is no longer in your inventory">>)||Id<-Ids],
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now},
    {_,Plan}=lists:foldl(fun(Id,{World,Acc})->
        Player=maps:get(player,Acc),{ok,Item}=yonder_player:item_by_id(Player,Id),
        ensure(not maps:is_key(garden_relocation,Item),<<"Use Replant lifted garden on a tile or edge">>),
        Step=case one(World,Player,Item,Pose,Now,Alloc,Mode) of {ok,S}->S;{error,E}->fail(E) end,
        Ground=maps:get(ground,Step,[]),
        Items=lists:foldl(fun({put,I},A)->A#{maps:get(id,I)=>I};({delete,I},A)->maps:remove(I,A) end,maps:get(items,World,#{}),Ground),
        Corners=lists:foldl(fun({XY,_,New},A)->yonder_terrain:put(XY,New,A) end,maps:get(corners,World,#{}),maps:get(terrain,Step,[])),
        {World#{items=>Items,corners=>Corners},merge(Acc,Step)}
    end,{W,Base},Ids),
    After=maps:get(player,Plan),
    Text=case maps:get(terrain,Plan) of
        []->iolist_to_binary(io_lib:format("You drop ~B selected items.",[length(Ids)]));
        _->iolist_to_binary(io_lib:format("You drop ~B selected items, raising the ground.",[length(Ids)]))
    end,
    {ok,Plan#{messages=>[{inventory,After},{log,Text}]}}
catch throw:{drop,E}->{error,E} end.

one(W,P,#{type:=water,id:=Id},_,_,_,_)->yonder_water:drain(W,P,{inv,Id});
%% Piles use the usual loose-item transfer, retaining the entire stack and ID.
%% Other selected items still follow their normal drop rules.
one(W,P,I,Pose,Now,Alloc,pile)->ground(W,P,I,Pose,Now,Alloc);
one(W,P,I,Pose,Now,Alloc,normal)->
    Fill=maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=0 andalso yonder_map:fillable(maps:get(type,I)),
    case Fill of
        true->
            {X,Y}=maps:get(drop_corner,W,yonder_map:nearest_corner(maps:get(x,P),maps:get(y,P),maps:get(width,W),maps:get(height,W))),
            Old=yonder_terrain:get({X,Y},maps:get(corners,W)),
            Units=yonder_map:fill_units(yonder_item:weight(I),yonder_map:corner_height(Old)),
            case Units of
                0->ground(W,P,I,Pose,Now,Alloc);
                _->Left=yonder_item:weight(I)-Units*yonder_map:dig_kg(),Id=maps:get(id,I),
                    After=case Left+1.0e-9<yonder_item:min_weight() of
                        true->{ok,_,N}=yonder_player:take_id(P,Id),N;
                        false->{ok,N}=yonder_player:replace_id(P,Id,I#{weight=>Left}),N end,
                    {_,_,Corners}=yonder_map:apply_fill(maps:get(corners,W),X,Y,maps:get(type,I),Units),
                    {ok,yonder_economy:terrain(yonder_economy:plan(P,After,[]),{X,Y},Old,yonder_terrain:get({X,Y},Corners))}
            end;
        false->ground(W,P,I,Pose,Now,Alloc)
    end.
ground(W,P,I,Pose,Now,Alloc)->
    case yonder_vessel:is_vessel(maps:get(type,I)) of
        true->yonder_vessel_actions:drop(W,P,maps:get(id,I),Pose,Alloc);
        false->case maps:get(ship_id,P,0) of
            Sid when Sid>0->yonder_vessel_deck:drop(W,P,I);
            _->Position=case maps:get(type,I) of
                handcart->{X0,Y0}=yonder_cart:pose(maps:get(x,P),maps:get(y,P),maps:get(yaw,P,0.0)),
                    {X,Y}=yonder_map:clamp_pos(X0,Y0,maps:get(width,W),maps:get(height,W)),
                    {floor(X),floor(Y),X-floor(X),Y-floor(Y)};
                _->Pose end,
                yonder_transfer:drop(P,maps:get(id,I),Position,Now)
        end
    end.

merge(A,B)->
    Expected=maps:merge(maps:from_list(maps:get(expected_ground,B,[])),maps:from_list(maps:get(expected_ground,A))),
    Ground=maps:merge(maps:from_list([{ground_id(G),G}||G<-maps:get(ground,A)]),
        maps:from_list([{ground_id(G),G}||G<-maps:get(ground,B,[])])),
    Terrain=lists:foldl(fun({XY,Old,New},Acc)->
        First=case maps:find(XY,Acc) of {ok,{Before,_}}->Before;error->Old end,
        Acc#{XY=>{First,New}}
    end,maps:from_list([{XY,{Old,New}}||{XY,Old,New}<-maps:get(terrain,A)]),maps:get(terrain,B,[])),
    Changes=maps:values(Ground),
    A#{player=>maps:get(player,B),expected_ground=>maps:to_list(Expected),ground=>Changes,
        terrain=>[{XY,Old,New}||{XY,{Old,New}}<-maps:to_list(Terrain)],
        events=>[{spawn,I}||{put,I}<-Changes]}.
ground_id({put,I})->maps:get(id,I);
ground_id({delete,Id})->Id.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({drop,E}).
