-module(yonder_civic_context).
-export([actions/3,plan/8,view/4,duration/2,label/1]).

%% Context IDs describe a physical interaction. Civic command IDs describe its
%% legal effect; the transaction rechecks the captured anchor and authority.
actions(W,P,T)->
    try
        surface(P),
        options(W,P,T)
    catch _:_ -> [] end.

options(W,P,{tile,X,Y}=T)->
    tile(W,P,X,Y),
    Found=case selected(P) of #{type:=settlement_writ}=I->case bound(I) of 0->[{2201,<<"Found settlement">>}];_->[] end;_->[] end,
    Rebuild=case hammer(P) andalso original_site(P,X,Y)=/=none of true->[{2232,<<"Rebuild settlement token">>}];false->[] end,
    case T of {tile,_,_}->Found++Rebuild end;
options(_W,P,{player,Id})->
    ensure(Id=:=maps:get(id,P),<<"Use your own character">>),[{2200,<<"Read civic standing">>}]++personal(P);
options(_W,P,{inv,Id})->
    I=inventory(P,Id),
    case maps:get(type,I) of settlement_writ->[{2200,<<"Read charter">>}]++case bound(I)>0 andalso bound(I)=:=sid(P) of true->personal(P);false->[] end;_->[] end;
options(W,P,{item,Id})->
    I=near(W,P,Id),
    Repair=case lists:member(maps:get(type,I),[settlement_marker,watchtower,market_stall,mint]) andalso yonder_civic_actions:repair_material_active(P) andalso yonder_item:damage(I)>0 andalso yonder_civic_actions:project_complete(I) of true->[{2222,<<"Repair">>}];false->[] end,
    Repair++case maps:get(type,I) of
      settlement_marker->token_options(P,I);
      market_stall->case yonder_civic_actions:project_complete(I) of false->[];true->market_options(P,I) end;
      mint->case maps:get(type,selected(P),none)=:=metal andalso yonder_civic_actions:project_complete(I) of true->[{2213,<<"Mint coins">>}];false->[] end;
      watchtower->case record(refuge,Id) of none->[];F->post_options(P,I,F) end;
      _->[] end;
options(_,_,_)->[].

personal(P)->
    Leave=case sid(P)>0 of true->[{2207,<<"Leave settlement">>}];false->[] end,
    Leave++case yonder_civic:outlaw(person(P)) of true->[];false->[{2208,<<"Declare yourself outlaw">>}] end.
token_options(P,I)->
    S=token_record(I),Id=maps:get(id,S),Own=Id=:=sid(P),Leader=Own andalso maps:get(leader,S)=:=maps:get(id,P),
    Membership=case sid(P) of 0->[{2205,<<"Request membership">>}];_->[] end,
    LeaderOps=case Leader of false->[];true->[{2235,<<"Applications">>},{2238,<<"Declare settlement outlaw">>}]++
      case maps:get(parent,S,0)>0 of true->[{2210,<<"Lodge departure notice">>},{case maps:get(guard_service,S,false) of true->2240;false->2229 end,case maps:get(guard_service,S,false) of true-><<"Stop guard recruitment">>;false-><<"Enable guard recruitment">> end}];false->[] end end,
    Guard=case Own andalso cash_selected(P) andalso maps:get(guard_service,S,false) of true->[{2230,<<"Fund guard replacements">>}];false->[] end,
    Post=case Leader andalso bound(selected(P))=:=Id of true->[{2233,<<"Designate guard post">>}];false->[] end,
    K=record(kingdom,maps:get(parent,S,0)),
    CapitalOps=case is_map(K) andalso maps:get(capital,K,0)=:=Id of false->[];true->
      Affiliate=case leader(P) andalso bound(selected(P))=:=sid(P) andalso sid(P)=/=Id of true->[{2209,<<"Join this kingdom">>}];false->[] end,
      Royal=case maps:get(leader,K,0)=:=maps:get(id,P) of false->[];true->
        [{2211,<<"Proclaim sales tax">>},{2212,<<"Rename kingdom">>}]++
        case maps:get(type,selected(P),none) of
          fountain_pen->[{2227,<<"Write announcement">>}];
          paper->case maps:is_key(document,selected(P)) of true->[{2227,<<"Post announcement">>}];false->[] end;
          banner->[{2228,<<"Install banner">>}];_->[] end end,
      Affiliate++Royal end,
    [{2200,<<"Read charter">>}]++Membership++LeaderOps++Guard++Post++CapitalOps++treasury_options(P,I,S).
market_options(P,I)->
    Selected=selected(P),Type=maps:get(type,Selected,none),M=record(market,maps:get(id,I)),
    Offer=case Type=/=none andalso Type=/=hand andalso not yonder_documents:coin_type(Type) andalso not maps:get(fixed,Selected,false) of true->[{2214,<<"Offer for sale">>}];false->[] end,
    Deposit=case cash_selected(P) andalso maps:get(fund,Selected,normal)=:=treasury of true->[{2226,<<"Deposit treasury parcel">>}];false->[] end,
    K=case M of none->none;_->kingdom_for(maps:get(parent,M,0)) end,
    Royal=case K of #{leader:=LeaderId} when LeaderId=:=map_get(id,P)->[{2217,<<"Collect treasury">>},{2218,<<"Allocate grant">>}];_->[] end,
    [{2236,<<"Browse goods">>},{2216,<<"Collect proceeds">>},{2225,<<"Collect royal income">>}]++Offer++Deposit++Royal.
