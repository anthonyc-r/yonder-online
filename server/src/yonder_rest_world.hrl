%% Furniture rest uses the existing action and condition clocks. Only entry
%% holds a normal action timer; occupied furniture has no timer or world job.
rest_start(State,P,A,T)->
    case rest_check(State,P,A,T) of
        {error,E}->{reply,{error,E},State};
        {ok,I,_}->start_or_run(State,P,A,{rest,A,T,yonder_rest:signature(I)})
    end.
rest_check(State,P,A,T)->
    case yonder_rest:validate(world_view(State),P,A,T) of
        {error,E}->{error,E};
        {ok,I,Profile}->
            Candidates=[yonder_rest:anchor(I,Profile,N)||N<-lists:seq(0,length(maps:get(slots,Profile))-1),
                yonder_rest:available(maps:get(id,I),N)],
            Near=lists:sort(fun(L,R)->rest_distance(P,L)<rest_distance(P,R) end,Candidates),
            case [R||R<-Near,rest_destination(State,P,R)] of
                [R|_]->{ok,I,R};
                []->{error,case Candidates of []-><<"That furniture is occupied">>;
                    _-><<"Move to a clear, dry approach to the furniture">> end}
            end
    end.
rest_distance(P,R)->math:pow(maps:get(x,P)-maps:get(x,R),2)+math:pow(maps:get(y,P)-maps:get(y,R),2).
rest_destination(State,P,R)->
    Old={maps:get(x,P),maps:get(y,P)},Dest={maps:get(x,R),maps:get(y,R)},
    %% A tile is four metres. Keep the snap to a short ordinary approach.
    Near=rest_distance(P,R)=<math:pow(2.0/yonder_map:tile_metres(),2),
    Walls=maps:merge(maps:merge(State#state.walls,State#state.expansion_walls),yonder_lock:denied_edges(State#state.locked_doors,P)),
    Wall=yonder_collision:move(Walls,Old,Dest),
    Clear=yonder_collision:trees(State#state.tree_at,State#state.trees,Old,Wall),
    Close=abs(element(1,Clear)-element(1,Dest))<0.000001 andalso abs(element(2,Clear)-element(2,Dest))<0.000001,
    Near andalso Close andalso
    yonder_trap:crossing(world_view(State),Old,Dest,erlang:system_time(millisecond),maps:get(mine_cell,P,0))=:=none andalso
    case maps:get(mine_cell,P,0) of
        0->S=yonder_locomotion:sample(State#state.corners,element(1,Dest),element(2,Dest),State#state.width,State#state.height),
            Here=yonder_locomotion:sample(State#state.corners,element(1,Old),element(2,Old),State#state.width,State#state.height),
            maps:get(z,Here)>=0.05 andalso maps:get(z,S)>=0.05 andalso
            not maps:get(swimming,Here) andalso not maps:get(swimming,S) andalso
            abs(maps:get(z,S)-maps:get(z,Here))=<0.3 andalso
            math:sqrt(math:pow(maps:get(gx,S),2)+math:pow(maps:get(gy,S),2))=<0.18;
        Mine->Moved=yonder_mining:move(world_view(State),P,element(1,Dest),element(2,Dest),erlang:system_time(millisecond)),
            maps:get(mine_cell,Moved,0)=:=Mine andalso abs(maps:get(x,Moved)-element(1,Dest))<0.000001 andalso
                abs(maps:get(y,Moved)-element(2,Dest))<0.000001
    end.
rest_plan(State,P,A,T,Signature)->
    case rest_check(State,P,A,T) of
        {error,E}->{error,E,State};
        {ok,I,R}->case yonder_rest:signature(I)=:=Signature of
            false->{error,<<"The furniture moved or changed">>,State};
            true->case yonder_rest:claim(maps:get(id,I),maps:get(slot,R),P) of
                {error,_}->{error,<<"That furniture is occupied">>,State};
                {ok,Claim}->Entry=#{rest=>R#{claim=>Claim},sequence=>maps:get(action_seq,P),session=>maps:get(session,P)},
                    Pending=put_player(State,P#{rest_pending=>Entry}),
                    Plan=(yonder_economy:plan(P,P,[]))#{read_ground=>[{maps:get(id,I),I}],rest_enter=>Entry},
                    commit_economy(Pending,Plan)
            end
        end
    end.
rest_apply(State,#{rest_enter:=Entry,player:=#{id:=Id}})->
    P=maps:get(Id,State#state.players),R=maps:get(rest,Entry),
    Same=maps:get(rest_pending,P,none)=:=Entry andalso maps:get(action_seq,P,0)=:=maps:get(sequence,Entry) andalso
        maps:get(session,P,none)=:=maps:get(session,Entry),
    A=case maps:get(mode,R) of sitting->1930;sleeping->1931 end,T={item,maps:get(support,R)},
    %% Our own reservation is occupied, so validate the stored slot directly.
    Valid=case yonder_rest:validate(world_view(State),P,A,T) of
        {ok,I,_}->yonder_rest:signature(I)=:=maps:get(signature,R) andalso rest_destination(State,P,R);
        _->false end,
    case Same andalso Valid of
        false->rest_abort(State,P);
        true->
            yonder_motion:remove(State#state.motion,Id),
            X=maps:get(x,R),Y=maps:get(y,R),
            Bare=(maps:remove(rest_pending,P))#{x=>X,y=>Y,yaw=>maps:get(yaw,R),moving=>false,swimming_moving=>false},
            Z=case maps:get(mine_cell,P,0) of 0->yonder_map:surface_z(State#state.corners,X,Y,State#state.width,State#state.height);_->maps:get(floor_z,P)+0.05 end,
            L=#{mode=>walking,z=>Z,peak=>Z,vx=>0.0,vy=>0.0,vz=>0.0},
            Resting=Bare#{locomotion=>L,rest=>R,rest_revision=>yonder_rest:next_revision()},
            %% Anchor pose must precede posture for the owner's camera.
            notify_owner(Resting,[{player_moved,Id,X,Y,Z,maps:get(yaw,R)}]),
            Anchored=put_player(State,Resting),
            AOI=yonder_aoi:move(Anchored#state.aoi,Id,maps:get(x,P),maps:get(y,P),X,Y),
            Next=Anchored#state{aoi=AOI,locomotion_active=maps:remove(Id,Anchored#state.locomotion_active)},
            case yonder_map:chunk_of(maps:get(x,P),maps:get(y,P))=:=yonder_map:chunk_of(X,Y) of
                true->Next;false->refresh_chunks(Next,Id) end
    end;
rest_apply(State,_)->State.
rest_abort(State,P)->case maps:get(rest_pending,P,none) of
    #{rest:=#{claim:=C}}->yonder_rest:release(C),put_player(State,maps:remove(rest_pending,P));
    _->State end.
rest_stand(State,P)->
    Aborted=rest_abort(State,P),Current=maps:get(maps:get(id,P),Aborted#state.players,P),
    case maps:is_key(rest,Current) of
        false->Aborted;
        true->put_player(Aborted,yonder_rest:clear(Current))
    end.
rest_move(State,Id,Fwd,Strafe)->
    case clamp_dir(Fwd)/=0.0 orelse clamp_dir(Strafe)/=0.0 of
        false->State;
        true->P=maps:get(Id,State#state.players),
            case maps:get(busy,P,none) of
                #{job:={rest,_,_,_}}->{reply,{ok,Msgs},S}=stop_action(State,P),notify_owner(P,Msgs),S;
                #{job:={world_prop,_,_,_}}->{reply,{ok,Msgs},S}=stop_action(State,P),notify_owner(P,Msgs),S;
                _->rest_stand(State,P)
            end
    end.
rest_request(State,Q) when is_tuple(Q),tuple_size(Q)>=2->
    Physical=case Q of
        {context_act,_,A,_} when A>=1960,A=<1975->false;
        {context_act,Actor,6,Wire}->
            case {yonder_context:decode_target(Wire),maps:get(Actor,State#state.players,none)} of
                {{surface_item,_,_,_}=T,#{rest:=#{mode:=sitting}}=Sitter}->
                    case yonder_surface_container:open(world_view(State),Sitter,T,decay_now()) of {ok,_,_}->false;_->true end;
                _->true end;
        {context_act,Actor,5,{9,_,_,_,Item}}->
            not rest_surface_transfer(State,Actor,2,Item);
        {context_act,Actor,10,{6,_,_,_,_}}->
            case maps:get(Actor,State#state.players,none) of #{rest:=#{mode:=sitting}}->false;_->true end;
        {container_transfer,Actor,Source,Target,Items}->
            case maps:get(Actor,State#state.players,none) of
                #{open_container:=Cid} when Source=:=0,Target=:=Cid ->
                    not lists:all(fun(Item)->rest_surface_transfer(State,Actor,1,Item) end,Items);
                #{open_container:=Cid} when Source=:=Cid,Target=:=0 ->
                    not lists:all(fun(Item)->rest_surface_transfer(State,Actor,2,Item) end,Items);
                _->true end;
        {container_command,Actor,Op,Cid,Item} when Op=:=1;Op=:=2->
            case maps:get(Actor,State#state.players,none) of
                #{open_container:=Cid}->not rest_surface_transfer(State,Actor,Op,Item);
                _->true end;
        {context_act,Actor,A,_} when A=:=750;A=:=1920;A>=1945,A=<1952->
            case maps:get(Actor,State#state.players,none) of
                #{rest:=#{mode:=sitting}}->false;_->true end;
        {context_act,Actor,A,Wire} when A=:=1942;A=:=1943->
            %% Preserve our occupied support until rotation admission rejects
            %% it. A stale menu command must not silently stand us up first.
            case {yonder_context:decode_target(Wire),maps:get(Actor,State#state.players,none)} of
                {{surface_item,_,_,_},#{rest:=#{mode:=sitting}}}->false;
                {{item,Support},#{rest:=#{support:=Support}}}->false;
                _->true end;
        {context_act,_,A,_}->not lists:member(A,[0,1,1930,1931,1932]);
        {identity,_,1400,_,_,_}->false;
        {container_command,_,0,_,_}->false;
        {document,_,0,_,_,_}->false;
        {civic_context,_,A,_,_,_,_} when A=:=2200;A=:=2235;A=:=2236;A=:=2237->false;
        {civic,_,Op,_,_,_} when Op=:=0;Op=:=24->false;
        _->lists:member(element(1,Q),[forage,craft,drop,drop_items,place,dig,identity,document,civic,civic_context,trade,animal_command,combat,container_command,pour_fluid])
    end,
    case {Physical,maps:get(element(2,Q),State#state.players,none)} of
        {true,P} when is_map(P)->rest_stand(State,P);
        _->State end;
rest_request(State,_)->State.
rest_surface_transfer(State,Actor,Op,Item)->case maps:get(Actor,State#state.players,none) of
    #{rest:=#{mode:=sitting},open_container:=Cid}=P->
        case yonder_surface_container:source(world_view(State),P,Cid) of
            {ok,_,C}->case Op of
                1->yonder_player:item_by_id(P,Item)=/=none;
                2->yonder_item:content_by_id(C,Item)=/=none end;
            none->false end;
    _->false end.
rest_support_changed(State,Old,New)->
    case yonder_rest:signature(Old)=/=yonder_rest:signature(New) of
        false->State;
        true->Id=maps:get(id,Old,maps:get(id,New,0)),
            lists:foldl(fun({_Key,Actor,Owner,_,_,_},S)->case Owner=:=self() of
                true->rest_wake_support(S,Actor,Id);
                false->Owner!{rest_support_changed,Actor,Id},S end end,State,yonder_rest:occupants(Id))
    end.
rest_wake_support(State,Id,Support)->case maps:get(Id,State#state.players,none) of
    P when is_map(P)->case maps:get(support,maps:get(rest,P,#{}),0)=:=Support orelse
        maps:get(support,maps:get(rest,maps:get(rest_pending,P,#{}),#{}),0)=:=Support of
            true->rest_stand(State,P);false->State end;
    _->State end.
rest_invalidated(State,Before,Ids)->lists:foldl(fun(Id,S)->
    rest_support_changed(S,maps:get(Id,Before,#{}),maps:get(Id,S#state.items,#{})) end,State,Ids).
