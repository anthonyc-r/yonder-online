-module(yonder_civic_actions).
-export([plan/7,decorate/2,coins/1,price/1,market_view/1,costs/1,project_complete/1]).
-export([found/8,mint/6,listing/6,buy/6,collect/6,collect_amount/7,repair/4,repair_material_active/1,
         deposit/5,rebuild/5,buy_writ/4,ground/3,credit/5,spend/2]).

plan(W,P,Op,Target,Arg,Text,Now)->
    try
      ensure(yonder_civic_service:ready(),<<"Civic records are loading; please try again shortly">>),
      ensure(maps:get(mine_cell,P,0)=:=0,<<"Use civic facilities on the surface">>),
      Pos={floor(maps:get(x,P)),floor(maps:get(y,P))},
      Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[]},
      {Plan,Assets}=case Op of
        1->found(W,P,Target,Arg,Text,Pos,Now,Base);
        O when O>=2,O=<4->throw(<<"Activate a mallet and use Build on a tile">>);
        13->mint(W,P,Target,Arg,Text,Base);
        14->listing(W,P,Target,Arg,Text,Base);
        15->buy(W,P,Target,Arg,Now,Base);
        O when O=:=16;O=:=17;O=:=18;O=:=25->collect(W,P,O,Target,Arg,Base);
        22->repair(W,P,Target,Base);
        26->deposit(W,P,Target,Arg,Base);
        30->guard_payment(W,P,Target,Arg,Text,Base);
        31->throw(<<"Activate a mallet and use Continue on the structure">>);
        32->rebuild(W,P,Target,Now,Base);
        34->buy_writ(W,P,Target,Base);
        _->{Base,#{}}
      end,
      Next=maps:get(player,Plan),
      {ok,Plan#{civic=>[{command,Op,Target,Arg,Text,Pos,Assets}],
        messages=>[{inventory,Next},{log,<<"Settlement action saved.">>}]}}
    catch throw:E when is_binary(E)->{error,E};throw:E->{error,atom_to_binary(E)};error:_->{error,<<"Invalid civic action or unavailable target">>} end.
ensure(true,_)->ok;ensure(false,E)->throw(E).
site(W,P,Id,Type)->I=maps:get(Id,maps:get(items,W),none),
    ensure(is_map(I) andalso maps:get(type,I)=:=Type,<<"Select the matching nearby facility">>),
    ensure(yonder_context:item_in_reach(W,P,I),<<"Move within reach of the facility">>),
    ensure(project_complete(I),<<"Finish construction before using this facility">>),I.