post_options(P,I,F)->
    Own=maps:get(parent,F,0)=:=sid(P) andalso sid(P)>0,
    Designate=case Own andalso leader(P) andalso bound(selected(P))=:=sid(P) of true->[{2233,<<"Designate guard post">>}];false->[] end,
    S=record(settlement,sid(P)),Post=case S of none->0;_->maps:get(id,maps:get(guard_post,S,#{}),0) end,
    Fund=case Own andalso Post=:=maps:get(id,F) andalso maps:get(guard_service,S,false) andalso cash_selected(P) of true->[{2230,<<"Fund guard replacements">>}];false->[] end,
    Recruitment=case Own andalso leader(P) andalso Post=:=maps:get(id,F) andalso maps:get(parent,S,0)>0 of
      true->A=case maps:get(guard_service,S,false) of true->2240;false->2229 end,[{A,label(A)}];false->[] end,
    Designate++Fund++Recruitment++case record(settlement,maps:get(parent,F,0)) of none->[];Owner->treasury_options(P,I,Owner) end.
treasury_options(P,I,S)->
    K=record(kingdom,maps:get(parent,S,0)),
    Available=lists:any(fun(C)->yonder_civic_actions:coins(C)>0 andalso maps:get(fund,C,normal)=:=treasury andalso maps:get(kingdom,C,0)=:=maps:get(parent,S,0) end,yonder_item:contents(I)),
    case is_map(K) andalso maps:get(leader,K,0)=:=maps:get(id,P) andalso Available of true->[{2217,<<"Collect treasury">>}];false->[] end.

duration(A,P)->
    Base=case A of 2213->5000;2222->10000;2232->30000;2227->5000;2228->3000;_->0 end,
    round(Base*yonder_condition:stamina_duration_scale(P)).

label(2200)-><<"Read charter">>;label(2201)-><<"Found settlement">>;
label(2205)-><<"Request membership">>;label(2206)-><<"Accept applicant">>;
label(2207)-><<"Leave settlement">>;label(2208)-><<"Declare yourself outlaw">>;
label(2209)-><<"Join kingdom">>;label(2210)-><<"Lodge departure notice">>;
label(2211)-><<"Proclaim sales tax">>;label(2212)-><<"Rename kingdom">>;
label(2213)-><<"Mint coins">>;label(2214)-><<"Offer for sale">>;
label(2215)-><<"Buy goods">>;label(2216)-><<"Collect proceeds">>;
label(2217)-><<"Collect treasury">>;label(2218)-><<"Allocate grant">>;
label(2219)-><<"Hold court">>;label(2220)-><<"Sign proceeding">>;
label(2222)-><<"Repair">>;label(2225)-><<"Collect royal income">>;
label(2226)-><<"Deposit treasury parcel">>;label(2227)-><<"Post announcement">>;
label(2228)-><<"Install banner">>;label(2229)-><<"Enable guard recruitment">>;
label(2230)-><<"Fund guard replacements">>;label(2232)-><<"Rebuild settlement token">>;
label(2233)-><<"Designate guard post">>;label(2234)-><<"Buy settlement writ">>;
label(2235)-><<"Applications">>;label(2236)-><<"Browse goods">>;
label(2237)-><<"Read docket">>;label(2238)-><<"Declare settlement outlaw">>;
label(2239)-><<"Oppose proceeding">>;label(2240)-><<"Stop guard recruitment">>;
label(_)-><<"Civic action">>.

plan(W,P,A,T,Arg,Aux,Text,Now)->
    try
      ensure(yonder_civic_service:ready(),<<"Civic records are loading; please try again shortly">>),surface(P),
      ensure(is_integer(Arg) andalso is_integer(Aux) andalso is_binary(Text),<<"Invalid civic parameters">>),
      Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[]},
      {Op,Target,Value,Body,Pos,Anchor,Planned,Assets}=operation(W,P,A,T,Arg,Aux,Text,Now,Base),
      Next=maps:get(player,Planned),Tool=maps:get(id,selected(P),0),
      Metadata=Assets#{anchor=>Anchor,context_action=>A,context_tool=>Tool},
      Reads=case T of {item,Id}->I=maps:get(Id,maps:get(items,W)),lists:keystore(Id,1,maps:get(read_ground,Planned,[]),{Id,I});_->maps:get(read_ground,Planned,[]) end,
      {ok,Planned#{read_ground=>Reads,civic=>[{command,Op,Target,Value,Body,Pos,Metadata}],
        messages=>[{inventory,Next},{log,<<"Settlement action saved.">>}]}}
    catch throw:{expansion,E}->{error,E};throw:E when is_binary(E)->{error,E};error:_->{error,<<"Invalid civic action or unavailable target">>} end.

