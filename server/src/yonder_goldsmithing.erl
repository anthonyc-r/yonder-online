-module(yonder_goldsmithing).
-export([find/5,gem/1,config/0,probability/1,actions/3,label/1,duration/1,plan/7,
         sockets/1,zones/0,limit/1,normalize/2,visible/1,describe/1,render/1,
         encode_detail/1,decode_detail/1,detail/1]).

config()->
    C=maps:merge(#{tiles_for_half=>20.0,min_carats=>0.1,max_carats=>50.0,
        median_carats=>1.0,log_sigma=>1.1},application:get_env(yonder,goldsmithing,#{})),
    #{tiles_for_half:=Half,min_carats:=Min,max_carats:=Max,median_carats:=Median,log_sigma:=Sigma}=C,
    case lists:all(fun(X)->is_number(X) andalso X>0 end,[Half,Min,Max,Median,Sigma])
        andalso Min<Max andalso Min>=0.005 andalso Max=<5000 andalso Sigma=<10 of
        true->C;false->error(invalid_goldsmithing_configuration) end.
probability(F)->1-math:pow(0.5,F/maps:get(tiles_for_half,config())).
u(Key)-><<N:53,_:3,_/binary>>=crypto:hash(sha256,term_to_binary({goldsmithing,1,Key},[deterministic])),(N+0.5)/9007199254740992.
find(Seed,Cell,Before,Kg,Total)->
    Key={Seed,Cell,Total-Before},
    case u({Key,find})<probability(Kg/Total) of true->gem(Key);false->none end.
gem(Key)->
    Q=1.0+99*u({Key,quality}),C=carats(Key,0,config()),
    #{type=>rough_gem,quality=>Q,weight=>max(0.000001,round(C*200)/1000000),
      gem=>#{species=>1+trunc(u({Key,species})*6),natural_quality=>Q,cut_quality=>0.0}}.
carats(_,100000,_)->error(goldsmithing_distribution_too_narrow);
carats(Key,N,Cfg)->
    Z=math:sqrt(-2*math:log(u({Key,N,a})))*math:cos(2*math:pi()*u({Key,N,b})),
    C=maps:get(median_carats,Cfg)*math:exp(maps:get(log_sigma,Cfg)*Z),
    case C>=maps:get(min_carats,Cfg) andalso C=<maps:get(max_carats,Cfg) of
        true->C;false->carats(Key,N+1,Cfg) end.
sockets(jewelry_ring)->1;sockets(necklace)->1;sockets(bracelet)->1;sockets(goblet)->1;
sockets(sceptre)->3;sockets(ornate_mirror)->3;sockets(crown)->5;sockets(ornate_chair)->5;sockets(_)->0.
zones()->[neck,left_wrist,right_wrist,left_fingers,right_fingers,adornment_head].
limit(neck)->3;limit(left_wrist)->4;limit(right_wrist)->4;limit(left_fingers)->5;limit(right_fingers)->5;limit(adornment_head)->1.
accept(necklace,neck)->true;accept(bracelet,Z)->Z=:=left_wrist orelse Z=:=right_wrist;
accept(jewelry_ring,Z)->Z=:=left_fingers orelse Z=:=right_fingers;accept(crown,adornment_head)->true;accept(_,_) -> false.
normalize(P,E)->
    Inv=maps:from_list([{maps:get(id,I),I}||I<-maps:get(inventory,P,[])]),
    Old=maps:get(accessories,maps:get(equipment,P,#{}),#{}),
    Seen=maps:from_keys([Id||Id<-maps:values(E),is_integer(Id),Id>0],true),
    {Lists,_}=lists:foldl(fun(Z,{Acc,Used})->
        {Ids,Next}=lists:foldl(fun(Id,{Out,U})->case maps:get(Id,Inv,none) of
            #{type:=T}=I->case not maps:is_key(Id,U) andalso accept(T,Z) andalso yonder_item:damage(I)<100 of
                true->{[Id|Out],U#{Id=>true}};false->{Out,U} end;
            _->{Out,U} end end,{[],Used},maps:get(Z,Old,[])),
        {Acc#{Z=>lists:reverse(Ids)},Next} end,{#{},Seen},zones()),
    case lists:any(fun(L)->L=/=[] end,maps:values(Lists)) of true->E#{accessories=>Lists};false->E end.
visible(P)->
    E=yonder_equipment:normalize(P),A=maps:get(accessories,E,#{}),
    Worn=lists:append([[{N,I}||Id<-lists:sublist(maps:get(Z,A,[]),limit(Z)),{ok,I}<-[yonder_player:item_by_id(P,Id)]]||{Z,N}<-lists:zip(zones(),lists:seq(0,5))]),
    Worn++[{N,I}||{S,N}<-[{main_hand,6},{off_hand,7}],{ok,I}<-[yonder_player:item_by_id(P,maps:get(S,E,0))],sockets(maps:get(type,I))>0].
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>0} end.
object(_,P,{inv,Id})->case yonder_player:item_by_id(P,Id) of {ok,I}->I;_->#{} end;
object(W,_,{item,Id})->maps:get(Id,maps:get(items,W,#{}),#{});object(_,_,_)->#{}.
actions(W,P,T)->
    case yonder_context:can_examine(W,P,T) of false->[];true->
        O=object(W,P,T),I=selected(P),Ty=maps:get(type,O,none),
        Cut=case {maps:get(type,I),Ty,T} of {lapidary_tool,rough_gem,{inv,_}}->case maps:is_key(gem,O) of true->[1320];false->[] end;_->[] end,
        Set=case maps:get(type,I)=:=cut_gem andalso maps:is_key(gem,I) andalso maps:get(id,I)=/=maps:get(id,O,0) of
            true->[1330+N||N<-lists:seq(0,sockets(Ty)-1),not maps:is_key(N,maps:get(gem_settings,O,#{}))];false->[] end,
        E=yonder_equipment:normalize(P),A=maps:get(accessories,E,#{}),Id=maps:get(id,O,0),
        Wear=case T of {inv,_}->[1340+N||{Z,N}<-lists:zip(zones(),lists:seq(0,5)),accept(Ty,Z)];_->[] end,
        Worn=lists:any(fun(Ids)->lists:member(Id,Ids) end,maps:values(A)),
        Extra=case Worn of true->[1346,1347];false->[] end,
        [{X,case X>=1330 andalso X=<1334 of true->iolist_to_binary(["Set gem - ",socket_name(Ty,X-1330)]);false->label(X) end}||X<-Cut++Set++Wear++Extra]
    end.
socket_name(T,N) when T=:=crown;T=:=ornate_chair->lists:nth(N+1,["outer left","inner left","centre","inner right","outer right"]);
socket_name(T,N) when T=:=sceptre;T=:=ornate_mirror->lists:nth(N+1,["left","centre","right"]);
socket_name(_,0)->"centre".
label(1320)-><<"Cut and polish gem">>;
label(A) when A>=1330,A=<1334->iolist_to_binary(io_lib:format("Set gem - setting ~B",[A-1329]));
label(A) when A>=1340,A=<1345->iolist_to_binary(["Wear - ",binary:replace(atom_to_binary(lists:nth(A-1339,zones())),<<"_">>,<<" ">>,[global])]);
label(1346)-><<"Remove jewelry">>;label(1347)-><<"Display first">>.
duration(A) when A>=1340->0;duration(_)->30000.
ensure(true,_)->ok;ensure(false,E)->throw({goldsmithing,E}).
%% Completion settles inputs via the ordinary action path; reject expired inputs too.
alive(I,Now)->case yonder_item:settle(I,Now) of {ok,_}->true;_->false end.
plan(W,P,A,T,Now,_Alloc,Roll)->
    try
        ensure(lists:keymember(A,1,actions(W,P,T)),<<"That action is not available">>),
        O=object(W,P,T),ensure(alive(O,Now),<<"The target has decayed">>),
        B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>case T of {item,Id}->[{Id,O}];_->[] end,now=>Now},
        Out=work(P,A,T,O,Now,Roll,B),N=maps:get(player,Out),
        {ok,Out#{messages=>[{inventory,N},{skills,N},{log,maps:get(text,Out,<<"Work complete.">>)}]}}
    catch throw:{goldsmithing,E}->{error,E};throw:{expansion,E}->{error,E} end.
work(P,A,_,O,_,_,B) when A>=1340->
    E=yonder_equipment:normalize(P),As=maps:get(accessories,E,#{}),Id=maps:get(id,O),
    Prior=[Z||Z<-zones(),lists:member(Id,maps:get(Z,As,[]))],
    Cleared=maps:map(fun(_,Ids)->lists:delete(Id,Ids) end,As),
    Next=case A of 1346->Cleared;_->Z=case A of 1347->hd(Prior);_->lists:nth(A-1339,zones()) end,
        Cleared#{Z=>[Id|maps:get(Z,Cleared,[])]} end,
    NoHeld=maps:map(fun(_,V)->case V=:=Id of true->0;false->V end end,E),
    B#{player=>P#{equipment=>NoHeld#{accessories=>Next}}};
work(P,1320,T,O,Now,Roll,B)->
    Tool=selected(P),ensure(alive(Tool,Now),<<"The lapidary tool has decayed">>),
    G=maps:get(gem,O),Cap=maps:get(natural_quality,G),Success=success(P,Cap,Roll),
    N=case Success of
        true->Weight=round(yonder_item:weight(O)*0.7*1000000)/1000000,
            case Weight<0.000001 orelse Weight>=yonder_item:weight(O) of
                true->gone;
                false->Q=quality(P,Cap,Roll),O#{type=>cut_gem,quality=>Q,weight=>Weight,gem=>G#{cut_quality=>Q}} end;
        false->case yonder_item:apply_damage(O,5) of {ok,X}->X;_->gone end end,
    put_item(B#{player=>train(yonder_expansion:wear(P,Tool),Roll),text=>case Success of true-><<"You cut and polish the gem.">>;false-><<"The cut failed; the gem suffered 5 damage.">> end},T,O,N);
work(P,A,T,O,Now,Roll,B) when A>=1330,A=<1334->
    Gem=selected(P),ensure(alive(Gem,Now),<<"The gem has decayed">>),
    Tools=[I||I<-maps:get(inventory,P),maps:get(type,I)=:=jewelers_pliers,alive(I,Now)],
    ensure(Tools=/=[],<<"Carry intact jeweler's pliers">>),Tool=hd(Tools),
    Cap=min(yonder_craft:effective_ql(Gem),yonder_craft:effective_ql(O)),
    P1=train(yonder_expansion:wear(P,Tool),Roll),
    case success(P,Cap,Roll) of
        true->{ok,_,P2}=yonder_player:take_id(P1,maps:get(id,Gem)),
            G=(maps:get(gem,Gem))#{weight=>yonder_item:weight(Gem),damage=>yonder_item:damage(Gem),setting_quality=>quality(P,Cap,Roll)},
            Settings=maps:get(gem_settings,O,#{}),
            put_item(B#{player=>P2},T,O,O#{weight=>yonder_item:body_weight(O)+yonder_item:weight(Gem),gem_settings=>Settings#{A-1330=>G}});
        false->N=case yonder_item:apply_damage(Gem,5) of {ok,X}->X;_->gone end,
            put_item(B#{player=>P1,text=><<"The setting failed; the gem suffered 5 damage.">>},{inv,maps:get(id,Gem)},Gem,N)
    end.
put_item(B,{inv,Id},_,gone)->{ok,_,P}=yonder_player:take_id(maps:get(player,B),Id),B#{player=>P};
put_item(B,{inv,Id},_,N)->{ok,P}=yonder_player:replace_id(maps:get(player,B),Id,N),B#{player=>P};
put_item(B,{item,Id},Old,N)->B#{expected_ground=>[{Id,Old}],ground=>[{put,N}],events=>[{spawn,N}]}.
train(P,validate)->P;train(P,_)->S=maps:get(skills,P),yonder_mind:gain(P#{skills=>S#{goldsmithing=>yonder_craft:tick_skill(maps:get(goldsmithing,S,1.0))}}).
success(_,_,validate)->true;success(_,_,success)->true;success(_,_,fail)->false;
success(P,Q,roll)->rand:uniform()*100=<yonder_craft:success_chance(maps:get(goldsmithing,maps:get(skills,P),1.0),20,Q).
quality(P,Q,validate)->min(Q,maps:get(goldsmithing,maps:get(skills,P),1.0));
quality(P,Q,_)->yonder_craft:roll_quality(maps:get(goldsmithing,maps:get(skills,P),1.0),Q).
species(N)->lists:nth(N,["diamond","ruby","sapphire","emerald","amethyst","topaz"]).
describe(I)->
    Loose=case maps:find(gem,I) of {ok,G}->gem_text(G#{weight=>yonder_item:weight(I),damage=>yonder_item:damage(I)});_->[] end,
    [Loose,case sockets(maps:get(type,I,none)) of 0->[];N->io_lib:format(" Settings: ~B/~B (permanent).",[map_size(maps:get(gem_settings,I,#{})),N]) end,
        [io_lib:format(" Setting ~B: ~s",[N+1,gem_text(G)])||{N,G}<-lists:sort(maps:to_list(maps:get(gem_settings,I,#{}))) ]].
gem_text(G)->io_lib:format(" ~s, ~.3f ct; natural QL ~.2f, cut QL ~.2f, damage ~B.~s",[species(maps:get(species,G)),maps:get(weight,G)*5000,maps:get(natural_quality,G),maps:get(cut_quality,G),maps:get(damage,G,0),case maps:find(setting_quality,G) of {ok,Q}->io_lib:format(" Setting QL ~.2f.",[Q]);_->[] end]).
color(1)->{0.85,0.95,1.0};color(2)->{0.85,0.04,0.12};color(3)->{0.06,0.18,0.9};color(4)->{0.03,0.7,0.25};color(5)->{0.6,0.13,0.8};color(6)->{1.0,0.65,0.08}.
render(I)->
    T=maps:get(type,I),Yaw=maps:get(mirror_yaw,I,0.0),
    {R,G,B}=case maps:find(gem,I) of {ok,Gem}->color(maps:get(species,Gem));_->case yonder_item:material(I) of gold->{1.0,0.72,0.22};_->{0.85,0.88,0.95} end end,
    [{T,0.0,0.0,0.0,1.0,1.0,1.0,Yaw,R,G,B}]++
    [begin {X,Y,Z,SocketYaw,Size}=yonder_goldsmithing_fittings:socket(T,N),{Cr,Cg,Cb}=color(maps:get(species,Gem)),
        S=Size*max(0.35,min(1.0,math:pow(maps:get(weight,Gem)*5000,1/3)/1.71)),
        {cut_gem,X*math:cos(Yaw)+Z*math:sin(Yaw),Y-0.007*S,Z*math:cos(Yaw)-X*math:sin(Yaw),S,S,S,Yaw-SocketYaw,Cr,Cg,Cb}
     end||{N,Gem}<-lists:sort(maps:to_list(maps:get(gem_settings,I,#{})))].
%% Bounded binary metadata, shared by inventory/container and appearance rows.
detail(I)->maps:with([gem,gem_settings],I).
detail_quality(Q)->max(0,min(10000,round(Q*100))).
encode_detail(I)->
    Loose=case maps:find(gem,I) of {ok,G}->[{255,G#{weight=>yonder_item:weight(I),damage=>yonder_item:damage(I)}}];_->[] end,
    Rows=Loose++lists:sort(maps:to_list(maps:get(gem_settings,I,#{}))),
    <<(round(yonder_item:weight(I)*1000000)):64/little,(length(Rows)):8,(iolist_to_binary([<<N:8,(maps:get(species,G)):8,(round(maps:get(weight,G)*1000000)):32/little,
        (detail_quality(maps:get(natural_quality,G))):16/little,(detail_quality(maps:get(cut_quality,G))):16/little,
        (maps:get(damage,G,0)):8,(detail_quality(maps:get(setting_quality,G,0.0))):16/little>>||{N,G}<-Rows]))/binary>>.
decode_detail(<<Mass:64/little,N:8,Rest/binary>>) when N=<5,byte_size(Rest)>=N*13->
    <<Rows:(N*13)/binary,Tail/binary>>=Rest,
    Parsed=[{Slot,#{species=>S,weight=>Ug/1000000,natural_quality=>Q/100,cut_quality=>C/100,damage=>D,setting_quality=>Sq/100}}||<<Slot:8,S:8,Ug:32/little,Q:16/little,C:16/little,D:8,Sq:16/little>><=Rows],
    Valid=lists:all(fun({Slot,G})->(Slot<5 orelse (Slot=:=255 andalso N=:=1)) andalso maps:get(species,G)>=1 andalso maps:get(species,G)=<6 andalso maps:get(weight,G)>0 andalso maps:get(natural_quality,G)=<100 andalso maps:get(cut_quality,G)=<100 andalso maps:get(setting_quality,G)=<100 andalso maps:get(damage,G)=<100 end,Parsed),
    case Valid andalso length(lists:usort([S||{S,_}<-Parsed]))=:=N of
        true->case Parsed of [{255,G}]->{#{gem=>maps:without([weight,damage,setting_quality],G),weight=>maps:get(weight,G)},Tail};_-> {#{weight=>Mass/1000000,gem_settings=>maps:from_list(Parsed)},Tail} end;
        false->error end;
decode_detail(_)->error.
