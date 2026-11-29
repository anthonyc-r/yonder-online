-module(yonder_container_batch).
-export([plan/6,allowed/3]).

%% One selection is one atomic economy plan. Reuse the ordinary endpoint
%% rules against a tentative view, then retain only the final roots/events.
%% Nothing becomes visible (or is written) if any member cannot be moved.
plan(W,P,Source,Target,Ids,Now) ->
    try
        ensure(is_list(Ids) andalso length(Ids)>0 andalso length(Ids)=<60,
            <<"Transfer between 1 and 60 items at once">>),
        ensure(lists:all(fun(I)->is_integer(I) andalso I>0 end,Ids) andalso
            length(Ids)=:=length(lists:usort(Ids)),<<"Choose each item only once">>),
        ensure(Source=/=Target,<<"Choose a different destination">>),
        ensure(allowed(P,Source,Target),<<"Open that container first">>),
        Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now,moves=>[]},
        {_,Final}=lists:foldl(fun(Id,{View,Acc})->
            {TakenView,Taken}=case Source of
                0->{View,Acc};
                _->step(View,Acc,taken(take(View,maps:get(player,Acc),Source,Id,Now),Source,Id)) end,
            case Target of
                0->{TakenView,Taken};
                _->step(TakenView,Taken,store(TakenView,maps:get(player,Taken),Target,Id,Now)) end
        end,{W,Base},Ids),
        After=maps:get(player,Final),
        Text=iolist_to_binary(io_lib:format("You transfer ~B item~s.",
            [length(Ids),case Ids of [_]->"";_->"s" end])),
        {ok,Final#{messages=>[{inventory,After},{log,Text}]}}
    catch throw:{batch,E}->{error,E};throw:{expansion,E}->{error,E} end.

allowed(P,Source,Target)->
    (Source=:=0 orelse maps:get(open_container,P,none)=:=Source) andalso
    (Target=:=0 orelse maps:get(open_container,P,none)=:=Target orelse
        case yonder_player:item_by_id(P,Target) of
            {ok,C}->yonder_item:is_container(C);none->false end).

%% Some ordinary surface/ship helpers return economy plans rather than
%% transfer plans. Keep their physical taking visible to civic adjudication.
taken({ok,Plan},Source,Id)->{ok,Plan#{move=>maps:get(move,Plan,{move,Id,{container,Source},player})}};
taken(Error,_,_)->Error.

take(W,#{open_container:=Cid,open_pile:=_}=P,Cid,Id,_)->
    yonder_pile:take(W,P,Cid,Id);
take(W,#{open_container:=Cid,open_surface:={_,_,Cid}}=P,Cid,Id,Now)->
    yonder_surface_container:take(W,P,Cid,Id,Now);
take(W,P,Cid,Id,_)->
    case yonder_player:item_by_id(P,Cid) of
        {ok,_}->yonder_transfer:take_carried(P,Cid,Id);
        none->case yonder_vessel_cargo:find(W,Cid) of
            {ok,_}->yonder_vessel_cargo:take(W,P,Cid,Id);
            none->case maps:get(Cid,maps:get(items,W,#{}),none) of
                #{vessel:=_}=Ship->yonder_vessel_deck:take(W,P,Ship,Id);
                C when is_map(C)->yonder_transfer:take_stored(W,P,C,Id);
                _->{error,<<"Nothing there">>} end end
    end.
store(W,#{open_container:=Cid,open_pile:=_}=P,Cid,Id,Now)->
    yonder_pile:store(W,P,Cid,Id,Now);
store(W,P,Cid,Id,Now)->case yonder_surface_container:parent_id(P,Cid) of
    none->yonder_container:store(W,P,Cid,Id,Now);
    _->yonder_surface_container:store(W,P,Cid,Id,Now) end.

step(_,_,{error,E})->throw({batch,E});
step(W,Acc,{ok,Next})->
    Ground=maps:get(ground,Next,[]),
    %% Keep tentative spatial membership current so a sixty-item pile take
    %% uses indexed first-member lookups, without sixty world-wide scans.
    View=lists:foldl(fun view_change/2,W,Ground),
    Before=first(maps:get(expected_ground,Acc),maps:get(expected_ground,Next,[])),
    Reads=first(maps:get(read_ground,Acc,[]),maps:get(read_ground,Next,[])),
    Changes=last(maps:get(ground,Acc),Ground,fun({put,I})->maps:get(id,I);({delete,I})->I end),
    Events=last(maps:get(events,Acc),maps:get(events,Next,[]),fun
        ({container,Id,_})->{container,Id};({_,I})->{world,maps:get(id,I)} end),
    Moves=maps:get(moves,Acc)++case maps:find(move,Next) of {ok,M}->[M];error->[] end,
    {View,Acc#{player=>maps:get(player,Next),expected_ground=>Before,
        read_ground=>Reads,ground=>Changes,events=>Events,moves=>Moves,
        vessel_action=>maps:get(vessel_action,Acc,false) orelse maps:get(vessel_action,Next,false)}}.
view_change(Change,W)->
    {Id,New}=case Change of {put,I}->{maps:get(id,I),I};{delete,N}->{N,#{}} end,
    Items=maps:get(items,W,#{}),Stored=maps:get(stored_items,W,Items),
    %% Existing indexes describe durable roots, before live ship transforms.
    Old=maps:get(Id,Stored,maps:get(Id,Items,#{})),
    Update=fun(M)->case Change of {put,_}->M#{Id=>New};{delete,_}->maps:remove(Id,M) end end,
    View=W#{items=>Update(Items),stored_items=>Update(Stored)},
    WithPiles=case maps:find(pile_index,W) of
        {ok,Piles}->View#{pile_index=>yonder_pile_index:replace(Piles,Old,New)};error->View end,
    case maps:find(items_by_chunk,W) of
        {ok,Chunks}->WithPiles#{items_by_chunk=>chunk_change(chunk_change(Chunks,Old,remove),New,put)};
        error->WithPiles end.
chunk_change(Index,#{id:=Id}=I,Op)->
    lists:foldl(fun(K,Acc)->
        Cell=maps:get(K,Acc,#{}),
        Next=case Op of remove->maps:remove(Id,Cell);put->Cell#{Id=>true} end,
        case map_size(Next) of 0->maps:remove(K,Acc);_->Acc#{K=>Next} end
    end,Index,yonder_expansion_storage:chunks(I));
chunk_change(Index,_,_)->Index.
first(Old,New)->maps:to_list(maps:merge(maps:from_list(New),maps:from_list(Old))).
last(Old,New,Key)->
    M=maps:from_list([{Key(I),I}||I<-Old++New]),
    [I||{_,I}<-lists:sort(maps:to_list(M))].
ensure(true,_)->ok;
ensure(false,E)->throw({batch,E}).
