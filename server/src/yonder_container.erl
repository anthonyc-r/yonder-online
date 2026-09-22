-module(yonder_container).
-export([store/5]).

%% The dragged identity is explicit: activation can change while a drag is in
%% flight. The world settles both endpoints before committing this plan.
store(W,P,Cid,Id,Now) ->
    try
        ensure(Cid=/=Id,<<"A container cannot contain itself">>),
        {ok,I}=case yonder_player:item_by_id(P,Id) of
            none->fail(<<"No such inventory item">>);Found->Found end,
        ensure(not maps:is_key(garden_relocation,I),<<"Use Replant lifted garden on a tile or edge">>),
        {ok,Where,C}=case yonder_water:source(W,P,Cid) of
            none->fail(<<"Choose a reachable container">>);Source->Source end,
        ensure(yonder_item:is_container(C) andalso not yonder_vessel:is_vessel(C),<<"Open a container or ship hold first">>),
        Plan=case Where of
            {ship,Ship}->yonder_vessel_cargo:load(W,P,Ship,C,I);
            _->store_plain(W,P,Where,C,I,Now)
        end,
        After=maps:get(player,Plan),
        Final=After#{equipment=>yonder_equipment:normalize(After)},
        {ok,Plan#{player=>Final,messages=>[{inventory,Final},{log,<<"You store the item.">>}]}}
    catch throw:{expansion,E}->{error,E} end.

store_plain(W,P,Where,C,I,Now) ->
    Heat=lists:member(maps:get(type,C),[campfire,furnace,brick_oven]),
    ensure(length(yonder_item:contents(C))<60,<<"Containers hold at most 60 items">>),
    ensure(not yonder_item:is_container(I) orelse Heat,<<"Containers cannot be nested">>),
    ensure(not Heat orelse ((maps:get(type,I)=:=crucible orelse yonder_item:contents(I)=:=[]) andalso (not yonder_item:is_container(I) orelse yonder_fluids:volume(I)=:=0)),
        <<"Empty the container before putting it in a fire">>),
    ensure(maps:get(type,C)=/=crucible orelse yonder_alloy:charge(I),<<"Crucibles hold only ore, metal and charcoal">>),
    ensure(maps:get(type,C)=/=crucible orelse
        lists:sum([yonder_item:weight(X)||X<-yonder_item:contents(C)])+yonder_item:weight(I)=<20.0000001,
        <<"A crucible holds at most 20 kg">>),
    ensure(Heat orelse yonder_water:can_store(C,I),<<"This container cannot hold that material or amount">>),
    ensure(maps:get(type,C)=/=settlement_marker orelse
        (yonder_civic_actions:coins(I)>0 andalso maps:get(fund,I,normal)=:=normal),
        <<"Settlement tokens accept spendable silver coins only">>),
    {ok,_,After}=yonder_player:take_id(P,maps:get(id,I)),
    Loaded=case Heat of
        true->load_heat(I,P,Now);
        false->case maps:get(type,C) of settlement_marker->I#{upkeep_deposited_at=>Now};_->I end
    end,
    Base=(yonder_economy:plan(P,After,[]))#{expansion=>true},
    yonder_water:update_source(W,Base,Where,C,C#{contents=>yonder_item:contents(C)++[Loaded]}).

load_heat(I,P,Now) ->
    Loaded=I#{loaded_at=>Now,burn_at=>Now,batch_skill=>maps:get(blacksmithing,maps:get(skills,P),1.0),
        batch_seed=>maps:get(batch_seed,I,maps:get(id,I) bxor Now)},
    case yonder_item:contents(I) of
        []->Loaded;
        Cs->Loaded#{contents=>[load_heat(C,P,Now)||C<-Cs]}
    end.

ensure(true,_)->ok;
ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
