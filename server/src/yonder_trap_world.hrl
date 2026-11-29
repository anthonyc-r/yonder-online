%% Movement discovers a crossing before admitting any damage. The player stays
%% at the last safe pose when another durable mutation owns their inventory;
%% the next input retries against current trap state instead of skipping it.
trap_move(State,Before,Moved)->
    Now=erlang:system_time(millisecond),
    case yonder_trap:crossing(world_view(State),combat_position(Before),combat_position(Moved),Now,maps:get(mine_cell,Moved,0)) of
        none->{State,Moved};
        Entry->case player_storage_busy(State,maps:get(id,Before)) of
            true->{State,Before};
            false->Plan=trap_crossing_plan(State,Before,Entry,Now),
                case yonder_store_pg:submit_economy(Plan,#{kind=>trap_hit,player=>maps:get(id,Before)}) of
                    {ok,_}->{State,Before};_->{State,Before} end
        end
    end.
trap_crossing_plan(State,P,{RootId,Key,I,_},Now)->
    Root=maps:get(RootId,State#state.items),{Where,Host}=trap_host(Root,Key),
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
    yonder_trap:trigger(Base,Where,Root,Key,Host,I).
trap_host(Root,self)->{ground,Root};
trap_host(Root,{section,construction})->{{section,construction},maps:get(construction,Root)};
trap_host(Root,{section,E})->{{section,{sections,E}},maps:get(E,maps:get(sections,Root))}.
trap_committed(State,Plan,#{player:=Id})->
    Next=apply_economy(State,Plan),P=maps:get(Id,Next#state.players),
    notify_owner(P,[{player_condition,P},{inventory,P}]),
    broadcast_local(Next,combat_position(P),{log,maps:get(text,Plan)}),
    case maps:get(trap_alarm,Plan,false) of true->broadcast_local(Next,combat_position(P),trap_alarm);false->ok end,
    case yonder_condition:is_dead(maps:get(condition,P)) of
        true->death_state(do_respawn(Next,P));false->Next end.

trap_open(State,P,Id,Item,NeedReach)->
    T=yonder_trap:storage(Item),Now=erlang:system_time(millisecond),
    case yonder_trap:armed(T,Now) of
        false->open_container_clear(State,P,Id,Item);
        true->{ok,Where,_}=yonder_water:source(world_view(State),P,Id),
            B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now,trap_world=>world_view(State)},
            Plan=maps:remove(trap_world,yonder_trap:trigger(B,Where,Item,fitted,Item,T)),
            pack_job(commit_economy(State,Plan#{continuation=>{trap_open,Id,case Where of {ship,_}->ship;_->NeedReach end},messages=>[{player_condition,maps:get(player,Plan)},{log,maps:get(text,Plan)}]}))
    end.

trap_animal_move(State,Old,New)->
    Now=erlang:system_time(millisecond),
    case yonder_trap:crossing(world_view(State),yonder_animal:position(Old),yonder_animal:position(New),Now,maps:get(mine_cell,New,0)) of
        none->put(animal_move_batch,[{Old,New}|get(animal_move_batch)]),State;
        {RootId,Key,Trap,_}->
            Root=maps:get(RootId,State#state.items),{Where,Host}=trap_host(Root,Key),
            Spent=Trap#{trap=>(maps:get(trap,Trap))#{state=>spent},damage=>min(99,yonder_item:damage(Trap)+5)},
            Host1=case Key of self->Spent;_->Host#{fitted_trap=>Spent} end,
            B=#{expected_ground=>[],ground=>[],events=>[]},
            #{ground:=[{put,AfterRoot}]}=yonder_trap:replace(B,Where,Root,Host1),
            Hurt=yonder_animal:damage(New,yonder_trap:damage(Trap),Now),
            Next=Hurt#{animal=>yonder_trap:slow(maps:get(animal,Hurt),maps:get(slow,yonder_trap:spec(maps:get(type,Trap))),Now)},
            Victim=case yonder_animal:alive(Next) of true->[{Old,Next}];false->[{Old,gone},{absent,yonder_animal:carcass(Next,animal_allocate(item),Now)}] end,
            Text=case maps:get(type,Trap) of trap_clatter_alarm-><<"A trap alarm clatters loudly!">>;_->iolist_to_binary([yonder_combat:name(Old),<<" triggers a trap.">>]) end,
            _=yonder_store_pg:submit_animals([{Root,AfterRoot}|Victim],#{text=>Text,position=>yonder_animal:position(New),trap_alarm=>maps:get(type,Trap)=:=trap_clatter_alarm}),State
    end.

trap_applied(State,Plan,Player)->
    Known=case maps:get(trap_discovery,Plan,none) of
        #{id:=Id}->Old=maps:get(trap_known,Player,#{}),
            Limited=case map_size(Old)>=128 of true->#{};false->Old end,
            Player#{trap_known=>Limited#{Id=>true}};
        _->Player end,
    C=maps:get(condition,Known),Until=maps:get(trap_slow_until,Plan,maps:get(trap_slow_until,C,0)),
    Next=Known#{condition=>C#{trap_slow_until=>Until}},
    Closed=case maps:get(close_trap_container,Plan,none) of none->State;Cid->close_container_id(State,Cid) end,
    Final=case maps:get(close_trap_container,Plan,none) of none->Next;Cid2->case maps:get(open_container,Next,none)=:=Cid2 of true->Next#{open_container=>none};false->Next end end,
    {Closed,Final}.
