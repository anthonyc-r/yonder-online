-module(yonder_rest).
-export([profile/1,actions/3,validate/4,anchor/3,signature/1,message/1,public/1,
         claim/3,release/1,occupants/1,available/2,clear/1,mode/1,normalize/1,next_revision/0,release_owner/1]).

%% Heights are measured support surfaces, not overall furniture bounds. Offsets
%% are metres; world XY is tiles. The client aligns its pelvis/body to this top.
profile(chair)->seat(0.455,[0.0],math:pi());
profile(bench)->seat(0.355,[-0.32,0.32],math:pi());
profile(stool)->seat(0.500,[0.0],math:pi());
profile(garden_bench)->seat(0.510,[-0.43,0.43],math:pi());
profile(ornate_chair)->seat(0.404,[0.0],0.0);
profile(rough_bench)->seat(0.451,[-0.29,0.29],math:pi());
profile(rough_stool)->seat(0.407,[0.0],math:pi());
profile(town_bench)->seat(0.47025,[-0.43,0.43],math:pi());
profile(bed)->bed(0.580,math:pi());
profile(reed_mat)->bed(0.028,math:pi());
profile(brush_bed)->bed(0.105,math:pi());
profile(sleeping_mat)->bed(0.029,math:pi());
profile(hide_bedroll)->bed(0.058,0.0);
profile(_)->none.
seat(H,Slots,Yaw)->#{mode=>sitting,height=>H,slots=>Slots,yaw=>Yaw}.
bed(H,Yaw)->#{mode=>sleeping,height=>H,slots=>[0.0],yaw=>Yaw}.
next_revision()->erlang:unique_integer([monotonic,positive]).
mode(P)->maps:get(mode,maps:get(rest,P,#{}),standing).
public(P)->{maps:get(rest_revision,P,1),maps:get(rest,P,none)}.
message(P)->
    R=maps:get(rest,P,#{}),Mode=case mode(P) of sitting->1;sleeping->2;_->0 end,
    {player_posture,maps:get(id,P),maps:get(combat_life,P,maps:get(owner_epoch,P,0)),
        maps:get(rest_revision,P,1),Mode,maps:get(support,R,0),maps:get(slot,R,0),
        maps:get(height,R,0.0),maps:get(yaw,R,0.0)}.
normalize(P)->case maps:is_key(rest,P) orelse maps:is_key(rest_pending,P) of
    false->P;true->case maps:get(leaving,P,false) orelse maps:get(pending_death,P,false) orelse
        maps:get(awaiting_respawn,P,false) orelse maps:is_key(disconnected_until,P) orelse maps:is_key(handoff,P) orelse
        yonder_condition:is_dead(maps:get(condition,P)) of true->clear(P);false->P end end.
clear(P)->case maps:is_key(rest,P) orelse maps:is_key(rest_pending,P) of
    false->P;
    true->lists:foreach(fun(K)->case maps:get(K,P,none) of #{claim:=C}->release(C);#{rest:=#{claim:=C}}->release(C);_->ok end end,[rest,rest_pending]),
        (maps:without([rest,rest_pending],P))#{rest_revision=>next_revision()}
end.

actions(W,P,T)->
    Stand=case mode(P) of standing->[];sleeping->[{1932,<<"Wake up">>}];_->[{1932,<<"Stand">>}] end,
    case T of {item,Id}->case maps:get(Id,maps:get(items,W,#{}),none) of
        #{type:=Type}=I->case profile(Type) of
            none->Stand;
            #{mode:=M,slots:=Slots}->case mode(P)=:=standing andalso yonder_context:item_in_reach(W,P,I) of
                true->A=case M of sitting->1930;sleeping->1931 end,
                    case lists:any(fun(N)->available(Id,N) end,lists:seq(0,length(Slots)-1)) of
                        true->[{A,case M of sitting-><<"Sit">>;sleeping-><<"Sleep">> end}|Stand];false->Stand end;
                false->Stand end end;
        _->Stand end;
    _->Stand end.

validate(W,P,A,{item,Id}) when A=:=1930;A=:=1931 ->
    case maps:get(Id,maps:get(items,W,#{}),none) of
        #{type:=Type,tile_x:=_,tile_y:=_}=I->
            M=case A of 1930->sitting;1931->sleeping end,
            case {profile(Type),eligible(P),yonder_context:item_in_reach(W,P,I),intact(I)} of
                {#{mode:=M}=Profile,true,true,true}->{ok,I,Profile};
                {none,_,_,_}->{error,<<"Choose a chair, bench or bed">>};
                {_,false,_,_}->{error,<<"Finish moving, working or fighting before resting">>};
                {_,_,false,_}->{error,<<"Move closer on the same floor">>};
                _->{error,<<"This furniture cannot support that posture">>}
            end;
        _->{error,<<"Choose intact furniture placed on the ground">>}
    end;
validate(_,_,_,_)->{error,<<"Choose furniture placed on the ground">>}.
eligible(P)->
    C=maps:get(combat,P,#{}),Now=erlang:monotonic_time(millisecond),
    mode(P)=:=standing andalso maps:get(busy,P,none)=:=none andalso maps:get(ship_id,P,0)=:=0 andalso
    yonder_locomotion:mode(P)=:=walking andalso not yonder_condition:is_dead(maps:get(condition,P)) andalso
    not maps:get(leaving,P,false) andalso not maps:get(pending_death,P,false) andalso
    not maps:get(awaiting_respawn,P,false) andalso not maps:is_key(disconnected_until,P) andalso
    not maps:is_key(handoff,P) andalso maps:get(target,C,0)=:=0 andalso
    maps:get(phase,C,idle)=:=idle andalso maps:get(exposed_until,C,Now)=<Now.
anchor(I,Profile,Slot)->
    Offset=lists:nth(Slot+1,maps:get(slots,Profile)),Yaw=maps:get(yaw,I,0.0),
    X=maps:get(tile_x,I)+maps:get(ox,I,0.5),Y=maps:get(tile_y,I)+maps:get(oy,I,0.5),
    #{support=>maps:get(id,I),slot=>Slot,mode=>maps:get(mode,Profile),height=>maps:get(height,Profile),
      x=>X+math:cos(Yaw)*Offset/yonder_map:tile_metres(),
      y=>Y-math:sin(Yaw)*Offset/yonder_map:tile_metres(),yaw=>Yaw+maps:get(yaw,Profile),
      signature=>signature(I)}.
signature(#{type:=T}=I)->case profile(T) of none->none;
    _->case yonder_item:damage(I)<100.0 of false->none;
        true->maps:with([type,tile_x,tile_y,ox,oy,yaw,mine_cell,floor_z],I) end end;
signature(_)->none.

%% One public ETS row per occupied slot. Region actors atomically reserve it;
%% stale owner/session claims are reclaimed on demand, never by a sweep job.
available(Id,Slot)->case lookup({Id,Slot}) of none->true;_->false end.
claim(Id,Slot,P)->
    Key={Id,Slot},Row={Key,maps:get(id,P),self(),maps:get(combat_life,P,maps:get(owner_epoch,P,0)),maps:get(session,P),make_ref()},
    case lookup(Key) of
        none->case ets:insert_new(yonder_rest_claims,Row) of true->{ok,Row};false->{error,occupied} end;
        _->{error,occupied}
    end.
release_owner(Owner)->case ets:whereis(yonder_rest_claims) of undefined->ok;_->
    ets:select_delete(yonder_rest_claims,[{{'_','_',Owner,'_','_','_'},[],[true]}]),ok end.
release(Row)->case ets:whereis(yonder_rest_claims) of undefined->ok;_->ets:delete_object(yonder_rest_claims,Row),ok end.
occupants(Id)->[R||N<-[0,1],R<-[lookup({Id,N})],R=/=none].
lookup(Key)->case ets:whereis(yonder_rest_claims) of
    undefined->none;
    _->case ets:lookup(yonder_rest_claims,Key) of
        [Row={_,Id,Owner,Life,Session,_}]->
            Live=is_process_alive(Owner) andalso case ets:whereis(yonder_player_replicas) of
                undefined->true;
                _->case yonder_router:public(Id) of #{owner:=Owner,session:=Session,combat_life:=Life}->true;_->false end end,
            case Live of true->Row;false->ets:delete_object(yonder_rest_claims,Row),none end;
        []->none end
end.

intact(I)->case yonder_item:settle(I,erlang:system_time(millisecond)) of {ok,N}->yonder_item:damage(N)<100.0;_->false end.
