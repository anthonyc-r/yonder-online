-module(yonder_burial_pg).
-export([request/7,ground_decay/6,ground_decay/7,decay_spills/2,decay_spills/3]).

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
        EntityIds = [maps:get(id,R) || {put,R}<-Writes]++[I || {delete,I}<-Writes],
        true = length(EntityIds) =:= length(lists:usort(EntityIds)),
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
    case maps:get(id,Old) =:= maps:get(id,New) andalso yonder_lock:children(Old) =:= yonder_lock:children(New) of
        true -> Id = maps:get(id,Old), {#{Id=>{Old,null,OB}},#{Id=>{New,null,NB}}};
        false -> case maps:get(id,Old)=:=maps:get(id,New) of
            true->diff_tree(Old,New,null,OB,NB,#{},#{},64);
            false->{forest([{Old,OB}]),forest([{New,NB}])} end
    end;
forests(Old,New) -> {forest(Old),forest(New)}.
%% Walk only changed branches. A full ship can contain hundreds of identities,
%% but settling one hold must retain the ordinary transaction row budget.
diff_tree(_,_,_,_,_,_,_,0)->throw(container_depth_budget);
diff_tree(Old,New,Parent,OB,NB,Before,After,Depth)->
    Id=maps:get(id,Old),true=Id=:=maps:get(id,New),
    case map_size(Before)<63 andalso map_size(After)<63 of true->ok;false->throw(operation_budget) end,
    B=Before#{Id=>{Old,Parent,OB}},A=After#{Id=>{New,Parent,NB}},
    OI=maps:from_list([{maps:get(id,I),I}||I<-yonder_lock:children(Old)]),
    NI=maps:from_list([{maps:get(id,I),I}||I<-yonder_lock:children(New)]),
    lists:foldl(fun(K,{Bs,As})->case {maps:get(K,OI,absent),maps:get(K,NI,absent)} of
        {Same,Same}->{Bs,As};
        {absent,N}->{Bs,walk(N,Id,false,As,Depth-1)};
        {O,absent}->{walk(O,Id,false,Bs,Depth-1),As};
        {O,N}->diff_tree(O,N,Id,false,false,Bs,As,Depth-1)
    end end,{B,A},lists:usort(maps:keys(OI)++maps:keys(NI))).
forest(Roots) -> lists:foldl(fun({I,B},Acc)->walk(I,null,B,Acc,64) end,#{},Roots).
walk(_,_,_,_,0) -> throw(container_depth_budget);
walk(Item,Parent,Buried,Acc,Depth) ->
    case map_size(Acc) < 63 of true -> ok; false -> throw(operation_budget) end,
    Id = maps:get(id,Item),
    case maps:is_key(Id,Acc) of true -> throw(container_cycle); false -> ok end,
    lists:foldl(fun(I,A)->walk(I,Id,false,A,Depth-1) end,Acc#{Id=>{Item,Parent,Buried}},yonder_lock:children(Item)).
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
    true = yonder_transfer_pg:item_matches(maps:get(payload,R),Item), R.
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

%% Actorless ground decay still has a stable root as the operation actor. It
%% commits changed descendants and parent removal together, under the same
%% ordered locks and revision checks as burial.
ground_decay(W,G,Op,Hash,{Old,Next},Rows) ->
    ground_decay(W,G,Op,Hash,{Old,Next},Rows,decay_spills(Old,Next)).
ground_decay(W,G,Op,Hash,{Old,Next},Rows,Spilled) ->
    try
        NewRoots = (case Next of gone->[];_->[{Next,false}] end)++[{I,false}||I<-Spilled],
        {Before,After} = forests([{Old,false}],NewRoots),
        Ids = lists:usort(maps:keys(Before)++maps:keys(After)),
        {Locks,Writes} = lists:foldl(fun(Id,{Ls,Ws}) ->
            Prev = maps:get(Id,Before,absent), New = maps:get(Id,After,absent),
            R = source(Id,Prev,Rows),
            L = case Prev of absent->{Id,0,0}; _->{Id,maps:get(revision,R),maps:get(owner_epoch,R)} end,
            Change = case New of
                absent -> {delete,Id};
                {Item,Parent,Buried} -> {put,locate(R,Item,Parent,Buried)}
            end,
            {[L|Ls],[Change|Ws]}
        end,{[],[]},Ids),
        Actor=maps:get(id,Old),
        Request={mutate,W,Actor,Op,G,Hash,lists:sort(Locks),Writes,
            term_to_binary(#{version=>1,action=>ground_decay,item=>Actor},[deterministic])},
        case yonder_pg:valid_request(Request) andalso erlang:external_size(Request)=<131072 of
            true->{ok,Request}; false->{error,operation_budget}
        end
    catch throw:Reason->{error,Reason}; error:_->{error,invalid_decay_state} end.

released_at(Old,Next,Now)->[yonder_mining:locate((yonder_item:strip_world(L))#{tile_x=>maps:get(tile_x,Old),tile_y=>maps:get(tile_y,Old),ox=>maps:get(ox,Old,0.5),oy=>maps:get(oy,Old,0.5)},Old)||L<-yonder_lock:released(Old,Next,Now,yonder_decay:claims(Old))].

%% Compute surviving releases once, before transaction admission. The live
%% world must publish these exact items rather than age them again on commit.
decay_spills(Old,Next)->
    Now=case Next of gone->erlang:system_time(millisecond);_->maps:get(last_decay_ms,Next,erlang:system_time(millisecond)) end,
    decay_spills(Old,Next,Now).
decay_spills(Old,gone,Now)->spilled_at(Old,Now);
decay_spills(Old,Next,Now)->
    case yonder_item:is_container(Old) andalso not yonder_item:is_container(Next) of
        true->spilled_at(Old,Now);
        false->released_at(Old,Next,Now)
    end.
spilled_at(Old,Now)->
    [yonder_mining:locate((yonder_item:strip_world(I))#{tile_x=>maps:get(tile_x,Old),
        tile_y=>maps:get(tile_y,Old),ox=>0.5,oy=>0.5},Old)||I<-yonder_item:spill_contents(Old,Now)].
