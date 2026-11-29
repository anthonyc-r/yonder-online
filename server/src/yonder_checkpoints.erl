-module(yonder_checkpoints).
-export([new/0,new/1,register/5,remove/2,due/3,complete/4,status/2,payload/1,restore/3]).

%% Owner-local scheduling only. The region builds each compact row from its
%% current state when due, then submits it asynchronously. No full player or
%% inventory is retained here. Entries awaiting storage cannot generate a
%% second write; failures retry against current state with a newer sequence.
new() -> new(#{}).
new(Opts) ->
    Period = maps:get(period_ms,Opts,5000), Retry = maps:get(retry_ms,Opts,1000),
    Limit = maps:get(limit,Opts,8192),
    true = is_integer(Period) andalso Period > 0 andalso Period =< 5000,
    true = is_integer(Retry) andalso Retry > 0 andalso Retry =< Period,
    true = is_integer(Limit) andalso Limit > 0,
    #{period=>Period,retry=>Retry,limit=>Limit,entries=>#{},queue=>gb_trees:empty(),pending=>0}.
register(State,Id,Epoch,Sequence,Now) when is_integer(Id),is_integer(Epoch),Epoch>0,is_integer(Sequence),Sequence>=0,is_integer(Now) ->
    Entries = maps:get(entries,State),
    case maps:find(Id,Entries) of
        {ok,#{epoch:=Epoch}} -> {error,already_registered,State};
        {ok,#{epoch:=Previous}} when Epoch < Previous -> {error,stale_owner,State};
        Found ->
            case Found =/= error orelse map_size(Entries) < maps:get(limit,State) of
                false -> {error,busy,State};
                true ->
                    S = remove(State,Id),
                    At = Now + erlang:phash2(Id,maps:get(period,S)),
                    E = #{epoch=>Epoch,sequence=>Sequence,due=>At,last_saved=>Now,phase=>scheduled},
                    {ok,S#{entries=>(maps:get(entries,S))#{Id=>E},queue=>gb_trees:insert({At,Id},true,maps:get(queue,S))}}
            end
    end.
remove(State,Id) ->
    case maps:take(Id,maps:get(entries,State)) of
        error -> State;
        {E,Rest} ->
            case maps:get(phase,E) of
                scheduled -> State#{entries=>Rest,queue=>gb_trees:delete({maps:get(due,E),Id},maps:get(queue,State))};
                pending -> State#{entries=>Rest,pending=>maps:get(pending,State)-1}
            end
    end.
due(State,Now,Limit) when is_integer(Now),is_integer(Limit),Limit>0,Limit=<128 ->
    take(State,Now,Limit,[]).
take(State,_,0,Acc) -> {lists:reverse(Acc),State};
take(State,Now,Remaining,Acc) ->
    Q = maps:get(queue,State),
    case gb_trees:is_empty(Q) of
        true -> {lists:reverse(Acc),State};
        false ->
            {{At,Id},_} = gb_trees:smallest(Q),
            case At =< Now of
                false -> {lists:reverse(Acc),State};
                true ->
                    E = maps:get(Id,maps:get(entries,State)), Seq = maps:get(sequence,E)+1,
                    %% A unique token also fences leave/rejoin with the same epoch.
                    Token = make_ref(), Next = E#{phase=>pending,sequence=>Seq,token=>Token},
                    S = State#{entries=>(maps:get(entries,State))#{Id=>Next},queue=>gb_trees:delete({At,Id},Q),
                        pending=>maps:get(pending,State)+1},
                    Row = #{id=>Id,owner_epoch=>maps:get(epoch,E),sequence=>Seq,token=>Token},
                    take(S,Now,Remaining-1,[Row|Acc])
            end
    end.
complete(State,#{id:=Id,owner_epoch:=Epoch,sequence:=Seq,token:=Token},Result,Now) ->
    case maps:find(Id,maps:get(entries,State)) of
        {ok,#{epoch:=Epoch,sequence:=Seq,token:=Token,phase:=pending}=E} ->
            Last = case Result of ok->Now; _->maps:get(last_saved,E) end,
            %% Deadlines follow the original cadence, not response time. A long
            %% outage produces one fresh checkpoint, never a backlog of old poses.
            At = case Result of
                ok -> max(Now+1,maps:get(due,E)+maps:get(period,State));
                _ -> Now+maps:get(retry,State)
            end,
            Next = (maps:remove(token,E))#{due=>At,last_saved=>Last,phase=>scheduled},
            State#{entries=>(maps:get(entries,State))#{Id=>Next},queue=>gb_trees:insert({At,Id},true,maps:get(queue,State)),
                pending=>maps:get(pending,State)-1};
        _ -> State
    end.
status(State,Now) ->
    %% Fixed-size operational status. Owners can alert on earliest overdue work
    %% without a per-tick fold over all registered entities.
    Lag = case gb_trees:is_empty(maps:get(queue,State)) of
        true -> 0;
        false -> {{At,_},_} = gb_trees:smallest(maps:get(queue,State)),max(0,Now-At)
    end,
    #{registered=>map_size(maps:get(entries,State)),pending=>maps:get(pending,State),
      scheduled=>gb_trees:size(maps:get(queue,State)),overdue_ms=>Lag}.
payload(Player) ->
    term_to_binary(maps:merge(maps:with([cart_id,mount,animal_lead,locomotion,awaiting_respawn,death_info,ship_id,ship_local,starter_guide],Player),#{version=>1,x=>maps:get(x,Player),y=>maps:get(y,Player),yaw=>maps:get(yaw,Player),
        playtime_ms=>yonder_playtime:total(Player),
        climb_seconds=>maps:get(climb_seconds,Player,0.0),swim_seconds=>maps:get(swim_seconds,Player,0.0),strength_effort=>maps:get(strength_effort,Player,0.0),
        condition=>yonder_condition:to_store(maps:get(condition,Player)),mine_cell=>maps:get(mine_cell,Player,0),floor_z=>maps:get(floor_z,Player,0.0)}),[deterministic]).

%% A previous-life checkpoint can remain physically present after respawn.
%% It must never replace the durable lifecycle fallback when loading the player.
restore(Generation,#{owner_epoch:=Epoch,revision:=Revision,payload:=EntityBody}=EntityRow,Checkpoint) ->
    try
        %% The router restores existing players before creating a player or
        %% loading their inventory. Intern the persisted vocabulary from its
        %% schema modules before safe decoding, including all catalogue skills.
        ok = code:ensure_modules_loaded([yonder_catalogue,yonder_condition,yonder_transfer_pg,yonder_locomotion,yonder_strength,yonder_equipment,yonder_death_reason]),
        #{version:=1}=Entity = binary_to_term(EntityBody,[safe]),
        Life = maps:get(life_state,Entity,none),
        Result=case Checkpoint of
            #{generation:=Generation,owner_epoch:=Epoch,entity_revision:=Revision,payload:=Body} ->
                {ok,decode(Body)};
            _ ->
                case Life of none -> {error,initial_state_required}; _ -> {ok,validate(Life)} end
        end,
        case Result of
            {ok,Saved}->Location=maps:get(vessel_location,EntityRow,#{}),
                case maps:get(ship_id,Saved,0)>0 andalso maps:get(ship_id,Saved,0)=:=maps:get(ship_id,Location,0) of
                    true->{ok,maps:merge(Saved,Location)};false->Result end;
            _->Result
        end
    catch error:_ -> {error,invalid_checkpoint} end.
decode(Body) -> validate(binary_to_term(Body,[safe])).
validate(#{version:=1,x:=X,y:=Y,yaw:=Yaw,condition:=C}=State) when is_number(X),is_number(Y),is_number(Yaw),is_map(C) ->
    true = X >= 0 andalso Y >= 0,
    Cell=maps:get(mine_cell,State,0),Z=maps:get(floor_z,State,0.0),
    true=is_integer(Cell) andalso Cell>=0 andalso is_number(Z) andalso Z>=-1000 andalso Z=<10000,
    Base=(maps:with([version,x,y,yaw,condition],State))#{mine_cell=>Cell,floor_z=>Z},
    Seconds=maps:get(climb_seconds,State,0.0),true=is_number(Seconds) andalso Seconds>=0,
    SwimSeconds=maps:get(swim_seconds,State,0.0),true=is_number(SwimSeconds) andalso SwimSeconds>=0 andalso SwimSeconds<1.0e9,
    Waiting=maps:get(awaiting_respawn,State,false),true=is_boolean(Waiting),
    ShipId=maps:get(ship_id,State,0),true=is_integer(ShipId) andalso ShipId>=0,
    ShipLocal=maps:get(ship_local,State,#{}),true=is_map(ShipLocal),
    Effort=maps:get(strength_effort,State,0.0),true=is_number(Effort) andalso Effort>=0 andalso Effort<1.0e9,
    Guide=maps:get(starter_guide,State,0),true=is_integer(Guide) andalso Guide>=0,
    GuideBase=case maps:is_key(starter_guide,State) of true->Base#{starter_guide=>Guide};false->Base end,
    Playtime=maps:get(playtime_ms,State,0),true=is_integer(Playtime) andalso Playtime>=0,
    Cart=maps:get(cart_id,State,0),true=is_integer(Cart) andalso Cart>=0,
    Relations=case maps:is_key(cart_id,State) of true->(validate_relations(State))#{cart_id=>Cart};false->validate_relations(State) end,
    SavedBase=(maps:merge(GuideBase,Relations))#{playtime_ms=>Playtime,climb_seconds=>Seconds,swim_seconds=>SwimSeconds,strength_effort=>Effort},
    Saved0=case maps:is_key(ship_id,State) of true->SavedBase#{ship_id=>ShipId,ship_local=>ShipLocal};false->SavedBase end,
    WithDeath=case maps:find(death_info,State) of
        {ok,Info}->Saved0#{death_info=>yonder_death_reason:validate_info(Info)};error->Saved0 end,
    Saved=case Waiting of true->WithDeath#{awaiting_respawn=>true,respawn_confirmed=>false,pending_death=>true};false->WithDeath end,
    case maps:get(locomotion,State,none) of none->Saved;L->Saved#{locomotion=>yonder_locomotion:validate(L)} end.

validate_relations(State)->
    lists:foldl(fun(K,Acc)->case maps:find(K,State) of
        error->Acc;
        {ok,M} when is_map(M),map_size(M)=:=0->Acc#{K=>#{}};
        {ok,#{id:=Id,speed:=V}=M} when K=:=mount,is_integer(Id),Id bsr 56=:=5,is_number(V),V>0,V=<100->Acc#{K=>maps:with([id,speed],M)};
        {ok,#{animal:=Id,rope:=R}=M} when K=:=animal_lead,is_integer(Id),Id bsr 56=:=5,is_integer(R),R>0->Acc#{K=>maps:with([animal,rope],M)};
        _->error(invalid_animal_relation) end end,#{},[mount,animal_lead]).
