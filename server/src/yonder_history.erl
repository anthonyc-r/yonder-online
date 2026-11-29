-module(yonder_history).
-export([decode/3,section/4,items/3,relic/4,describe/1]).

%% This is a saved world-generation artifact, never a runtime random generator.
%% Bounds apply before allocation and IDs remain separate from live entity IDs.
decode(B,W,H) when is_binary(B),byte_size(B)=<67108864,W>0,H>0 ->
    try
        <<"YHIS",1:16/little,Seed:32/little,2000:16/little,A:16/little,R0/binary>>=B,
        true=A>0 andalso A=<16,{Ages,R1}=records(age,A,R0),
        <<P:16/little,R2/binary>>=R1,true=P>0 andalso P=<64,{Polities,R3}=records(polity,P,R2),
        <<E:32/little,R4/binary>>=R3,true=E=<32768,{Events,R5}=records(event,E,R4),
        <<S:32/little,R6/binary>>=R5,true=S=<8192,{Sites,R7}=records(site,S,R6),
        <<R:32/little,R8/binary>>=R7,true=R=<24576,{Relics,<<>>}=records(relic,R,R8),
        M=#{schema=>1,seed=>Seed,present=>2000,ages=>Ages,polities=>Polities,events=>Events,sites=>Sites,relics=>Relics},
        ok=validate(M,W,H),{ok,M}
    catch _:_->{error,invalid_history} end;
decode(_,_,_)->{error,invalid_history}.
section(F,Sections,W,H)->
    case [S||{8,_,_}=S<-Sections] of
        []->none;
        [{8,At,N}] when N=<67108864 ->
            case file:pread(F,At,N) of
                {ok,B} when byte_size(B)=:=N->case decode(B,W,H) of {ok,M}->{B,M};_->throw(invalid_history) end;
                _->throw(invalid_history)
            end;
        _->throw(invalid_history)
    end.
