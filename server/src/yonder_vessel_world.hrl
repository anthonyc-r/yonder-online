%% Regional vessel runtime. Canonical item payloads remain unchanged until the
%% asynchronous checkpoint commits; live transforms are a separate cache.
vessel_sync(State,Ground,Before)->
    {Region,_}=get(yonder_region_identity),
    lists:foldl(fun
        ({put,#{id:=Id,vessel:=V}=I},St)->
            case maps:get(Id,St#state.vessel_live,none) of
                #{vessel:=Live}=Existing->
                    Old=maps:get(vessel,maps:get(Id,Before#state.items,#{}),#{}),
                    %% Background decay and attachment commits carry a durable
                    %% checkpoint, not the latest simulation transform. Preserve
                    %% motion unless this transaction deliberately changes it.
                    Keep=[K||K<-[speed,throttle,sail_trim,rowing_effort,helm,anchored,mode],
                        maps:get(K,V,none)=:=maps:get(K,Old,none)],
                    Ps=maps:map(fun(E,A)->case maps:get(E,St#state.players,none) of
                        #{ship_id:=Id,ship_local:=Local}->maps:merge(A,maps:with([x,y,z],Local));
                        _->A end end,maps:get(passengers,V)),
                    Next=maps:merge(I,maps:with([tile_x,tile_y,ox,oy],Existing)),
                    NextV=(maps:merge(V,maps:with([x,y,yaw|Keep],Live)))#{passengers=>Ps},
                    St#state{vessel_live=(St#state.vessel_live)#{Id=>Next#{vessel=>NextV}}};
                none->case yonder_regions:from_tile({maps:get(tile_x,I),maps:get(tile_y,I)})=:=Region of
                    true->case maps:is_key(Id,Before#state.items) of false->vessel_open_thin_ice(I,I);true->ok end,
                        St#state{vessel_live=(St#state.vessel_live)#{Id=>I}};
                    false->St end
            end;
        ({delete,Id},St)->St#state{vessel_live=maps:remove(Id,St#state.vessel_live)};
        (_,St)->St
    end,State,Ground).
%% Explicit helm/anchor/mode commands win even if their value happens to
%% equal an older durable checkpoint (for example, a reconnect before save).
vessel_apply_control(State,#{vessel_control:=true,ground:=Ground})->
    lists:foldl(fun
        ({put,#{id:=Id,vessel:=V}},St)->case maps:get(Id,St#state.vessel_live,none) of
            #{vessel:=Live}=I->St#state{vessel_live=(St#state.vessel_live)#{Id=>I#{vessel=>maps:merge(Live,maps:with([helm,anchored,mode,speed,throttle,sail_trim,rowing_effort],V))}},
                vessel_sent=maps:remove(Id,St#state.vessel_sent)};
            _->St end;
        (_,St)->St
    end,State,Ground);
vessel_apply_control(State,_)->State.
vessel_tick(State,Start,Now)->
    Began=erlang:monotonic_time(microsecond),
    Next=lists:foldl(fun(Id,St)->vessel_step(St,Id,(Now-Start)/1000000,Now) end,State,maps:keys(State#state.vessel_live)),
    case map_size(State#state.vessel_live) of
        0->ok;
        _->Elapsed=erlang:monotonic_time(microsecond)-Began,
            yonder_metrics:observe(vessel_tick,Elapsed),yonder_metrics:maximum(vessel_tick_max_us,Elapsed)
    end,Next.
vessel_step(State,Id,_Dt,_Now) when is_map_key(Id,State#state.vessel_handoffs)->State;
vessel_step(State0,Id,Dt,Now)->
    State=vessel_resume(State0,Id),
    I=maps:get(Id,State#state.vessel_live),V=maps:get(vessel,I),
    case yonder_vessel:ready(I) andalso not maps:get(anchored,V) of
        false->vessel_step_ready(State,Id,Dt,Now);
        true->M=yonder_map:tile_metres(),
            Keys=terrain_near(State,#{x=>maps:get(x,V)/M,y=>maps:get(y,V)/M}),
            case yonder_environment_cache:with_motion(Keys,
                    fun()->vessel_step_ready(State,Id,Dt,Now) end) of
                {ready,Next}->Next;pending->State end
    end.
%% Releasing the wheel keeps the rig and heading. An empty or disconnected
%% vessel still stops; a connected passenger can walk the deck under sail.
vessel_has_crew(#{id:=Id,vessel:=V}=I,Players)->
    Eligible=fun(E)->case maps:get(E,Players,none) of
        #{ship_id:=Id,session:=_}=Q->yonder_lock:allowed(Q,I) andalso
            not maps:get(leaving,Q,false) andalso not maps:get(pending_death,Q,false);
        _->false end end,
    case maps:get(helm,V) of
        0->lists:any(Eligible,maps:keys(maps:get(passengers,V)));
        Pilot->Eligible(Pilot)
    end.
vessel_step_ready(State,Id,Dt,Now)->
    I=maps:get(Id,State#state.vessel_live),V=maps:get(vessel,I),Pilot=maps:get(helm,V),
    P=maps:get(Pilot,State#state.players,#{}),
    Connected=vessel_has_crew(I,State#state.players),
    Input=case Now-maps:get(ship_input_at,P,Now-250001)<250000 of true->maps:get(ship_input,P,#{});false->#{} end,
    Rowers=[E||{E,A}<-maps:to_list(maps:get(passengers,V)),(E=:=Pilot orelse maps:get(rowing,A,false)),
                 Q<-[maps:get(E,State#state.players,#{})],maps:is_key(condition,Q),maps:get(stamina,maps:get(condition,Q),0)>0],
    RowerSet=maps:from_keys(Rowers,true),
    Wind=yonder_vessel:wind(State#state.climate,maps:get(x,V),maps:get(y,V)),
    OldPersisted=maps:get(Id,State#state.items,I),
    Busy=yonder_store_pg:pending_player(Id),
    N=case {Connected,Busy} of
        {false,_}->(yonder_vessel:stop(I))#{vessel=>V#{helm=>0,anchored=>true,speed=>0.0}};
        {_,true}->I;
        _->case yonder_vessel:ready(I) andalso not maps:get(anchored,V) of
            false->yonder_vessel:stop(I);
            true->World=yonder_vessel_actions:collision_world(world_view(State),Id),
                yonder_vessel:step(I,Input#{rowers=>length(Rowers)},Wind,Dt,fun(X,Y,D)->yonder_vessel_actions:clear(World,X,Y,D) end)
        end
    end,
    case maps:with([x,y,yaw],maps:get(vessel,N))=/=maps:with([x,y,yaw],V) of
        true->vessel_open_thin_ice(I,N,snapshot);
        false->ok end,
    V1=(maps:get(vessel,N))#{wind=>Wind},
    St0=State#state{vessel_live=(State#state.vessel_live)#{Id=>N#{vessel=>V1}}},
    St1=lists:foldl(fun(E,St)->case maps:get(E,St#state.players,none) of
        #{ship_id:=Id}=Q->
            A=maps:get(ship_local,Q,maps:get(E,maps:get(passengers,V1))),
            {X,Y}=yonder_vessel:local_to_world(N,maps:get(x,A),maps:get(y,A)),M=yonder_map:tile_metres(),
            Z=yonder_vessel:base_z(N)+maps:get(z,A),
            C=case maps:get(mode,V1)=:=rowing andalso maps:get(speed,V1)>0 andalso maps:is_key(E,RowerSet) of
                true->yonder_condition:consume_stamina(maps:get(condition,Q),3.0*Dt);false->maps:get(condition,Q) end,
            Q1=Q#{x=>X/M,y=>Y/M,z=>Z,condition=>C,locomotion=>(maps:get(locomotion,Q,#{}))#{mode=>walking,z=>Z}},
            %% Membership already registered subscriptions and checkpointing.
            %% Moving the hull only updates the pose; do not re-register each
            %% passenger's inventory/viewers/checkpoint schedule at 20 Hz.
            StA=put_internal_player(St,E,Q1),
            case maps:is_key(session,Q1) of true->publish_replica(StA,Q1);false->ok end,
            StB=StA#state{aoi=yonder_aoi:move(StA#state.aoi,E,maps:get(x,Q),maps:get(y,Q),X/M,Y/M)},
            case yonder_map:chunk_of(maps:get(x,Q),maps:get(y,Q))=:=yonder_map:chunk_of(X/M,Y/M) of true->StB;false->refresh_chunks(StB,E) end;
        _->St end end,St0,maps:keys(maps:get(passengers,V1))),
    %% Publish a single compact transform and its local attachments together.
    Interval=case maps:get(speed,V1)>0 orelse lists:any(fun(E)->maps:is_key(E,St1#state.players) end,maps:keys(maps:get(passengers,V1))) of true->100000;false->1000000 end,
    Last=maps:get(Id,St1#state.vessel_sent,Now-Interval),
    St2=case Now-Last>=Interval of
        true->broadcast_object(St1,{maps:get(tile_x,N),maps:get(tile_y,N)},{vessel_state,N#{vessel=>V1}}),
              St1#state{vessel_sent=(St1#state.vessel_sent)#{Id=>Now}};
        false->St1 end,
    SavedAt=maps:get(Id,St2#state.vessel_saved,Now-5000000),
    {Region,_}=get(yonder_region_identity),
    Crossing=yonder_regions:from_tile({maps:get(tile_x,N),maps:get(tile_y,N)})=/=Region,
    case Crossing of
        true->vessel_handoff_begin(St2,Id);
        false->case not Busy andalso N=/=OldPersisted andalso Now-SavedAt>=5000000 of
        true->case yonder_store_pg:submit_decay(OldPersisted,N,#{kind=>vessel_checkpoint,vessel=>Id}) of
            {ok,_}->St2#state{vessel_saved=(St2#state.vessel_saved)#{Id=>Now}};
            _->St2 end;
        false->St2 end end.
vessel_player_move(State,P,Yaw,Fwd,Strafe,Dt)->
    Id=maps:get(ship_id,P),Pid=maps:get(id,P),
    case maps:get(Id,State#state.vessel_live,maps:get(Id,State#state.items,none)) of
        #{vessel:=V,type:=T}=I->
            A=maps:get(ship_local,P),
            case maps:get(helm,V)=:=Pid of
                true->put_internal_player(State,Pid,#{yaw=>Yaw,ship_input=>#{forward=>Fwd,strafe=>Strafe},ship_input_at=>erlang:monotonic_time(microsecond)});
                false->
                    case maps:get(walkable,yonder_vessel:spec(T)) of
                        false->put_internal_player(State,Pid,#{yaw=>Yaw});
                        true->Angle=Yaw-maps:get(yaw,V),Norm=max(1.0,math:sqrt(Fwd*Fwd+Strafe*Strafe)),
                            ToX=maps:get(x,A)+(math:sin(Angle)*Fwd+math:cos(Angle)*Strafe)*2.0*yonder_strength:speed(P)*Dt/Norm,
                            ToY=maps:get(y,A)+(math:cos(Angle)*Fwd-math:sin(Angle)*Strafe)*2.0*yonder_strength:speed(P)*Dt/Norm,
                            {X,Y}=yonder_vessel:deck_move(I,maps:get(x,A),maps:get(y,A),ToX,ToY),
                            case yonder_vessel:deck_height(I,X,Y) of
                                outside->put_internal_player(State,Pid,#{yaw=>Yaw});
                                {ok,Z}->A1=A#{x=>X,y=>Y,z=>Z},Ps=maps:get(passengers,V),
                                    St=State#state{vessel_live=(State#state.vessel_live)#{Id=>I#{vessel=>V#{passengers=>Ps#{Pid=>A1}}}}},
                                    {WX,WY}=yonder_vessel:local_to_world(I,X,Y),M=yonder_map:tile_metres(),
                                    Height=yonder_vessel:base_z(I)+Z,
                                    Trained=yonder_strength:travel(P,math:sqrt(math:pow(X-maps:get(x,A),2)+math:pow(Y-maps:get(y,A),2)+math:pow(Z-maps:get(z,A,Z),2)),Fwd=/=0 orelse Strafe=/=0),
                                    Moved=put_internal_player(St,Pid,#{strength_effort=>maps:get(strength_effort,Trained,0.0),yaw=>Yaw,ship_local=>A1,x=>WX/M,y=>WY/M,z=>Height,
                                        locomotion=>(maps:get(locomotion,P,#{}))#{mode=>walking,z=>Height}}),
                                    Indexed=Moved#state{aoi=yonder_aoi:move(Moved#state.aoi,Pid,maps:get(x,P),maps:get(y,P),WX/M,WY/M)},
                                    case yonder_map:chunk_of(maps:get(x,P),maps:get(y,P))=:=yonder_map:chunk_of(WX/M,WY/M) of
                                        true->Indexed;false->refresh_chunks(Indexed,Pid) end
                            end
                    end
            end;
        _->State
    end.

%% Newly resident ships always resume at rest; never replay offline controls.
vessel_hydrate(State,Items)->
    {Region,_}=get(yonder_region_identity),
    Live=maps:fold(fun(Id,I,Acc)->case I of
        #{vessel:=V}->case maps:get(Id,Acc,none) of
            #{vessel:=LV}=Existing->
                Motion=case maps:get(helm,V)=:=maps:get(helm,LV) andalso maps:get(anchored,V)=:=maps:get(anchored,LV) of
                    true->[x,y,yaw,speed,throttle,sail_trim,rowing_effort];false->[x,y,yaw] end,
                Ps=maps:map(fun(E,A)->case maps:get(E,State#state.players,none) of
                    #{ship_id:=Id,ship_local:=Local}->Local;_->A end end,maps:get(passengers,V)),
                Updated=I#{vessel=>(maps:merge(V,maps:with(Motion,LV)))#{passengers=>Ps}},
                Acc#{Id=>maps:merge(Updated,maps:with([tile_x,tile_y,ox,oy],Existing))};
            none->case yonder_regions:from_tile({maps:get(tile_x,I),maps:get(tile_y,I)})=:=Region of
                false->Acc;
                true->Acc#{Id=>I#{vessel=>V#{speed=>0.0,helm=>0,anchored=>true}}} end
        end;
        _->Acc end end,State#state.vessel_live,Items),
    State#state{vessel_live=Live}.

vessel_handoff_begin(State,Id)->
    I=maps:get(Id,State#state.vessel_live),
    Online=[Pid||Pid<-maps:keys(maps:get(passengers,maps:get(vessel,I))),
        P<-[maps:get(Pid,State#state.players,#{})],maps:is_key(session,P)],
    case Online of
        []->State#state{vessel_live=(State#state.vessel_live)#{Id=>maps:get(Id,State#state.items)}};
        _->Ticket=make_ref(),
            Next=lists:foldl(fun(Pid,St)->P=maps:get(Pid,St#state.players),
                maps:get(session,P)!{handoff_prepare,self(),Pid,Ticket},
                put_player(St,P#{handoff=>{Ticket,waiting}}) end,State,Online),
            Next#state{vessel_handoffs=(Next#state.vessel_handoffs)#{Id=>#{ticket=>Ticket,players=>Online,phase=>draining}}}
    end.
vessel_handoff_drain(State,Id)->
    H=maps:get(Id,State#state.vessel_handoffs),Ticket=maps:get(ticket,H),
    Players=[P||Pid<-maps:get(players,H),P<-[maps:get(Pid,State#state.players,none)],is_map(P)],
    Ready=Players=/=[] andalso lists:all(fun(P)->maps:get(handoff,P,none)=:={Ticket,draining} andalso
        not yonder_store_pg:pending_player(maps:get(id,P)) andalso
        not yonder_commands:pending_actor(State#state.commands,maps:get(id,P)) end,Players),
    case maps:get(phase,H)=:=draining andalso Ready andalso not yonder_store_pg:pending_player(Id) of
        false->case {maps:get(phase,H),Players} of
            {draining,[P|_]}->erlang:send_after(20,self(),{handoff_drain,maps:get(id,P),Ticket}),State;
            {draining,[]}->State#state{vessel_handoffs=maps:remove(Id,State#state.vessel_handoffs),
                vessel_live=(State#state.vessel_live)#{Id=>yonder_vessel:stop(maps:get(Id,State#state.items))}};
            _->State end;
        true->
            [cancel_condition_timer(P)||P<-Players],
            Saved=[begin {Q,_,_}=advance_condition(State,P,fun(C)->yonder_condition:set_blocked(C,false) end),
                Q#{busy=>none,condition_timer=>none,handoff=>{Ticket,committing}} end||P<-Players],
            I=maps:get(Id,State#state.vessel_live),V=maps:get(vessel,I),
            %% The durable recovery point is always stopped. Sessions reconnect
            %% through the root's new region, including actors across a deck edge.
            Next=I#{vessel=>V#{helm=>0,anchored=>true,speed=>0.0}},
            Old=maps:get(Id,State#state.items),[Pilot|_]=Saved,
            Plan=(yonder_economy:plan(Pilot,Pilot,[]))#{vessel_handoff=>{Old,Next,Saved},vessel_resume=>maps:with([helm,anchored,speed,throttle,sail_trim,rowing_effort,mode],V),
                expected_ground=>[{Id,Old}],ground=>[{put,Next}]},
            case yonder_store_pg:submit_economy(Plan,#{kind=>vessel_handoff,vessel=>Id,ticket=>Ticket,players=>maps:get(players,H)}) of
                {ok,_}->St=lists:foldl(fun(P,A)->put_player(A,P) end,State,Saved),
                    St#state{vessel_handoffs=(St#state.vessel_handoffs)#{Id=>H#{phase=>committing}}};
                {error,_}->[P|_]=Players,erlang:send_after(20,self(),{handoff_drain,maps:get(id,P),Ticket}),State
            end
    end.

vessel_resume(State,Id)->
    case ets:lookup(yonder_vessel_transits,Id) of
        [{Id,Region,Owner,Until,Motion,Pids}=Entry]->
            {Here,_}=get(yonder_region_identity),
            case Region=:=Here of
                false->State;
                true->case Until>erlang:monotonic_time(millisecond) andalso (Owner=:=none orelse Owner=:=self()) of
                    false->ets:delete_object(yonder_vessel_transits,Entry),State;
                    true->ets:insert(yonder_vessel_transits,{Id,Region,self(),Until,Motion,Pids}),
                        case lists:all(fun(P)->maps:is_key(P,State#state.players) end,Pids) of
                            false->State;
                            true->ets:delete(yonder_vessel_transits,Id),I=maps:get(Id,State#state.vessel_live),
                                V=maps:get(vessel,I),
                                State#state{vessel_live=(State#state.vessel_live)#{Id=>I#{vessel=>maps:merge(V,Motion)}}}
                        end
                end
            end;
        []->State
    end.

vessel_handoff_finish(State,Id,Ticket)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Sid}=P->
            Stream={sets:to_list(maps:get(chunks,P,sets:new([{version,2}]))),
                yonder_streams:checkpoint(State#state.streams,Id),yonder_router:content_revision(),maps:get(distant_revision,P,none),
                maps:get(seen,P,sets:new([{version,2}])),maps:get(debug_speed,P,1.0)},
            ets:insert(yonder_combat_handoffs,{Id,Sid,maps:get(owner_epoch,P),combat_now()+60000,{combat_state(P),maps:get(combat_life,P,maps:get(owner_epoch,P))}}),
            Next=leave_ready(State,Id),
            Sid!{handoff_saved,self(),Ticket,Stream,maps:get(acked_seq,P,none)},Next;
        _->State
    end.

%% Called only for committed deployment or a changed hull pose. Ice may freeze
%% around an idle occupied vessel without being broken every simulation tick.
vessel_open_thin_ice(I,N)->vessel_open_thin_ice(I,N,committed).
vessel_open_thin_ice(I,N,Mode)->
    At=erlang:system_time(millisecond),
    %% Deployment is already committed and may outlive this region. Transfer
    %% each intent to the bounded environment queue, preserving its event time;
    %% the database checks ice thickness under the same lock as settlement.
    lists:foreach(fun({X,Y})->
        Needed=case Mode of
            committed->true;
            snapshot->Ice=maps:get(ice,yonder_environment_cache:cell(X,Y)),Ice>0 andalso Ice<120
        end,
        case Needed of true->yonder_environment_cache:break_thin(X,Y,At);false->ok end
    end,
        yonder_vessel:swept_tiles(I,N)).
