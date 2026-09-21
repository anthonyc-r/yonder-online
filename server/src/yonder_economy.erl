-module(yonder_economy).
-export([plan/3, terrain/4, unearth/4, place_wall/3, bury/4, apply_player/2]).

%% Outcomes, time and any allocated IDs are supplied before storage admission.
%% Retrying a transaction reuses this value; it never rolls quality or decay.
plan(Before, After0, Messages) ->
    After=After0#{equipment=>yonder_equipment:normalize(After0)},
    #{before=>Before,player=>After,messages=>Messages,expected_ground=>[],
      ground=>[],events=>[],terrain=>[],buried=>[],bury=>[],walls=>[],trees=>[]}.

place_wall(Before, After, {Edge,Type,Quality}) ->
    Text = iolist_to_binary(io_lib:format("You place a wooden wall, QL ~.1f",[Quality])),
    (plan(Before,After,[{inventory,After},{log,Text}]))#{walls=>[{Edge,Type,Quality}]}.

%% The ground precondition is the unmodified stored source. Decay is settled
%% before admission and becomes durable with the move, never as an early write.
bury(Before, After, Old, Settled) ->
    Id = maps:get(id,Old),
    (plan(Before,After,[]))#{expected_ground=>[{Id,Old}],ground=>[{delete,Id}],
        events=>[{remove,Old}],bury=>[Settled]}.

terrain(Plan, XY, Before, After) ->
    Plan#{terrain=>[{XY,Before,After}|maps:get(terrain,Plan)]}.

unearth(Plan, none, _, _) -> {ok,Plan};
unearth(Plan, Old, Now, SkeletonId) ->
    case yonder_item:settle(Old,Now) of
        {ok,Item} ->
            X = maps:get(tile_x,Old), Y = maps:get(tile_y,Old),
            case yonder_item:damage(Item) < 50 of
                true -> uncover(Plan,Old,[at(Item,X,Y)],<<"You unearth a corpse.">>);
                false ->
                    Contents = yonder_item:contents(Item),
                    %% Refuse a large spill before retaining or writing it.
                    case bounded_length(Contents,60) of
                        false -> {error,<<"Too many buried items to uncover at once">>};
                        true ->
                            Skeleton = yonder_item:make_skeleton(SkeletonId,Now),
                            uncover(Plan,Old,[at(Skeleton,X,Y)|[at(I,X,Y) || I<-Contents]],
                                <<"You unearth a skeleton.">>)
                    end
            end;
        _ -> {ok,Plan#{buried=>[Old]}}
    end.

uncover(Plan,Old,Ground,Text) ->
    {ok,Plan#{buried=>[Old],expected_ground=>[{maps:get(id,I),absent} || I<-Ground],
        ground=>[{put,I} || I<-Ground],events=>[{spawn,I} || I<-Ground],
        messages=>maps:get(messages,Plan)++[{log,Text}]}}.
at(Item,X,Y) -> (yonder_item:strip_world(Item))#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
bounded_length([],_) -> true;
bounded_length([_|_],0) -> false;
bounded_length([_|Rest],N) -> bounded_length(Rest,N-1).

apply_player(Current,#{before:=Before,player:=After}) ->
    Identity = [id,entity_id,username,session],
    Fields = [inventory,selected,selected_water,skills,equipment]++yonder_strength:fields(),
    case maps:with(Identity,Current) =:= maps:with(Identity,Before) of
        false -> {error,stale_player};
        true ->
            case maps:with(Fields,Current) =:= maps:with(Fields,Before) of
                false -> {error,revision_conflict};
                true -> {ok,maps:merge(Current,maps:with(Fields,After))}
            end
    end.
