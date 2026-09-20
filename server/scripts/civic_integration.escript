#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),application:set_env(yonder,starter_refuge,disabled),{ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{20,dirt,0}}||X<-lists:seq(0,128),Y<-lists:seq(0,128)]),
    File=filename:join(Directory,"civic.ymap"),ok=yonder_map:save(File,#{width=>128,height=>128,spawn=>{24.0,24.0,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(File),{C,W}=get(fixture_pg),put(corners,Corners),
    ets:new(yonder_civic_cache,[named_table,public,set]),ets:new(yonder_civic_index,[named_table,public,bag]),
    ets:insert(yonder_civic_cache,{ready,true}),
    {ok,Ids}=yonder_pg:execute(C,{allocate,item,128}),put({yonder_store_pg,ids,item},Ids),put(yonder_store_pg,#{rows=>#{},allocations=>#{}}),
    [seed(user(N))||N<-lists:seq(1,25)],
    Now=erlang:system_time(millisecond),put(now,Now),
    Sid1=found(user(1),{24.0,24.0},<<"First">>),
    Before=player(user(2)),
    {error,settlement_buffer}=action(user(2),1,writ(user(2)),32,<<"Too close">>,{60.0,24.0}),
    Before=player(user(2)),
    Sid2=found(user(2),{61.0,24.0},<<"Second">>),
    Sid3=found(user(3),{98.0,24.0},<<"Third">>),
    Sid4=found(user(4),{24.0,61.0},<<"Fourth">>),
    Sid5=found(user(5),{61.0,61.0},<<"Fifth">>),
    Sids=[Sid1,Sid2,Sid3,Sid4,Sid5],
    %% Five genuine accounts in each settlement; fixtures advance activity only.
    [begin Sid=lists:nth(1+((N-1) rem 5),Sids),Id=maps:get(id,player(user(N))),
      R=(yonder_civic:person(Id,Now))#{parent=>Sid,joined=>Now-8*86400000,days=>[Now div 86400000-D||D<-[0,1,2]]},
      tx(fun()->yonder_civic_pg:save(C,W,R) end)
    end||N<-lists:seq(1,25)],cache(),
    Positions=[{24.0,24.0},{61.0,24.0},{98.0,24.0},{24.0,61.0},{61.0,61.0}],
    [begin {X,Y}=Pos,ok=success(action(user(N),2,0,0,<<>>,{X+4,Y})),ok=success(action(user(N),2,0,0,<<>>,{X+4,Y+8})) end||{N,Pos}<-lists:zip(lists:seq(1,5),Positions)],
    application:set_env(yonder,kingdoms,#{founding_ms=>1000}),
    [tx(fun()->yonder_civic_pg:work(C,W,1,Now+60000) end)||_<-lists:seq(1,8)],
    [tx(fun()->yonder_civic_pg:work(C,W,1,Now+121000) end)||_<-lists:seq(1,8)],
    cache(),{ok,[Kingdom]}=yonder_civic_pg:page(C,W,3,0),K=maps:get(id,Kingdom),
    true=maps:get(leader,Kingdom)>0,
    [K=maps:get(parent,yonder_civic_pg:get(C,W,settlement,Sid))||Sid<-Sids],
    io:format("PASS automatic founding and claim buffer~n"),
    %% Real physical minting and market transactions, including concurrent replay.
    ok=success(action(user(1),3,0,0,<<>>,{24.0,28.0})),Market=last_site(market),
    ok=success(action(user(1),4,0,0,<<>>,{24.0,32.0})),Mint=last_site(mint),
    ok=success(action(user(6),13,Mint,1000,<<>>,{24.0,32.0})),
    Buyer=player(user(6)),1000=money(Buyer),
    Seller=player(user(1)),Goods=hd([I||I<-maps:get(inventory,Seller),maps:get(type,I)=:=wooden_shield]),
    ok=success(action(user(1),14,Market,maps:get(id,Goods),<<"100">>,{24.0,28.0})),
    {ok,Purchase}=plan(user(6),15,Market,maps:get(id,Goods),<<>>,{24.0,28.0}),Q=project(Purchase),
    Results=race(Q),1=length([ok||{ok,_,committed}<-Results]),1=length([ok||{ok,_,replayed}<-Results]),
    900=money(player(user(6))),
    M=maps:get(Market,maps:get(items,world())),Cs=yonder_item:contents(M),
    95=lists:sum([yonder_civic_actions:coins(I)||I<-Cs,maps:get(fund,I,normal)=:=normal]),
    4=lists:sum([yonder_civic_actions:coins(I)||I<-Cs,maps:get(fund,I,normal)=:=treasury]),
    1=lists:sum([yonder_civic_actions:coins(I)||I<-Cs,maps:get(fund,I,normal)=:=royal]),
    %% Tax coins remain physical through transport and retain their kingdom.
    KingUser=hd([user(N)||N<-lists:seq(1,5),maps:get(id,player(user(N)))=:=maps:get(leader,Kingdom)]),
    ok=success(action(KingUser,17,Market,0,<<>>,{24.0,28.0})),
    Parcel=hd([I||I<-maps:get(inventory,player(KingUser)),maps:get(fund,I,normal)=:=treasury]),
    4=yonder_civic_actions:coins(Parcel),-1=maps:get(beneficiary,Parcel),
    ok=success(action(user(2),3,0,0,<<>>,{61.0,28.0})),OtherMarket=last_site(market),
    ok=success(action(KingUser,26,OtherMarket,maps:get(id,Parcel),<<>>,{61.0,28.0})),
    ok=success(action(KingUser,18,OtherMarket,Sid2,<<>>,{61.0,28.0})),
    ok=success(action(user(2),16,OtherMarket,0,<<>>,{61.0,28.0})),
    4=money(player(user(2))),
    %% A resident stealing protected commercial proceeds commits theft.
    Thief=(player(user(11)))#{x=>24.0,y=>28.0},Cash=hd([I||I<-Cs,maps:get(fund,I,normal)=:=normal]),
    FreshM=maps:get(Market,maps:get(items,world())),
    {ok,Take}=yonder_transfer:take_stored(world(),Thief,FreshM,maps:get(id,Cash)),
    TQ=project_transfer(Take),{ok,_,committed}=yonder_pg:execute(C,TQ),
    -5=maps:get(alignment,yonder_civic_pg:get(C,W,person,maps:get(id,Thief))),
    {ok,_,replayed}=yonder_pg:execute(C,TQ),-5=maps:get(alignment,yonder_civic_pg:get(C,W,person,maps:get(id,Thief))),
    io:format("PASS mint, tax conservation, concurrent purchase, protected resident theft~n"),
    %% Killing still harms alignment independently of legal assault exemptions.
    Accused=maps:get(id,player(user(16))),Victim=maps:get(id,player(user(17))),
    [effect(user(16),[{offence,Accused,killing,Victim+N, {24.0,24.0}}])||N<-[1,2,3]],
    #{outlaw:=true,alignment:= -120}=yonder_civic_pg:get(C,W,person,Accused),
    ok=success(action(user(1),19,Accused,0,<<>>,{24.0,24.0})),Case=last_site(court),
    {error,ineligible_supporter}=action(user(16),20,Case,1,<<>>,{24.0,24.0}),
    [ok=success(action(user(N),20,Case,1,<<>>,{24.0,24.0}))||N<-lists:seq(2,11)],
    #{closes:=Close}=yonder_civic_pg:get(C,W,court,Case),
    [tx(fun()->yonder_civic_pg:work(C,W,1,Close+1) end)||_<-lists:seq(1,10)],
    #{status:=passed}=yonder_civic_pg:get(C,W,court,Case),
    #{outlaw:=false,alignment:=0}=yonder_civic_pg:get(C,W,person,Accused),
    effect(user(16),[{offence,Accused,killing,Victim,{24.0,24.0}}]),
    #{alignment:= -40}=yonder_civic_pg:get(C,W,person,Accused),
    {ok,_,[{Count}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_civic_events WHERE world_id=$1 AND subject_id=$2 AND kind='killing'",[W,Accused]),4=Count,
    io:format("PASS court quorum, pardon, retained history and new-offence liability~n"),
    %% Reload from a new connection; no cached data can conceal missing writes.
    fixture_pg:close(),{ok,C2}=epgsql:connect(yonder_db_config:connection()),put(fixture_pg,{C2,W}),
    #{alignment:= -40}=yonder_civic_pg:get(C2,W,person,Accused),
    900=money(player(user(6))),
    paid_guards(Sid1,Market,K),
    writ_founding(),
    trader_upkeep(),
    protected_tower_decay(Sid1),
    ets:delete(yonder_civic_cache),ets:delete(yonder_civic_index),erase(yonder_store_pg),
    live_panel(),
    io:format("PASS civic restart and live panel~n").
trader_upkeep()->
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),User=user(28),
    Cash=(yonder_item:new(fixture_pg:next_item_id(),silver_coin,100.0,0.30))#{coins=>30},
    fixture_pg:seed_player((yonder_player:new(User,{110.0,70.0}))#{inventory=>[Cash]}),
    Trader=(yonder_item:new(fixture_pg:next_item_id(),settlement_trader,100.0))#{fixed=>true,tile_x=>110,tile_y=>70,ox=>0.5,oy=>0.5},
    TraderId=maps:get(id,Trader),ok=fixture_pg:save_ground_item(Trader),
    Before=player(User),
    {error,_}=action(User,34,TraderId,0,<<>>,{10.0,10.0}),Before=player(User),
    {error,_}=action(user(27),34,TraderId,0,<<>>,{110.0,70.0}),
    true=lists:member({762,<<"Buy settlement writ (1 silver coin)">>},yonder_context:actions(world(),Before,{item,TraderId})),
    {ok,Buy}=plan(User,34,TraderId,0,<<>>,{110.0,70.0}),
    Results=race(project(Buy)),1=length([ok||{ok,_,committed}<-Results]),1=length([ok||{ok,_,replayed}<-Results]),
    29=money(player(User)),Wid=writ(User),
    ok=success(action(User,1,Wid,11,<<"Purchased town">>,{112.0,94.0})),
    Sid=last_site(settlement),8=money(player(User)),
    S=yonder_civic_pg:get(C,W,settlement,Sid),#{x:=112.5,y:=94.5,radius:=5.5}=S,
    Due=maps:get(upkeep_until,S),true=Due>=Now+yonder_settlement_upkeep:period_ms(),
    Buyer=(player(User))#{x=>112.0,y=>94.0},
    Slot=length(lists:takewhile(fun(I)->maps:get(type,I)=/=silver_coin end,maps:get(inventory,Buyer))),
    ok=success(yonder_pg:execute(C,project(yonder_economy:plan(Buyer,Buyer#{selected=>Slot},[])))),
    {ok,Deposit}=yonder_expansion:plan(world(),(player(User))#{x=>112.0,y=>94.0},401,{item,Sid},Now,fun fixture_pg:next_item_id/0,success),
    ok=success(yonder_pg:execute(C,project(Deposit))),0=money(player(User)),
    M=yonder_settlement_upkeep:period_ms(),
    #{upkeep_balance:=7,upkeep_until:=Until}=upkeep_work(C,W,Sid,Due),true=Until=:=Due+M,
    Token=maps:get(Sid,maps:get(items,world())),[Coin]=yonder_item:contents(Token),7=yonder_civic_actions:coins(Coin),
    #{upkeep_balance:=7,upkeep_until:=Until}=upkeep_work(C,W,Sid,Due),
    #{upkeep_balance:=0,upkeep_until:=Last}=upkeep_work(C,W,Sid,Due+7*M),true=Last=:=Due+8*M,
    []=yonder_item:contents(maps:get(Sid,maps:get(items,world()))),
    #{dissolved:=false}=upkeep_work(C,W,Sid,Last+yonder_settlement_upkeep:grace_ms()-1),
    #{dissolved:=true,parent:=0,leader:=0}=upkeep_work(C,W,Sid,Last+yonder_settlement_upkeep:grace_ms()),
    #{parent:=0}=yonder_civic_pg:get(C,W,person,maps:get(id,player(User))),
    none=yonder_civic_pg:claim(C,W,{112,94}),
    io:format("PASS trader purchase, price, proximity, replay, physical token funding, monthly catch-up and dissolution~n").
upkeep_work(C,W,Sid,At)->tx(fun()->
    %% Isolate this clock jump from other settlements in the same fixture.
    {ok,_,DueRows}=epgsql:equery(C,"SELECT kind,id,due_ms FROM yonder_civic_records WHERE world_id=$1",[W]),
    {ok,_}=epgsql:equery(C,"UPDATE yonder_civic_records SET due_ms=9223372036854775807 WHERE world_id=$1",[W]),
    Current=yonder_civic_pg:get(C,W,settlement,Sid),yonder_civic_pg:save(C,W,Current#{due=>At}),
    yonder_civic_pg:work(C,W,1,At),
    [epgsql:equery(C,"UPDATE yonder_civic_records SET due_ms=$4 WHERE world_id=$1 AND kind=$2 AND id=$3",[W,K,Id,Due])||{K,Id,Due}<-DueRows,{K,Id}=/={1,Sid}],
    yonder_civic_pg:get(C,W,settlement,Sid)
end).
writ_founding()->
    User=user(26),Writ=yonder_item:new(fixture_pg:next_item_id(),settlement_writ,50.0),Wid=maps:get(id,Writ),
    fixture_pg:seed_player((yonder_player:new(User,{112.0,112.0}))#{inventory=>[Writ]}),
    Before=player(User),
    true=lists:member({760,<<"Use settlement writ">>},yonder_context:actions(world(),Before,{inv,Wid})),
    {error,_}=action(User,1,0,10,<<"No writ">>,{112.0,112.0}),
    {error,_}=action(User,1,Wid,9,<<"Too small">>,{112.0,112.0}),
    {error,_}=action(User,1,Wid,129,<<"Too big">>,{112.0,112.0}),
    {error,_}=action(User,1,Wid,11,<<"No coins">>,{112.0,112.0}),
    {error,invalid_name}=action(User,1,Wid,10,<<>>, {112.0,112.0}),
    {error,claim_outside_world}=action(User,1,Wid,10,<<"Outside">>,{127.0,127.0}),
    Before=player(User),
    {ok,Plan}=plan(User,1,Wid,10,<<"Freehold">>,{112.0,112.0}),
    Results=race(project(Plan)),1=length([ok||{ok,_,committed}<-Results]),1=length([ok||{ok,_,replayed}<-Results]),
    Sid=last_site(settlement),{C,W}=get(fixture_pg),#{radius:=5.0}=yonder_civic_pg:get(C,W,settlement,Sid),
    After=player(User),[#{id:=Wid,civic:=#{settlement:=Sid}}]=maps:get(inventory,After),
    cache(),Acts=yonder_context:actions(world(),After,{inv,Wid}),
    true=lists:member({761,<<"Manage">>},Acts),false=lists:member({760,<<"Use settlement writ">>},Acts),
    {error,_}=action(User,1,Wid,10,<<"Reuse">>,{112.0,94.0}),After=player(User),
    {ok,Drop}=yonder_transfer:drop(After,Wid,{112,112,0.5,0.5}),
    ok=success(yonder_pg:execute(C,project_transfer(Drop))),
    []=maps:get(inventory,player(User)),Ground=maps:get(Wid,maps:get(items,world())),
    #{civic:=#{settlement:=Sid}}=Ground,false=maps:get(fixed,Ground,false),
    ThiefUser=user(27),fixture_pg:seed_player(yonder_player:new(ThiefUser,{112.0,112.0})),
    {ok,Take}=yonder_transfer:take_ground(world(),player(ThiefUser),Ground),
    ok=success(yonder_pg:execute(C,project_transfer(Take))),
    Thief=player(ThiefUser),[#{id:=Wid,civic:=#{settlement:=Sid}}]=maps:get(inventory,Thief),
    #{alignment:=-5}=yonder_civic_pg:get(C,W,person,maps:get(id,Thief)),
    cache(),{civic_state,_,[First|_]}=yonder_civic_service:view(Thief,world(),Wid),
    1=element(1,First),Sid=element(2,First),
    %% Storage and subsequent taking preserve the same item identity and binding.
    Chest=(yonder_item:new(fixture_pg:next_item_id(),chest,50.0))#{tile_x=>112,tile_y=>112,ox=>0.5,oy=>0.5,contents=>[]},
    ok=fixture_pg:save_ground_item(Chest),
    ChestId=maps:get(id,Chest),
    Selection=yonder_economy:plan(Thief,Thief#{selected=>0},[]),
    ok=success(yonder_pg:execute(C,project(Selection))),
    {ok,StorePlan}=yonder_expansion:plan(world(),player(ThiefUser),401,{item,ChestId},erlang:system_time(millisecond),fun fixture_pg:next_item_id/0,success),
    ok=success(yonder_pg:execute(C,project(StorePlan))),
    Stored=maps:get(ChestId,maps:get(items,world())),
    {ok,Retrieve}=yonder_transfer:take_stored(world(),player(ThiefUser),Stored,Wid),
    ok=success(yonder_pg:execute(C,project_transfer(Retrieve))),
    [#{id:=Wid,civic:=#{settlement:=Sid}}]=maps:get(inventory,player(ThiefUser)),
    io:format("PASS free writ founding, binding, payment validation, atomic replay, theft and storage~n").
user(N)->list_to_binary("civic"++integer_to_list(N)).
seed(User)->
    Items=[yonder_item:new(fixture_pg:next_item_id(),T,80.0,Kg,Mat)||{T,Kg,Mat}<-[{mallet,1.1,pine},{brick,6000.0,stone},{mortar,1000.0,stone},{plank,500.0,pine},{large_nail,5.0,iron},{metal,20.0,silver},{wooden_shield,2.1,pine}]],
    Base=yonder_player:new(User,{24.0,24.0}),
    fixture_pg:seed_player(Base#{inventory=>Items++[yonder_item:new(fixture_pg:next_item_id(),settlement_writ,80.0)]++case lists:member(User,[user(N)||N<-lists:seq(1,5)]) of true->[(yonder_item:new(fixture_pg:next_item_id(),silver_coin,100.0,9.24))#{coins=>924}];false->[] end,selected=>0,skills=>(maps:get(skills,Base))#{masonry=>80.0,carpentry=>80.0}}).
player(User)->{ok,P}=fixture_pg:load_player(User),P#{id=>maps:get(entity_id,P)}.
world()->{_,Walls,Items}=fixture_pg:load_world(),#{width=>128,height=>128,corners=>get(corners),walls=>Walls,items=>Items,trees=>#{},players=>#{}}.
cache()->{C,W}=get(fixture_pg),[begin {ok,Rows}=yonder_civic_pg:page(C,W,K,0),[ets:insert(yonder_civic_cache,{{maps:get(kind,R),maps:get(id,R)},R})||R<-Rows] end||K<-lists:seq(1,8)].
plan(User,Op,Target,Arg,Text,{X,Y})->cache(),P=(player(User))#{x=>X,y=>Y},yonder_civic_actions:plan(world(),P,Op,Target,Arg,Text,erlang:system_time(millisecond)).
raw_action(User,Op,Target,Arg,Text,Pos)->case plan(User,Op,Target,Arg,Text,Pos) of {ok,P}->{C,_}=get(fixture_pg),yonder_pg:execute(C,project(P));E->E end.
action(User,Op,Target,Arg,Text,Pos)->
    Result=raw_action(User,Op,Target,Arg,Text,Pos),
    case {Op,Result} of
      {N,{ok,_,committed}} when N>=2,N=<4->Kind=case N of 2->tower;3->market;4->mint end,Id=last_site(Kind),
        {C,W}=get(fixture_pg),#{active:=false}=yonder_civic_pg:get(C,W,Kind,Id),
        Item=maps:get(Id,maps:get(items,world())),
        Trial=get(construction_checked)=/=true,
        case Trial of true->
          put(construction_checked,true),Before=player(User),
          Brick=hd([I||I<-maps:get(inventory,Before),maps:get(type,I)=:=brick]),
          {error,_}=raw_action(User,31,Id,maps:get(id,Brick),<<"2001">>,Pos),Before=player(User),
          Other=player(user(2)),OtherBrick=hd([I||I<-maps:get(inventory,Other),maps:get(type,I)=:=brick]),
          {error,not_your_structure}=raw_action(user(2),31,Id,maps:get(id,OtherBrick),<<"10">>,Pos),Other=player(user(2)),
          success(raw_action(User,31,Id,maps:get(id,Brick),<<"10">>,Pos)),
          #{active:=false,project:=#{mass:=10.0}}=yonder_civic_pg:get(C,W,Kind,Id);
          false->ok end,
        Project=maps:get(project,maps:get(civic,maps:get(Id,maps:get(items,world())))),
        Costs=maps:to_list(maps:get(remaining,Project)),
        [begin Material=hd([I||I<-maps:get(inventory,player(User)),maps:get(type,I)=:=T]),
          TextKg=float_to_binary(Kg,[{decimals,2}]),
          case Trial andalso {T,Kg}=:=lists:last(Costs) of
            true->{ok,Finish}=plan(User,31,Id,maps:get(id,Material),TextKg,Pos),
              Replies=race(project(Finish)),1=length([ok||{ok,_,committed}<-Replies]),1=length([ok||{ok,_,replayed}<-Replies]);
            false->success(raw_action(User,31,Id,maps:get(id,Material),TextKg,Pos)) end
        end||{T,Kg}<-Costs,Kg>0],
        Completed=maps:get(Id,maps:get(items,world())),QL=maps:get(quality,Completed),true=QL>=case Kind of mint->1.0;_->56.0 end andalso QL=<80.0,
        Totals=maps:get(project,maps:get(civic,Completed)),
        true=abs(maps:get(mass,Totals)-lists:sum([Kg||{_,Kg}<-yonder_civic_actions:costs(maps:get(type,Item))]))<0.000001,
        true=abs(QL-maps:get(quality_mass,Totals)/maps:get(mass,Totals))<0.000001,
        #{active:=true}=yonder_civic_pg:get(C,W,Kind,Id),Result;
      _->Result end.
success({ok,_,committed})->ok;success(E)->error({action_failed,E}).
writ(User)->maps:get(id,hd([I||I<-maps:get(inventory,player(User)),maps:get(type,I)=:=settlement_writ])).
found(User,Pos,Name)->
    Before=player(User),ok=success(action(User,1,writ(User),32,Name,Pos)),
    0=money(player(User)),Sid=last_site(settlement),
    {ok,Bound}=yonder_player:item_by_id(player(User),writ(User)),Sid=maps:get(settlement,maps:get(civic,Bound)),
    %% Founding uses coins, never construction materials.
    [true=yonder_player:item_by_id(Before,maps:get(id,I))=:=yonder_player:item_by_id(player(User),maps:get(id,I))
      ||I<-maps:get(inventory,Before),lists:member(maps:get(type,I),[brick,mortar,mallet])],Sid.
last_site(Kind)->{C,W}=get(fixture_pg),{ok,Rows}=yonder_civic_pg:page(C,W,yonder_civic:kind(Kind),0),maps:get(id,lists:last(Rows)).
money(P)->lists:sum([yonder_civic_actions:coins(I)||I<-maps:get(inventory,P)]).
effect(User,Effects)->P=player(User),Plan=(yonder_economy:plan(P,P,[]))#{civic=>Effects}, {C,_}=get(fixture_pg),ok=success(yonder_pg:execute(C,project(Plan))).
project(Plan)->
    {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
    Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan,[]),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan,[])]++[I||{_,I}<-maps:get(read_ground,Plan,[])],
    Rows=(rows(Is))#{A=>PR},Raw=yonder_economy_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Rows,#{}),
    {ok,Q}=yonder_civic_actions:decorate(Raw,Plan),Q.
project_transfer(Plan)->
    {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
    Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan,[]),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan,[])],
    {ok,Q}=yonder_civic_actions:decorate(yonder_transfer_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,(rows(Is))#{A=>PR}),Plan),Q.
rows(Is)->{C,W}=get(fixture_pg),maps:from_list([{Id,case yonder_pg:execute(C,{get_entity,W,Id}) of {ok,R}->R;not_found->absent end}||Id<-lists:usort(lists:append([ids(I)||I<-Is]))]).
ids(I)->[maps:get(id,I)|lists:append([ids(V)||V<-yonder_item:contents(I)])].
uuid()-><<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).
tx(F)->{C,_}=get(fixture_pg),epgsql:with_transaction(C,fun(_)->F() end,#{ensure_committed=>true,reraise=>true}).
race(Q)->Parent=self(),Pids=[spawn(fun()->{ok,C}=epgsql:connect(yonder_db_config:connection()),Parent!{ready,self()},receive go->R=yonder_pg:execute(C,Q),Parent!{done,R},epgsql:close(C) end end)||_<-[1,2]],
    [receive {ready,Pid}->ok after 5000->error(timeout) end||Pid<-Pids],[Pid!go||Pid<-Pids],
    [receive {done,R}->R after 10000->error(timeout) end||_<-Pids].
live_panel()->
    {ok,Sup}=yonder_sup:start_link(),try
      wait_ready(100),{ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_router,{session_join,self(),user(6)},30000),
      gen_server:cast(yonder_router:player(Id),{stream_ready,Id,self()}),
      {ok,[{civic_state,Text,Rows}]}=gen_server:call(yonder_router:player(Id),{civic,Id,0,0,0,<<>>}),
      true=byte_size(Text)>0,true=length(Rows)>0,
      Wire=yonder_proto:encode({civic_state,Text,Rows}),true=byte_size(Wire)<1048576,
      capture_fixture(Id)
    after unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end.
wait_ready(0)->error(civic_cache_timeout);
wait_ready(N)->case yonder_civic_service:ready() of true->ok;false->receive after 100->wait_ready(N-1) end end.

capture_fixture(LiveId)->
    %% Feed real public replicas into the persisted capture worker. No scheduler,
    %% announcement or attack window is created, and rival kingdoms are irrelevant.
    ok=sys:suspend(yonder_civic_service),
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    Actor=maps:get(id,player(user(1))),Other=maps:get(id,player(user(2))),
    Sid=maps:get(parent,yonder_civic_pg:get(C,W,person,Actor)),
    {ok,Ts}=yonder_civic_pg:page(C,W,2,0),T=hd([R||R<-Ts,maps:get(parent,R)=/=Sid]),Tid=maps:get(id,T),
    X=maps:get(x,T)*1.0,Y=maps:get(y,T)*1.0,Cell=yonder_map:aoi_cell(X,Y),
    Public=yonder_router:public(LiveId),Owner=maps:get(owner,Public),
    Replica=Public#{id=>Actor,x=>X,y=>Y,cell=>Cell},
    application:set_env(yonder,kingdoms,#{founding_ms=>1000,capture_ms=>2000}),
    try
      tx(fun()->
        {ok,_}=epgsql:equery(C,"UPDATE yonder_civic_records SET due_ms=9223372036854775807 WHERE world_id=$1",[W]),
        yonder_civic_pg:save(C,W,T#{guards=>[],guard_due=>Now,repaired=>Now,due=>Now}) end),
      ets:insert(yonder_player_replicas,{Actor,Replica}),ets:insert(yonder_player_cells,{Cell,Actor,Owner}),
      tx(fun()->yonder_civic_pg:work(C,W,1,Now) end),
      #{captor:=Sid,guards:=[],capture_progress:=0}=yonder_civic_pg:get(C,W,tower,Tid),
      ets:insert(yonder_player_replicas,{Other,Replica#{id=>Other}}),ets:insert(yonder_player_cells,{Cell,Other,Owner}),
      tx(fun()->yonder_civic_pg:work(C,W,1,Now+1000) end),
      #{captor:=0,capture_progress:=0}=yonder_civic_pg:get(C,W,tower,Tid),
      ets:delete(yonder_player_replicas,Other),ets:delete_object(yonder_player_cells,{Cell,Other,Owner}),
      R=yonder_civic_pg:get(C,W,tower,Tid),
      tx(fun()->yonder_civic_pg:save(C,W,R#{guards=>[],due=>Now+2000}) end),
      [tx(fun()->yonder_civic_pg:work(C,W,1,Now+N) end)||N<-[2000,3000,4000]],
      #{parent:=Sid,captor:=0}=yonder_civic_pg:get(C,W,tower,Tid),
      io:format("PASS unscheduled capture, contested hold and physical tower transfer~n")
    after
      [begin ets:delete(yonder_player_replicas,A),ets:delete_object(yonder_player_cells,{Cell,A,Owner}) end||A<-[Actor,Other]],
      sys:resume(yonder_civic_service)
    end.

paid_guards(Sid,Market,K)->
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    %% Start from quiet, empty marker; payment is a normal physical transaction.
    S0=yonder_civic_pg:get(C,W,settlement,Sid),
    tx(fun()->yonder_civic_pg:save(C,W,S0#{alarm_until=>0,guards=>[],guard_slots=>#{}}) end),
    ok=success(action(user(1),29,Sid,1,<<>>,{24.0,24.0})),
    Cash0=money(player(user(6))),Market0=maps:get(Market,maps:get(items,world())),
    Treasury0=lists:sum([yonder_civic_actions:coins(I)||I<-yonder_item:contents(Market0),maps:get(fund,I,normal)=:=treasury]),
    {ok,Pay}=plan(user(6),30,Market,1,<<"2">>,{24.0,28.0}),
    Results=race(project(Pay)),1=length([ok||{ok,_,committed}<-Results]),1=length([ok||{ok,_,replayed}<-Results]),
    Cash=money(player(user(6))),true=Cash=:=Cash0-2,
    Market1=maps:get(Market,maps:get(items,world())),
    Treasury1=lists:sum([yonder_civic_actions:coins(I)||I<-yonder_item:contents(Market1),maps:get(fund,I,normal)=:=treasury]),true=Treasury1=:=Treasury0+2,
    S=yonder_civic_pg:get(C,W,settlement,Sid),K=maps:get(guard_kingdom,S),
    #{paid_until:=Until}=yonder_civic:service_slot(S,1,Now),true=Until>=Now+2*86400000,
    {error,_}=action(user(6),30,Market,11,<<"1">>,{24.0,28.0}),
    {error,market_membership_required}=action(user(2),30,Market,1,<<"1">>,{24.0,28.0}),
    tx(fun()->R=yonder_civic_guard_pg:settlement(C,W,S#{guard_due=>Now},Now),yonder_civic_pg:save(C,W,R) end),
    Living=yonder_civic_pg:get(C,W,settlement,Sid),[Guard]=maps:get(guards,Living),
    tx(fun()->R=yonder_civic_guard_pg:settlement(C,W,Living,Until+1),yonder_civic_pg:save(C,W,R) end),
    [Guard]=maps:get(guards,yonder_civic_pg:get(C,W,settlement,Sid)),
    [{Row,_}]=yonder_civic_guard_pg:entities(C,W,[Guard]),tx(fun()->yonder_civic_guard_pg:save_item(C,W,Row,gone) end),
    tx(fun()->R=yonder_civic_guard_pg:settlement(C,W,Living,Until+1000),yonder_civic_pg:save(C,W,R) end),
    []=maps:get(guards,yonder_civic_pg:get(C,W,settlement,Sid)),
    ok=success(action(user(1),29,Sid,0,<<>>,{24.0,24.0})),
    {error,guard_service_disabled}=action(user(6),30,Market,1,<<"1">>,{24.0,28.0}),
    %% Disabling only stops new payments; purchased replacement time still works.
    Disabled=yonder_civic_pg:get(C,W,settlement,Sid),
    tx(fun()->R=yonder_civic_guard_pg:settlement(C,W,Disabled#{guard_due=>Now},Now),yonder_civic_pg:save(C,W,R) end),
    [Replacement]=maps:get(guards,yonder_civic_pg:get(C,W,settlement,Sid)),
    true=Replacement=/=Guard,
    ok=success(action(user(1),29,Sid,1,<<>>,{24.0,24.0})),
    ok=success(action(user(6),30,Market,1,<<"1">>,{24.0,28.0})),
    Renewed=yonder_civic_pg:get(C,W,settlement,Sid),
    tx(fun()->R=yonder_civic_guard_pg:settlement(C,W,Renewed#{guard_due=>Now},Now),yonder_civic_pg:save(C,W,R) end),
    [Replacement]=maps:get(guards,yonder_civic_pg:get(C,W,settlement,Sid)),
    %% A destroyed marker has no replacements; rebuild retains the original claim.
    Current=yonder_civic_pg:get(C,W,settlement,Sid),Marker=maps:get(marker,Current),
    [{MarkerRow,_}]=yonder_civic_guard_pg:entities(C,W,[Marker]),
    tx(fun()->yonder_civic_guard_pg:save_item(C,W,MarkerRow,gone),yonder_civic_pg:sync(C,W,[{delete,Marker}],Now) end),
    ok=success(action(user(1),32,Sid,0,<<>>,{24.0,24.0})),
    Rebuilt=yonder_civic_pg:get(C,W,settlement,Sid),true=maps:get(marker,Rebuilt)=/=Marker,
    24.0=maps:get(x,Rebuilt)*1.0,24.0=maps:get(y,Rebuilt)*1.0,
    [{RebuiltRow,_}]=yonder_civic_guard_pg:entities(C,W,[maps:get(marker,Rebuilt)]),
    tx(fun()->yonder_civic_guard_pg:save_item(C,W,RebuiltRow,gone),yonder_civic_pg:sync(C,W,[{delete,maps:get(marker,Rebuilt)}],Now) end),
    #{active:=false}=yonder_civic_pg:get(C,W,settlement,Sid),
    %% Sponsorship ends immediately when the settlement leaves its kingdom.
    tx(fun()->R=yonder_civic_pg:get(C,W,settlement,Sid),yonder_civic_pg:save(C,W,R#{parent=>0}) end),
    #{guard_service:=false,guard_slots:=Slots,guards:=[]}=yonder_civic_pg:get(C,W,settlement,Sid),0=map_size(Slots),
    #{phase:=returning,retire:=true}=yonder_civic_pg:get(C,W,deployment,Replacement),
    tx(fun()->R=yonder_civic_pg:get(C,W,settlement,Sid),yonder_civic_pg:save(C,W,R#{parent=>K}) end),
    io:format("PASS paid guard slots, physical treasury, replay, membership, expiry, renewal, marker rebuilding and allegiance~n").


protected_tower_decay(Sid)->
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),Day=86400000,
    %% Isolate the aging checks from the later live-world fixture.
    {ok,[],[]}=epgsql:squery(C,"BEGIN"),
    try
        {ok,_}=epgsql:equery(C,"UPDATE yonder_civic_records SET due_ms=9223372036854775807 WHERE world_id=$1",[W]),
        S=yonder_civic_pg:get(C,W,settlement,Sid),
        [T|_]=yonder_civic_pg:children(C,W,tower,Sid),Tid=maps:get(id,T),
        yonder_civic_pg:save(C,W,S#{created=>Now,due=>9223372036854775807}),
        Inside=T#{x=>maps:get(x,S),y=>maps:get(y,S),repaired=>Now,health=>100.0,hostile_damage=>false,
            due=>Now+31*Day,guards=>[],guard_due=>Now+200*Day},
        yonder_civic_pg:save(C,W,Inside),
        ok=yonder_civic_pg:work(C,W,1,Now+31*Day),
        #{active:=true}=yonder_civic_pg:get(C,W,tower,Tid),
        ok=yonder_civic_pg:work(C,W,1,Now+120*Day),
        #{active:=false}=yonder_civic_pg:get(C,W,tower,Tid),
        yonder_civic_pg:save(C,W,Inside#{x=>127,y=>127}),
        ok=yonder_civic_pg:work(C,W,1,Now+31*Day),
        #{active:=false}=yonder_civic_pg:get(C,W,tower,Tid),
        io:format("PASS watchtower claim decay: 120 protected days versus 30 outside~n")
    after epgsql:squery(C,"ROLLBACK") end.
