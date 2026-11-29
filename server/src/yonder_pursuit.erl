-module(yonder_pursuit).
-export([step/5,provoke/4,active/1,runtime/2,provoke_target/5]).
%% Runtime epochs change on restart, but remain stable through regional handoff.
runtime(#{animal:=A}=I,Epoch)->
    case maps:get(combat_runtime,A,0)=:=Epoch of
        true->I;
        %% Retain the legacy threat atom in the loaded schema vocabulary:
        %% saved pre-pursuit animals must still decode with [safe] on restart.
        %% Its obsolete target/timer is discarded with other runtime state.
        false->I#{animal=>(maps:without([pursuit,route,threat],A))#{combat_runtime=>Epoch}} end.
%% This state travels with the animal's versioned payload, not its observer.
active(#{animal:=A})->case maps:get(pursuit,A,#{}) of #{phase:=P}->P=/=idle andalso P=/=return;_->false end;
active(_)->false.
provoke(#{animal:=_}=I,Identity,Pos,Now)->
    {Player,Life}=case Identity of {Id,Epoch}->{Id,Epoch};Id->{Id,0} end,
    provoke_target(I,{player,Player},Life,Pos,Now).
provoke_target(#{animal:=A}=I,Key,Life,Pos,Now)->
    P=maps:get(pursuit,A,#{}),
    case maps:get(phase,P,idle) of
        idle->set(I,(start(I,Key,Pos,Now))#{phase=>chase,target_life=>Life});
        return->set(I,(start(I,Key,Pos,Now))#{phase=>chase,target_life=>Life});
        Phase->case maps:get(target,P)=:=Key of
            true->set(I,P#{last_seen=>Pos,seen_at=>Now,
                phase=>case Phase of threaten->chase;_->Phase end});
            false->I end
    end.

step(W,#{type:=guard}=I,Players,Animals,Now)->
    case yonder_civic_service:mission(I) of
      #{phase:=Phase,x:=X,y:=Y} when Phase=:=outbound;Phase=:=returning->
        {set(I,#{phase=>idle}),{pursuit_move,{X,Y}}};
      _->step_ready(W,I,Players,Animals,Now) end;
step(W,I,Players,Animals,Now)->step_ready(W,I,Players,Animals,Now).
step_ready(W,I,Players,Animals,Now)->
    A=maps:get(animal,I),P0=maps:get(pursuit,A,#{phase=>idle}),
    %% No offline/catch-up impact: a suspended simulation must wind up afresh.
    P=case Now-maps:get(ai_at,A,Now)>1500 andalso maps:get(phase,P0)=:=windup of
        true->P0#{phase=>chase};false->P0 end,
    Candidates=[{{player,maps:get(id,T)},{maps:get(x,T),maps:get(y,T)},T}||T<-Players,maps:get(mine_cell,T,0)=:=0]++
        [{{animal,maps:get(id,T)},yonder_animal:position(T),T}||T<-Animals,maps:is_key(animal,T),
            yonder_animal:alive(T),maps:get(id,T)=/=maps:get(id,I)],
    advance(W,I,P,Candidates,Now).
advance(W,I,#{phase:=idle},Targets,Now)->
    R=species(I,notice_m)/yonder_map:tile_metres(),From=yonder_animal:position(I),
    Visible=[{dist(From,Pos),Key,Pos,T}||{Key,Pos,T}<-Targets,enemy(I,T),dist(From,Pos)=<R*R,visible(W,From,Pos)],
    case Visible of []->patrol(I,Targets,Now);_->
        {_,Key,Pos,T}=lists:min(Visible),P=(start(I,Key,Pos,Now))#{target_life=>maps:get(combat_life,T,0)},{set(I,P),stay} end;
advance(_W,I,#{phase:=return,origin:=Origin}=P,_Targets,_Now)->
    case dist(yonder_animal:position(I),Origin)<0.25 of
        true->{set(I,#{phase=>idle}),stay};false->{set(I,P),{pursuit_move,Origin}} end;
advance(W,I,P,Targets,Now)->
    From=yonder_animal:position(I),Origin=maps:get(origin,P),R=species(I,leash_m)/yonder_map:tile_metres(),
    InReach=dist(From,maps:get(last_seen,P))=<math:pow(yonder_combat:cfg(animal_reach_m)/yonder_map:tile_metres(),2),
    case (Now>=maps:get(until,P) orelse dist(From,Origin)>R*R) andalso not InReach of
        true->{set(I,P#{phase=>return}),{pursuit_move,Origin}};
        false->
            Found=[{Pos,T}||{Key,Pos,T}<-Targets,Key=:=maps:get(target,P),(maps:get(type,I)=/=guard orelse enemy(I,T)),maps:get(target_life,P,0)=:=maps:get(combat_life,T,0),visible(W,From,Pos)],
            case Found of
                []->search(I,P,Now);
                [{Pos,T}|_]->visible_target(I,P#{last_seen=>Pos,seen_at=>Now},T,Pos,Now)
            end
    end.
search(I,#{phase:=search,due:=Due}=P,Now)->
    case Now>=Due of true->{set(I,P#{phase=>return}),{pursuit_move,maps:get(origin,P)}};
        false->
            Last=maps:get(last_seen,P),
            %% Four fixed local waypoints, independent of the unseen target.
            Way=case dist(yonder_animal:position(I),Last)<0.04 orelse maps:get(search_local,P,false) of
                true->{X,Y}=Last,Offsets={{0.5,0.0},{0.0,0.5},{-0.5,0.0},{0.0,-0.5}},
                    {Dx,Dy}=element(1+((Now div 1000) rem 4),Offsets),{X+Dx,Y+Dy};
                false->Last end,
            {set(I,P#{search_local=>Way=/=Last}),{pursuit_move,Way}} end;
search(I,P,Now)->{set(I,P#{phase=>search,due=>Now+round(species(I,search_ms))}),{pursuit_move,maps:get(last_seen,P)}}.
visible_target(I,#{phase:=threaten,due:=Due}=P,_,_,Now) when Now<Due->{set(I,P),stay};
visible_target(I,#{phase:=windup,due:=Due}=P,T,Pos,Now)->
    case Now>=Due of
        false->{set(I,P),stay};
        true->{Kind,_}=maps:get(target,P),New=set(I,P#{phase=>recover,due=>Now+yonder_animal:cfg(attack_ms)}),
            case dist(yonder_animal:position(I),Pos)=<math:pow(yonder_combat:cfg(animal_reach_m)/yonder_map:tile_metres(),2) of
                true->{New,{impact,Kind,T}};false->{New,{miss,Kind,T}} end
    end;
visible_target(I,#{phase:=recover,due:=Due}=P,_,Pos,Now) when Now<Due->{set(I,P),{pursuit_move,Pos}};
visible_target(I,P,_T,Pos,Now)->
    case dist(yonder_animal:position(I),Pos)=<math:pow(yonder_combat:cfg(animal_reach_m)/yonder_map:tile_metres(),2) of
        true->{X,Y}=yonder_animal:position(I),{TX,TY}=Pos,A=maps:get(animal,I),
            {set(I#{animal=>A#{yaw=>math:atan2(TX-X,TY-Y)}},P#{phase=>windup,due=>Now+round(species(I,windup_ms)),sequence=>maps:get(sequence,P,0)+1}),stay};
        false->{set(I,P#{phase=>chase}),{pursuit_move,Pos}} end.
start(I,Key,Pos,Now)->#{version=>1,phase=>threaten,target=>Key,origin=>yonder_animal:position(I),last_seen=>Pos,
    seen_at=>Now,until=>Now+round(species(I,chase_ms)),due=>Now+round(species(I,warn_ms)),sequence=>maps:get(combat_sequence,maps:get(animal,I),0)}.
set(#{animal:=A}=I,P)->I#{animal=>A#{pursuit=>P,combat_sequence=>max(maps:get(combat_sequence,A,0),maps:get(sequence,P,0))}}.
patrol(#{type:=guard}=I,Targets,Now)->
    case yonder_civic_service:guard_home(I) of
      #{active:=true}=H->
        Goal=yonder_guard_patrol:goal(I,H,Now),
        Neighbours=[T||{{animal,_},_,T}<-Targets],
        Separated=yonder_guard_patrol:separate(I,Goal,Neighbours),
        Routed=case Separated=:=Goal of true->I;false->I#{animal=>maps:remove(route,maps:get(animal,I))} end,
        {Routed,{patrol_move,Separated}};
      _->{I,stay} end;
patrol(I,_,_)->{I,stay}.
enemy(#{type:=guard},#{animal:=_,type:=T}=V)->T=/=guard andalso yonder_animal:hostile(V);
enemy(#{type:=guard}=I,P)->yonder_civic_service:hostile(I,P);
enemy(I,T)->yonder_animal:hostile(I) andalso not yonder_animal:hostile(T).
species(#{type:=guard},K)->case K of notice_m->240.0;leash_m->260.0;chase_ms->30000;warn_ms->500;search_ms->5000;windup_ms->600 end;
species(I,K)->yonder_combat:cfg(case {maps:get(type,I),K} of
    {wolf,notice_m}->wolf_notice_m;{wolf,leash_m}->wolf_leash_m;{wolf,chase_ms}->wolf_chase_ms;
    {wolf,warn_ms}->wolf_warn_ms;{wolf,search_ms}->wolf_search_ms;{wolf,windup_ms}->wolf_windup_ms;
    {_,notice_m}->bear_notice_m;{_,leash_m}->bear_leash_m;{_,chase_ms}->bear_chase_ms;
    {_,warn_ms}->bear_warn_ms;{_,search_ms}->bear_search_ms;{_,windup_ms}->bear_windup_ms end).
dist({X,Y},{A,B})->(X-A)*(X-A)+(Y-B)*(Y-B).
visible(W,From,To)->
    Walls=maps:merge(maps:get(walls,W),maps:get(expansion_walls,W,#{})),
    yonder_map:in_range(yonder_collision:move(Walls,From,To),To,0.01).
