-module(yonder_civic_pg).
-export([apply/6,get/4,save/3,children/4,near/5,page/4,changes/2,work/4,sync/4,
         command/9,event/8,offence/7,person/4,network/3,required/4,claim/3,lock/3,occupants/4,structure/3]).

%% All mutating functions run inside the caller's fenced PostgreSQL transaction.
%% A civic operation never writes a character/inventory row behind its owner.
get(C,W,K,Id)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND kind=$2 AND id=$3",[W,yonder_civic:kind(K),Id]),
    case Rows of [{B}]->binary_to_term(B,[safe]);[]->none end.
save(C,W,#{kind:=K,id:=Id}=Original)->
    R=case K=:=settlement andalso maps:get(guard_kingdom,Original,0)>0 andalso
      (maps:get(parent,Original)=/=maps:get(guard_kingdom,Original) orelse yonder_civic:outlaw(Original)) of
      true->yonder_civic_guard_pg:revoke(C,W,Original,erlang:system_time(millisecond));false->Original end,
    Tag=yonder_civic:kind(K),
    Priority=case K of deployment->1;_->case maps:get(captor,R,0)>0 orelse maps:get(alarm_until,R,0)>erlang:system_time(millisecond) of true->0;false->2 end end,
    {ok,1,_,[{Rev}]}=epgsql:equery(C,"INSERT INTO yonder_civic_records(world_id,kind,id,parent_id,x,y,radius,due_ms,payload,priority)"
      " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) ON CONFLICT(world_id,kind,id) DO UPDATE SET"
      " parent_id=EXCLUDED.parent_id,x=EXCLUDED.x,y=EXCLUDED.y,radius=EXCLUDED.radius,due_ms=EXCLUDED.due_ms,"
      " payload=EXCLUDED.payload,priority=EXCLUDED.priority,revision=yonder_civic_records.revision+1 RETURNING revision",
      [W,Tag,Id,maps:get(parent,R,0),maps:get(x,R,0),maps:get(y,R,0),maps:get(radius,R,0),
       maps:get(due,R,9223372036854775807),term_to_binary(R,[compressed,deterministic]),Priority]),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_dirty VALUES($1,$2,$3,$4) ON CONFLICT(world_id,kind,id) DO UPDATE SET revision=EXCLUDED.revision",[W,Tag,Id,Rev]),ok.
children(C,W,K,Parent)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND kind=$2 AND parent_id=$3 ORDER BY id LIMIT $4",
      [W,yonder_civic:kind(K),Parent,yonder_civic:cfg(record_budget)+1]),
    ensure(length(Rows)=<yonder_civic:cfg(record_budget),civic_capacity),decode(Rows).
near(C,W,K,{X,Y},Radius)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND kind=$2"
      " AND area && box(point($3::float8-$5::float8,$4::float8-$5::float8),point($3::float8+$5::float8,$4::float8+$5::float8)) ORDER BY id LIMIT $6",
      [W,yonder_civic:kind(K),X,Y,Radius,yonder_civic:cfg(network_budget)+1]),
    ensure(length(Rows)=<yonder_civic:cfg(network_budget),civic_capacity),decode(Rows).
decode(Rows)->[binary_to_term(B,[safe])||{B}<-Rows].
page(C,W,K,After)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND kind=$2 AND id>$3 ORDER BY id LIMIT 128",[W,K,After]),{ok,decode(Rows)}.
changes(C,W)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT r.payload,d.kind,d.id,d.revision FROM yonder_civic_dirty d JOIN yonder_civic_records r USING(world_id,kind,id) WHERE d.world_id=$1 ORDER BY d.kind,d.id LIMIT 128 FOR UPDATE OF d SKIP LOCKED",[W]),
    [begin {ok,_}=epgsql:equery(C,"DELETE FROM yonder_civic_dirty WHERE world_id=$1 AND kind=$2 AND id=$3 AND revision=$4",[W,K,Id,Rev]) end||{_,K,Id,Rev}<-Rows],
    {ok,[binary_to_term(B,[safe])||{B,_,_,_}<-Rows]}.
person(C,W,Id,Now)->
    P=case get(C,W,person,Id) of none->yonder_civic:person(Id,Now);Found->Found end,
    case maps:is_key(name,P) of true->P;false->
      {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND id=$2 AND kind=1",[W,Id]),
      case Rows of [{B}]->Body=binary_to_term(B,[safe]),P#{name=>maps:get(username,Body,integer_to_binary(Id))};_->P end end.
ensure(true,_)->ok;ensure(false,E)->throw(E).
required(C,W,K,Id)->case get(C,W,K,Id) of none->throw(civic_not_found);R->R end.
lock(C,W,Key)->
    {ok,_,_}=epgsql:equery(C,"SELECT pg_advisory_xact_lock(hashtextextended($1,$2))",[W,erlang:phash2(Key)]),ok.
event(C,W,Actor,Op,Subject,Kind,Points,Body)->
    Key=term_to_binary({Subject,Kind},[deterministic]),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_events(world_id,actor_id,operation_id,event_key,subject_id,at_ms,kind,points,payload)"
      " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9) ON CONFLICT DO NOTHING",
      [W,Actor,Op,Key,Subject,erlang:system_time(millisecond),atom_to_binary(Kind),Points,term_to_binary(Body,[compressed,deterministic])]),ok.

apply(_,_,_,_,[],_)->ok;
apply(C,W,Actor,Operation,[{activity}]=Effects,Now)->
    %% Economic actions only renew participation once per minute. A recent
    %% committed timestamp proves this action needs no civic mutation, so it
    %% must not hold the world-wide civic lock while waiting on terrain or
    %% object writes. Missing/due records still take the normal locks and
    %% reread current membership before saving; no civic state is cached.
    case get(C,W,person,Actor) of
        #{activity_at:=At} when is_integer(At),Now-At=<60000->ok;
        _->apply_locked(C,W,Actor,Operation,Effects,Now)
    end;
apply(C,W,Actor,Operation,Effects,Now)->
    apply_locked(C,W,Actor,Operation,Effects,Now).
