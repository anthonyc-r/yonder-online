-module(yonder_civic_guard_pg).
-export([tower/4,settlement/4,alarm/7,damage/5,marker_deleted/4,deployment/4,
         garrison/5,home/4,owner/1,friendly/4,entities/3,spawn_guard/5,save_item/4,revoke/4]).

save(C,W,R)->
    Stored=case maps:get(claim_geometry,R,none) of none->R;{X,Y,Rad}->(maps:remove(claim_geometry,R))#{x=>X,y=>Y,radius=>Rad} end,
    yonder_civic_pg:save(C,W,Stored).
site(#{guard_post:=#{x:=X,y:=Y,radius:=Rad}}=S)->
    case maps:is_key(claim_geometry,S) of true->S;false->S#{claim_geometry=>{maps:get(x,S),maps:get(y,S),maps:get(radius,S)},x=>X,y=>Y,radius=>Rad} end;
site(R)->R.
get(C,W,K,Id)->site(yonder_civic_pg:get(C,W,K,Id)).
owner(#{kind:=settlement,id:=Id})->Id;owner(R)->maps:get(parent,R,0).
home(C,W,K,Id)->get(C,W,K,Id).
homes(C,W,Pos,Radius)->
    Rs=lists:append([yonder_civic_pg:near(C,W,K,Pos,Radius)||K<-[tower,settlement,refuge]]),
    Extra=[site(S)||R<-Rs,maps:get(kind,R)=:=refuge,S<-[get(C,W,settlement,maps:get(parent,R))],S=/=none,
      maps:get(id,maps:get(guard_post,S,#{}),0)=:=maps:get(id,R)],
    [R||R<-Rs,not (maps:get(kind,R)=:=settlement andalso maps:is_key(guard_post,R))]++Extra.
kingdom(C,W,Sid)->case get(C,W,settlement,Sid) of none->0;S->maps:get(parent,S,0) end.
friendly(C,W,A,B)->
    SA=owner(A),SB=owner(B),
    (SA=:=SB andalso (SA>0 orelse maps:get(refuge,A,0)=:=maps:get(refuge,B,-1))) orelse
    (SA>0 andalso SB>0 andalso kingdom(C,W,SA)>0 andalso kingdom(C,W,SA)=:=kingdom(C,W,SB)).
entities(C,W,Ids)->
    [begin #{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),{R,Body#{id=>Id}} end || Id<-Ids,
      {ok,#{deleted:=false}=R}<-[yonder_pg:execute(C,{get_entity,W,Id})]].
save_item(C,W,R,I)->
    %% Never wait behind a player holding this entity and awaiting the civic lock.
    case epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE NOWAIT",[W,maps:get(id,R)]) of
      {ok,_,_}->ok;_->throw(revision_conflict) end,
    Changes=case I of gone->[{delete,maps:get(id,R)}];_ ->[{put,yonder_animal_pg:row(I)}] end,
    Changed=yonder_pg:animal_apply(C,W,0,[yonder_animal_pg:lock(R)],Changes),
    _=yonder_animal_pg:publish(C,W,Changed),ok.
spawn_guard(C,W,H,N,Now)->
    {ok,_,[{Serial}]}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence')",[]),
    Id=yonder_identity:entity(animal,Serial),
    Living=[I||{_,I}<-entities(C,W,maps:get(guards,H,[])),yonder_animal:alive(I)],
    Position=yonder_guard_patrol:spawn(H,N,Living),
    I0=yonder_animal:new(Id,guard,Position,Now,{W,Id}),
    A=maps:get(animal,I0),Neutral=owner(H)=:=0 andalso maps:get(refuge,H,0)>0,
    Scale=case Neutral of true->1.5;false->1.0 end,
    I=I0#{animal=>A#{tower=>maps:get(id,H),home_kind=>maps:get(kind,H),home_settlement=>owner(H),
      health=>maps:get(health,A)*Scale,defence_scale=>Scale,name=><<"Settlement guard">>,grazing=>true}},
    Changed=yonder_pg:animal_apply(C,W,0,[{Id,0,0}],[{put,yonder_animal_pg:row(I)}]),
    _=yonder_animal_pg:publish(C,W,Changed),Id.

alarm(C,W,_Actor,Kind,_Subject,{X,Y},Now)->
    case lists:member(Kind,[assault,theft,destruction,killing]) of false->ok;true->
      Ranked=lists:sort([{distance({X,Y},{maps:get(x,H),maps:get(y,H)}),maps:get(id,H),H}||H<-homes(C,W,{X,Y},0),
        abs(X-maps:get(x,H))=<maps:get(radius,H),abs(Y-maps:get(y,H))=<maps:get(radius,H)]),
      case Ranked of []->ok;[{_,_,H}|_]->save(C,W,H#{alarm_until=>Now+yonder_civic:cfg(alarm_ms),last_alarm=>Now,due=>Now}) end end,ok.
damage(C,W,Actor,Id,Now)->
    P=yonder_civic_pg:person(C,W,Actor,Now),PS=maps:get(parent,P),
    R=try yonder_civic_pg:structure(C,W,Id) catch throw:civic_not_found->none end,
    case R of none->ok;_->save(C,W,R#{hostile_damage=>PS=/=owner(R) andalso (kingdom(C,W,PS)=:=0 orelse kingdom(C,W,PS)=/=kingdom(C,W,owner(R)))}) end,ok.
marker_deleted(C,W,Id,Now)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT settlement_id FROM yonder_civic_markers WHERE world_id=$1 AND item_id=$2",[W,Id]),
    [begin S=yonder_civic_pg:required(C,W,settlement,Sid),save(C,W,S#{active=>false,marker_active=>false,health=>0,due=>Now}) end||{Sid}<-Rows],ok.
settlement(C,W,Stored,Now)->
    S=site(Stored),Marker=maps:get(marker,S,maps:get(id,S)),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_markers VALUES($1,$2,$3) ON CONFLICT DO NOTHING",[W,Marker,maps:get(id,S)]),
    Post=maps:get(guard_post,S,none),
    PostValid=case Post of none->true;#{id:=PostId}->case get(C,W,refuge,PostId) of #{parent:=Sid}->Sid=:=maps:get(id,S);_->false end end,
    Active=case Post of none->entities(C,W,[Marker])=/=[];#{id:=PostId2}->case get(C,W,refuge,PostId2) of none->false;Fort->PostValid andalso maps:get(active,Fort,false) end end,
    K=maps:get(parent,S),Sponsor=maps:get(guard_kingdom,S,0),
    Valid=PostValid andalso K>0 andalso K=:=Sponsor andalso not yonder_civic:outlaw(S),
    S0=case Valid of true->S;false->
      recall_service(C,W,S,Now),S#{guard_service=>false,guard_kingdom=>0,guard_slots=>#{},guards=>[]} end,
    %% A conquered refuge may house the service, but never creates extra slots.
    S1=S0#{active=>Active,marker=>Marker,marker_active=>entities(C,W,[Marker])=/=[]},
    Result=garrison(C,W,S1,Now,false),
    case maps:get(claim_geometry,Result,none) of none->Result;{CX,CY,CR}->(maps:remove(claim_geometry,Result))#{x=>CX,y=>CY,radius=>CR} end.
revoke(C,W,S,Now)->recall_service(C,W,S,Now),S#{guard_service=>false,guard_kingdom=>0,guard_slots=>#{},guards=>[]}.
recall_service(C,W,S,Now)->
    [recall(C,W,I,S,Now,true)||{_,I}<-entities(C,W,maps:get(guards,S,[]))],ok.
recall(C,W,I,H,Now,Retire)->
    Id=maps:get(id,I),Existing=get(C,W,deployment,Id),
    D=case Existing of none->assignment(C,W,I,H,H,Now);_->Existing end,
    save(C,W,D#{phase=>returning,retire=>Retire,due=>Now}).

tower(C,W,T,Now)->
    %% Lazy backfill uses authoritative item quality, including pre-v35 towers.
    T0=case maps:is_key(quality,T) of true->T;false->case entities(C,W,[maps:get(id,T)]) of
      [{_,I}]->T#{quality=>maps:get(quality,I,50.0)};_->T#{quality=>50.0} end end,
    garrison(C,W,T0,Now,true).
garrison(C,W,H,Now,Capturable)->
    case site_active(W,H) of
        false->H;
        true->garrison_active(C,W,H,Now,Capturable)
    end.
garrison_active(C,W,H,Now,Capturable)->
    Living=entities(C,W,maps:get(guards,H,[])),Ids=[maps:get(id,I)||{_,I}<-Living,yonder_animal:alive(I)],
    Present=[maps:get(id,I)||{_,I}<-Living,contains(H,#{x=>element(1,yonder_animal:position(I)),y=>element(2,yonder_animal:position(I))}),
      case get(C,W,deployment,maps:get(id,I)) of none->true;#{phase:=idle}->true;_->false end],
    Incoming=incoming(C,W,H),
    Defenders=[I||{_,I}<-Living++entities(C,W,[maps:get(id,D)||D<-Incoming]),
      abs(element(1,yonder_animal:position(I))-maps:get(x,H))=<maps:get(radius,H),
      abs(element(2,yonder_animal:position(I))-maps:get(y,H))=<maps:get(radius,H)],
    %% Home guards patrol nearby; away deployments cannot block the home hold.
    PaidLiving=case maps:get(kind,H) of refuge->case get(C,W,settlement,owner(H)) of
      #{guard_post:=#{id:=PostId}}=Paid when PostId=:=map_get(id,H)->entities(C,W,maps:get(guards,Paid,[]));_->[] end;_->[] end,
    PaidPresent=lists:any(fun({_,I})->contains(H,#{x=>element(1,yonder_animal:position(I)),y=>element(2,yonder_animal:position(I))}) end,PaidLiving),
    Blocking=Present=/=[] orelse Defenders=/=[] orelse PaidPresent,
    Held=case Capturable of true->yonder_civic:capture(H,yonder_civic_pg:occupants(C,W,H,Now),Blocking,Now,get({yonder_pg,runtime_epoch}));false->H end,
    Changed=owner(Held)=/=owner(H),
    H0=case Changed of true->
      [recall(C,W,I,H,Now,true)||{_,I}<-Living],
      yonder_civic_pg:event(C,W,0,term_to_binary({capture,maps:get(id,H),Now}),maps:get(id,H),capture,0,#{settlement=>owner(Held)}),
      Held#{guards=>[],guard_due=>Now+yonder_civic:cfg(guard_respawn_ms)};
      false->Held#{guards=>Ids} end,
    S=get(C,W,settlement,owner(H0)),Outlaw=case S of none->maps:get(outlaw,H0,false);_->yonder_civic:outlaw(S) end,
    H1=H0#{outlaw=>Outlaw,due=>Now+case maps:get(captor,H0,0)>0 orelse maps:get(alarm_until,H0,0)>Now of true->1000;false->60000 end},
    Clean=clean_slots(H1),
    H2=case maps:get(active,Clean,false) andalso maps:get(captor,Clean,0)=:=0 andalso maps:get(alarm_until,Clean,0)=<Now
         andalso Now>=maps:get(guard_due,Clean,0) of
      false->Clean;
      true->case next_slot(Clean,Now) of none->Clean;N->
        Id=spawn_guard(C,W,Clean,N,Now),
        Interval=case owner(Clean)=:=0 andalso maps:get(refuge,Clean,0)>0 of true->60000;false->yonder_civic:cfg(guard_respawn_ms) end,
        Slots=maps:get(guard_slots,Clean,#{}),
        Extra=case maps:get(kind,Clean) of settlement->#{guard_slots=>Slots#{N=>(maps:get(N,Slots))#{guard=>Id}}};_->#{} end,
        maps:merge(Clean#{guards=>[Id|maps:get(guards,Clean)],guard_due=>Now+Interval},Extra) end end,
    save(C,W,H2),
    case maps:get(alarm_until,H2,0)>Now andalso maps:get(active,H2,false) of true->reinforce(C,W,H2,Now);false->ok end,
    H2.
clean_slots(#{kind:=settlement}=S)->Ids=maps:get(guards,S,[]),Slots=maps:map(fun(_,V)->case lists:member(maps:get(guard,V,0),Ids) of true->V;false->maps:remove(guard,V) end end,maps:get(guard_slots,S,#{})),S#{guard_slots=>Slots};
clean_slots(H)->H.
next_slot(#{kind:=settlement}=S,Now)->
    case [N||N<-lists:seq(1,10),V<-[yonder_civic:service_slot(S,N,Now)],maps:get(funded,V),maps:get(guard,V,0)=:=0] of []->none;[N|_]->N end;
next_slot(#{kind:=refuge,parent:=Sid},_) when Sid>0->none;
next_slot(H,_)->case length(maps:get(guards,H))<yonder_civic:guard_capacity(H) of true->length(maps:get(guards,H))+1;false->none end.
incoming(C,W,H)->[D||D<-yonder_civic_pg:children(C,W,deployment,maps:get(id,H)),maps:get(target_kind,D)=:=maps:get(kind,H),lists:member(maps:get(phase,D),[outbound,defending])].
linked(C,W,A,B)->
    %% Markers attach to towers whose coverage contains their location.
    Near=homes(C,W,{maps:get(x,A),maps:get(y,A)},240),
    Ts=[T||T<-Near,maps:get(kind,T)=:=tower,maps:get(active,T,false),friendly(C,W,A,T)],
    Starts=case maps:get(kind,A) of tower->[A];_->[T||T<-Ts,contains(T,A)] end,
    Ends=case maps:get(kind,B) of tower->[B];_->[T||T<-Ts,contains(T,B)] end,
    lists:any(fun(X)->lists:any(fun(Y)->maps:get(id,X)=:=maps:get(id,Y) orelse yonder_civic:connected(X,Y) orelse
      lists:any(fun(Z)->yonder_civic:connected(X,Z) andalso yonder_civic:connected(Z,Y) end,Ts) end,Ends) end,Starts).
contains(A,B)->abs(maps:get(x,A)-maps:get(x,B))=<maps:get(radius,A) andalso abs(maps:get(y,A)-maps:get(y,B))=<maps:get(radius,A).
reinforce(C,W,H,Now)->
    Existing=incoming(C,W,H),Needed=max(0,4-length(Existing)),
    Donors=[D||D<-homes(C,W,{maps:get(x,H),maps:get(y,H)},240),
      {maps:get(kind,D),maps:get(id,D)}=/={maps:get(kind,H),maps:get(id,H)},
      maps:get(active,D,false),maps:get(alarm_until,D,0)=<Now,friendly(C,W,H,D),
      not lists:any(fun(E)->maps:get(home_id,E)=:=maps:get(id,D) andalso maps:get(home_kind,E)=:=maps:get(kind,D) end,Existing),linked(C,W,H,D)],
    lend(C,W,H,Donors,Needed,Now).
lend(_,_,_,_,0,_)->ok;
lend(_,_,_,[],_,_)->ok;
lend(C,W,H,[D|Rest],N,Now)->
    Free=[I||{_,I}<-entities(C,W,maps:get(guards,D,[])),
      case get(C,W,deployment,maps:get(id,I)) of none->true;#{phase:=idle}->true;_->false end,
      not yonder_pursuit:active(I)],
    case length(Free)>2 of true->[I|_]=Free,save(C,W,assignment(C,W,I,D,H,Now)),lend(C,W,H,Rest,N-1,Now);
      false->lend(C,W,H,Rest,N,Now) end.
assignment(C,W,I,H,T,Now)->
    #{kind=>deployment,id=>maps:get(id,I),parent=>maps:get(id,T),target_kind=>maps:get(kind,T),
      home_id=>maps:get(id,H),home_kind=>maps:get(kind,H),home_settlement=>owner(H),home_kingdom=>kingdom(C,W,owner(H)),
      home_x=>maps:get(x,H),home_y=>maps:get(y,H),x=>maps:get(x,T),y=>maps:get(y,T),radius=>maps:get(radius,T),
      phase=>outbound,retire=>false,until=>Now+yonder_civic:cfg(journey_ms),due=>Now,name=><<"Reinforcement">>}.

deployment(C,W,D,Now)->
    case entities(C,W,[maps:get(id,D)]) of
      []->save(C,W,D#{phase=>ended,due=>9223372036854775807});
      [{Row,I}]->
        {X,Y}=yonder_animal:position(I),
        case yonder_simulation_interest:active(W,floor(X/32),floor(Y/32)) of
          false->ok;
          true->deployment_active(C,W,D,Now,Row,I)
        end
    end.
deployment_active(C,W,D,Now,Row,I)->
        H=get(C,W,maps:get(home_kind,D),maps:get(home_id,D)),T=get(C,W,maps:get(target_kind,D),maps:get(parent,D)),
        Allegiance=H=/=none andalso owner(H)=:=maps:get(home_settlement,D) andalso kingdom(C,W,owner(H))=:=maps:get(home_kingdom,D),
        Valid=Allegiance andalso T=/=none andalso maps:get(active,T,false) andalso maps:get(alarm_until,T,0)>Now andalso friendly(C,W,H,T) andalso linked(C,W,H,T),
        Phase=maps:get(phase,D),
        Return=not Valid orelse (Phase=:=outbound andalso Now>=maps:get(until,D)),
        D0=case Return of true->D#{phase=>returning,retire=>maps:get(retire,D,false) orelse not Allegiance};false->D end,
        Destination=case maps:get(phase,D0) of returning->return_position(C,W,D0);_-> {maps:get(x,D0),maps:get(y,D0)} end,
        Distance=distance(yonder_animal:position(I),Destination),
        D1=case {maps:get(phase,D0),Distance<1.0} of
          {returning,true}->case maps:get(retire,D0,false) of true->save_item(C,W,Row,gone);false->ok end,D0#{phase=>case maps:get(retire,D0,false) of true->ended;false->idle end};
          {outbound,true}->D0#{phase=>defending};_->D0 end,
        Moving=lists:member(maps:get(phase,D1),[outbound,returning]),
        D2=D1#{x=>element(1,Destination),y=>element(2,Destination),due=>case maps:get(phase,D1) of ended->9223372036854775807;idle->9223372036854775807;_->Now+250 end},
        save(C,W,D2),
        case Moving andalso unobserved(I) of true->background_move(C,W,Row,I,Destination,Now);false->ok end.
return_position(C,W,#{retire:=true}=D)->case yonder_civic_pg:get(C,W,settlement,maps:get(home_settlement,D)) of
    none->{maps:get(home_x,D),maps:get(home_y,D)};S->{maps:get(x,S),maps:get(y,S)} end;
return_position(_,_,D)->{maps:get(home_x,D),maps:get(home_y,D)}.
distance({X,Y},{A,B})->(X-A)*(X-A)+(Y-B)*(Y-B).
unobserved(I)->case whereis(yonder_router) of undefined->false;_->
    B=yonder_router:boot(),{X,Y}=yonder_animal:position(I),yonder_router:nearby(X,Y,maps:get(width,B),maps:get(height,B),yonder_animal:cfg(active_radius_m)/4)=:=[] end.
background_move(C,W,R,I,Destination,Now)->
    {X,Y}=yonder_animal:position(I),
    case yonder_simulation_interest:active(W,floor(X/32),floor(Y/32)) of
        false->ok;
        true->View=yonder_civic_refuge_pg:local_world(C,W,{X,Y},4),
            case yonder_animal_sim:travel(View,I,Destination,Now) of
                none->ok;New->yonder_trap_pg:guard_move(C,W,R,I,New,View,Now) end
    end.
site_active(W,#{x:=X,y:=Y})->yonder_simulation_interest:active(W,floor(X/32),floor(Y/32)).
