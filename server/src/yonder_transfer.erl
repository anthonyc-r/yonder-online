-module(yonder_transfer).
-export([drop/3, take_ground/3, take_carried/3, take_stored/4, apply_player/2]).

%% Pure gameplay transitions. Callers settle decay first. Plans contain no
%% writes, sends, timers or new identities; their effects run only after commit.
drop(Player,Id,{Tx,Ty,Ox,Oy}) ->
    case yonder_player:take_id(Player,Id) of
        {error,Reason} -> {error,Reason};
        {ok,Taken,After} ->
            case maps:is_key(garden_relocation,Taken) of
                true -> {error,<<"Use Replant lifted garden on a tile or edge">>};
                false ->
            Placed = case maps:get(type,Taken) of
                standing_mirror -> Taken#{mirror_yaw=>math:atan2(-(maps:get(x,Player)-(Tx+Ox)),-(maps:get(y,Player)-(Ty+Oy)))};
                _ -> Taken end,
            Ground = yonder_mining:locate(Placed#{tile_x=>Tx,tile_y=>Ty,ox=>Ox,oy=>Oy},Player),
            Text = iolist_to_binary(io_lib:format("You drop a ~s, QL ~.1f",
                [yonder_item:display_name(Taken),maps:get(quality,Taken)])),
            plan(Player,After,[{Id,absent}],[{put,Ground}],
                [{spawn,Ground}],Text,{move,Id,player,ground})
            end
    end.

take_ground(_,_,#{type:=water}) -> {error,<<"Water must stay in a container">>};
take_ground(_,_,#{vessel:=_}) -> {error,<<"That boat is too heavy to take">>};
take_ground(_,_,#{fixed:=true}) -> {error,<<"This structure cannot be taken">>};
take_ground(_,_,#{type:=felled_tree}) -> {error,<<"That is too large to take">>};
take_ground(World,Player,Item) ->
    case yonder_context:item_in_reach(World,Player,Item) of
        false -> {error,<<"Too far away">>};
        true ->
            Id = maps:get(id,Item), Taken = possession(yonder_item:strip_world(Item)),
            case yonder_player:item_by_id(Player,Id) of
                {ok,_} -> {error,<<"Item identity conflict">>};
                none -> plan(Player,yonder_player:add_item(Player,Taken),[{Id,Item}],
                    [{delete,Id}],[{remove,Item}],take_log(Taken),{move,Id,ground,player})
            end
    end.

take_carried(Player,Cid,Id) ->
    case yonder_player:item_by_id(Player,Cid) of
        none -> {error,<<"Nothing there">>};
        {ok,C} ->
            case take_content(Player,C,Id) of
                {error,_}=Error -> Error;
                {ok,Taken,C1} ->
                    {ok,P1} = yonder_player:replace_id(Player,Cid,C1),
                    plan(Player,yonder_player:add_item(P1,Taken),[],[],
                        [{container,Cid,C1}],take_log(Taken),{move,Id,{container,Cid},player})
            end
    end.

take_stored(World,Player,C,Id) ->
    case yonder_context:item_in_reach(World,Player,C) of
        false -> {error,<<"Too far away">>};
        true ->
            case take_content(Player,C,Id) of
                {error,_}=Error -> Error;
                {ok,Taken,C1} ->
                    Cid = maps:get(id,C),
                    plan(Player,yonder_player:add_item(Player,possession(Taken)),[{Cid,C}],
                        [{put,C1}],[{container,Cid,C1}],take_log(Taken),
                        {move,Id,{container,Cid},player})
            end
    end.

take_content(Player,C,Id) ->
    case yonder_lock:allowed(Player,C) of
        false->{error,<<"You need a matching key">>};
        true->take_authorized_content(Player,C,Id) end.
take_authorized_content(Player,C,Id) ->
    case yonder_item:content_by_id(C,Id) of
        {ok,#{type:=water}} -> {error,<<"Water must stay in a container">>};
        _ -> take_solid_content(Player,C,Id)
    end.
take_solid_content(Player,C,Id) ->
    case yonder_player:item_by_id(Player,Id) of
        {ok,_} -> {error,<<"Item identity conflict">>};
        none -> case yonder_item:take_content(C,Id) of
            none -> {error,<<"Nothing there">>};
            {ok,Taken,C1} -> {ok,yonder_item:strip_world(Taken),C1}
        end
    end.
plan(Before,After0,Expected,Ground,Events,Text,Move) ->
    After=After0#{equipment=>yonder_equipment:normalize(After0)},
    {ok,#{before=>Before,player=>After,expected_ground=>Expected,ground=>Ground,
          events=>Events,messages=>[{inventory,After},{log,Text}],move=>Move}}.
apply_player(Current,#{before:=Before,player:=After}) ->
    %% Motion/condition can advance while PostgreSQL commits. Never restore
    %% those fields from the tentative inventory plan or from an old session.
    Identity = [id,entity_id,username,session],
    case maps:with(Identity,Current) =:= maps:with(Identity,Before) of
        true ->
            case maps:with([inventory,selected,skills],Current) =:=
                    maps:with([inventory,selected,skills],Before) of
                true -> {ok,Current#{inventory=>maps:get(inventory,After),selected=>maps:get(selected,After),equipment=>maps:get(equipment,After)}};
                false -> {error,revision_conflict}
            end;
        false -> {error,stale_player}
    end.
take_log(Taken) ->
    iolist_to_binary(io_lib:format("You take a ~s.",[yonder_item:display_name(Taken)])).

%% A physical taking is adjudicated against the old beneficiary in the same
%% transaction. Once stolen, coins are spendable property of their possessor.
possession(#{type:=silver_coin}=I)->I#{fund=>normal,beneficiary=>0,kingdom=>0};
possession(I)->I.