apply_locked(C,W,Actor,Operation,Effects,Now)->
    lock(C,W,civic),
    %% Sorted independent civic locks avoid reciprocal attacks deadlocking.
    Actors=lists:usort([Actor|[A||{offence,A,_,_,_}<-Effects]]),
    [lock(C,W,{person,A})||A<-Actors],
    lists:foreach(fun
      ({documents,DocEffects})->yonder_documents_pg:apply(C,W,DocEffects);
      ({writing_law,Expected})->P=person(C,W,Actor,Now),ensure(maps:get(lawkeeper,P,1.0)=:=Expected,lawkeeper_changed),
          save(C,W,P#{lawkeeper=>yonder_craft:tick_skill(Expected)});
      ({activity})->P=person(C,W,Actor,Now),case Now-maps:get(activity_at,P,0)>60000 of true->save(C,W,yonder_civic:activity(P,Now));false->ok end;
      ({offence,A,K,Subject,Pos})->offence(C,W,A,Operation,K,Subject,{Pos,Now});
      ({take,Subject,Pos,Owner})->P=person(C,W,Actor,Now),
        Theft=case Owner of 0->case claim(C,W,Pos) of none->false;S->maps:get(parent,P,0)=/=maps:get(id,S) end;_->Owner=/=Actor end,
        case Theft of true->offence(C,W,Actor,Operation,theft,Subject,{Pos,Now});false->ok end;
      ({garden,Kind,Subject,Pos})->P=person(C,W,Actor,Now),
        case claim(C,W,Pos) of none->ok;S->case maps:get(parent,P,0)=:=maps:get(id,S) of true->ok;false->offence(C,W,Actor,Operation,Kind,Subject,{Pos,Now}) end end;
      ({damage,Subject,Pos})->yonder_civic_guard_pg:damage(C,W,Actor,Subject,Now),P=person(C,W,Actor,Now),Owner=case get(C,W,tower,Subject) of none->case claim(C,W,Pos) of none->0;S->maps:get(id,S) end;T->maps:get(parent,T) end,
        case Owner>0 andalso Owner=:=maps:get(parent,P) of true->ok;false->offence(C,W,Actor,Operation,destruction,Subject,{Pos,Now}) end;
      ({command,Op,Target,Arg,Text,Pos,Assets})->command(C,W,Actor,Op,Target,Arg,Text,Pos,Assets#{now=>Now,operation=>Operation})
    end,Effects),ok.
claim(C,W,{X,Y})->case [S||S<-near(C,W,settlement,{X,Y},0),yonder_civic:inside(S,X,Y),not maps:get(dissolved,S,false)] of [S|_]->S;_->none end.
offence(C,W,A,Operation,Kind,Subject,{Pos,Now})->
    yonder_civic_guard_pg:alarm(C,W,A,Kind,Subject,Pos,Now),
    P=person(C,W,A,Now),
    Exempt=case Kind of assault->justified(C,W,P,Subject,Now);_->false end,
    case Exempt of true->ok;false->
      {After,Points}=yonder_civic:crime(P,Kind,Subject,Now),
      H=case Points>0 of true->lists:sublist([#{at=>Now,offence=>Kind,points=>Points}|maps:get(history,P,[])],12);false->maps:get(history,P,[]) end,
      save(C,W,After#{history=>H}),
      case Points>0 of true->event(C,W,A,Operation,A,Kind,Points,#{target=>Subject,position=>Pos}),settlement_crime(C,W,P,Points,Now);false->ok end end.
justified(C,W,P,Target,Now)->
    V=person(C,W,Target,Now),
    yonder_civic:outlaw(V) orelse maps:get(crime_until,V,0)>Now orelse
    maps:get({assault,maps:get(id,P)},maps:get(assaults,V,#{}),0)>Now orelse
    case get(C,W,settlement,maps:get(parent,V,0)) of none->false;S->yonder_civic:outlaw(S) end.
settlement_crime(C,W,P,Points,Now)->
    Id=maps:get(parent,P,0),case Id of 0->ok;_->lock(C,W,{settlement,Id}),
      S=required(C,W,settlement,Id),Pop=yonder_civic:population(children(C,W,person,Id),Now),
      Burden=maps:get(burden,S,0.0)+Points/max(5,Pop),
      Bad=Burden>=yonder_civic:cfg(settlement_outlaw_points),
      S1=S#{burden=>Burden,outlaw=>yonder_civic:outlaw(S) orelse Bad},
      save(C,W,suspend(S1)),wake_towers(C,W,Id,Now) end.
suspend(#{outlaw:=true}=S)->S#{former_kingdom=>case maps:get(parent,S,0) of 0->maps:get(former_kingdom,S,0);K->K end,parent=>0};suspend(S)->S.
leader(C,W,A)->P=person(C,W,A,0),S=required(C,W,settlement,maps:get(parent,P,0)),ensure(maps:get(leader,S)=:=A,settlement_leader_required),S.
king(C,W,A,Kid)->K=required(C,W,kingdom,Kid),ensure(maps:get(leader,K,0)=:=A andalso not maps:get(dissolved,K,false),kingdom_leader_required),P=person(C,W,A,erlang:system_time(millisecond)),ensure(not inherited_outlaw(C,W,P),lawful_leader_required),K.
name(B)->ensure(is_binary(B) andalso byte_size(B)>0 andalso byte_size(B)=<48,invalid_name),
    ensure(unicode:characters_to_binary(B)=:=B andalso not lists:any(fun(C)->C<32 end,binary_to_list(B)),invalid_name),B.

command(C,W,A,Op,Target,Arg,Text0,{X,Y}=Pos,Assets)->
    ok=yonder_civic_context_pg:validate(C,W,A,Op,Target,Arg,Assets),
    Text=case Op of 27->yonder_civic_context_pg:announcement(C,W,A,Text0,Assets);_->Text0 end,
    Now=maps:get(now,Assets),Operation=maps:get(operation,Assets),P=person(C,W,A,Now),
    case Op of
      1->
        lock(C,W,claims),ensure(maps:get(parent,P)=:=0,already_settled),
        ensure(maps:get(writ,Assets)=:=Target andalso Arg=:=maps:get(claim_side,Assets),invalid_writ),
        ensure(is_integer(Arg) andalso Arg>=10 andalso Arg=<128,invalid_claim_size),
        R=Arg/2,CX=X+(Arg rem 2)/2,CY=Y+(Arg rem 2)/2,Id=maps:get(site,Assets),
        {ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
        S=#{kind=>settlement,id=>Id,parent=>0,x=>CX,y=>CY,radius=>R,name=>name(Text),leader=>A,
          outlaw=>false,burden=>0.0,population=>0,marker=>Id,active=>true,guards=>[],guard_slots=>#{},guard_service=>false,guard_kingdom=>0,created=>Now,upkeep_until=>Now+yonder_settlement_upkeep:period_ms(),upkeep_balance=>0,due=>Now+60000},
        ensure(CX-R>=0 andalso CY-R>=0 andalso CX+R=<Width andalso CY+R=<Height,claim_outside_world),
        ensure(lists:all(fun(O)->maps:get(dissolved,O,false) orelse yonder_civic:separated(S,O) end,near(C,W,settlement,{CX,CY},R+yonder_civic:cfg(buffer_tiles))),settlement_buffer),
        ensure(lists:all(fun(O)->yonder_civic:separated(S,O) end,near(C,W,refuge,{CX,CY},R+yonder_civic:cfg(buffer_tiles))),refuge_footprint),
        save(C,W,S),save(C,W,P#{parent=>Id,joined=>Now});
      2->
        S=builder_settlement(C,W,P),Id=maps:get(site,Assets),
        ensure(length(children(C,W,tower,maps:get(id,S)))<yonder_civic:cfg(record_budget),civic_capacity),
        ensure(lists:all(fun(T)->abs(maps:get(x,T)-X)>=4 orelse abs(maps:get(y,T)-Y)>=4 end,near(C,W,tower,Pos,4)),tower_too_close),
        save(C,W,#{kind=>tower,id=>Id,parent=>maps:get(id,S),x=>X,y=>Y,radius=>yonder_civic:cfg(tower_radius_tiles),
          name=><<"Watchtower">>,active=>false,project=>maps:get(project,Assets),quality=>maps:get(quality,Assets),owner=>A,outlaw=>yonder_civic:outlaw(S),health=>100.0,repaired=>Now,
          guards=>[],guard_due=>Now,due=>Now,created=>Now});
      O when O=:=3;O=:=4->
        S=builder_settlement(C,W,P),
        K=case O of 3->market;4->mint end,
        save(C,W,#{kind=>K,id=>maps:get(site,Assets),parent=>maps:get(id,S),x=>X,y=>Y,radius=>1,
          name=>case O of 3-><<"Market stall">>;4-><<"Mint">> end,owner=>A,active=>false,project=>maps:get(project,Assets)});
      5->
        ensure(maps:get(parent,P)=:=0,already_settled),Joining=required(C,W,settlement,Target),ensure(not maps:get(dissolved,Joining,false),settlement_dissolved),
        save(C,W,P#{applications=>lists:usort([Target|lists:sublist(maps:get(applications,P,[]),7)])});
      6->
        S=leader(C,W,A),Id=maps:get(id,S),Q=person(C,W,Target,Now),
        ensure(maps:get(parent,Q)=:=0 andalso lists:member(Id,maps:get(applications,Q,[])),membership_consent_required),
        ensure(length(children(C,W,person,Id))<yonder_civic:cfg(record_budget),civic_capacity),
        save(C,W,Q#{parent=>Id,joined=>Now,applications=>[]});
      7->
        S=required(C,W,settlement,maps:get(parent,P)),ensure(maps:get(leader,S)=/=A,appoint_successor_first),
        save(C,W,P#{parent=>0,joined=>Now});
      8->case Arg of
        0->save(C,W,P#{outlaw=>true,voluntary=>true});
        1->S=leader(C,W,A),save(C,W,suspend(S#{outlaw=>true,voluntary=>true})),wake_towers(C,W,maps:get(id,S),Now);
        _->throw(invalid_civic_command) end;
      9->
        S=leader(C,W,A),K=required(C,W,kingdom,Target),
        ensure(not yonder_civic:outlaw(S) andalso not maps:get(dissolved,K,false) andalso maps:get(parent,S)=:=0,invalid_affiliation),
        Ts=children(C,W,tower,maps:get(id,S)),
        Joined=lists:any(fun(T)->lists:any(fun(U)->case get(C,W,settlement,maps:get(parent,U)) of
          none->false;Other->maps:get(parent,Other)=:=Target andalso yonder_civic:connected(T,U) end end,
          near(C,W,tower,{maps:get(x,T),maps:get(y,T)},maps:get(radius,T))) end,Ts),
        ensure(Joined,kingdom_not_connected),save(C,W,S#{parent=>Target,departure=>0});
      10->S=leader(C,W,A),ensure(maps:get(parent,S)>0,not_in_kingdom),save(C,W,S#{departure=>Now+yonder_civic:cfg(departure_ms),due=>Now+60000});
      11->K=king(C,W,A,Target),ensure(Arg>=0 andalso Arg=<yonder_civic:cfg(max_tax),invalid_tax),save(C,W,K#{pending_tax=>Arg,tax_at=>Now+yonder_civic:cfg(tax_notice_ms)});
      12->K=king(C,W,A,Target),save(C,W,K#{name=>name(Text)});
      O when O>=13,O=<18->market_command(C,W,A,O,Target,Arg,Assets);
      19->yonder_civic_court:validate_site_pg(C,W,A,19,Target,Pos,Assets),
        file_case(C,W,A,Target,Arg,Text,Now,Assets);
      20->yonder_civic_court:validate_site_pg(C,W,A,20,Target,Pos,Assets),
        vote(C,W,A,Target,Arg,Now);
      22->R=structure(C,W,Target),ensure((owner(R)>0 andalso maps:get(parent,P)=:=owner(R)) orelse maps:get(owner,R,0)=:=A,not_your_structure),
        ensure(maps:get(health,R,100)<100,repair_not_needed),
        case maps:get(hostile_damage,R,false) of true->credit(C,W,Target,owner(R),A,Now,true);false->ok end,
        save(C,W,R#{active=>true,health=>100.0,hostile_damage=>false,repaired=>Now,due=>Now});
      25->market_command(C,W,A,25,Target,Arg,Assets);
      26->market_command(C,W,A,26,Target,Arg,Assets);
      27->K=king(C,W,A,Target),ensure(byte_size(Text)=<192,announcement_too_long),save(C,W,K#{announcement=>Text});
      28->K=king(C,W,A,Target),ensure(Arg=<16777215,invalid_banner_colour),save(C,W,K#{banner=>name(Text),banner_colour=>Arg});
      29->S=leader(C,W,A),ensure(maps:get(id,S)=:=Target andalso (Arg=:=0 orelse Arg=:=1),invalid_guard_service),
        ensure(maps:get(parent,S)>0 andalso not yonder_civic:outlaw(S),kingdom_membership_required),
        ensure(post_available(C,W,S),guard_post_lost),
        K=required(C,W,kingdom,maps:get(parent,S)),ensure(not maps:get(dissolved,K,false),kingdom_membership_required),
        save(C,W,S#{guard_service=>Arg=:=1,guard_kingdom=>maps:get(parent,S),due=>Now});
      30->S=yonder_civic_context_pg:guard_settlement(C,W,A,Target,Assets),
        ensure(maps:get(parent,P)=:=maps:get(id,S),market_membership_required),
        ensure(maps:get(guard_service,S,false) andalso not yonder_civic:outlaw(S),guard_service_disabled),
        ensure(post_available(C,W,S),guard_post_lost),
        K=required(C,W,kingdom,maps:get(parent,S)),ensure(not maps:get(dissolved,K,false),kingdom_membership_required),
        ensure(maps:get(kingdom,Assets)=:=maps:get(id,K) andalso maps:get(guard_kingdom,S,0)=:=maps:get(id,K) andalso maps:get(rate,Assets)=:=yonder_civic:cfg(guard_price),market_quote_changed),
        Days=maps:get(days,Assets),ensure(Arg>=1 andalso Arg=<10 andalso Days>=1 andalso Days=<30,invalid_guard_purchase),
        save(C,W,(yonder_civic:service_purchase(S,Arg,Days,Now))#{due=>Now,guard_due=>maps:get(guard_due,S,Now+yonder_civic:cfg(guard_respawn_ms))});
      31->R=structure(C,W,Target),
        ensure(not maps:get(complete,maps:get(project,R,#{}),true),construction_finished),
        Project=maps:get(project,Assets),Done=maps:get(complete,Project),
        credit(C,W,Target,owner(R),A,Now,Done),
        case Done of true->{ok,_}=epgsql:equery(C,"UPDATE yonder_civic_contributions SET completed=true WHERE world_id=$1 AND structure_id=$2",[W,Target]);false->ok end,
        save(C,W,R#{project=>Project,quality=>maps:get(quality,Assets),active=>Done,repaired=>Now,guard_due=>Now+yonder_civic:cfg(guard_respawn_ms),due=>Now});
      32->S=required(C,W,settlement,Target),ensure(maps:get(parent,P)=:=Target,not_your_structure),
        ensure(not maps:get(marker_active,S,maps:get(active,S,true)),marker_still_exists),
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_markers VALUES($1,$2,$3)",[W,maps:get(site,Assets),Target]),
        save(C,W,S#{marker=>maps:get(site,Assets),marker_active=>true,active=>true,health=>100.0,due=>Now});
      33->S=leader(C,W,A),ensure(maps:get(guards,S,[])=:=[],relocate_only_empty_garrison),
        case Target of
          0->save(C,W,maps:remove(guard_post,S));
          _->F=required(C,W,refuge,Target),ensure(maps:get(parent,F)=:=maps:get(id,S),not_your_refuge),
            save(C,W,S#{guard_post=>maps:with([id,x,y,radius],F),due=>Now}) end;
      34->ensure(maps:get(trader,Assets)=:=Target,invalid_trader);
      _->throw(invalid_civic_command)
    end,
    event(C,W,A,Operation,Target,civic_command,0,#{op=>Op,arg=>Arg,text=>Text}),ok.

%% Resolve alignment under the civic transaction lock, when the first construction contribution commits.
builder_settlement(C,W,P)->
    case get(C,W,settlement,maps:get(parent,P)) of
        #{dissolved:=true}->#{id=>0,parent=>0,outlaw=>yonder_civic:outlaw(P)};
        none->#{id=>0,parent=>0,outlaw=>yonder_civic:outlaw(P)};
        S->S
    end.
facility_member(P,M)->
    maps:get(id,P)=:=maps:get(owner,M,0) orelse
        (maps:get(parent,M)>0 andalso maps:get(parent,P)=:=maps:get(parent,M)).

post_available(C,W,S)->case maps:get(guard_post,S,none) of none->true;#{id:=Id}->case get(C,W,refuge,Id) of #{parent:=Sid}->Sid=:=maps:get(id,S);_->false end end.

market_command(C,W,A,15,Id,Listing,#{revoke_listing:=true,listing_seller:=A})->
    M=required(C,W,market,Id),ensure(maps:get(active,M,true),unfinished_facility),
    {ok,#{deleted:=false,payload:=B}}=yonder_pg:execute(C,{get_entity,W,Id}),
    #{item:=I}=yonder_expansion_storage:decode(B),
    L=maps:get(Listing,maps:get(listings,maps:get(civic,I,#{}),#{}),#{}),
    ensure(maps:get(seller,L,0)=:=A,not_your_listing);
market_command(C,W,A,17,Id,_Arg,#{guard_treasury:=true,settlement:=Sid,kingdom:=Kid})->
    S=required(C,W,settlement,Sid),_=king(C,W,A,Kid),
    ensure(maps:get(parent,S)=:=Kid,wrong_kingdom_treasury),
    %% Paid coins stay at their physical post even after an empty garrison moves.
    Site=case get(C,W,refuge,Id) of #{parent:=Sid}->true;_->false end,
    ensure(Id=:=maps:get(marker,S,maps:get(id,S)) orelse Site,guard_post_changed);
market_command(C,W,A,13,Id,_N,_Assets)->
    M=required(C,W,mint,Id),ensure(maps:get(active,M,true),unfinished_facility),ensure(facility_member(person(C,W,A,0),M),mint_membership_required);
market_command(C,W,A,Op,Id,_Arg,Assets)->
    M=required(C,W,market,Id),ensure(maps:get(active,M,true),unfinished_facility),S=case get(C,W,settlement,maps:get(parent,M)) of none->#{parent=>0};Settlement->Settlement end,
    case Op of
      14->ensure(facility_member(person(C,W,A,0),M),market_membership_required);
      15->
        K=case get(C,W,kingdom,maps:get(parent,S)) of none->#{id=>0,tax=>0,leader=>0};Found->Found end,
        Rate=effective_tax(K,maps:get(now,Assets)),
        ensure(maps:get(tax_rate,Assets)=:=Rate andalso maps:get(kingdom,Assets)=:=maps:get(id,K) andalso maps:get(royal_owner,Assets)=:=maps:get(leader,K,0),market_quote_changed);
      16->ok;
      17->_=king(C,W,A,maps:get(parent,S)),ensure(maps:get(kingdom,Assets)=:=maps:get(parent,S),market_quote_changed);
      18->_=king(C,W,A,maps:get(parent,S)),Recipient=required(C,W,settlement,maps:get(recipient,Assets)),ensure(maps:get(parent,Recipient)=:=maps:get(parent,S) andalso maps:get(kingdom,Assets)=:=maps:get(parent,S),invalid_grant_recipient);
      25->ok;
      26->ensure(maps:get(kingdom,Assets)=:=maps:get(parent,S),wrong_kingdom_treasury)
    end.
effective_tax(K,Now)->case maps:get(dissolved,K,false) of true->0;false->
    case maps:get(tax_at,K,9223372036854775807)=<Now of true->maps:get(pending_tax,K,maps:get(tax,K,0));false->maps:get(tax,K,0) end end.

file_case(C,W,A,Subject,Type,Text,Now,Assets)->
    P=person(C,W,A,Now),ensure(not inherited_outlaw(C,W,P) andalso yonder_civic:active(P,Now),lawful_established_lawkeeper_required),
    ensure(Type>=0 andalso Type=<4,invalid_case),
    {Kind,Eligible,Proposal}=case Type of
      0->ensure(Subject=/=A,self_pardon),V=person(C,W,Subject,Now),ensure(yonder_civic:outlaw(V),not_outlaw),{pardon_player,[],#{}};
      1->S=required(C,W,settlement,Subject),ensure(yonder_civic:outlaw(S) andalso maps:get(parent,P)=/=Subject,self_pardon),{pardon_settlement,[],#{}};
      2->S=required(C,W,settlement,Subject),Candidate=integer(Text),Q=person(C,W,Candidate,Now),ensure(maps:get(parent,Q)=:=Subject andalso yonder_civic:active(Q,Now),invalid_successor),{replace_leader,electorate(C,W,S,Now),#{candidate=>Candidate}};
      3->Q=person(C,W,Subject,Now),S=required(C,W,settlement,maps:get(parent,Q)),ensure(maps:get(leader,S)=/=Subject,replace_leader_first),{expel,electorate(C,W,S,Now),#{settlement=>maps:get(id,S)}};
      4->K=required(C,W,kingdom,Subject),{identity,[maps:get(id,S)||S<-children(C,W,settlement,maps:get(id,K)),not yonder_civic:outlaw(S)],#{name=>name(Text)}} end,
    Id=maps:get(docket,Assets),
    save(C,W,#{kind=>court,id=>Id,parent=>Subject,name=>atom_to_binary(Kind),case_type=>Kind,
      docket=>Id,table=>maps:get(table,Assets),x=>maps:get(x,Assets),y=>maps:get(y,Assets),
      lawkeeper=>A,required=>yonder_civic:quorum(maps:get(lawkeeper,P,1)),eligible=>Eligible,
      proposal=>Proposal,ballots=>#{},opened=>Now,closes=>Now+yonder_civic:cfg(court_ms),
      due=>Now+yonder_civic:cfg(court_ms),status=>open}).
integer(B)->try binary_to_integer(B) catch _:_ ->throw(invalid_number) end.
electorate(C,W,S,Now)->[maps:get(id,P)||P<-children(C,W,person,maps:get(id,S)),yonder_civic:active(P,Now)].
inherited_outlaw(C,W,P)->yonder_civic:outlaw(P) orelse case get(C,W,settlement,maps:get(parent,P)) of none->false;S->yonder_civic:outlaw(S) end.
vote(C,W,A,Id,Yes,Now)->
    lock(C,W,{court,Id}),R=required(C,W,court,Id),P=person(C,W,A,Now),
    ensure(maps:get(status,R)=:=open andalso Now<maps:get(closes,R),case_closed),
    ensure(A=/=maps:get(lawkeeper,R) andalso not (maps:get(case_type,R)=:=pardon_player andalso A=:=maps:get(parent,R)),ineligible_supporter),
    ensure(yonder_civic:active(P,Now) andalso not inherited_outlaw(C,W,P),lawful_established_supporter_required),
    ensure(Yes=:=0 orelse Yes=:=1,invalid_vote),
    Bs=maps:get(ballots,R),ensure(map_size(Bs)<yonder_civic:cfg(record_budget) orelse maps:is_key(A,Bs),civic_capacity),
    save(C,W,R#{ballots=>Bs#{A=>Yes}}).
close_case(C,W,R,Now)->
    Law=person(C,W,maps:get(lawkeeper,R),Now),
    Votes=[person(C,W,A,Now)||{A,1}<-maps:to_list(maps:get(ballots,R)),A=/=maps:get(lawkeeper,R)],
    Valid=[P||P<-Votes,yonder_civic:active(P,Now),not inherited_outlaw(C,W,P)],
    Type=maps:get(case_type,R),Eligible=maps:get(eligible,R),
    Community=case Type of
      identity->lists:usort([maps:get(parent,P)||P<-Valid,lists:member(maps:get(parent,P),Eligible),
        S<-[get(C,W,settlement,maps:get(parent,P))],S=/=none,maps:get(leader,S)=:=maps:get(id,P),maps:get(parent,S)=:=maps:get(parent,R)]);
      _->[maps:get(id,V)||V<-Valid,lists:member(maps:get(id,V),Eligible),maps:get(parent,V)=:=case Type of expel->maps:get(settlement,maps:get(proposal,R));_->maps:get(parent,R) end] end,
    Passed=yonder_civic:active(Law,Now) andalso not inherited_outlaw(C,W,Law) andalso length(Valid)>=maps:get(required,R) andalso
      (lists:member(Type,[pardon_player,pardon_settlement]) orelse yonder_civic:majority(Community,Eligible)) andalso enactable(C,W,R,Now),
    case Passed of true->enact(C,W,R,Now),train(C,W,Law,R,Now);false->ok end,
    save(C,W,R#{status=>case Passed of true->passed;false->failed end,due=>9223372036854775807}).
enactable(C,W,R,Now)->
    Id=maps:get(parent,R),Proposal=maps:get(proposal,R),
    case maps:get(case_type,R) of
      replace_leader->P=person(C,W,maps:get(candidate,Proposal),Now),maps:get(parent,P)=:=Id andalso yonder_civic:active(P,Now) andalso not inherited_outlaw(C,W,P);
      expel->P=person(C,W,Id,Now),maps:get(parent,P)=:=maps:get(settlement,Proposal);
      _->true end.
enact(C,W,R,Now)->
    Id=maps:get(parent,R),Proposal=maps:get(proposal,R),
    case maps:get(case_type,R) of
      pardon_player->save(C,W,yonder_civic:pardon(person(C,W,Id,Now)));
      pardon_settlement->S=required(C,W,settlement,Id),save(C,W,(yonder_civic:pardon(S))#{due=>Now}),wake_towers(C,W,Id,Now);
      replace_leader->S=required(C,W,settlement,Id),Q=person(C,W,maps:get(candidate,Proposal),Now),
        ensure(maps:get(parent,Q)=:=Id andalso yonder_civic:active(Q,Now),invalid_successor),save(C,W,S#{leader=>maps:get(id,Q),due=>Now});
      expel->P=person(C,W,Id,Now),ensure(maps:get(parent,P)=:=maps:get(settlement,Proposal),membership_changed),save(C,W,P#{parent=>0,joined=>Now});
      identity->K=required(C,W,kingdom,Id),save(C,W,K#{name=>maps:get(name,Proposal)}) end,
    event(C,W,maps:get(lawkeeper,R),term_to_binary({court,maps:get(id,R)}),Id,verdict,0,#{case_id=>maps:get(id,R)}).
train(C,W,P,R,Now)->
    Key={maps:get(case_type,R),maps:get(parent,R)},Old=maps:filter(fun(_,At)->Now-At<2592000000 end,maps:get(training,P,#{})),
    case maps:is_key(Key,Old) orelse map_size(Old)>=256 of true->ok;false->
      Skill=maps:get(lawkeeper,P,1.0),save(C,W,P#{lawkeeper=>yonder_craft:gain_skill(Skill,2*math:exp(-Skill/70)),training=>Old#{Key=>Now}}) end.

optional_structure(C,W,Id)->
    {ok,_,Rows}=epgsql:equery(C,"(SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND id=$2 AND kind IN (1,2,7,8,10)) UNION ALL (SELECT r.payload FROM yonder_civic_markers m JOIN yonder_civic_records r ON r.world_id=m.world_id AND r.kind=1 AND r.id=m.settlement_id WHERE m.world_id=$1 AND m.item_id=$2) LIMIT 1",[W,Id]),
    case Rows of [{B}]->binary_to_term(B,[safe]);_->none end.
structure(C,W,Id)->case optional_structure(C,W,Id) of none->throw(civic_not_found);R->R end.
owner(#{kind:=settlement,id:=Id})->Id;owner(R)->maps:get(parent,R).
credit(C,W,Id,Sid,A,Now,Done)->
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_contributions VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(world_id,structure_id,actor_id,day) DO UPDATE SET completed=yonder_civic_contributions.completed OR EXCLUDED.completed",[W,Id,Sid,A,Now div 86400000,Done]),ok.
condition(#{kind:=settlement}=S,D,_Complete,Now)->
    S#{marker_active=>D<100,health=>100-D,active=>case maps:is_key(guard_post,S) of true->maps:get(active,S,true);false->D<100 end,due=>Now};
condition(R,D,Complete,Now)->R#{health=>100-D,active=>Complete andalso D<case maps:get(kind,R) of tower->75;refuge->75;_->100 end,due=>Now}.
sync(C,W,Changes,Now)->
    lists:foreach(fun
      ({put,#{kind:=item,id:=Id,payload:=B}})->case yonder_expansion_storage:decode(B) of
        #{item:=I}->case lists:member(maps:get(type,I),[watchtower,settlement_marker,market_stall,mint]) of
          true->lock(C,W,civic),
            Key=maps:get(settlement,maps:get(civic,I,#{}),Id),
            case optional_structure(C,W,Key) of
              R when is_map(R)->D=yonder_item:damage(I),Complete=yonder_civic_actions:project_complete(I),
                save(C,W,(condition(R,D,Complete,Now))#{quality=>maps:get(quality,I)});_->ok end;
          false->ok end;
        _->ok end;
      ({delete,Id})->case optional_structure(C,W,Id) of
        none->ok;_->lock(C,W,civic),R=structure(C,W,Id),save(C,W,condition(R,100,false,Now)) end;
      (_)->ok end,Changes),ok.
wake_towers(C,W,Sid,Now)->[save(C,W,T#{due=>Now})||T<-children(C,W,tower,Sid)],ok.

%% A bounded component is evaluated on a pool worker, never on a movement owner.
network(C,W,Start)->S=required(C,W,settlement,maps:get(parent,Start)),walk(C,W,[Start],#{},yonder_civic:cfg(network_budget),maps:get(parent,S)).
walk(_,_,[],Seen,_,_)->maps:values(Seen);
walk(_C,_W,[_|_],_Seen,0,_)->throw(civic_network_capacity);
walk(C,W,[T|Rest],Seen,Budget,Kingdom)->
    Id=maps:get(id,T),case maps:is_key(Id,Seen) orelse maps:get(parent,T)=:=0 orelse yonder_civic:guard_capacity(T)=:=0 orelse not maps:get(active,T,false) of
      true->walk(C,W,Rest,Seen,Budget,Kingdom);
      false->S=required(C,W,settlement,maps:get(parent,T)),
        case yonder_civic:outlaw(S) orelse maps:get(parent,S)=/=Kingdom of true->walk(C,W,Rest,Seen,Budget-1,Kingdom);false->
          Neighbours=[N||N<-near(C,W,tower,{maps:get(x,T),maps:get(y,T)},maps:get(radius,T)),
            yonder_civic:connected(T,N),not maps:is_key(maps:get(id,N),Seen),not maps:get(outlaw,N,false)],
          walk(C,W,Rest++Neighbours,Seen#{Id=>T},Budget-1,Kingdom) end end.
work(C,W,_G,Now)->
    lock(C,W,civic),
    yonder_civic_refuge_pg:bootstrap(C,W,Now),
    ok=yonder_civic_court:backfill(C,W,Now),
    Rows=work_rows(C,W,Now,yonder_simulation_interest:scope(W,civic)),
    lists:foreach(fun(R)->Current=required(C,W,maps:get(kind,R),maps:get(id,R)),
        case maps:get(due,Current,9223372036854775807)=<Now andalso physical_record_active(W,Current) of
            true->tick(C,W,Current,Now);false->ok end
    end,decode(Rows)),ok.

work_rows(C,W,Now,all)->global_due(C,W,Now,"",8);
work_rows(C,W,Now,[])->global_due(C,W,Now," AND kind NOT IN (2,10,11)",8);
work_rows(C,W,Now,Keys)->
    %% Reserve half of each batch for law/upkeep and half for active physical
    %% sites. Dormant sites never enter a global due-order candidate scan.
    global_due(C,W,Now," AND kind NOT IN (2,10,11)",4)++
        physical_due(C,W,Now,Keys,"=0")++physical_due(C,W,Now,Keys,">0").
global_due(C,W,Now,Filter,Limit)->
    %% save/3 assigns priority 1 only to deployments. Equality lets the scoped
    %% global query use its partial priority/due index without dormant rows.
    Priorities=case Filter of ""->["=0",">0"];_->["=0","=2"] end,
    lists:append([begin
        {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND priority"++Priority++
            " AND due_ms<=$2"++Filter++" ORDER BY due_ms,priority,kind,id LIMIT $3 FOR UPDATE SKIP LOCKED",[W,Now,Limit]),Rows
    end||Priority<-Priorities]).
physical_due(C,W,Now,Keys,Priority)->
    {Xs,Ys}=lists:unzip(Keys),
    {ok,_,Rows}=epgsql:equery(C,
        "WITH keys AS MATERIALIZED (SELECT * FROM unnest($3::integer[],$4::integer[]) k(x,y)),"
        " sites AS MATERIALIZED (SELECT s.kind,s.id,s.due_ms,s.priority FROM keys k CROSS JOIN LATERAL"
        " (SELECT kind,id,due_ms,priority FROM yonder_civic_records WHERE world_id=$1 AND kind IN (2,10)"
        " AND floor(x/32)::integer=k.x AND floor(y/32)::integer=k.y AND priority"++Priority++
        " AND due_ms<=$2 ORDER BY due_ms,priority,kind,id LIMIT 4) s),"
        " guards AS MATERIALIZED (SELECT e.id FROM keys k CROSS JOIN LATERAL"
        " (SELECT id FROM yonder_entities WHERE world_id=$1 AND chunk_x=k.x AND chunk_y=k.y AND kind=5"
        " AND container_id IS NULL AND NOT deleted AND NOT buried OFFSET 0) e),"
        " deployments AS MATERIALIZED (SELECT r.kind,r.id,r.due_ms,r.priority FROM guards g"
        " CROSS JOIN LATERAL (SELECT kind,id,due_ms,priority FROM yonder_civic_records"
        " WHERE world_id=$1 AND kind=11 AND id=g.id AND priority"++Priority++" AND due_ms<=$2 LIMIT 1) r),"
        " orphans AS MATERIALIZED (SELECT d.kind,d.id,d.due_ms,d.priority FROM keys k CROSS JOIN LATERAL"
        " (SELECT kind,id,due_ms,priority FROM yonder_civic_records d WHERE d.world_id=$1 AND d.kind=11"
        " AND floor(d.x/32)::integer=k.x AND floor(d.y/32)::integer=k.y AND d.priority"++Priority++
        " AND d.due_ms<=$2 AND NOT EXISTS (SELECT 1 FROM yonder_entities e WHERE e.world_id=$1 AND e.id=d.id AND NOT e.deleted)"
        " ORDER BY d.due_ms,d.id LIMIT 4) d),"
        " candidates AS MATERIALIZED (SELECT * FROM sites UNION ALL SELECT * FROM deployments UNION ALL SELECT * FROM orphans)"
        " SELECT r.payload FROM candidates c JOIN yonder_civic_records r ON r.world_id=$1 AND r.kind=c.kind AND r.id=c.id"
        " ORDER BY c.due_ms,c.priority,c.kind,c.id LIMIT 4 FOR UPDATE OF r SKIP LOCKED",[W,Now,Xs,Ys]),Rows.
physical_record_active(W,#{kind:=Kind,x:=X,y:=Y}) when Kind=:=tower;Kind=:=refuge->
    yonder_simulation_interest:active(W,floor(X/32),floor(Y/32));
physical_record_active(_,_) -> true.
tick(C,W,#{kind:=settlement,dissolved:=true}=S,_Now)->save(C,W,S#{active=>false,due=>9223372036854775807});
tick(C,W,#{kind:=settlement}=Stored,Now)->
    S=yonder_settlement_upkeep:tick(C,W,Stored,Now),
    case maps:get(dissolved,S,false) of
        true->yonder_settlement_upkeep:dissolve(C,W,S,Now);
        false->settlement_tick(C,W,S,Now)
    end;
tick(C,W,#{kind:=tower}=T,Now)->
    S=case maps:get(parent,T) of 0->#{outlaw=>maps:get(outlaw,T,false)};Sid->required(C,W,settlement,Sid) end,
    Pos={maps:get(x,T),maps:get(y,T)},
    Claims=[R||R<-near(C,W,settlement,Pos,0),yonder_civic:inside(R,element(1,Pos),element(2,Pos))],
    Age=yonder_decay:elapsed(Claims,maps:get(repaired,T,Now),Now),
    Active=not maps:get(dissolved,S,false) andalso maps:get(complete,maps:get(project,T,#{}),true) andalso maps:get(health,T,100)>25 andalso Age<yonder_civic:cfg(tower_decay_ms),
    T0=case Active andalso not yonder_civic:outlaw(S) of true->T;false->maps:without([qualifying_since,qualification,qualified_at],T) end,
    T1=yonder_civic_guard_pg:tower(C,W,T0#{active=>Active,outlaw=>yonder_civic:outlaw(S),due=>Now+60000},Now),save(C,W,T1),
    case maps:get(parent,T1)>0 andalso Active andalso yonder_civic:guard_capacity(T1)>0 andalso not yonder_civic:outlaw(S) of true->found(C,W,T1,Now);false->ok end;
tick(C,W,#{kind:=refuge}=R,Now)->yonder_civic_refuge_pg:tick(C,W,R,Now);
tick(C,W,#{kind:=deployment}=R,Now)->yonder_civic_guard_pg:deployment(C,W,R,Now);
tick(C,W,#{kind:=kingdom}=K,Now)->review(C,W,K,Now);
tick(C,W,#{kind:=court,status:=open}=R,Now)->close_case(C,W,R,Now);
tick(C,W,R,_)->save(C,W,R#{due=>9223372036854775807}).
settlement_tick(C,W,S,Now)->
    Ps=children(C,W,person,maps:get(id,S)),S0=S#{population=>yonder_civic:population(Ps,Now),due=>Now+60000},
    S1=case maps:get(departure,S,9223372036854775807)=<Now of true->S0#{parent=>0,departure=>9223372036854775807};false->S0 end,
    save(C,W,yonder_civic_guard_pg:settlement(C,W,S1,Now)),
    case get(C,W,kingdom,maps:get(parent,S1)) of none->ok;K->
      CapitalChanged=maps:get(capital,K,0)=:=maps:get(id,S1) andalso maps:get(leader,K,0)=/=maps:get(leader,S1),
      LP=person(C,W,maps:get(leader,K,0),Now),
      case CapitalChanged orelse inherited_outlaw(C,W,LP) orelse not yonder_civic:active(LP,Now) of true->review(C,W,K,Now);false->ok end end.
found(C,W,T,Now)->
    S=required(C,W,settlement,maps:get(parent,T)),
    case maps:get(parent,S)=:=0 of false->ok;true->
      %% Exclude existing kingdoms from the founding graph, including bridges.
      Ts0=network(C,W,T),Ts=[U||U<-Ts0,yonder_civic:guard_capacity(U)>0,O<-[required(C,W,settlement,maps:get(parent,U))],maps:get(parent,O)=:=0,not yonder_civic:outlaw(O)],
      Ss=[required(C,W,settlement,Id)||Id<-lists:usort([maps:get(parent,U)||U<-Ts])],
      Anchors=[U||U<-Ts,maps:get(qualification,U,[])=/=[],maps:get(qualified_at,U,0)+120000>=Now],
      Root=case Anchors of []->lists:min([maps:get(id,U)||U<-Ts]);_->element(2,lists:min([{maps:get(qualifying_since,U,Now),maps:get(id,U)}||U<-Anchors])) end,
      case maps:get(id,T)=:=Root of false->ok;true->
        Qualified=yonder_civic:formation(Ss,Ts,Now),
        Fingerprint=lists:sort([maps:get(id,U)||U<-Ts]),
        Previous=maps:get(qualification,T,[]),
        Continuous=Previous=/=[] andalso lists:all(fun(Id)->lists:member(Id,Fingerprint) end,Previous) andalso Now-maps:get(qualified_at,T,0)=<120000,
        Since=case Continuous of true->maps:get(qualifying_since,T,Now);false->Now end,
        case Qualified andalso Now-Since>=yonder_civic:cfg(founding_ms) of
          false->save(C,W,T#{qualifying_since=>case Qualified of true->Since;false->0 end,qualification=>case Qualified of false->[];true->case Continuous of true->Previous;false->Fingerprint end end,qualified_at=>Now});
          true->
            Id=Root,K0=#{kind=>kingdom,id=>Id,parent=>0,name=><<"Kingdom">>,capital=>0,leader=>0,
              tax=>yonder_civic:cfg(default_tax),created=>Now,dissolved=>false,due=>Now,abandoned_since=>0},
            [save(C,W,O#{parent=>Id})||O<-Ss],save(C,W,K0),review(C,W,K0,Now)
        end end end.
review(C,W,K,Now)->
    Ss0=children(C,W,settlement,maps:get(id,K)),Ss=[leadership(C,W,S,Now)||S<-Ss0,not yonder_civic:outlaw(S),not maps:get(dissolved,S,false)],
    Towers=lists:append([children(C,W,tower,maps:get(id,S))||S<-Ss]),
    Scores=maps:from_list([{maps:get(id,S),yonder_civic:standing(S,Ss,distances(S,Towers))}||S<-Ss]),
    [save(C,W,S#{standing=>maps:get(maps:get(id,S),Scores),base_standing=>yonder_civic:standing(S#{participation=>0.0},Ss,distances(S,Towers))})||S<-Ss],
    Candidates=[S||S<-Ss,P<-[person(C,W,maps:get(leader,S),Now)],maps:get(parent,P)=:=maps:get(id,S),yonder_civic:active(P,Now),not inherited_outlaw(C,W,P)],
    K1=yonder_civic:succession(K,Candidates,Now,Scores),
    Live=lists:any(fun(S)->maps:get(population,S)>0 andalso lists:any(fun(T)->maps:get(parent,T)=:=maps:get(id,S) andalso maps:get(active,T,false) end,Towers) end,Ss),
    Since=case {Live,maps:get(abandoned_since,K,0)} of {true,_}->0;{false,0}->Now;{false,V}->V end,
    Gone=Since>0 andalso Now-Since>=yonder_civic:cfg(abandon_ms),
    Named=case maps:get(name,K1)=:=<<"Kingdom">> of true->case [S||S<-Ss,maps:get(id,S)=:=maps:get(capital,K1)] of [Capital]->K1#{name=><<"Kingdom of ",(maps:get(name,Capital))/binary>>};_->K1 end;false->K1 end,
    save(C,W,Named#{tax=>effective_tax(K,Now),abandoned_since=>Since,dissolved=>Gone,due=>case Gone of true->9223372036854775807;false->Now+yonder_civic:cfg(review_ms) end}),
    case Gone of true->[save(C,W,S#{parent=>0})||S<-Ss];false->ok end.
distances(S,Ts)->
    Starts=[{maps:get(id,T),0}||T<-Ts,maps:get(parent,T)=:=maps:get(id,S),maps:get(active,T,false)],
    Ds=bfs(Starts,Ts,#{}),lists:foldl(fun(T,A)->case maps:find(maps:get(id,T),Ds) of
      error->A;{ok,D}->Sid=maps:get(parent,T),A#{Sid=>min(D,maps:get(Sid,A,1000000))} end end,#{},Ts).
bfs([],_,Ds)->Ds;
bfs([{Id,D}|Rest],Ts,Ds)->case maps:is_key(Id,Ds) of true->bfs(Rest,Ts,Ds);false->
    [T]=[U||U<-Ts,maps:get(id,U)=:=Id],Ns=[{maps:get(id,U),D+1}||U<-Ts,yonder_civic:connected(T,U),not maps:is_key(maps:get(id,U),Ds)],
    bfs(Rest++Ns,Ts,Ds#{Id=>D}) end.

leadership(C,W,S,Now)->
    Ps=children(C,W,person,maps:get(id,S)),
    {ok,_,Credits}=epgsql:equery(C,"SELECT DISTINCT actor_id,day FROM yonder_civic_contributions WHERE world_id=$1 AND settlement_id=$2 AND completed AND day>=$3",[W,maps:get(id,S),(Now-yonder_civic:cfg(activity_window_ms)) div 86400000]),
    S#{population=>yonder_civic:population(Ps,Now),participation=>yonder_civic:participation(Ps,Credits,Now)}.

occupants(C,W,T,Now)->
    %% No router before live startup, and no offline capture during recovery.
    case whereis(yonder_router) of undefined->[];_->
      X=maps:get(x,T),Y=maps:get(y,T),Boot=yonder_router:boot(),
      Ps=yonder_router:nearby(X,Y,maps:get(width,Boot),maps:get(height,Boot),6),
      [maps:get(parent,person(C,W,maps:get(id,P),Now))||P<-Ps,maps:get(mine_cell,P,0)=:=0,
        not maps:get(pending_death,P,false),not maps:get(leaving,P,false),
        abs(maps:get(x,P)-X)=<2,abs(maps:get(y,P)-Y)=<2] end.
