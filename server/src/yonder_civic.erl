-module(yonder_civic).
-export([cfg/1,kind/1,kind_name/1,inside/3,separated/2,connected/2,
         active/2,population/2,standing/3,quorum/1,majority/2,tax/3,
         outlaw/1,penalty/1,person/2,activity/2,crime/4,pardon/1,
         formation/3,succession/4,capture/5,public/1,guard_capacity/1,participation/3,service_slot/3,service_purchase/4]).

-define(DAY,86400000).
cfg(K)->
    Defaults=#{claim_tiles=>10,buffer_tiles=>5,tower_radius_tiles=>40,
      founding_settlements=>3,founding_towers=>6,founding_ms=>7*?DAY,
      active_days=>3,residency_ms=>7*?DAY,activity_window_ms=>14*?DAY,
      established_population=>3,departure_ms=>7*?DAY,abandon_ms=>30*?DAY,
      succession_ms=>7*?DAY,review_ms=>?DAY,tax_notice_ms=>?DAY,
      court_ms=>3*?DAY,
      capture_ms=>900000,guard_price=>1,alarm_ms=>180000,journey_ms=>300000,
      guard_respawn_ms=>600000,tower_decay_ms=>30*?DAY,
      outlaw_threshold=> -100,settlement_outlaw_points=>100,
      record_budget=>256,network_budget=>512,default_tax=>5,max_tax=>10,
      royal_percent=>20,coin_kg=>0.01},
    V=maps:get(K,application:get_env(yonder,kingdoms,#{}),maps:get(K,Defaults)),
    case is_number(V) andalso V>0 andalso (K=/=max_tax orelse V=<100) of
      true when K=:=guard_price,is_integer(V)->V;
      true when K=/=guard_price->V;false when K=:=outlaw_threshold,is_integer(V),V<0->V;
      _->error({invalid_kingdom_config,K,V}) end.
kind(settlement)->1;kind(tower)->2;kind(kingdom)->3;kind(person)->4;
kind(court)->5;kind(siege)->6;kind(market)->7;kind(mint)->8;kind(refuge)->10;kind(deployment)->11.
kind_name(1)->settlement;kind_name(2)->tower;kind_name(3)->kingdom;
kind_name(4)->person;kind_name(5)->court;kind_name(6)->siege;
kind_name(7)->market;kind_name(8)->mint;kind_name(10)->refuge;kind_name(11)->deployment.
%% Claims are half-open tile rectangles. Exactly five empty tiles is legal;
%% buffers may overlap. Coverage includes its perimeter, so touching links.
inside(#{x:=X,y:=Y,radius:=R},PX,PY)->PX>=X-R andalso PX<X+R andalso PY>=Y-R andalso PY<Y+R.
separated(A,B)->
    D=maps:get(radius,A)+maps:get(radius,B)+cfg(buffer_tiles),
    abs(maps:get(x,A)-maps:get(x,B))>=D orelse abs(maps:get(y,A)-maps:get(y,B))>=D.
connected(A,B)->
    maps:get(active,A,false) andalso maps:get(active,B,false) andalso
    abs(maps:get(x,A)-maps:get(x,B))=<maps:get(radius,A)+maps:get(radius,B) andalso
    abs(maps:get(y,A)-maps:get(y,B))=<maps:get(radius,A)+maps:get(radius,B).
person(Id,Now)->#{kind=>person,id=>Id,parent=>0,joined=>Now,alignment=>0,
    outlaw=>false,voluntary=>false,days=>[],lawkeeper=>1.0,applications=>[],
    last_offence=>0,crime_until=>0,assaults=>#{},activity_at=>0}.
active(P,Now)->maps:get(parent,P,0)>0 andalso Now-maps:get(joined,P,Now)>=cfg(residency_ms)
    andalso length([D||D<-maps:get(days,P,[]),D>=((Now-cfg(activity_window_ms)) div ?DAY)])>=cfg(active_days).
population(Ps,Now)->length(lists:usort([maps:get(id,P)||P<-Ps,active(P,Now)])).
activity(P,Now)->P#{days=>lists:usort([Now div ?DAY|[D||D<-maps:get(days,P,[]),D>=(Now-cfg(activity_window_ms)) div ?DAY]]),activity_at=>Now}.
outlaw(P)->maps:get(outlaw,P,false).
penalty(forgery)->5;penalty(assault)->10;penalty(theft)->5;penalty(destruction)->15;penalty(killing)->40.
crime(P,Kind,Subject,Now)->
    Old=maps:filter(fun(_,Until)->Until>Now end,maps:get(assaults,P,#{})),
    Key={Kind,Subject},Repeated=(Kind=:=assault orelse Kind=:=destruction) andalso maps:is_key(Key,Old),
    Points=case Repeated of true->0;false->penalty(Kind) end,
    Alignment=maps:get(alignment,P,0)-Points,
    {P#{alignment=>Alignment,outlaw=>outlaw(P) orelse Alignment=<cfg(outlaw_threshold),
        last_offence=>Now,crime_until=>Now+60000,
        assaults=>case map_size(Old)<64 of true->Old#{Key=>Now+60000};false->Old end},Points}.
pardon(P)->P#{outlaw=>false,voluntary=>false,alignment=>0,crime_until=>0,assaults=>#{},burden=>0.0}.
quorum(Level)->max(1,10-trunc(9*(min(100,max(1,Level))-1)/99)).
majority(Yes,Eligible)->length(lists:usort(Yes))>length(lists:usort(Eligible)) div 2.
tax(Price,Rate,Remainder) when is_integer(Price),Price>0,is_integer(Rate),Rate>=0,Rate=<100 ->
    N=Price*Rate+Remainder,{N div 100,N rem 100}.
%% Distances are shortest tower-link paths from settlements' home towers.
%% Keep disconnected populations in the denominator: fragmentation has a cost.
standing(S,Settlements,Distances)->
    Id=maps:get(id,S),Others=[T||T<-Settlements,maps:get(id,T)=/=Id],
    Total=lists:sum([maps:get(population,T,0)||T<-Others]),
    C=case Total of 0->0.0;_->lists:sum([case maps:get(maps:get(id,T),Distances,infinity) of
      infinity->0.0;D->maps:get(population,T,0)/max(1,D) end||T<-Others])/Total end,
    maps:get(population,S,0)*(1+0.5*C)*(1+0.20*maps:get(participation,S,0.0)).
formation(Settlements,Towers,Now)->
    Ss=[S||S<-Settlements,not outlaw(S),not maps:get(dissolved,S,false),maps:get(parent,S,0)=:=0,
        maps:get(population,S,0)>=cfg(established_population)],
    Ts=[T||T<-Towers,maps:get(active,T,false),guard_capacity(T)>0,lists:keymember(maps:get(parent,T),1,[{maps:get(id,S)}||S<-Ss])],
    length(Ss)>=cfg(founding_settlements) andalso length(Ts)>=cfg(founding_towers) andalso Now>=0.
succession(K,[],_Now,_Scores)->K#{leader=>0,capital=>0,challenger=>0};
succession(K,Ss,Now,Scores)->
    Ranked=lists:sort([{ -maps:get(maps:get(id,S),Scores,0.0),maps:get(id,S),S}||S<-Ss,
        maps:get(population,S,0)>0,not outlaw(S)]),
    case Ranked of []->K#{leader=>0,capital=>0,challenger=>0};[{_,BestId,Best}|_]->
      Current=maps:get(capital,K,0),
      case [S||S<-Ss,maps:get(id,S)=:=Current,maps:get(population,S,0)>0,not outlaw(S)] of
        []->crown(K,Best);
        [Inc]->
          Stable=K#{leader=>maps:get(leader,Inc)},
          case BestId=/=Current andalso maps:get(BestId,Scores)>1.1*maps:get(Current,Scores,0.0) of
            false->Stable#{challenger=>0};
            true->case {maps:get(challenger,K,0),maps:get(challenge_since,K,Now)} of
              {BestId,Since}->case Now-Since>=cfg(succession_ms) of true->crown(K,Best);false->Stable end;
              _->Stable#{challenger=>BestId,challenge_since=>Now} end end end end.
crown(K,S)->K#{capital=>maps:get(id,S),leader=>maps:get(leader,S),challenger=>0}.
%% Capture is always available. Only one rival settlement may hold the site;
%% every other present player contests it. Offline time never earns progress.
capture(T,Residents,GuardsAlive,Now,Epoch)->
    Groups=lists:usort(Residents),Owner=maps:get(parent,T),
    Candidate=case {GuardsAlive,Groups} of {false,[Sid]} when Sid>0,Sid=/=Owner->Sid;_->0 end,
    Continuous=Candidate>0 andalso Candidate=:=maps:get(captor,T,0) andalso
      maps:get(capture_runtime,T,none)=:=Epoch andalso Now-maps:get(capture_tick,T,0)=<2500,
    Progress=case Continuous of true->maps:get(capture_progress,T,0)+min(1000,max(0,Now-maps:get(capture_tick,T)));false->0 end,
    Won=Candidate>0 andalso Progress>=cfg(capture_ms),
    T#{parent=>case Won of true->Candidate;false->Owner end,
      captor=>case Won of true->0;false->Candidate end,
      capture_progress=>case Won of true->0;false->Progress end,
      capture_tick=>Now,capture_runtime=>Epoch}.
public(R)->maps:without([applications,assaults,days,training,ballots],R).

%% Intrinsic quality defines slots; condition controls recruitment separately.
guard_capacity(#{kind:=settlement})->10;
guard_capacity(#{kind:=refuge,parent:=0})->8;
guard_capacity(#{kind:=refuge})->10;
guard_capacity(T)->max(0,min(10,floor(maps:get(quality,T,50.0)/10))).
participation(Ps,Credits,Now)->
    Active=[maps:get(id,P)||P<-Ps,active(P,Now)],
    Useful=[Id||Id<-Active,length(lists:usort([D||{A,D}<-Credits,A=:=Id,D>=(Now-cfg(activity_window_ms)) div ?DAY]))>=2],
    case length(Useful)>=3 andalso Active=/=[] of true->length(Useful)/length(Active);false->0.0 end.
service_slot(S,N,Now)->
    Slot=maps:get(N,maps:get(guard_slots,S,#{}),#{}),
    Slot#{funded=>maps:get(paid_until,Slot,0)>Now}.
service_purchase(S,N,Days,Now) when N>=1,N=<10,is_integer(N),Days>=1,Days=<30,is_integer(Days)->
    Slots=maps:get(guard_slots,S,#{}),Slot=maps:get(N,Slots,#{}),
    Until=max(Now,maps:get(paid_until,Slot,0))+Days*?DAY,
    S#{guard_slots=>Slots#{N=>Slot#{paid_until=>Until}}}.