records(_,0,B)->{[],B};
records(T,N,B)->{M,R}=record(T,B),{Ms,Tail}=records(T,N-1,R),{[M|Ms],Tail}.
record(age,<<Id:16/little,Start:16/little,End:16/little,B/binary>>)->
    {Name,R}=string(B,128),{#{id=>Id,start=>Start,'end'=>End,name=>Name},R};
record(polity,<<Id:16/little,Founded:16/little,Fallen:16/little,B/binary>>)->
    {Name,R1}=string(B,128),{Culture,R2}=string(R1,128),{Tradition,R3}=string(R2,8192),
    {#{id=>Id,founded=>Founded,fallen=>Fallen,name=>Name,culture=>Culture,tradition=>Tradition},R3};
record(event,<<Id:32/little,Year:16/little,P:16/little,Other:16/little,Kind,Site:32/little,B/binary>>)->
    {Text,R}=string(B,8192),{#{id=>Id,year=>Year,polity=>P,other=>Other,kind=>Kind,site=>Site,text=>Text},R};
record(site,<<Id:32/little,P:16/little,Founded:16/little,Abandoned:16/little,Kind,Condition,
              X:16/little,Y:16/little,W:16/little,H:16/little,Z:32/little-signed,B/binary>>)->
    {Name,R}=string(B,128),{#{id=>Id,polity=>P,founded=>Founded,abandoned=>Abandoned,kind=>Kind,
        condition=>Condition,x=>X,y=>Y,width=>W,height=>H,elevation=>Z,name=>Name},R};
record(relic,<<Id:32/little,Site:32/little,Event:32/little,Kind,X:16/little,Y:16/little,Damage,B/binary>>)->
    {Name,R1}=string(B,128),{Text,R2}=string(R1,8192),
    {#{id=>Id,site=>Site,event=>Event,kind=>Kind,x=>X,y=>Y,damage=>Damage,name=>Name,text=>Text},R2}.
string(<<N:16/little,B/binary>>,Max) when N>0,N=<Max->
    <<Text:N/binary,Rest/binary>>=B,Cs=unicode:characters_to_list(Text),true=is_list(Cs),
    true=lists:all(fun(C)->C>=32 orelse C=:=10 orelse C=:=9 end,Cs),
    true=Max=/=8192 orelse length(Cs)=<2000,{binary:copy(Text),Rest}.
index(L)->M=maps:from_list([{maps:get(id,V),V}||V<-L]),true=map_size(M)=:=length(L),true=not maps:is_key(0,M),M.
ended(0)->2000;ended(N)->N.
validate(#{ages:=As,polities:=Ps,events:=Es,sites:=Ss,relics:=Rs},W,H)->
    _=index(As),PI=index(Ps),EI=index(Es),SI=index(Ss),_=index(Rs),
    2001=lists:foldl(fun(#{start:=Start,'end':=End},Previous)->true=Start=<End andalso End=<2000,true=Start=:=Previous,End+1 end,0,As),
    lists:foreach(fun(#{founded:=F,fallen:=D})->true=F=<2000 andalso F=<ended(D) andalso D=<2000 end,Ps),
    lists:foreach(fun(#{polity:=P,founded:=F,abandoned:=A,kind:=K,condition:=C,x:=X,y:=Y,width:=Sw,height:=Sh,elevation:=Z})->
        #{founded:=PF,fallen:=PD}=maps:get(P,PI),true=F>=PF andalso F=<ended(PD) andalso F=<ended(A) andalso A=<2000,
        true=K=<7 andalso C>=1 andalso C=<100 andalso Sw>=1 andalso Sh>=1 andalso Sw=<64 andalso Sh=<64,
        true=X+Sw=<W andalso Y+Sh=<H andalso Z>=0 andalso Z=<100000
    end,Ss),
    _=lists:foldl(fun(S,Bins)->Keys=site_bins(S),
        Neighbours=lists:append([maps:get(Key,Bins,[])||Key<-Keys]),
        true=not lists:any(fun(Other)->overlap(S,Other) end,Neighbours),
        lists:foldl(fun(Key,Acc)->Acc#{Key=>[S|maps:get(Key,Acc,[])]} end,Bins,Keys)
    end,#{},Ss),
    lists:foreach(fun(#{year:=Y,polity:=P,other:=O,kind:=K,site:=S})->
        #{founded:=F,fallen:=D}=maps:get(P,PI),true=Y>=F andalso Y=<ended(D) andalso Y=<2000 andalso K=<6,
        true=O=:=0 orelse maps:is_key(O,PI),
        case S of 0->ok;_->#{founded:=SF}=maps:get(S,SI),true=Y>=SF end
    end,Es),
    lists:foreach(fun(#{site:=S,event:=E,kind:=K,x:=X,y:=Y,damage:=D,text:=T})->
        #{x:=Sx,y:=Sy,width:=Sw,height:=Sh}=maps:get(S,SI),true=X>=Sx andalso Y>=Sy andalso X<Sx+Sw andalso Y<Sy+Sh,
        true=maps:is_key(E,EI),true=K=<5 andalso D=<99,
        _=yonder_documents:normalize(T)
    end,Rs),ok.
overlap(A,B)->maps:get(x,A)<maps:get(x,B)+maps:get(width,B) andalso maps:get(x,B)<maps:get(x,A)+maps:get(width,A)
    andalso maps:get(y,A)<maps:get(y,B)+maps:get(height,B) andalso maps:get(y,B)<maps:get(y,A)+maps:get(height,A).

site_bins(#{x:=X,y:=Y,width:=W,height:=H})->
    [{A,B}||A<-lists:seq(X div 64,(X+W-1) div 64),B<-lists:seq(Y div 64,(Y+H-1) div 64)].

%% Pure templates use existing buildings and normal destroyed-wall frames.
%% Grids leave two-tile streets between households; cities keep larger blocks.
items(S,Seed,Now)->
    #{x:=X,y:=Y,width:=W,height:=H,kind:=K,condition:=Condition}=S,
    Lots=lots(K,W,H,Seed),
    Homes=[house(S,X+Dx,Y+Dy,Sw,Sh,Stone,Seed+I,Now)
        ||{{Dx,Dy,Sw,Sh,Stone},I}<-lists:zip(Lots,lists:seq(1,length(Lots)))],
    Walls=case K of 2->
        [wall(S,E,Seed,Now)||E={_,Ex,Ey}<-boundary(X,Y,W,H),
            E=/={h,X+W div 2,Y},stable(Seed,Ex,Ey)<Condition];_->[] end,
    Furnishings=[maps:remove(identity,(base(S,T,X+W div 2,Y+H div 2,Now))#{damage=>min(90,100-Condition),fixed=>false})
        ||T<-case K of 4->[campfire];5->[wooden_bucket];3->[table];6->[table,stool];7->[campfire];_->[stool] end],
    Homes++Walls++Furnishings++cache(S,Lots,Seed,Now).
%% Finite stores are ordinary lootable chests. Their contents receive durable
%% child identities during prepare, and normal transfers remove them forever.
cache(#{kind:=K,condition:=C,id:=Sid,x:=X,y:=Y,width:=W,height:=H}=S,Lots,Seed,Now)->
    Roll=stable(Seed+Sid*17,X,Y),
    case (K=:=2 orelse K=:=6 orelse Roll<35) andalso C>=15 of
        false->[];
        true->
            {Dx,Dy}=case Lots of [{A,B,Sw,Sh,_}|_]->{A+Sw div 2,B+Sh div 2};_->{W div 2,H div 2} end,
            Supplies=case K of
                4->[{iron_ore,3.0},{charcoal,2.0},{metal_pickaxe,2.2}];
                5->[{small_nail,0.2},{rope,0.5},{metal_sickle,0.4}];
                2->[{metal_longsword,2.1},{charcoal,2.0}];
                _->[{ceramic_vase,3.0},{metal_hatchet,1.1},{small_nail,0.1}]
            end,
            Goods=[maps:remove(identity,(yonder_item:strip_world(base(S,T,0,0,Now)))#{quality=>35.0+Roll/5,damage=>min(85,105-C),weight=>Kg})||{T,Kg}<-Supplies],
            Coins=case {K,Roll} of
                {N,R} when (N=:=2 orelse N=:=6),R<15->[{gold_coin,1}];
                {N,R} when (N=:=1 orelse N=:=2 orelse N=:=6),R<50->[{silver_coin,1+R rem 3}];
                {_,R} when R<20->[{copper_coin,3+R rem 8}];
                _->[]
            end,
            Money=[maps:remove(identity,(yonder_item:strip_world(base(S,T,0,0,Now)))#{coins=>N,weight=>yonder_item:default_weight(T)*N,damage=>0})||{T,N}<-Coins],
            Chest=base(S,chest,X+Dx,Y+Dy,Now),
            [Chest#{quality=>75.0,damage=>min(80,100-C),contents=>Goods++Money,
                identity=>#{name=>bounded_name(<<"Stores of ",(maps:get(name,S))/binary>>),inscriptions=>[]},
                history=>(maps:get(history,Chest))#{cache=>true}}]
    end.

bounded_name(Text)->bounded_name(unicode:characters_to_list(Text),<<>>).
bounded_name([],Acc)->Acc;
bounded_name([C|Cs],Acc)->B=unicode:characters_to_binary([C]),case byte_size(Acc)+byte_size(B)=<128 of
    true->bounded_name(Cs,<<Acc/binary,B/binary>>);false->Acc end.

lots(_,W,H,_) when W<3;H<3->[];
lots(K,W,H,Seed) when K=:=6;K=:=1->
    Grid=[{X,Y}||Y<-lists:seq(1,max(1,H-5),6),X<-lists:seq(1,max(1,W-5),6)],
    Limit=case K of 6->80;1->12 end,
    Chosen=lists:sublist(lists:sort(fun({Ax,Ay},{Bx,By})->{stable(Seed,Ax,Ay),Ax,Ay}<{stable(Seed,Bx,By),Bx,By} end,Grid),Limit),
    [{X,Y,min(4,W-X-1),min(4,H-Y-1),stable(Seed+1,X,Y)<case K of 6->35;1->15 end}||{X,Y}<-Chosen];
lots(K,W,H,_) when K=:=0;K=:=3;K=:=7->
    Corners=case W>=10 andalso H>=10 of true->[{1,1},{W-4,H-4},{W-4,1},{1,H-4}];false->[{1,1}] end,
    Limit=case K of 0->case W*H>=196 of true->4;false->2 end;3->3;7->2 end,
    [{X,Y,min(3,W-2),min(3,H-2),K=:=3}||{X,Y}<-lists:sublist(Corners,Limit)];
lots(2,W,H,_)->[{max(1,(W-4) div 2),max(1,(H-4) div 2),min(4,W-2),min(4,H-2),true}];
lots(_,W,H,_)->[{1,1,min(3,W-2),min(3,H-2),false}].

boundary(X,Y,W,H)->[{h,A,B}||A<-lists:seq(X,X+W-1),B<-[Y,Y+H]]++
    [{v,A,B}||A<-[X,X+W],B<-lists:seq(Y,Y+H-1)].
house(S,X,Y,W,H,Stone,Seed,Now)->
    #{condition:=C}=S,T=case Stone of true->stone_wall;false->timber_wall end,
    Door={h,X+W div 2,Y},Tiles=[{A,B}||A<-lists:seq(X,X+W-1),B<-lists:seq(Y,Y+H-1)],
    Sections=maps:from_list([{E,case E=/=Door andalso stable(Seed,A,B)<max(25,C) of true->part(T,C,Now);false->#{type=>boundary_frame,progress=>0,required=>10,quality=>1.0,damage=>0,last_decay_ms=>Now,ruined=>true} end}||E={_,A,B}<-boundary(X,Y,W,H)]),
    Roof=case Stone of true->slate_roof;false->wooden_roof end,
    Roofs=maps:from_list([{XY,part(Roof,C,Now)}||XY={A,B}<-Tiles,stable(Seed+7,A,B)<max(0,C-25)]),
    (base(S,building_plan,X,Y,Now))#{fixed=>true,finished=>true,tiles=>Tiles,sections=>Sections,roofs=>Roofs,slot=>{building,{X,Y}}}.
wall(S,E={_,X,Y},_,Now)->(base(S,tall_stone_wall,min(X,maps:get(x,S)+maps:get(width,S)-1),min(Y,maps:get(y,S)+maps:get(height,S)-1),Now))#{fixed=>true,edge=>E,slot=>{edge,E},construction=>part(tall_stone_wall,maps:get(condition,S),Now)}.
part(T,C,Now)->#{type=>T,progress=>10,required=>10,quality=>70.0,damage=>100-C,last_decay_ms=>Now}.
base(S,T,X,Y,Now)->
    (yonder_item:new(0,T,70.0))#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,last_decay_ms=>Now,
        history=>#{site=>maps:get(id,S),name=>maps:get(name,S),founded=>maps:get(founded,S),abandoned=>maps:get(abandoned,S)},
        identity=>#{name=>maps:get(name,S),inscriptions=>[]}}.
stable(Seed,X,Y)->erlang:phash2({Seed,X,Y},100).
relic(R,S,Seed,Now)->
    #{kind:=K,text:=Text,name:=Name,damage:=Damage}=R,
    Type=element(K+1,{book,paper,metal_longsword,metal_pickaxe,ceramic_vase,copper_coin}),
    I=(base(S,Type,maps:get(x,R),maps:get(y,R),Now))#{quality=>90.0,damage=>Damage,
        identity=>#{name=>Name,inscriptions=>[]},history=>(maps:get(history,base(S,Type,0,0,Now)))#{relic=>maps:get(id,R),event=>maps:get(event,R),text=>Text}},
    case K of
        N when N=<1->Count=length(unicode:characters_to_list(Text)),
            Page=#{text=>Text,runs=>[{Count,100.0}],paper_quality=>100.0,ink_runs=>[{Count,100.0}],seed=>{Seed,maps:get(id,R)},revision=>1},
            {I#{document=>#{pages=>1,characters=>Count,revision=>1,paper_quality=>100.0}},Page};
        5->{I#{coins=>1},none};
        _->{I,none}
    end.
describe(#{history:=#{name:=N,founded:=F,abandoned:=A}=D}=I)->
    Date=case A of 0-><<"still remembered in the present age">>;_->iolist_to_binary(io_lib:format("abandoned in year ~B",[A])) end,
    iolist_to_binary([io_lib:format("\nFrom ~s, founded in year ~B; ~s.",[N,F,Date]),
        case {maps:is_key(document,I),maps:find(text,D)} of {false,{ok,T}}->[<<"\n">>,yonder_item_identity:read(I,history,T)];_->[] end]);
describe(_)-><<>>.
