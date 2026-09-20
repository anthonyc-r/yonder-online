-module(yonder_civic_service).
-behaviour(gen_server).
-export([start_link/0,init/1,handle_call/3,handle_cast/2,handle_info/2,terminate/2,
         get/2,children/2,near/3,view/1,view/2,view/3,hostile/2,skill/1,ready/0,mission/1,guard_home/1,spawn_position/1,inspect/1]).
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
init([])->
    ets:new(yonder_civic_cache,[named_table,protected,set,{read_concurrency,true}]),
    ets:new(yonder_civic_index,[named_table,protected,bag,{read_concurrency,true}]),
    self()!tick,{ok,#{pending=>none,load=>{1,0},phase=>changes}}.
ready()->try ets:member(yonder_civic_cache,ready) catch error:badarg->false end.
get(K,Id)->try case ets:lookup(yonder_civic_cache,{K,Id}) of [{{_,_},R}]->R;_->none end catch error:badarg->none end.
children(K,Parent)->try [R||{_,Id}<-ets:lookup(yonder_civic_index,{parent,K,Parent}),R<-[get(K,Id)],R=/=none] catch error:badarg->[] end.
near(K,{X,Y},R)->
    try
      Ids=lists:usort(lists:append([[Id||{_,Id}<-ets:lookup(yonder_civic_index,{cell,K,Cx,Cy})]
        ||Cx<-lists:seq(floor((X-R)/64),floor((X+R)/64)),Cy<-lists:seq(floor((Y-R)/64),floor((Y+R)/64))])),
      [S||Id<-Ids,S<-[get(K,Id)],S=/=none,abs(maps:get(x,S)-X)=<R+maps:get(radius,S,0),abs(maps:get(y,S)-Y)=<R+maps:get(radius,S,0)]
    catch error:badarg->[] end.
skill(P)->case get(person,maps:get(id,P,0)) of none->1.0;R->maps:get(lawkeeper,R,1.0) end.
person(Id)->case get(person,Id) of none->yonder_civic:person(Id,0);R->R end.
is_outlaw(P)->yonder_civic:outlaw(P) orelse case get(settlement,maps:get(parent,P,0)) of none->false;S->yonder_civic:outlaw(S) end.
mission(#{id:=Id})->get(deployment,Id).
guard_home(#{animal:=A}=I)->
    H=get(maps:get(home_kind,A,tower),maps:get(tower,A,0)),
    case mission(I) of
      #{phase:=defending,target_kind:=K,parent:=Id}->get(K,Id);
      #{phase:=Phase} when Phase=:=returning;Phase=:=outbound;Phase=:=ended->none;
      _->case H of none->none;_->
        Sid=yonder_civic_guard_pg:owner(H),Valid=maps:get(home_settlement,A,Sid)=:=Sid,
        Paid=maps:get(kind,H)=/=settlement orelse (maps:get(guard_kingdom,H,0)>0 andalso maps:get(guard_kingdom,H,0)=:=maps:get(parent,H) andalso not yonder_civic:outlaw(H)),
        case Valid andalso Paid of true->case maps:get(guard_post,H,none) of
          none->H;#{id:=PostId,x:=X,y:=Y,radius:=Rad}->case get(refuge,PostId) of
            #{parent:=Sid,active:=true}->H#{x=>X,y=>Y,radius=>Rad};_->none end end;
          false->none end end end.
spawn_position(Default)->
    try case [R||{_,Id}<-ets:lookup(yonder_civic_index,{kind,refuge}),R<-[get(refuge,Id)],R=/=none] of
      [R|_]->{maps:get(spawn_x,R,maps:get(x,R)+4.0)*1.0,maps:get(spawn_y,R,maps:get(y,R))*1.0};_->Default end catch error:badarg->Default end.
hostile(#{type:=guard}=I,P)->
    case guard_home(I) of
      none->false;
      T->case maps:get(active,T,false) of false->false;true->
        Q=person(maps:get(id,P,0)),Now=erlang:system_time(millisecond),
        {X,Y}={maps:get(x,P,0),maps:get(y,P,0)},In=abs(X-maps:get(x,T))=<maps:get(radius,T) andalso abs(Y-maps:get(y,T))=<maps:get(radius,T),
        In andalso case maps:get(outlaw,T,false) of
          true->maps:get(parent,Q)=/=yonder_civic_guard_pg:owner(T);
          false->is_outlaw(Q) orelse maps:get(crime_until,Q,0)>Now end end end;
hostile(_,_) -> false.
inspect(I)->
    case [R||K<-[settlement,tower,market,mint,refuge],R<-[get(K,maps:get(settlement,maps:get(civic,I,#{}),maps:get(id,I)))],R=/=none] of
      [R|_]->iolist_to_binary([<<"\n">>,description(R)]);_-><<>> end.
view(P)->view(P,#{}).
view(P,World)->view(P,World,0).
view(P,World,WritId)->
    Linked=case yonder_player:item_by_id(P,WritId) of
        {ok,#{type:=settlement_writ,civic:=#{settlement:=LinkedId}}}->get(settlement,LinkedId);
        _->none end,
    Id=maps:get(id,P),Me=person(Id),Sid=maps:get(parent,Me),S=get(settlement,Sid),
    Pos={maps:get(x,P),maps:get(y,P)},Local=lists:append([near(K,Pos,80)||K<-[settlement,tower,market,mint,refuge]]),
    Preferred=case Linked of none->S;_->Linked end,
    WritRows=case Linked of none->[];_->[Linked]++children(tower,maps:get(id,Linked))++children(person,maps:get(id,Linked)) end,
    Mine=case S of none->[];_->[S]++children(tower,Sid)++children(person,Sid)++case get(kingdom,maps:get(parent,S)) of none->[];K->[K] end end,
    Courts=try [R||{_,Cid}<-ets:lookup(yonder_civic_index,{kind,court}),R<-[get(court,Cid)],true] catch error:badarg->[] end,
    Applications=try [R||{_,Pid}<-ets:lookup(yonder_civic_index,{kind,person}),R<-[get(person,Pid)],lists:member(Sid,maps:get(applications,R,[])),Sid>0] catch error:badarg->[] end,
    Kingdoms=[K||S0<-Local,maps:get(kind,S0)=:=settlement,K<-[get(kingdom,maps:get(parent,S0))],K=/=none],
    People=try [begin R=person(maps:get(id,Q)),R#{name=>maps:get(name,Q,maps:get(username,Q,<<"Player">>))} end
      ||Q<-yonder_router:nearby(maps:get(x,P),maps:get(y,P),maps:get(width,World,512),maps:get(height,World,512),25)] catch _:_ ->[] end,
    Unique=maps:values(maps:from_list([{{maps:get(kind,R),maps:get(id,R)},R}||R<-WritRows++Local++Mine++Courts++Applications++Kingdoms++People])),
    Ordered=lists:sort(fun(A,B)->priority(A)<priority(B) end,Unique),
    Rows=lists:sublist(case Preferred of none->Ordered;_->[Preferred|[R||R<-Ordered,R=/=Preferred]] end,176),
    Listings=lists:sublist(lists:append([listing_rows(I)||I<-maps:values(maps:get(items,World,#{})),maps:get(type,I)=:=market_stall,
      yonder_context:item_in_reach(World,P,I)]),64),
    Summary=iolist_to_binary(io_lib:format("Alignment: ~B | ~s | Lawkeeper: ~.1f\nSettlement: ~s\nSquare claims have a five-tile buffer. Kingdoms form automatically from sustained connected settlements.\nKilling always harms alignment, including while attacking towers.",
      [maps:get(alignment,Me),case is_outlaw(Me) of true->"Outlaw";false->"Lawful" end,maps:get(lawkeeper,Me,1.0),case S of none-><<"Independent">>;_->maps:get(name,S) end])),
    {civic_state,Summary,[display(R)||R<-Rows]++Listings++case S of none->[];_->slot_rows(S) end}.
priority(#{kind:=court,status:=open})->0;
priority(#{kind:=court})->2;priority(_)->1.
display(R)->
    Label=case maps:get(kind,R) of person->maps:get(name,R,person_name(maps:get(id,R)));_->maps:get(name,R,<<>>) end,
    {yonder_civic:kind(maps:get(kind,R)),maps:get(id,R),maps:get(parent,R,0),maps:get(x,R,0)*1.0,maps:get(y,R,0)*1.0,case maps:get(dissolved,R,false) of true->0.0;false->maps:get(radius,R,0)*1.0 end,
      case maps:get(outlaw,R,false) of true->1;false->case maps:get(active,R,true) of true->0;false->2 end end,Label,description(R),defence(R)}.
person_name(Id)->case get(person,Id) of #{name:=N}->N;_->live_name(Id) end.
live_name(Id)->try yonder_router:public(Id) of #{username:=N}->N;#{name:=N}->N;_->integer_to_binary(Id) catch _:_ ->integer_to_binary(Id) end.
title(K,Id)->case get(K,Id) of none-><<"None">>;R->maps:get(name,R,<<"Unnamed">>) end.
date(Ms)->list_to_binary(calendar:system_time_to_rfc3339(Ms div 1000,[{unit,second},{offset,"Z"}])).
description(#{kind:=settlement}=R)->iolist_to_binary([fmt("Leader: ~s | Active residents: ~B\nKingdom: ~s | ~s\nClaim: ~B x ~B tiles, plus a five-tile exclusion buffer.\nLeadership score: ~.2f | Population/network base: ~.2f | Contribution bonus: ~.1f%\nGuard service: ~s | ~B silver per slot per day. Maximum 10 guards.",
    [person_name(maps:get(leader,R)),maps:get(population,R,0),title(kingdom,maps:get(parent,R)),status(R),round(2*maps:get(radius,R)),round(2*maps:get(radius,R)),
     maps:get(standing,R,0.0)*1.0,maps:get(base_standing,R,0.0)*1.0,20*maps:get(participation,R,0.0),case maps:get(guard_service,R,false) of true-><<"Accepting payments">>;false-><<"Disabled">> end,yonder_civic:cfg(guard_price)]),upkeep_text(R),defence_text(R)]);
description(#{kind:=tower}=R)->iolist_to_binary([fmt("Settlement: ~s | ~s\nCondition: ~.1f% | Quality: ~.2f | Capacity: ~B\nCoverage: 320 x 320 metres. Repair before 30 days of decay (120 days entirely inside settlement claims).",
    [title(settlement,maps:get(parent,R)),case maps:get(active,R,false) of true->status(R);false-><<"Inactive">> end,maps:get(health,R,100)*1.0,maps:get(quality,R,50.0)*1.0,yonder_civic:guard_capacity(R)]),
    project_text(R),defence_text(R),formation_text(R),fmt("\nCapture: ~s | ~B / ~B seconds. Attackable at any time.",[title(settlement,maps:get(captor,R,0)),maps:get(capture_progress,R,0) div 1000,yonder_civic:cfg(capture_ms) div 1000])]);
description(#{kind:=refuge}=R)->iolist_to_binary([fmt("Controller: ~s\nNew players and default respawns remain here after conquest. Protection follows the current ruler.\nCentral fort capture: ~s | ~B / ~B seconds.",
    [case maps:get(parent,R) of 0-><<"Neutral refuge">>;Sid->title(settlement,Sid) end,title(settlement,maps:get(captor,R,0)),maps:get(capture_progress,R,0) div 1000,yonder_civic:cfg(capture_ms) div 1000]),defence_text(R)]);
description(#{kind:=kingdom}=R)->iolist_to_binary([fmt("Leader: ~s | Capital: ~s\nSales tax: ~B% | Founded: ~s\nChallenger: ~s | Lead must exceed 10% for seven days.\nChallenge began: ~s\n~s",[person_name(maps:get(leader,R,0)),title(settlement,maps:get(capital,R,0)),maps:get(tax,R),date(maps:get(created,R)),title(settlement,maps:get(challenger,R,0)),case maps:get(challenger,R,0) of 0-><<"No active challenge">>;_->date(maps:get(challenge_since,R)) end,case maps:get(dissolved,R,false) of true-><<"Dissolved">>;false-><<"Leadership follows active population, connections and community work.">> end]),"\nBanner: ",maps:get(banner,R,<<"Unadorned">>),"\n",maps:get(announcement,R,<<>>)]);
description(#{kind:=person}=R)->iolist_to_binary([fmt("Alignment: ~B | ~s\nLawkeeper: ~.1f | Settlement: ~s",[maps:get(alignment,R),status(R),maps:get(lawkeeper,R,1.0),title(settlement,maps:get(parent,R))]),[fmt("\n~s: ~s (-~B)",[date(maps:get(at,H)),atom_to_binary(maps:get(offence,H)),maps:get(points,H)])||H<-maps:get(history,R,[])]]);
description(#{kind:=court}=R)->fmt("Lawkeeper: ~s\nSubject: ~s\nSupport: ~B / ~B witnesses; community electorate: ~B\nCloses: ~s | ~s",[person_name(maps:get(lawkeeper,R)),subject_name(R),length([ok||{_,1}<-maps:to_list(maps:get(ballots,R))]),maps:get(required,R),length(maps:get(eligible,R)),date(maps:get(closes,R)),atom_to_binary(maps:get(status,R))]);
description(R)->iolist_to_binary([fmt("Settlement: ~s\nOperate this facility while within reach. Coins and goods remain physical possessions.",[title(settlement,maps:get(parent,R))]),project_text(R)]).
subject_name(R)->case maps:get(case_type,R) of pardon_player->person_name(maps:get(parent,R));expel->person_name(maps:get(parent,R));identity->title(kingdom,maps:get(parent,R));_->title(settlement,maps:get(parent,R)) end.
status(R)->case is_outlaw(R) of true-><<"Outlaw">>;false-><<"Lawful">> end.
fmt(F,A)->iolist_to_binary(io_lib:format(F,A)).
listing_rows(I)->
    Ls=maps:get(listings,maps:get(civic,I,#{}),#{}),
    [{9,Id,maps:get(id,I),0.0,0.0,0.0,0,fmt("~s - ~B coins",[yonder_item:display_name(Item),maps:get(price,L)]),fmt("Seller: ~s. Sales tax is deducted from seller proceeds.",[person_name(maps:get(seller,L))])}
      ||{Id,L}<-maps:to_list(Ls),{ok,Item}<-[yonder_item:content_by_id(I,Id)]].
handle_call(_,_,S)->{reply,ok,S}.
handle_cast(_,S)->{noreply,S}.
handle_info(tick,#{pending:=none}=S)->
    Boot=yonder_router:boot(),Ctx=maps:get(context,Boot),W=maps:get(world,Ctx),G=maps:get(generation,Ctx),Epoch=maps:get(runtime_epoch,Ctx),
    Q=case maps:get(load,S) of {K,After}->{civic_page,W,G,K,After};done->case maps:get(phase,S) of changes->{civic_changes,W,G};work->{civic_work,W,G,erlang:system_time(millisecond)} end end,
    case yonder_db_pool:submit({runtime,Epoch,Q}) of
      {ok,Pool,Ref}->{noreply,S#{pending=>{Ref,monitor(process,Pool)}}};_->later(),{noreply,S} end;
handle_info({yonder_db,Ref,Result},#{pending:={Ref,M}}=S)->
    demonitor(M,[flush]),S0=S#{pending=>none},
    Next=case {maps:get(load,S),Result} of
      {{K,_},{ok,Rows}}->[install(R)||R<-Rows],case Rows of
        [] when K<11->S0#{load=>{K+1,0}};
        []->ets:insert(yonder_civic_cache,{ready,true}),S0#{load=>done};
        _->S0#{load=>{K,maps:get(id,lists:last(Rows))}} end;
      {done,{ok,Rows}} when is_list(Rows)->[install(R)||R<-Rows],S0#{phase=>work};
      {done,ok}->S0#{phase=>changes};
      {_,{error,Reason}}->logger:warning("Civic background operation failed: ~p",[Reason]),S0;
      _->S0 end,
    later(),{noreply,Next};
handle_info({'DOWN',M,process,_,_},#{pending:={_,M}}=S)->later(),{noreply,S#{pending=>none}};
handle_info(_,S)->{noreply,S}.
install(#{kind:=K,id:=Id}=R)->
    case get(K,Id) of none->ok;Old->[ets:delete_object(yonder_civic_index,{Key,Id})||Key<-keys(Old)] end,
    % Hard resident budget; fail visibly instead of silently omitting law data.
    true=ets:info(yonder_civic_cache,memory)*erlang:system_info(wordsize)<67108864,
    ets:insert(yonder_civic_cache,{{K,Id},R}),[ets:insert(yonder_civic_index,{Key,Id})||Key<-keys(R)],ok.
keys(#{kind:=K}=R)->
    [{kind,K},{parent,K,maps:get(parent,R,0)}]++case maps:is_key(x,R) of false->[];true->
      X=maps:get(x,R),Y=maps:get(y,R),Rad=maps:get(radius,R,0),
      [{cell,K,Cx,Cy}||Cx<-lists:seq(floor((X-Rad)/64),floor((X+Rad)/64)),Cy<-lists:seq(floor((Y-Rad)/64),floor((Y+Rad)/64))] end.
later()->erlang:send_after(250,self(),tick).
terminate(_,_) -> ok.

defence(R)->
    Ids=maps:get(guards,R,[]),Away=length([Id||Id<-Ids,D<-[get(deployment,Id)],D=/=none,lists:member(maps:get(phase,D),[outbound,defending,returning])]),
    Incoming=length([D||D<-children(deployment,maps:get(id,R)),maps:get(target_kind,D)=:=maps:get(kind,R),lists:member(maps:get(phase,D),[outbound,defending])]),
    #{quality=>maps:get(quality,R,0.0),capacity=>case lists:member(maps:get(kind,R),[tower,settlement,refuge]) of true->yonder_civic:guard_capacity(R);false->0 end,
      home=>length(Ids)-Away,deployed=>Away,incoming=>Incoming,alarm_until=>maps:get(alarm_until,R,0)}.
defence_text(R)->D=defence(R),iolist_to_binary([fmt("\nGuards at home: ~B | Deployed: ~B | Incoming: ~B",[maps:get(home,D),maps:get(deployed,D),maps:get(incoming,D)]),
    case maps:get(alarm_until,R,0)>erlang:system_time(millisecond) of true->fmt("\nAlarm until ~s. Recruitment is paused.",[date(maps:get(alarm_until,R))]);false-><<>> end]).
upkeep_text(#{dissolved:=true})-><<"\nSettlement dissolved: upkeep was not paid within the seven-day grace period.">>;
upkeep_text(R)->
    Due=maps:get(upkeep_until,R,0),
    fmt("\nToken funds: ~B silver | Upkeep: 1 silver every 30 real-world days.\nNext payment: ~s. Unpaid claims dissolve seven days after payment is due.\nActivate silver coins and put them inside the settlement token to fund upkeep.\nBuildings and stored items inside the claim decay 75% slower, including during the grace period.",
        [maps:get(upkeep_balance,R,0),case Due of 0-><<"First 30-day period starts on adoption">>;_->date(Due) end]).
project_text(R)->case maps:get(project,R,none) of
    #{complete:=false,remaining:=Remaining}->iolist_to_binary([<<"\nUnder construction. Still needed:">>,[fmt(" ~.2f kg ~s;",[Kg*1.0,atom_to_binary(T)])||{T,Kg}<-lists:sort(maps:to_list(Remaining)),Kg>0]]);_-><<>> end.
formation_text(R)->case maps:get(qualifying_since,R,0) of
    0-><<>>;Since->fmt("\nFormation: ~B settlements with ~B established active residents each; ~B connected operational towers for ~B days.\nCurrent qualifying period: ~s",[yonder_civic:cfg(founding_settlements),yonder_civic:cfg(established_population),yonder_civic:cfg(founding_towers),yonder_civic:cfg(founding_ms) div 86400000,case maps:get(qualification,R,[]) of []-><<"Requirements not met">>;_->date(Since) end]) end.
slot_rows(S)->Now=erlang:system_time(millisecond),
    [begin V=yonder_civic:service_slot(S,N,Now),Guard=maps:get(guard,V,0),Until=maps:get(paid_until,V,0),
      State=case {maps:get(funded,V),Guard>0} of {true,true}-><<"Guard alive; replacements funded">>;{true,false}-><<"Awaiting recruitment">>;{false,true}-><<"Guard alive; replacements unfunded">>;_-><<"Empty; unfunded">> end,
      {12,N,maps:get(id,S),0.0,0.0,0.0,0,fmt("Guard slot ~B",[N]),fmt("~s\nPrice: ~B silver per slot per day.\nReplacement service expires: ~s",[State,yonder_civic:cfg(guard_price),case Until of 0-><<"Never funded">>;_->date(Until) end]),#{paid_until=>Until,guard_id=>Guard}}
    end||N<-lists:seq(1,10)].
