%% Regional combat integration. Included by yonder_world to keep authority local.
combat_now()->erlang:monotonic_time(millisecond).
combat_default()->#{target=>0,phase=>idle,stance=>attack,sequence=>0,pending=>ordinary,due=>combat_now(),ready_at=>combat_now()}.
combat_state(P)->maps:get(combat,P,combat_default()).
combat_message(P)->
    C=combat_state(P),E=yonder_combat:equipment(P),
    {combat_state,0,maps:get(id,P),maps:get(combat_life,P,maps:get(owner_epoch,P,0)),maps:get(sequence,C),maps:get(target,C),
        yonder_combat:phase_id(maps:get(phase,C)),yonder_combat:stance_id(maps:get(stance,C)),
        max(0,maps:get(due,C,0)-combat_now()),maps:get(main_hand,E),maps:get(off_hand,E)}.
combat_put(State,P,C)->
    Condition=case maps:get(busy,P,none) of
        none->yonder_condition:set_blocked(maps:get(condition,P),maps:get(target,C)=/=0 andalso maps:get(stance,C)=:=attack andalso not maps:is_key(waiting,C) andalso maps:get(phase,C)=/=idle);
        _->maps:get(condition,P) end,
    P1=P#{combat=>C,condition=>Condition},notify_owner(P1,[combat_message(P1)]),
    combat_broadcast_player(State,P1),
    Id=maps:get(id,P),Q=case maps:get(phase,C) of
        idle->yonder_combat_queue:remove(State#state.combat_queue,Id);
        _->yonder_combat_queue:put(State#state.combat_queue,Id,maps:get(due,C),maps:get(sequence,C)) end,
    put_player(State#state{combat_queue=Q},P1).
combat_reply(State,P,C)->{reply,{ok,[]},combat_put(State,P,C)}.
combat_engage(State,P,Target)->
    case combat_target(State,Target) of
        I when is_map(I)->
            case Target=/=maps:get(id,P) andalso combat_alive(I) andalso
                maps:get(mine_cell,P,0)=:=maps:get(mine_cell,I,0) andalso
                yonder_map:in_range({maps:get(x,P),maps:get(y,P)},combat_position(I),25.0) of
                false->{reply,{error,<<"Choose a visible living animal or another player">>},State};
                true->
                    {reply,{ok,Msgs},S}=stop_action(State,P),notify_owner(P,Msgs),
                    Current=maps:get(maps:get(id,P),S#state.players),C=combat_state(Current),Now=combat_now(),
                    notify_owner(Current,[{log,iolist_to_binary(["Targeting ",yonder_combat:name(I),". You will attack automatically in reach."])}]),
                    combat_reply(S,Current,(maps:remove(waiting,C))#{target=>Target,target_life=>maps:get(combat_life,I,0),
                        phase=>ready,stance=>attack,pending=>ordinary,
                        due=>max(Now,maps:get(ready_at,C)),sequence=>maps:get(sequence,C)+1})
            end;
        _->{reply,{error,<<"No living animal or player selected">>},State}
    end.
combat_target(State,Id)->
    case maps:get(Id,State#state.items,none) of
        #{animal:=_}=I->I;
        _->case maps:get(Id,State#state.players,none) of
            P when is_map(P)->P;
            _->yonder_router:public(Id) end end.
combat_alive(#{animal:=_}=I)->yonder_animal:alive(I);
combat_alive(P)->not maps:get(pending_death,P,false) andalso not maps:get(leaving,P,false) andalso
    case maps:find(condition,P) of {ok,Condition}->not yonder_condition:is_dead(Condition);error->true end.
combat_position(#{animal:=_}=I)->yonder_animal:position(I);
combat_position(P)->{maps:get(x,P),maps:get(y,P)}.
combat_same_life(C,I)->maps:get(target_life,C,0)=:=maps:get(combat_life,I,0).

combat_control(State,P,Op,Target)->
    C=combat_state(P),
    case Op of
        0->
            case maps:get(target,C) of 0->ok;_->notify_owner(P,[{log,<<"You stop attacking.">>}]) end,
            combat_reply(State,P,C#{target=>0,phase=>idle,pending=>ordinary,stance=>attack,sequence=>maps:get(sequence,C)+1});
        1->combat_engage(State,P,Target);
        6->combat_reply(State,P,C#{stance=>attack,pending=>ordinary});

        _->{reply,{error,<<"Invalid combat control">>},State}
    end.
combat_equip(State,P,Op,Target)->
    Slot=case Op of 7->main_hand;8->off_hand;_ when Op>=9,Op=<18->lists:nth(Op-8,yonder_equipment:slots());_->invalid end,
    C=combat_state(P),
    case yonder_combat:equip(P,Slot,Target) of
        {error,Reason}->{reply,{error,Reason},put_player(State,P#{combat=>maps:remove(equipping,C)})};
        {ok,After}->case combat_now()<maps:get(ready_at,C) of
            true->{reply,{error,<<"Wait for recovery before changing equipment">>},State};
            false->commit_economy(State,(yonder_economy:plan(P,After,[{inventory,After},{log,<<"Equipment changed">>}]))#{combat_equipment=>true}) end
    end.
combat_tick(State)->
    Now=combat_now(),{Due,Q}=yonder_combat_queue:due(State#state.combat_queue,Now,round(yonder_combat:cfg(budget))),
    lists:foldl(fun({At,Id,Seq},S)->
        yonder_metrics:observe(combat_deadline,max(0,Now-At)*1000),
        try combat_step(S,Id,Seq,Now) catch throw:{terrain_missing,_}->combat_retry(S,Id,Now+50);throw:{storage_busy,_}->combat_retry(S,Id,Now+50) end
    end,State#state{combat_queue=Q},Due).
combat_retry(State,Id,At)->case maps:get(Id,State#state.players,none) of
    P when is_map(P)->C=combat_state(P),put_player(State#state{combat_queue=yonder_combat_queue:put(State#state.combat_queue,Id,At,maps:get(sequence,C))},P#{combat=>C#{due=>At}});
    _->State end.
combat_step(State,Id,Seq,Now)->
    case maps:get(Id,State#state.players,none) of
        #{combat:=#{sequence:=Seq}=C}=P->
            case maps:get(leaving,P,false) orelse maps:is_key(pending_death,P) orelse maps:is_key(disconnected_until,P) of
                true->combat_put(State,P,C#{phase=>idle,target=>0});
                false->case maps:is_key(handoff,P) orelse player_storage_busy(State,Id) of
                    true->combat_retry(State,Id,Now+50);
                    false->combat_phase(State,P,C,Now) end end;
        _->State end.
combat_phase(State,P,#{phase:=windup}=C,Now)->combat_impact(State,P,C,Now);
combat_phase(State,P,C,Now)->
    Target=maps:get(target,C),
    case combat_target(State,Target) of
        I when is_map(I)->case combat_alive(I) andalso combat_same_life(C,I) of
            false->combat_put(State,P,C#{phase=>idle,target=>0});
            true->
                case maps:get(equipping,C,false) orelse maps:get(stance,C)=/=attack orelse Now<maps:get(ready_at,C) of
                    true->combat_retry(State,maps:get(id,P),Now+250);
                    false->combat_begin(State,P,C,I,Now) end end;
        _->combat_put(State,P,C#{phase=>idle,target=>0}) end.
combat_tool(P,_C)->yonder_combat:attack_item(P).
combat_wait(State,P,C,Reason,Now)->
    case maps:get(waiting,C,none)=:=Reason of
        true->combat_retry(State,maps:get(id,P),Now+250);
        false->notify_owner(P,[{log,Reason}]),combat_put(State,P,C#{phase=>ready,waiting=>Reason,due=>Now+250}) end.

combat_clear(State,P,#{username:=_}=I,Reach)->
    maps:get(mine_cell,P,0)=:=0 andalso maps:get(mine_cell,I,0)=:=0 andalso
        yonder_combat:player_clear(world_view(State),P,I,Reach);
combat_clear(State,P,I,Reach)->
    maps:get(mine_cell,P,0)=:=0 andalso maps:get(mine_cell,I,0)=:=0 andalso
    yonder_combat:player_clear(world_view(State),P,I,Reach) andalso yonder_animal_sim:attack_clear(world_view(State),
        {maps:get(x,P),maps:get(y,P)},combat_position(I)).
combat_begin(State,P,C,I,Now)->
    Tool=combat_tool(P,C),Move=ordinary,Cost=yonder_combat:cost(Move),
    Reach=yonder_combat:reach(maps:get(type,Tool)),
    case combat_clear(State,P,I,Reach) of
        false->combat_wait(State,P,C,<<"Target out of reach or behind an obstacle. Move closer to attack.">>,Now);
        true->case maps:get(stamina,maps:get(condition,P))>=Cost of
            false->combat_wait(State,P,C,<<"Catching your breath. Attacks resume when stamina recovers.">>,Now);
            true->
                After=P#{condition=>yonder_condition:consume_stamina(maps:get(condition,P),Cost)},
                Seq=maps:get(sequence,C)+1,Plan=condition_plan(P,After,#{}),
                Context=#{kind=>combat_begin,player=>maps:get(id,P),sequence=>Seq,move=>Move,started=>Now},
                case yonder_store_pg:submit_economy(Plan,Context) of
                    {ok,_}->combat_put(State,P,(maps:remove(waiting,C))#{phase=>charging,sequence=>Seq,move=>Move,pending=>ordinary,
                        due=>Now+50,ready_at=>Now+yonder_combat:windup(Move)+yonder_combat:recovery(Move)});
                    _->combat_retry(State,maps:get(id,P),Now+50) end
        end
    end.

combat_impact(State,P,C,Now)->
    Tool=combat_tool(P,C),Move=maps:get(move,C,ordinary),Id=maps:get(id,P),Target=maps:get(target,C),
    Recovery=C#{phase=>recover,due=>Now+yonder_combat:recovery(Move),ready_at=>Now+yonder_combat:recovery(Move)},
    case combat_target(State,Target) of
        #{username:=_}=Victim->
            case combat_alive(Victim) andalso combat_same_life(C,Victim) of
                false->combat_put(State,P,Recovery#{phase=>idle,target=>0});
                true->case combat_clear(State,P,Victim,yonder_combat:reach(maps:get(type,Tool))) of
                    true->combat_pvp_start(State,P,C,Recovery,Victim);
                    false->notify_owner(P,[{log,<<"Your attack misses: target no longer in reach.">>}]),
                        combat_put(State,P,Recovery) end end;
        #{animal:=_}=I->
            Reach=yonder_combat:reach(maps:get(type,Tool)),
            case yonder_animal:alive(I) andalso combat_clear(State,P,I,Reach) andalso
                yonder_animal:next_due(I)>erlang:system_time(millisecond) of
                false->notify_owner(P,[{log,iolist_to_binary(["Your attack on ",yonder_combat:name(I)," misses: target no longer in reach."])}]),
                    combat_put(State,P,Recovery);
                true->
                    Time=erlang:system_time(millisecond),{Settled0,[]}=yonder_animal:advance(I,Time),
                    Settled=yonder_pursuit:runtime(Settled0,maps:get(runtime_epoch,get(yonder_store_pg))),
                    Key={Id,maps:get(combat_life,P,0),maps:get(sequence,C),Target},Part=yonder_combat:body_part(Key),
                    Hit=case yonder_combat:roll(Key,hit)<yonder_combat:hit_chance(yonder_combat:skill(P,weaponry),yonder_combat:animal_skill(I)) of
                        true->yonder_combat:player_damage(P,Tool);false->0.0 end,
                    After=yonder_combat:gain(yonder_expansion:wear(P,Tool),weaponry),
                    Hurt=yonder_animal:damage(Settled,Hit,Time),
                    New=yonder_pursuit:provoke(Hurt,{Id,maps:get(combat_life,P,maps:get(owner_epoch,P,0))},{maps:get(x,P),maps:get(y,P)},Time),
                    Text=yonder_combat:report(P,yonder_combat:verb(Tool),I,Part,Hit,not yonder_animal:alive(New)),
                    {Ground,Events,Expected}=case yonder_animal:alive(New) of
                        true->{[{put,New}],[{spawn,New}],[{Target,I}]};
                        false->Carcass=yonder_animal:carcass(New,animal_allocate(item),Time),
                            {[{delete,Target},{put,Carcass}],[{remove,I},{spawn,Carcass}],[{Target,I},{maps:get(id,Carcass),absent}]} end,
                    Law=case maps:get(type,I) of guard->[{offence,Id,assault,Target,yonder_animal:position(I)}]++case yonder_animal:alive(New) of true->[];false->[{offence,Id,killing,Target,yonder_animal:position(I)}] end;_->[] end,
                    BasePlan=(yonder_economy:plan(P,After,[]))#{expansion=>true,expected_ground=>Expected,ground=>Ground,events=>Events,civic=>Law},
                    Plan=yonder_mind:complete(case yonder_animal:alive(New) of
                        true->BasePlan;false->yonder_animal_care:release_plan(BasePlan,I,Time) end),
                    case yonder_store_pg:submit_economy(Plan,#{kind=>combat_hit,player=>Id,sequence=>maps:get(sequence,C),target=>Target,hit=>Hit,text=>Text,started=>maps:get(due,C)}) of
                        {ok,_}->combat_put(State,P,Recovery#{phase=>resolving});
                        _->combat_retry(State,Id,Now+50) end
            end;
        _->combat_put(State,P,Recovery#{phase=>idle,target=>0}) end.
combat_committed(State,Plan,#{kind:=Kind,player:=Id}=Context)->
    Next=apply_economy(State,Plan),P=maps:get(Id,Next#state.players),C=combat_state(P),Now=combat_now(),
    yonder_metrics:observe(combat_commit,(Now-maps:get(started,Context,Now))*1000),
    notify_owner(P,[{player_condition,P},{inventory,P},{skills,P}]),
    case Kind of
        combat_begin->
            Move=maps:get(move,Context),
            case maps:get(sequence,C)=:=maps:get(sequence,Context) andalso maps:get(target,C)=/=0 of
                true->combat_put(Next,P,C#{phase=>case maps:get(stance,C) of attack->windup;_->recover end,
                    due=>Now+yonder_combat:windup(Move),ready_at=>Now+yonder_combat:windup(Move)+yonder_combat:recovery(Move)});
                false->combat_put(Next,P,C#{ready_at=>max(maps:get(ready_at,C),Now+yonder_combat:recovery(Move))}) end;
        combat_hit->
            yonder_metrics:observe(combat_impact,(Now-maps:get(started,Context,Now))*1000),
            combat_log(Next,P,maps:get(text,Context),case maps:is_key(source,Context) of
                true->[maps:get(target,Context)];false->[] end),
            combat_equipment_lost(P,maps:get(before,Plan)),
            notify_owner(P,[{combat_outcome,Id,maps:get(sequence,Context),maps:get(target,Context),maps:get(hit,Context),false}]),
            case maps:get(sequence,C)=:=maps:get(sequence,Context) of
                true->case is_map(combat_target(Next,maps:get(target,C))) of
                    true->combat_put(Next,P,C#{phase=>recover,due=>max(Now,maps:get(ready_at,C))});
                    false->combat_put(Next,P,C#{phase=>idle,target=>0}) end;false->Next end
    end.
combat_failed(State,#{player:=Id},_Reason)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->C=combat_state(P),notify_owner(P,[{error,<<"Combat storage conflict; recovering">>}]),
            combat_put(State,P,C#{phase=>recover,due=>max(combat_now()+250,maps:get(ready_at,C))});
        _->State end.
combat_defence(P,_I,Hit)->yonder_combat:protection(P,Hit).
combat_log(State,P,Text)->combat_log(State,P,Text,[]).
combat_log(State,P,Text,Excluded)->
    notify_owner(P,[{log,Text}]),
    [yonder_session:push(maps:get(session,V),{log,Text})||V<-yonder_router:nearby(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height),
        maps:get(id,V)=/=maps:get(id,P),not lists:member(maps:get(id,V),Excluded)],ok.
combat_equipment_lost(P,Before)->
    Old=yonder_combat:equipment(Before),New=yonder_combat:equipment(P),
    [notify_owner(P,[{log,case Slot of main_hand-><<"Your weapon broke. You are now fighting unarmed.">>;
        off_hand-><<"Your shield broke.">> end}])||Slot<-[main_hand,off_hand],maps:get(Slot,Old)=/=0,maps:get(Slot,New)=:=0],ok.

combat_disconnect(State,undefined)->State;
combat_disconnect(StateBefore,Id)->
    State=case maps:get(Id,StateBefore#state.players,none) of P0 when is_map(P0)->
        Stopped=yonder_playtime:stop(P0,erlang:monotonic_time(millisecond)),
        rest_stand(put_player(StateBefore,Stopped),Stopped);_->StateBefore end,
    case maps:get(Id,State#state.players,none) of
        #{disconnected_until:=_}->State;
        P when is_map(P)->
            W=world_view(State),Pos={maps:get(x,P),maps:get(y,P)},
            Pursued=lists:any(fun(I)->case maps:get(pursuit,maps:get(animal,I,#{}),#{}) of
                #{target:={player,Id},phase:=Phase}->Phase=/=return andalso Phase=/=idle;_->false end end,
                yonder_animal_actions:near(W,Pos,32.0)),
            Targeted=lists:any(fun(V)->maps:get(combat_target,V,0)=:=Id end,
                yonder_router:nearby(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height,25.0)),
            case maps:get(target,combat_state(P))=/=0 orelse Pursued orelse Targeted orelse
                maps:get(exposed_until,combat_state(P),combat_now())>combat_now() of
                false->do_leave(State,Id);
                true->Until=combat_now()+round(yonder_combat:cfg(disconnect_ms)),
                    yonder_motion:remove(State#state.motion,Id),
                    erlang:send_after(round(yonder_combat:cfg(disconnect_ms)),self(),{combat_logout,Id,Until}),
                    {reply,{ok,Msgs},S}=stop_action(State,P),notify_owner(P,Msgs),
                    Current=maps:get(Id,S#state.players),C=combat_state(Current),
                    combat_put(S,Current#{disconnected_until=>Until,moving=>false},C#{phase=>idle,pending=>ordinary}) end;
        _->State end.

combat_broadcast_player(State,P)->
    Msg=combat_message(P),
    [yonder_session:push(maps:get(session,V),Msg)||V<-yonder_router:nearby(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height),maps:get(id,V)=/=maps:get(id,P)],ok.
combat_animal_message(I)->
    A=maps:get(animal,I),C=maps:get(pursuit,A,#{phase=>idle}),
    {combat_state,1,maps:get(id,I),0,maps:get(sequence,C,0),case maps:get(target,C,none) of {_,Id}->Id;_->0 end,
        yonder_combat:phase_id(maps:get(phase,C)),0,max(0,maps:get(due,C,0)-erlang:system_time(millisecond)),0,0}.
combat_animal_event(State,OldState,#{animal:=A}=I)->
    Id=maps:get(id,I),Old=maps:get(pursuit,maps:get(animal,maps:get(Id,OldState#state.items,#{}),#{}),#{}),
    New=maps:get(pursuit,A,#{}),
    case maps:with([phase,due,sequence,target],Old)=:=maps:with([phase,due,sequence,target],New) of
        true->ok;false->broadcast_object(State,{maps:get(tile_x,I),maps:get(tile_y,I)},combat_animal_message(I)) end;
combat_animal_event(_,_,_)->ok.

%% The attacker's owner reserves its character while the victim's owner validates
%% and commits both players atomically. No synchronous calls between regions.
combat_pvp_start(State,P,C,Recovery,V)->
    Id=maps:get(id,P),Ref=make_ref(),Owner=yonder_router:player(maps:get(id,V)),
    Monitor=case Owner=:=self() of true->none;false->monitor(process,Owner) end,
    yonder_store_pg:hold_checkpoints([Id]),
    Owner!{pvp_request,self(),Ref,P,C,yonder_store_pg:combat_rows(P)},
    Entry=#{role=>source,player=>Id,monitor=>Monitor},
    combat_put(State#state{combat_pending=(State#state.combat_pending)#{Ref=>Entry}},P,Recovery#{phase=>resolving}).

combat_pvp_request(State,Source,Ref,P,C,Rows)->
    try combat_pvp_request_ready(State,Source,Ref,P,C,Rows)
    catch throw:{terrain_missing,_}->Source!{pvp_result,Ref,{error,terrain_loading}},State end.
combat_pvp_request_ready(State,Source,Ref,P,C,Rows)->
    Id=maps:get(id,P),Target=maps:get(target,C),
    %% A local request runs on the same owner; replace the handshake reservation
    %% with the ordinary commit gate in this callback without yielding.
    case Source=:=self() of true->yonder_store_pg:release_checkpoints([Id]);false->ok end,
    V=maps:get(Target,State#state.players,none),Live=yonder_router:public(Id),
    Valid=is_map(V) andalso is_map(Live) andalso maps:get(owner,Live)=:=Source andalso
        maps:get(combat_life,Live)=:=maps:get(combat_life,P) andalso combat_alive(Live) andalso
        Id=/=Target andalso combat_same_life(C,V) andalso combat_alive(V) andalso
        not maps:is_key(handoff,V) andalso not player_storage_busy(State,Target) andalso
        combat_clear(State,Live,V,yonder_combat:reach(maps:get(type,yonder_combat:attack_item(P)))),
    case Valid of
        false->Source!{pvp_result,Ref,{error,target_unavailable}},State;
        true->
            Awake=rest_stand(State,V),
            Tool=yonder_combat:attack_item(P),Seq=maps:get(sequence,C),
            Key={Id,maps:get(combat_life,P),Seq,Target},Part=yonder_combat:body_part(Key),
            Raw=case yonder_combat:roll(Key,hit)<yonder_combat:hit_chance(yonder_combat:skill(P,weaponry),yonder_combat:skill(V,defence)) of
                true->yonder_combat:player_damage(P,Tool);false->0.0 end,
            {Blocked,Spent,Broken}=yonder_combat:protection(V,Raw),
            {Damage,Armoured}=yonder_equipment:protection(V,Part,Blocked),
            {_,Hurt}=yonder_condition:apply_damage(yonder_condition:consume_stamina(maps:get(condition,V),Spent),Part,Damage,#{type=>wound}),
            Protected=case Spent>0 of true->yonder_expansion:wear(Armoured,yonder_combat:blocking_item(V));false->Armoured end,
            After=(yonder_combat:gain(Protected,defence))#{condition=>Hurt},
            AttackPlan=yonder_mind:complete((yonder_economy:plan(P,yonder_combat:gain(yonder_expansion:wear(P,Tool),weaponry),[]))#{expansion=>true}),
            %% Combat is independent of any timed economic command the victim is
            %% performing, so its command envelope must not be finalized here.
            Plan0=(maps:remove(command,condition_plan(V,After,#{})))#{expansion=>true,animal_wound=>Damage,
                wound_part=>Part,wound_type=>wound,pvp_attacker=>AttackPlan,pvp_rows=>Rows,death_source=>{player_attack,<<>>},
                civic=>[{offence,Id,assault,Target,{maps:get(x,V),maps:get(y,V)}}]++
                  case yonder_condition:is_dead(Hurt) of true->[{offence,Id,killing,Target,{maps:get(x,V),maps:get(y,V)}}];false->[] end},
            Plan=case Source=:=self() of true->Plan0;
                false->Plan0#{pvp_owner=>{Id,{maps:get(region,Live),maps:get(token,Live)}}} end,
            Outcome=yonder_combat:report(P,yonder_combat:verb(Tool),V,Part,Damage,yonder_condition:is_dead(Hurt)),
            Text=case Spent>0 of true->iolist_to_binary([Outcome,io_lib:format(" ~s blocks ~.1f damage.",[yonder_combat:name(V),Spent])]);false->Outcome end,
            Context=#{kind=>pvp_hit,player=>Target,source=>Source,ref=>Ref,attacker=>Id,sequence=>Seq,
                target=>Target,hit=>Damage,broken=>Broken,text=>Text,borrowed_rows=>maps:keys(Rows),started=>maps:get(due,C)},
            case yonder_store_pg:submit_economy(Plan,Context) of
                {ok,_}->
                    case Source=:=self() of
                        true->Awake;
                        false->yonder_store_pg:combat_import_rows(Rows),
                            Monitor=monitor(process,Source),
                            Entry=#{role=>victim,player=>Target,monitor=>Monitor},
                            Awake#state{combat_pending=(Awake#state.combat_pending)#{Ref=>Entry}} end;
                {error,Reason}->Source!{pvp_result,Ref,{error,Reason}},Awake
            end
    end.

combat_pvp_committed(State,Plan,Context)->
    Source=maps:get(source,Context),Ref=maps:get(ref,Context),
    AttackPlan=maps:get(pvp_attacker,Plan),
    Applied=apply_economy(State,Plan),Id=maps:get(player,Context),V0=maps:get(Id,Applied#state.players),
    V=combat_expose(V0),Next=put_player(Applied,V),
    combat_equipment_lost(V,maps:get(before,Plan)),
    notify_owner(V,[{log,maps:get(text,Context)},{player_condition,V},{inventory,V},{skills,V},combat_message(V),
        {combat_outcome,maps:get(attacker,Context),maps:get(sequence,Context),Id,maps:get(hit,Context),maps:get(broken,Context)}]),
    %% Only the attacker's completion broadcasts the shared combat log.
    Rows=yonder_store_pg:combat_rows(maps:get(before,AttackPlan)),
    Done=case Source=:=self() of
        true->combat_pvp_result(Next,Ref,{ok,AttackPlan,Context,Rows});
        false->Source!{pvp_result,Ref,{ok,AttackPlan,Context,Rows}},
            yonder_store_pg:combat_forget_rows(maps:keys(Rows)),combat_pvp_release(Next,Ref) end,
    case yonder_condition:is_dead(maps:get(condition,V)) of true->death_state(do_respawn(Done,V));false->Done end.

combat_pvp_failed(State,Context,Reason)->
    Source=maps:get(source,Context),Ref=maps:get(ref,Context),
    Source!{pvp_result,Ref,{error,Reason}},
    case Source=:=self() of true->State;false->
        yonder_store_pg:combat_forget_rows(maps:get(borrowed_rows,Context)),combat_pvp_release(State,Ref) end.

combat_pvp_result(State,Ref,Result)->
    case maps:get(Ref,State#state.combat_pending,none) of
        #{role:=source,player:=Id}->
            yonder_store_pg:release_checkpoints([Id]),Next=combat_pvp_release(State,Ref),
            case Result of
                {error,_}->
                    P=maps:get(Id,Next#state.players),C=combat_state(P),
                    %% Spread retries so reciprocal cross-region attacks cannot
                    %% repeatedly collide while reserving each other.
                    Delay=250+trunc(yonder_combat:roll({Id,maps:get(sequence,C)},retry)*500),
                    combat_put(Next,P,C#{phase=>recover,due=>max(combat_now(),maps:get(ready_at,C))+Delay});
                {ok,Plan,Context,Rows}->
                    yonder_store_pg:combat_import_rows(Rows),
                    Applied=combat_committed(Next,Plan,Context#{kind=>combat_hit,player=>Id}),
                    P=maps:get(Id,Applied#state.players),
                    put_player(Applied,combat_expose(P))
            end;
        _->State
    end.
combat_pvp_release(State,Ref)->
    case maps:take(Ref,State#state.combat_pending) of
        {#{monitor:=Monitor},Rest}->case Monitor of none->ok;_->demonitor(Monitor,[flush]) end,
            State#state{combat_pending=Rest};
        error->State end.

combat_expose(P)->P#{combat=>(combat_state(P))#{exposed_until=>combat_now()+round(yonder_combat:cfg(disconnect_ms))}}.