buy_writ(W,P,Target,Base)->
    Trader=site(W,P,Target,settlement_trader),
    Writ=yonder_item:new(yonder_store_pg:next_item_id(),settlement_writ,50.0),
    After=yonder_player:add_item(spend(P,1),Writ),
    {Base#{player=>After,read_ground=>[{Target,Trader}]},#{trader=>Target}}.
found(W,P,WritId,Side,Name,{X,Y},Now,Base)->
    ensure(is_integer(Side) andalso Side>=10 andalso Side=<128,<<"Choose a claim side from 10 to 128 tiles">>),
    Writ=case yonder_player:item_by_id(P,WritId) of
        {ok,#{type:=settlement_writ}=Found}->Found;
        _->throw(<<"Use a settlement writ from your inventory">>) end,
    ensure(maps:get(settlement,maps:get(civic,Writ,#{}),0)=:=0,<<"This writ already belongs to a settlement">>),
    placement(W,{X,Y}),
    After=spend(P,Side*Side-100),Id=yonder_store_pg:next_item_id(),
    {ok,Bound}=yonder_player:replace_id(After,WritId,Writ#{label=>Name,civic=>#{settlement=>Id}}),
    Marker=(yonder_item:new(Id,settlement_marker,50.0))#{fixed=>true,tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,last_decay_ms=>Now,contents=>[],civic=>#{settlement=>Id}},
    {ground(Base#{player=>Bound},absent,Marker),#{site=>Id,claim_side=>Side,writ=>WritId}}.
placement(W,{X,Y})->
    ensure(yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W))>=0,<<"Choose dry ground">>),
    ensure(lists:all(fun(I)->not maps:get(fixed,I,false) orelse maps:is_key(animal,I) orelse maps:get(type,I)=:=court_docket orelse
      abs(maps:get(tile_x,I, -100)-X)>1 orelse abs(maps:get(tile_y,I, -100)-Y)>1 end,maps:values(maps:get(items,W))),<<"Choose an unoccupied site">>).
ground(Base,Old,New)->Id=maps:get(id,New),Base#{expected_ground=>[{Id,Old}],ground=>[{put,New}],events=>[{spawn,New}]}.
mint(W,P,Target,N,Text,Base)->
    Metal=case Text of <<"copper">>->copper;<<"gold">>->gold;_->silver end,
    Type=case Metal of copper->copper_coin;gold->gold_coin;silver->silver_coin end,
    I=site(W,P,Target,mint),ensure(N>0 andalso N=<10000,<<"Mint between 1 and 10,000 coins">>),
    Silver=[M||M<-maps:get(inventory,P),maps:get(type,M)=:=metal,yonder_item:material(M)=:=Metal],
    Kg=N*yonder_civic:cfg(coin_kg),ensure(lists:sum([yonder_item:weight(M)||M<-Silver])+0.000001>=Kg,<<"Each coin needs 0.01 kg of the selected metal">>),
    {Next,_}=lists:foldl(fun(M,{Acc,Remaining})->Take=min(Remaining,yonder_item:weight(M)),
      {consume_item(Acc,M,Take),max(0.0,Remaining-Take)} end,{P,Kg},Silver),
    Coin=(yonder_item:new(yonder_store_pg:next_item_id(),Type,100.0,N*0.01))#{coins=>N,fund=>normal,beneficiary=>0,kingdom=>0},
    {Base#{player=>yonder_player:add_item(Next,Coin),read_ground=>[{Target,I}]},#{}}.
consume_item(P,_,Kg) when Kg=<0->P;
consume_item(P,I,Kg)->
    Left=yonder_item:weight(I)-Kg,
    case Left<0.000001 of true->{ok,_,Next}=yonder_player:take_id(P,maps:get(id,I)),Next;
      false->{ok,Next}=yonder_player:replace_id(P,maps:get(id,I),I#{weight=>Left}),Next end.
coins(#{type:=silver_coin,coins:=N}) when is_integer(N),N>0->N;coins(_)->0.
coin(N,Owner,Kingdom,Fund)->(yonder_item:new(yonder_store_pg:next_item_id(),silver_coin,100.0,N*yonder_civic:cfg(coin_kg)))#{coins=>N,beneficiary=>Owner,kingdom=>Kingdom,fund=>Fund}.
price(B)->try N=binary_to_integer(B),ensure(N>0 andalso N=<1000000000,<<"Price must be between 1 and 1,000,000,000 coins">>),N catch error:_ ->throw(<<"Enter a whole-number coin price">>) end.
listing(W,P,Target,ItemId,Text,Base)->
    M=site(W,P,Target,market_stall),{ok,I}=yonder_player:item_by_id(P,ItemId),
    ensure(maps:get(type,I)=/=silver_coin andalso not maps:get(fixed,I,false),<<"List movable goods, not coins or structures">>),
    ensure(length(yonder_item:contents(M))<48,<<"This stall is full">>),
    Price=price(Text),{ok,_,After}=yonder_player:take_id(P,ItemId),
    Meta=maps:get(civic,M),Ls=maps:get(listings,Meta),
    Stock=(yonder_item:strip_world(I))#{beneficiary=>maps:get(id,P)},
    New=M#{contents=>[Stock|yonder_item:contents(M)],civic=>Meta#{listings=>Ls#{ItemId=>#{price=>Price,seller=>maps:get(id,P)}}}},
    {ground(Base#{player=>After},M,New),#{}}.
buy(W,P,Target,ItemId,Now,Base)->
    M=site(W,P,Target,market_stall),Meta=maps:get(civic,M),Ls=maps:get(listings,Meta),
    #{price:=Price,seller:=Seller}=maps:get(ItemId,Ls),{ok,I,Rest}=yonder_item:take_content(M,ItemId),
    Row=yonder_civic_service:get(market,Target),S=yonder_civic_service:get(settlement,maps:get(parent,Row)),
    K=case yonder_civic_service:get(kingdom,settlement_kingdom(S)) of none->#{id=>0,leader=>0,tax=>0};Found->Found end,
    Rate=case maps:get(tax_at,K,9223372036854775807)=<Now of true->maps:get(pending_tax,K,maps:get(tax,K));false->maps:get(tax,K) end,
    case Seller=:=maps:get(id,P) of
      true->New=Rest#{civic=>Meta#{listings=>maps:remove(ItemId,Ls)}},
        {ground(Base#{player=>yonder_player:add_item(P,maps:remove(beneficiary,I))},M,New),
          #{revoke_listing=>true,listing_seller=>Seller,tax_rate=>Rate,kingdom=>maps:get(id,K),royal_owner=>maps:get(leader,K)}};
      false->
    {Tax,Rem}=yonder_civic:tax(Price,Rate,maps:get(tax_remainder,Meta,0)),
    {Royal,RR}=case Tax of 0->{0,maps:get(royal_remainder,Meta,0)};_->yonder_civic:tax(Tax,yonder_civic:cfg(royal_percent),maps:get(royal_remainder,Meta,0)) end,
    After=yonder_player:add_item(spend(P,Price),maps:remove(beneficiary,I)),
    Contents0=yonder_item:contents(Rest),
    Contents1=credit(Contents0,Price-Tax,Seller,0,normal),
    Contents2=credit(Contents1,Royal,maps:get(leader,K),maps:get(id,K),royal),
    Contents=credit(Contents2,Tax-Royal,-1,maps:get(id,K),treasury),
    ensure(length(Contents)=<60,<<"Stall proceeds must be collected before further sales">>),
    New=Rest#{contents=>Contents,civic=>Meta#{listings=>maps:remove(ItemId,Ls),tax_remainder=>Rem,royal_remainder=>RR}},
    {ground(Base#{player=>After},M,New),#{tax_rate=>Rate,kingdom=>maps:get(id,K),royal_owner=>maps:get(leader,K)}} end.
settlement_kingdom(none)->0;
settlement_kingdom(S)->maps:get(parent,S,0).
spend(P,N)->
    Is=[I||I<-maps:get(inventory,P),coins(I)>0,maps:get(fund,I,normal)=:=normal],
    ensure(lists:sum([coins(I)||I<-Is])>=N,<<"You do not have enough spendable silver coins">>),
    {After,_}=lists:foldl(fun(I,{Acc,Need})->Take=min(Need,coins(I)),Left=coins(I)-Take,
      Next=case Take of 0->Acc;_->case Left of 0->{ok,_,P1}=yonder_player:take_id(Acc,maps:get(id,I)),P1;
        _->{ok,P1}=yonder_player:replace_id(Acc,maps:get(id,I),I#{coins=>Left,weight=>Left*yonder_civic:cfg(coin_kg)}),P1 end end,
      {Next,Need-Take} end,{P,N},Is),After.
credit(Is,0,_,_,_)->Is;
credit(Is,N,Owner,K,Fund)->
    case [I||I<-Is,coins(I)>0,maps:get(beneficiary,I,0)=:=Owner,maps:get(kingdom,I,0)=:=K,maps:get(fund,I,normal)=:=Fund] of
      [I|_]->Total=coins(I)+N,[case maps:get(id,V)=:=maps:get(id,I) of true->I#{coins=>Total,weight=>Total*yonder_civic:cfg(coin_kg)};false->V end||V<-Is];
      []->[coin(N,Owner,K,Fund)|Is] end.
collect(W,P,Op,Target,Recipient,Base)->
    M=site(W,P,Target,market_stall),Id=maps:get(id,P),
    MR=yonder_civic_service:get(market,Target),Settlement=yonder_civic_service:get(settlement,maps:get(parent,MR)),K=settlement_kingdom(Settlement),
    {Take,Keep}=lists:partition(fun(I)->case Op of
      16->coins(I)>0 andalso maps:get(beneficiary,I,0)=:=Id andalso maps:get(fund,I,normal)=:=normal;
      25->coins(I)>0 andalso maps:get(beneficiary,I,0)=:=Id andalso maps:get(fund,I,normal)=:=royal;
      _->coins(I)>0 andalso maps:get(fund,I,normal)=:=treasury andalso maps:get(kingdom,I,0)=:=K end end,yonder_item:contents(M)),
    ensure(Take=/=[],<<"No eligible proceeds to collect">>),
    {After,NewContents}=case Op of
      18->S=yonder_civic_service:get(settlement,Recipient),ensure(is_map(S),<<"Select a recipient settlement">>),
        Leader=maps:get(leader,S),{P,lists:foldl(fun(I,Acc)->credit(Acc,coins(I),Leader,0,normal) end,Keep,Take)};
      _->{lists:foldl(fun(I,Acc)->yonder_player:add_item(Acc,I#{beneficiary=>case Op of 17-> -1;_->0 end,fund=>case Op of 17->treasury;_->normal end}) end,P,Take),Keep} end,
    {ground(Base#{player=>After},M,M#{contents=>NewContents}),#{recipient=>Recipient,kingdom=>K}}.
%% Grants remain physical parcels at the selected market. A partial grant must
%% leave the unallocated treasury there rather than withdrawing the whole fund.
collect_amount(W,P,18,Target,Recipient,Amount,Base) when is_integer(Amount),Amount>=0->
    case Amount of 0->collect(W,P,18,Target,Recipient,Base);_->
      M=site(W,P,Target,market_stall),MR=yonder_civic_service:get(market,Target),
      Settlement=yonder_civic_service:get(settlement,maps:get(parent,MR)),K=settlement_kingdom(Settlement),
      S=yonder_civic_service:get(settlement,Recipient),ensure(is_map(S),<<"Select a recipient settlement">>),
      ensure(K>0 andalso maps:get(parent,S,0)=:=K,<<"Choose a settlement in this market's kingdom">>),
      {Eligible,Other}=lists:partition(fun(I)->coins(I)>0 andalso maps:get(fund,I,normal)=:=treasury andalso maps:get(kingdom,I,0)=:=K end,yonder_item:contents(M)),
      Total=lists:sum([coins(I)||I<-Eligible]),ensure(Total>=Amount,<<"This market does not hold enough treasury coins">>),
      Remaining=credit(Other,Total-Amount,-1,K,treasury),
      Cs=credit(Remaining,Amount,maps:get(leader,S),0,normal),
      ensure(length(Cs)=<60,<<"Collect market proceeds before allocating this grant">>),
      {ground(Base,M,M#{contents=>Cs}),#{recipient=>Recipient,kingdom=>K,grant_amount=>Amount}}
    end.
deposit(W,P,Target,ItemId,Base)->
    M=site(W,P,Target,market_stall),{ok,I}=yonder_player:item_by_id(P,ItemId),
    ensure(coins(I)>0 andalso maps:get(fund,I,normal)=:=treasury,<<"Select a transported treasury coin parcel">>),
    {ok,_,After}=yonder_player:take_id(P,ItemId),K=maps:get(kingdom,I),
    Cs=credit(yonder_item:contents(M),coins(I),-1,K,treasury),
    ensure(length(Cs)=<60,<<"This stall is full">>),
    {ground(Base#{player=>After},M,M#{contents=>Cs}),#{kingdom=>K}}.
repair(W,P,Target,Base)->
    I=near_structure(W,P,Target),ensure(project_complete(I),<<"Complete this construction first">>),
    ensure(yonder_item:damage(I)>0,<<"This structure does not need repairs">>),
    ensure(repair_material_active(P),<<"Activate brick to repair this structure">>),
    After=yonder_expansion:consume_type(yonder_expansion:consume_type(P,brick,20.0),mortar,2.0),
    {ground(Base#{player=>After},I,I#{damage=>0}),#{}}.
repair_material_active(P)->case yonder_player:selected_item(P) of
    {ok,#{type:=brick}=I}->yonder_item:damage(I)<100 andalso yonder_item:weight(I)>0;
    _->false
end.

costs(settlement_marker)->[{brick,200.0},{mortar,20.0}];
costs(watchtower)->[{brick,2000.0},{mortar,200.0},{plank,100.0}];
costs(market_stall)->[{plank,30.0},{large_nail,0.5}];
costs(mint)->[{brick,200.0},{mortar,20.0},{metal,20.0}].
project_complete(I)->maps:get(complete,maps:get(project,maps:get(civic,I,#{}),#{}),true).
near_structure(W,P,Id)->
    I=maps:get(Id,maps:get(items,W),none),
    ensure(is_map(I) andalso lists:member(maps:get(type,I),[settlement_marker,watchtower,market_stall,mint]),<<"Select a civic structure">>),
    ensure(yonder_context:item_in_reach(W,P,I),<<"Move within reach of the structure">>),I.
guard_payment(W,P,Market,Slot,Text,Base)->
    M=site(W,P,Market,market_stall),Days=price(Text),
    ensure(Slot>=1 andalso Slot=<10 andalso Days=<30,<<"Choose a guard slot from 1 to 10 and between 1 and 30 days">>),
    MR=yonder_civic_service:get(market,Market),S=yonder_civic_service:get(settlement,maps:get(parent,MR)),
    K=maps:get(parent,S),Rate=yonder_civic:cfg(guard_price),
    Cs=credit(yonder_item:contents(M),Days*Rate,-1,K,treasury),
    ensure(length(Cs)=<60,<<"Collect market proceeds before adding more coins">>),
    {ground(Base#{player=>spend(P,Days*Rate)},M,M#{contents=>Cs}),#{kingdom=>K,rate=>Rate,days=>Days}}.
rebuild(W,P,Id,Now,Base)->
    S=yonder_civic_service:get(settlement,Id),ensure(is_map(S),<<"Select your settlement">>),
    X=maps:get(x,S),Y=maps:get(y,S),
    ensure(yonder_map:in_range({maps:get(x,P),maps:get(y,P)},{X,Y},2),<<"Move to the original settlement marker site">>),
    ensure(not maps:is_key(maps:get(marker,S,Id),maps:get(items,W)),<<"The marker still exists">>),
    {ok,Tool}=yonder_player:selected_item(P),ensure(lists:member(maps:get(type,Tool),[mallet,metal_hammer]),<<"Activate a mallet or metal hammer">>),
    ensure(lists:all(fun(I)->not maps:get(fixed,I,false) orelse maps:is_key(animal,I) orelse maps:get(type,I)=:=court_docket orelse abs(maps:get(tile_x,I,-100)-X)>1 orelse abs(maps:get(tile_y,I,-100)-Y)>1 end,maps:values(maps:get(items,W))),<<"Clear the original marker site">>),
    After=lists:foldl(fun({T,Kg},Acc)->yonder_expansion:consume_type(Acc,T,Kg) end,P,costs(settlement_marker)),
    NewId=yonder_store_pg:next_item_id(),
    I=(yonder_item:new(NewId,settlement_marker,50.0))#{fixed=>true,tile_x=>floor(X),tile_y=>floor(Y),ox=>0.5,oy=>0.5,last_decay_ms=>Now,contents=>[],civic=>#{settlement=>Id}},
    {ground(Base#{player=>After},absent,I),#{site=>NewId}}.
market_view(I)->
    Ls=maps:get(listings,maps:get(civic,I,#{}),#{}),
    iolist_to_binary([io_lib:format("~s — ~B coins (item ~B)\n",[yonder_item:display_name(Item),maps:get(price,L),Id])
      ||{Id,L}<-maps:to_list(Ls),{ok,Item}<-[yonder_item:content_by_id(I,Id)]]).

decorate({ok,{mutate,W,A,Op,G,H,Locks,Changes,Receipt}},Plan)->
    Effects=effects(Plan),
    Extra=case Effects of []->[];_->[{civic,Effects}] end,
    Q={mutate,W,A,Op,G,H,Locks,Changes++Extra,Receipt},
    case yonder_pg:valid_request(Q) andalso erlang:external_size(Q)=<131072 of true->{ok,Q};false->{error,operation_budget} end;
decorate(Error,_)->Error.
effects(Plan)->
    Explicit=maps:get(civic,Plan,[]),
    %% Successful economic participation, not login/movement, establishes activity.
    Active=case meaningful(maps:get(player,Plan,#{}))=/=meaningful(maps:get(before,Plan,#{})) orelse maps:get(ground,Plan,[])=/=[] orelse maps:get(terrain,Plan,[])=/=[] of true->[{activity}];false->[] end,
    Take=lists:append([case Move of
      {move,Id,ground,player}->theft_effect(Plan,Id);
      {move,Id,{container,_},player}->theft_effect(Plan,Id);
      _->[] end || Move<-maps:get(moves,Plan,[maps:get(move,Plan,none)])]),
    Explicit++Active++Take.
theft_effect(Plan,Id)->
    Roots=[I||{_,I}<-maps:get(expected_ground,Plan,[]),is_map(I)],
    case [{Root,Item}||Root<-Roots,Item<-flatten(Root,0),maps:get(id,Item)=:=Id] of
      [{Root,I}|_]->[{take,Id,{maps:get(tile_x,Root),maps:get(tile_y,Root)},maps:get(beneficiary,I,0)}];
      []->[] end.
flatten(I,Parent)->Owner=maps:get(beneficiary,I,Parent),[I#{beneficiary=>Owner}|lists:append([flatten(C,Owner)||C<-yonder_lock:children(I)])].

meaningful(P)->maps:with([inventory,skills,equipment],P).