operation(W,P,2201,{tile,X,Y},Side,_,Name,Now,B)->
    tile(W,P,X,Y),I=need_selected(P,settlement_writ,<<"Activate an unbound settlement writ">>),
    ensure(bound(I)=:=0,<<"This writ already belongs to a settlement">>),ensure(sid(P)=:=0,<<"Leave your current settlement before founding another">>),
    valid_name(Name),{Plan,Assets}=yonder_civic_actions:found(W,P,maps:get(id,I),Side,Name,{X,Y},Now,B),
    {1,maps:get(id,I),Side,Name,{X,Y},#{kind=>tile,id=>0,x=>X,y=>Y},Plan,Assets};
operation(W,P,2229,T,Arg,_,_,_,B)->
    I=item_target(W,P,T),{S,Anchor}=guard_site(P,I),own_leader(P,S),
    ensure(Arg=:=0 orelse Arg=:=1,<<"Choose whether guard recruitment is enabled">>),
    result(29,maps:get(id,S),Arg,<<>>,I,Anchor,B,#{});
operation(W,P,A,T,Arg,_Aux,Text,_Now,B) when A=:=2205;A=:=2206;A=:=2210;A=:=2238->
    I=target(W,P,T,settlement_marker),S=token_record(I),Id=maps:get(id,S),
    {Op,Dest,Value}=case A of
      2205->ensure(sid(P)=:=0,<<"You already belong to a settlement">>),{5,Id,0};
      2206->own_leader(P,S),Q=required(person,Arg,<<"This application is no longer available">>),
        ensure(maps:get(parent,Q,0)=:=0 andalso lists:member(Id,maps:get(applications,Q,[])),<<"This person has not applied to this settlement">>),{6,Arg,0};
      2210->own_leader(P,S),ensure(maps:get(parent,S,0)>0,<<"Your settlement does not belong to a kingdom">>),{10,Id,0};
      2238->own_leader(P,S),{8,Id,1}
    end,
    result(Op,Dest,Value,Text,I,token_anchor(I,S),B,#{});
operation(_W,P,A,T,_,_,_,_,B) when A=:=2207;A=:=2208->
    Anchor=personal_target(P,T),
    case A of 2207->S=required(settlement,sid(P),<<"You do not belong to a settlement">>),
      ensure(maps:get(leader,S)=/=maps:get(id,P),<<"Appoint a successor before leaving your settlement">>);_->ok end,
    {A-2200,maps:get(id,P),0,<<>>,{floor(maps:get(x,P)),floor(maps:get(y,P))},Anchor,B,#{}};
operation(W,P,2209,T,_,_,_,_,B)->
    I=target(W,P,T,settlement_marker),{S,K}=capital(I),Own=own_settlement(P),own_leader(P,Own),
    require_writ(P,maps:get(id,Own)),
    ensure(maps:get(parent,Own,0)=:=0 andalso not yonder_civic:outlaw(Own),<<"Only an independent lawful settlement may affiliate">>),
    result(9,maps:get(id,K),0,<<>>,I,token_anchor(I,S),B,#{presented_settlement=>maps:get(id,Own)});
operation(W,P,A,T,Arg,_,Text,_,B) when A=:=2211;A=:=2212;A=:=2227;A=:=2228->
    I=target(W,P,T,settlement_marker),{S,K}=capital(I),king(P,K),
    {Value,Body,Plan,Assets}=case A of
      2211->ensure(Arg>=0 andalso Arg=<yonder_civic:cfg(max_tax),<<"Sales tax must be between 0 and the kingdom tax limit">>),{Arg,<<>>,B,#{}};
      2212->valid_name(Text),{0,Text,B,#{}};
      2227->announcement(P,Text,B);
      2228->install_banner(P,I,B)
    end,
    result(A-2200,maps:get(id,K),Value,Body,I,token_anchor(I,S),Plan,Assets);
operation(W,P,2213,T,N,_,_,_,B)->
    I=target(W,P,T,mint),Metal=need_selected(P,metal,<<"Activate copper, silver or gold metal">>),
    Material=yonder_item:material(Metal),ensure(lists:member(Material,[copper,silver,gold]),<<"Activate copper, silver or gold metal">>),
    facility_member(P,required(mint,maps:get(id,I),<<"The mint records are unavailable">>)),
    {Plan,Assets}=yonder_civic_actions:mint(W,P,maps:get(id,I),N,atom_to_binary(Material),B),
    result(13,maps:get(id,I),N,atom_to_binary(Material),I,facility_anchor(I,mint),Plan,Assets);
operation(W,P,2214,T,_,_,Text,_,B)->
    I=target(W,P,T,market_stall),Goods=selected(P),
    ensure(maps:get(id,Goods,0)>0 andalso not yonder_documents:coin_type(maps:get(type,Goods)),<<"Activate the goods to offer for sale">>),
    facility_member(P,required(market,maps:get(id,I),<<"The market records are unavailable">>)),
    {Plan,Assets}=yonder_civic_actions:listing(W,P,maps:get(id,I),maps:get(id,Goods),Text,B),
    result(14,maps:get(id,I),maps:get(id,Goods),Text,I,facility_anchor(I,market),Plan,Assets);
operation(W,P,2215,T,Listing,_,_,Now,B)->
    I=target(W,P,T,market_stall),Ls=maps:get(listings,maps:get(civic,I,#{}),#{}),
    ensure(maps:is_key(Listing,Ls),<<"This listing is no longer available at this stall">>),
    {Plan,Assets}=yonder_civic_actions:buy(W,P,maps:get(id,I),Listing,Now,B),
    result(15,maps:get(id,I),Listing,<<>>,I,facility_anchor(I,market),Plan,Assets);
operation(W,P,2217,{item,Id}=T,_,_,_,_,B) when is_integer(Id)->
    I=item_target(W,P,T),
    case maps:get(type,I) of
      market_stall->K=required_kingdom_for_facility(I),king(P,K),
        {Plan,Assets}=yonder_civic_actions:collect(W,P,17,Id,0,B),
        result(17,Id,0,<<>>,I,facility_anchor(I,market),Plan,Assets);
      _->{S,Anchor}=treasury_site(I),K=required(kingdom,maps:get(parent,S,0),<<"This post has no kingdom treasury">>),king(P,K),Kid=maps:get(id,K),
        {Coins,Keep}=lists:partition(fun(C)->yonder_civic_actions:coins(C)>0 andalso maps:get(fund,C,normal)=:=treasury andalso maps:get(kingdom,C,0)=:=Kid end,yonder_item:contents(I)),
        ensure(Coins=/=[],<<"No treasury coins remain at this post">>),
        After=lists:foldl(fun(C,Acc)->yonder_player:add_item(Acc,C) end,P,Coins),Plan=yonder_civic_actions:ground(B#{player=>After},I,I#{contents=>Keep}),
        result(17,Id,0,<<>>,I,Anchor,Plan,#{guard_treasury=>true,settlement=>maps:get(id,S),kingdom=>Kid})
    end;
operation(W,P,A,T,Arg,Aux,_,_,B) when A=:=2216;A=:=2217;A=:=2218;A=:=2225->
    I=target(W,P,T,market_stall),
    case A of X when X=:=2217;X=:=2218->K=required_kingdom_for_facility(I),king(P,K);_->ok end,
    {Plan,Assets}=case A of 2218->yonder_civic_actions:collect_amount(W,P,18,maps:get(id,I),Arg,Aux,B);_->yonder_civic_actions:collect(W,P,A-2200,maps:get(id,I),Arg,B) end,
    result(A-2200,maps:get(id,I),Arg,<<>>,I,facility_anchor(I,market),Plan,Assets);
operation(W,P,2226,T,_,_,_,_,B)->
    I=target(W,P,T,market_stall),Coins=need_selected(P,silver_coin,<<"Activate a transported treasury coin parcel">>),
    {Plan,Assets}=yonder_civic_actions:deposit(W,P,maps:get(id,I),maps:get(id,Coins),B),
    result(26,maps:get(id,I),maps:get(id,Coins),<<>>,I,facility_anchor(I,market),Plan,Assets);
operation(W,P,2222,{item,Id},_,_,_,_,B)->
    I=near(W,P,Id),
    ensure(can_repair(P,I),<<"Repair a structure owned by you or your settlement">>),
    {Plan,Assets}=yonder_civic_actions:repair(W,P,Id,B),
    result(22,Id,0,<<>>,I,structure_anchor(I),Plan,Assets);
operation(W,P,2230,T,Slot,Days,_,_,B)->
    I=item_target(W,P,T),{S,Anchor}=guard_site(P,I),
    ensure(yonder_civic_actions:project_complete(I) andalso yonder_item:damage(I)<100,<<"Complete or rebuild the guard post before funding replacements">>),
    ensure(cash_selected(P),<<"Activate silver coins to fund guard replacements">>),
    ensure(maps:get(fund,selected(P),normal)=:=normal,<<"Use spendable silver coins">>),
    ensure(Slot>=1 andalso Slot=<10 andalso Days>=1 andalso Days=<30,<<"Choose a guard slot from 1 to 10 and between 1 and 30 days">>),
    ensure(maps:get(guard_service,S,false),<<"Guard replacement recruitment is disabled">>),
    K=maps:get(parent,S,0),ensure(K>0,<<"Guard service requires kingdom membership">>),Rate=yonder_civic:cfg(guard_price),
    Cs=yonder_civic_actions:credit(yonder_item:contents(I),Days*Rate,-1,K,treasury),
    ensure(length(Cs)=<60,<<"Collect funds before adding more coins to this guard post">>),
    Paid=I#{contents=>Cs,civic=>(maps:get(civic,I,#{}))#{guard_treasury=>true}},
    Plan=yonder_civic_actions:ground(B#{player=>yonder_civic_actions:spend(P,Days*Rate)},I,Paid),
    result(30,maps:get(id,I),Slot,integer_to_binary(Days),I,Anchor,Plan,#{settlement=>maps:get(id,S),kingdom=>K,rate=>Rate,days=>Days});
operation(W,P,2232,{tile,X,Y},_,_,_,Now,B)->
    tile(W,P,X,Y),ensure(hammer(P),<<"Activate a mallet or metal hammer">>),
    S=original_site(P,X,Y),ensure(is_map(S),<<"Rebuild at the original settlement token site">>),Id=maps:get(id,S),
    {Plan0,Assets}=yonder_civic_actions:rebuild(W,P,Id,Now,B),Plan=wear(Plan0,P),
    {32,Id,0,<<>>,{X,Y},#{kind=>tile,id=>0,x=>X,y=>Y,settlement=>Id},Plan,Assets};
operation(W,P,2233,T,_,_,_,_,B)->
    I=item_target(W,P,T),S=own_settlement(P),own_leader(P,S),Sid=maps:get(id,S),require_writ(P,Sid),
    {Dest,Anchor}=case maps:get(type,I) of
      settlement_marker->TargetS=token_record(I),ensure(maps:get(id,TargetS)=:=Sid,<<"Use your own settlement token">>),{0,token_anchor(I,S)};
      watchtower->F=required(refuge,maps:get(id,I),<<"Designate the central refuge fort as a guard post">>),ensure(maps:get(parent,F,0)=:=Sid,<<"Your settlement must control this refuge">>),{maps:get(id,F),refuge_anchor(I,F)};
      _->throw(<<"Designate your settlement token or a controlled refuge fort">>) end,
    result(33,Dest,0,<<>>,I,Anchor,B,#{settlement=>Sid});
operation(W,P,2234,T,_,_,_,_,B)->
    I=target(W,P,T,settlement_trader),{Plan,Assets}=yonder_civic_actions:buy_writ(W,P,maps:get(id,I),B),
    result(34,maps:get(id,I),0,<<>>,I,(base_anchor(I))#{kind=>facility,record_kind=>trader},Plan,Assets);
operation(_,_,_,_,_,_,_,_,_)->throw(<<"Use this civic action on its matching object">>).

result(Op,Dest,Value,Text,I,Anchor,Plan,Assets)->
    {Op,Dest,Value,Text,{maps:get(tile_x,I),maps:get(tile_y,I)},Anchor,Plan,Assets}.
surface(P)->ensure(maps:get(mine_cell,P,0)=:=0,<<"Use civic facilities on the surface">>).
ensure(true,_)->ok;ensure(false,E)->throw(E).
record(K,Id)->yonder_civic_service:get(K,Id).
required(K,Id,Error)->R=record(K,Id),ensure(is_map(R),Error),R.
person(P)->case record(person,maps:get(id,P)) of none->yonder_civic:person(maps:get(id,P),0);R->R end.
sid(P)->maps:get(parent,person(P),0).
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{id=>0,type=>hand} end.
need_selected(P,Type,E)->I=selected(P),ensure(maps:get(type,I)=:=Type,E),ensure(yonder_item:damage(I)<100,<<"The activated item is broken">>),I.
bound(#{type:=settlement_writ}=I)->maps:get(settlement,maps:get(civic,I,#{}),0);bound(_)->0.
require_writ(P,Sid)->I=need_selected(P,settlement_writ,<<"Activate your settlement's bound writ">>),ensure(bound(I)=:=Sid andalso Sid>0,<<"Activate your settlement's bound writ">>).
hammer(P)->I=selected(P),lists:member(maps:get(type,I),[mallet,metal_hammer]) andalso yonder_item:damage(I)<100.
cash_selected(P)->yonder_civic_actions:coins(selected(P))>0.
inventory(P,Id)->case yonder_player:item_by_id(P,Id) of {ok,I}->I;_->throw(<<"Carry this item in your inventory">>) end.
near(W,P,Id)->
    I=maps:get(Id,maps:get(items,W,#{}),none),ensure(is_map(I),<<"This object is no longer here">>),
    ensure(yonder_context:item_in_reach(W,P,I),<<"Move within reach of this object">>),I.
item_target(W,P,{item,Id})->near(W,P,Id);item_target(_,_,_)->throw(<<"Use the placed world object">>).
target(W,P,T,Type)->I=item_target(W,P,T),ensure(maps:get(type,I)=:=Type,<<"Use the matching placed civic facility">>),
    ensure(yonder_civic_actions:project_complete(I),<<"Finish construction before using this facility">>),
    ensure(yonder_item:damage(I)<100,<<"Repair this facility before using it">>),I.
tile(W,P,X,Y)->ensure(is_integer(X) andalso is_integer(Y) andalso X>=0 andalso Y>=0 andalso X<maps:get(width,W) andalso Y<maps:get(height,W),<<"Choose a tile inside the world">>),
    ensure(yonder_map:tile_reach(maps:get(x,P),maps:get(y,P),X,Y,maps:get(width,W),maps:get(height,W)),<<"Move within reach of this tile">>).
token_record(I)->S=required(settlement,maps:get(settlement,maps:get(civic,I,#{}),maps:get(id,I)),<<"This settlement's records are unavailable">>),
    ensure(maps:get(marker,S,maps:get(id,S))=:=maps:get(id,I),<<"Use the current settlement token">>),
    ensure(not maps:get(dissolved,S,false),<<"This settlement has dissolved">>),S.
own_settlement(P)->required(settlement,sid(P),<<"You do not belong to a settlement">>).
own_leader(P,S)->ensure(maps:get(id,S)=:=sid(P) andalso maps:get(leader,S)=:=maps:get(id,P),<<"Only this settlement's leader may do that">>).
leader(P)->case record(settlement,sid(P)) of #{leader:=Id}->Id=:=maps:get(id,P);_->false end.
kingdom_for(Sid)->case record(settlement,Sid) of none->none;S->record(kingdom,maps:get(parent,S,0)) end.
capital(I)->S=token_record(I),K=required(kingdom,maps:get(parent,S,0),<<"This settlement is not a kingdom capital">>),
    ensure(maps:get(capital,K,0)=:=maps:get(id,S) andalso not maps:get(dissolved,K,false),<<"Use the current kingdom capital token">>),{S,K}.
king(P,K)->ensure(maps:get(leader,K,0)=:=maps:get(id,P) andalso not maps:get(dissolved,K,false),<<"Only this kingdom's leader may do that">>),
    ensure(not yonder_civic:outlaw(person(P)) andalso not yonder_civic:outlaw(own_settlement(P)),<<"A lawful kingdom leader is required">>).
facility_member(P,M)->ensure(maps:get(owner,M,0)=:=maps:get(id,P) orelse (maps:get(parent,M,0)>0 andalso maps:get(parent,M)=:=sid(P)),<<"Use a facility owned by you or your settlement">>).
required_kingdom_for_facility(I)->M=required(market,maps:get(id,I),<<"The market records are unavailable">>),K=kingdom_for(maps:get(parent,M,0)),ensure(is_map(K),<<"This market has no kingdom treasury">>),K.
personal_target(P,{player,Id})->ensure(Id=:=maps:get(id,P),<<"Use your own character">>),#{kind=>self,id=>Id};
personal_target(P,{inv,Id})->I=inventory(P,Id),ensure(bound(I)>0 andalso bound(I)=:=sid(P),<<"Use your own settlement's bound writ">>),#{kind=>inventory,id=>Id,settlement=>bound(I)};
personal_target(_,_) ->throw(<<"Use your character or your bound settlement writ">>).
base_anchor(I)->#{id=>maps:get(id,I),x=>maps:get(tile_x,I),y=>maps:get(tile_y,I)}.
token_anchor(I,S)->(base_anchor(I))#{kind=>token,settlement=>maps:get(id,S),kingdom=>maps:get(parent,S,0)}.
facility_anchor(I,K)->R=required(K,maps:get(id,I),<<"The facility records are unavailable">>),(base_anchor(I))#{kind=>facility,record_kind=>K,settlement=>maps:get(parent,R,0)}.
refuge_anchor(I,R)->(base_anchor(I))#{kind=>refuge,settlement=>maps:get(parent,R,0)}.
structure_anchor(#{type:=settlement_marker}=I)->token_anchor(I,token_record(I));
structure_anchor(#{type:=market_stall}=I)->facility_anchor(I,market);
structure_anchor(#{type:=mint}=I)->facility_anchor(I,mint);
structure_anchor(I)->case record(refuge,maps:get(id,I)) of none->facility_anchor(I,tower);R->refuge_anchor(I,R) end.
can_repair(P,I)->Anchor=structure_anchor(I),Owner=maps:get(settlement,Anchor,0),
    case Owner>0 of true->Owner=:=sid(P);false->Kind=maps:get(record_kind,Anchor,none),case record(Kind,maps:get(id,I)) of
      #{owner:=Actor}->Actor=:=maps:get(id,P);_->false end end.
guard_site(P,#{type:=settlement_marker}=I)->S=token_record(I),ensure(maps:get(id,S)=:=sid(P),<<"Fund guards at your own settlement token">>),{S,token_anchor(I,S)};
guard_site(P,I)->F=required(refuge,maps:get(id,I),<<"Fund guards at your settlement token or designated refuge post">>),S=own_settlement(P),
    ensure(maps:get(parent,F,0)=:=sid(P) andalso maps:get(id,maps:get(guard_post,S,#{}),0)=:=maps:get(id,F),<<"This is not your designated guard post">>),{S,refuge_anchor(I,F)}.
treasury_site(#{type:=settlement_marker}=I)->S=token_record(I),{S,token_anchor(I,S)};
treasury_site(I)->F=required(refuge,maps:get(id,I),<<"Collect treasury at a market, settlement token, or refuge guard post">>),S=required(settlement,maps:get(parent,F,0),<<"This refuge has no settlement treasury">>),
    {S,refuge_anchor(I,F)}.
original_site(P,X,Y)->case record(settlement,sid(P)) of
    #{x:=SX,y:=SY}=S->case floor(SX)=:=X andalso floor(SY)=:=Y andalso not maps:get(marker_active,S,maps:get(active,S,true)) andalso not maps:get(dissolved,S,false) of true->S;false->none end;_->none end.
valid_name(Text)->ensure(is_binary(Text) andalso byte_size(Text)>0 andalso byte_size(Text)=<48 andalso unicode:characters_to_binary(Text)=:=Text andalso not lists:any(fun(C)->C<32 end,binary_to_list(Text)),<<"Use a name of 1 to 48 UTF-8 bytes without control characters">>).
wear(Plan,P)->Tool=selected(P),Next=maps:get(player,Plan),{ok,Worn}=yonder_player:replace_id(Next,maps:get(id,Tool),Tool#{damage=>min(100.0,yonder_item:damage(Tool)+0.05)}),Plan#{player=>Worn}.
announcement(P,Text,B)->
    case selected(P) of
      #{type:=fountain_pen}=Pen->Body=yonder_documents:normalize(Text),ensure(byte_size(Body)>0 andalso byte_size(Body)=<192,<<"Announcements must contain 1 to 192 UTF-8 bytes">>),
        Spent=yonder_documents:spend(Pen,length(unicode:characters_to_list(Body))),{ok,After}=yonder_player:replace_id(P,maps:get(id,Pen),Spent),
        {0,Body,B#{player=>After},#{}};
      #{type:=paper,document:=D}=Paper->ensure(Text=:=<<>>,<<"Post the written paper itself; its text is read from the saved document">>),
        {0,<<>>,B,#{announcement_document=>maps:get(id,Paper),announcement_revision=>maps:get(revision,D,1),announcement_characters=>maps:get(characters,D,0),announcement_damage=>yonder_item:damage(Paper)}};
      _->throw(<<"Activate a fountain pen or written paper to make an announcement">>) end.
install_banner(P,I,B)->
    Banner=need_selected(P,banner,<<"Activate the physical banner to install">>),Identity=maps:get(identity,Banner,#{}),
    Name=case maps:get(name,Identity,<<>>) of <<>>-><<"Unadorned">>;N->N end,valid_name(Name),
    {R,G,Blue}=yonder_dye:rgb(maps:get(dye,Banner,0)),Colour=(round(R*255) bsl 16) bor (round(G*255) bsl 8) bor round(Blue*255),
    {ok,_,After0}=yonder_player:take_id(P,maps:get(id,Banner)),Civic=maps:get(civic,I,#{}),
    {After,BaseToken}=case yonder_item:take_content(I,maps:get(installed_banner,Civic,0)) of
      {ok,Old,Rest}->{yonder_player:add_item(After0,Old),Rest};_-> {After0,I} end,
    ensure(length(yonder_item:contents(BaseToken))<60,<<"Make room in the settlement token before installing a banner">>),
    New=BaseToken#{contents=>[yonder_item:strip_world(Banner)|yonder_item:contents(BaseToken)],civic=>Civic#{installed_banner=>maps:get(id,Banner)}},
    {Colour,Name,yonder_civic_actions:ground(B#{player=>After},I,New),#{banner_item=>maps:get(id,Banner)}}.

%% Reads share the small civic row wire format, but only include records needed
%% by the chosen object. No distant mint, stall, or unrelated court is exposed.
view(W,P,A,T)->
    try surface(P),
        {civic_state,Summary,Rows}=view_context(W,P,A,T),
        {civic_state,Summary,lists:sublist(Rows,256)}
    catch throw:E when is_binary(E)->{error,E};error:_->{error,<<"This civic record is unavailable">>} end.
view_context(W,P,2235,T)->
    I=target(W,P,T,settlement_marker),S=token_record(I),own_leader(P,S),Id=maps:get(id,S),
    Applicants=lists:sort(fun(A,B)->maps:get(id,A)<maps:get(id,B) end,
      [R||R<-all_people(),maps:get(parent,R,0)=:=0,lists:member(Id,maps:get(applications,R,[]))]),
    Summary=case length(Applicants)>256 of true-><<"Showing the first 256 pending applications. Accept applicants, then reopen Applications to see more.">>;false-><<"Pending membership applications">> end,
    {civic_state,Summary,[row(R)||R<-lists:sublist(Applicants,256)]};
view_context(W,P,2236,T)->
    I=target(W,P,T,market_stall),Market=required(market,maps:get(id,I),<<"The market records are unavailable">>),
    {civic_state,<<"Goods and prices at this market stall">>,[row(Market)|listing_rows(I,maps:get(id,P))]};
view_context(W,P,2200,{inv,Id})->
    I=inventory(P,Id),ensure(maps:get(type,I)=:=settlement_writ,<<"Read a settlement writ">>),
    charter(W,P,bound(I),Id);
view_context(W,P,2200,{player,Id})->
    ensure(Id=:=maps:get(id,P),<<"Read your own civic status">>),charter(W,P,sid(P),0);
view_context(W,P,2200,{tile,X,Y})->
    tile(W,P,X,Y),
    {civic_state,<<"Nearby public territory. Founding uses the selected tile as the claim centre.">>,
      [yonder_civic_service:display(R)||R<-geometry(P),lists:member(maps:get(kind,R),[settlement,refuge]) ]};
view_context(W,P,2200,{item,Id})->
    I=near(W,P,Id),
    case maps:get(type,I) of
      settlement_marker->S=token_record(I),charter(W,P,maps:get(id,S),0);
      market_stall->market_form_view(W,P,I);
      Table when Table=:=table;Table=:=rough_table;Table=:=trestle_table->court_form_view(W,P);
      watchtower->F=required(refuge,Id,<<"Use a settlement token or refuge guard post">>),
        ensure(maps:get(parent,F,0)=:=sid(P) andalso sid(P)>0,<<"Use your settlement's refuge guard post">>),charter(W,P,sid(P),0);
      _->throw(<<"Read a charter, table docket, or nearby market">>) end;
view_context(_,_,_,_)->throw(<<"Use the matching civic object to read these records">>).
charter(_W,_P,0,WritId) when WritId>0->
    {civic_state,<<"This writ is unbound. Activate it and right-click a tile to found a settlement.">>,[]};
charter(_W,P,0,0)->
    {civic_state,<<"Your civic standing">>,[yonder_civic_service:display(person(P))]};
charter(_W,P,Sid,_WritId)->
    S=required(settlement,Sid,<<"This settlement's records are unavailable">>),
    Kingdom=case record(kingdom,maps:get(parent,S,0)) of none->[];K->[K] end,
    Records=unique_records([S]++Kingdom++[person(P)]++geometry(P)++yonder_civic_service:children(tower,Sid)++yonder_civic_service:children(person,Sid)),
    Summary=iolist_to_binary([maps:get(name,S),<<" - charter and public territory">>]),
    %% Slots remain visible even when a large resident roster reaches the
    %% response budget. Standing and the linked charter always come first.
    [Linked|Others]=[yonder_civic_service:display(R)||R<-Records],
    {civic_state,Summary,[Linked]++lists:sublist(Others,length(Kingdom)+1)++yonder_civic_service:slot_rows(S)++lists:nthtail(length(Kingdom)+1,Others)}.
market_form_view(_W,P,I)->
    Id=maps:get(id,I),
    M=record(market,Id),K=case M of none->none;_->kingdom_for(maps:get(parent,M,0)) end,
    Recipients=case K of #{leader:=LeaderId} when LeaderId=:=map_get(id,P)->[row(S)||S<-yonder_civic_service:children(settlement,maps:get(id,K)),not maps:get(dissolved,S,false)];_->[] end,
    Sorted=lists:sort(fun(A,B)->element(2,A)<element(2,B) end,Recipients),
    Summary=case length(Sorted)>256 of true-><<"Choose a grant recipient. Showing the first 256 settlements in this kingdom.">>;false-><<"Choose a settlement in this market's kingdom to receive a grant.">> end,
    {civic_state,Summary,lists:sublist(Sorted,256)}.
court_form_view(W,P)->
    Own=case record(settlement,sid(P)) of none->[];S->[S] end,
    Local=yonder_civic_service:near(settlement,{maps:get(x,P),maps:get(y,P)},80),
    Settlements=unique_records(Own++Local),
    Kingdoms=unique_records([K||S<-Settlements,K<-[record(kingdom,maps:get(parent,S,0))],is_map(K)]),
    Members=case sid(P) of 0->[];Sid->yonder_civic_service:children(person,Sid) end,
    Records=unique_records(Own++Kingdoms++[person(P)]++nearby_people(W,P)++Settlements++Members),
    {civic_state,<<"Choose the subject of this proceeding from your community or the people nearby.">>,[yonder_civic_service:display(R)||R<-Records]}.
geometry(P)->unique_records(lists:append([yonder_civic_service:near(K,{maps:get(x,P),maps:get(y,P)},80)||K<-[settlement,tower,refuge]])).
unique_records(Rows)->
    {_,Reversed}=lists:foldl(fun(R,{Seen,Acc})->Key={maps:get(kind,R),maps:get(id,R)},
      case maps:is_key(Key,Seen) of true->{Seen,Acc};false->{Seen#{Key=>true},[R|Acc]} end end,{#{},[]},Rows),lists:reverse(Reversed).
nearby_people(W,P)->
    try [begin Id=maps:get(id,Q),R=case record(person,Id) of none->yonder_civic:person(Id,0);Found->Found end,
      R#{name=>maps:get(name,Q,maps:get(username,Q,<<"Player">>))} end
      ||Q<-yonder_router:nearby(maps:get(x,P),maps:get(y,P),maps:get(width,W,512),maps:get(height,W,512),25)]
    catch _:_ ->[] end.
all_people()->try [R||{_,Id}<-ets:lookup(yonder_civic_index,{kind,person}),R<-[record(person,Id)],is_map(R)] catch _:_ ->[] end.
row(R)->
    Id=maps:get(id,R),Name=maps:get(name,R,person_name(Id)),
    {yonder_civic:kind(maps:get(kind,R)),Id,maps:get(parent,R,0),maps:get(x,R,0)*1.0,maps:get(y,R,0)*1.0,maps:get(radius,R,0)*1.0,
      case maps:get(outlaw,R,false) of true->1;false->0 end,Name,<<>>,#{}}.
person_name(Id)->try yonder_router:public(Id) of #{username:=N}->N;#{name:=N}->N;_->integer_to_binary(Id) catch _:_ ->integer_to_binary(Id) end.
listing_rows(I,Actor)->Ls=maps:get(listings,maps:get(civic,I,#{}),#{}),
    [{9,Id,maps:get(id,I),0.0,0.0,0.0,0,
      iolist_to_binary([io_lib:format("~s - ~B coins",[yonder_item:display_name(Item),maps:get(price,L)]),case maps:get(seller,L)=:=Actor of true-><<" (your goods; reclaim)">>;false-><<>> end]),
      iolist_to_binary([<<"Seller: ">>,person_name(maps:get(seller,L)),<<". Sales tax is deducted from seller proceeds.">>])}
      ||{Id,L}<-maps:to_list(Ls),{ok,Item}<-[yonder_item:content_by_id(I,Id)]].
