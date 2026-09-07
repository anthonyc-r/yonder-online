-module(yonder_burial_pg).
-export([request/7]).

%% Burial is a root-location transition. Unchanged contents remain cold. If
%% decay changes contents, every affected descendant must fit the transaction
%% budget and be present in the authorized cache; no storage walk occurs here.
request(W,G,Op,Hash,Plan,Rows,View) ->
    try
        Base = Plan#{buried=>[],bury=>[],ground=>[],expected_ground=>[]},
        {ok,{mutate,W,A,Op,G,Hash,BaseLocks,BaseWrites,Receipt}} =
            yonder_economy_pg:request(W,G,Op,Hash,Base,Rows,View),
        OldRoots = [{I,false} || {_,I}<-maps:get(expected_ground,Plan),I =/= absent]++
            [{I,true} || I<-maps:get(buried,Plan)],
        NewRoots = [{I,false} || {put,I}<-maps:get(ground,Plan)]++[{I,true} || I<-maps:get(bury,Plan)],
        {Old,New} = forests(OldRoots,NewRoots),
        Ids = lists:usort(maps:keys(Old)++maps:keys(New)),
        {Locks,Writes} = lists:foldl(fun(Id,{Ls,Ws}) ->
            Prev = maps:get(Id,Old,absent), Next = maps:get(Id,New,absent),
            R = source(Id,Prev,Rows),
            L = case Prev of absent -> {Id,0,0}; _ -> {Id,maps:get(revision,R),maps:get(owner_epoch,R)} end,
            Change = case Next of
                absent -> [{delete,Id}];
                {Item,Parent,Buried} ->
                    Row = locate(R,Item,Parent,Buried),
                    case Prev =:= Next of true -> []; false -> [{put,Row}] end
            end,
            {[L|Ls],Change++Ws}
        end,{BaseLocks,BaseWrites},Ids),
        UniqueLocks = lists:usort(Locks),
        true = length(UniqueLocks) =:= length(lists:usort([I || {I,_,_}<-UniqueLocks])),
        true = length(Writes) =:= length(lists:usort([case C of {put,R}->maps:get(id,R); {delete,I}->I end || C<-Writes])),
        Result = term_to_binary((binary_to_term(Receipt,[safe]))#{burial=>maps:keys(New),removed=>maps:keys(Old)--maps:keys(New)},[deterministic]),
        Request = {mutate,W,A,Op,G,Hash,UniqueLocks,Writes,Result},
        case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
            true -> {ok,Request}; false -> {error,operation_budget}
        end
    catch
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,Reason}} -> {error,Reason};
        error:_ -> {error,invalid_burial_state}
    end.

forests([{Old,OB}],[{New,NB}]) ->
    case maps:get(id,Old) =:= maps:get(id,New) andalso yonder_item:contents(Old) =:= yonder_item:contents(New) of
        true -> Id = maps:get(id,Old), {#{Id=>{Old,null,OB}},#{Id=>{New,null,NB}}};
        false -> {forest([{Old,OB}]),forest([{New,NB}])}
    end;
forests(Old,New) -> {forest(Old),forest(New)}.
forest(Roots) -> lists:foldl(fun({I,B},Acc)->walk(I,null,B,Acc,64) end,#{},Roots).
walk(_,_,_,_,0) -> throw(container_depth_budget);
walk(Item,Parent,Buried,Acc,Depth) ->
    case map_size(Acc) < 63 of true -> ok; false -> throw(operation_budget) end,
    Id = maps:get(id,Item),
    case maps:is_key(Id,Acc) of true -> throw(container_cycle); false -> ok end,
    lists:foldl(fun(I,A)->walk(I,Id,false,A,Depth-1) end,Acc#{Id=>{Item,Parent,Buried}},yonder_item:contents(Item)).
source(Id,absent,Rows) ->
    case maps:find(Id,Rows) of
        {ok,absent} -> #{id=>Id,kind=>item,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0};
        error -> throw({cache_miss,Id});
        _ -> throw(identity_conflict)
    end;
source(Id,{Item,Parent,Buried},Rows) ->
    R = case maps:find(Id,Rows) of {ok,#{kind:=item,deleted:=false}=V}->V; error->throw({cache_miss,Id}); _->throw(invalid_entity) end,
    true = maps:get(container_id,R,null) =:= Parent,
    true = maps:get(buried,R,false) =:= Buried,
    true = maps:get(payload,R) =:= yonder_transfer_pg:item_payload(Item), R.
locate(R,Item,Parent,Buried) ->
    Base = R#{container_id=>Parent,buried=>Buried,payload=>yonder_transfer_pg:item_payload(Item)},
    case Parent of
        null ->
            X = maps:get(tile_x,Item), Y = maps:get(tile_y,Item),
            true = is_integer(X) andalso X >= 0 andalso is_integer(Y) andalso Y >= 0,
            Epoch = maps:get(owner_epoch,R),
            Next = case {X div 256,Y div 256} =:= {maps:get(region_x,R),maps:get(region_y,R)} of true->Epoch; false->Epoch+1 end,
            Base#{chunk_x=>X div 32,chunk_y=>Y div 32,region_x=>X div 256,region_y=>Y div 256,owner_epoch=>Next};
        _ -> Base
    end.
