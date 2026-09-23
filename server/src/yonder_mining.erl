-module(yonder_mining).
-export([enabled/0,actions/3,check/4,plan/6,label/1,duration/2,sections/1,
    status/2,floor_at/3,move/5,same_floor/2,locate/2,examine/3,visual/2,
    claims/1,geology/1,clear_cache/1,load_reference/2,can_target/3,items_reachable/3,light_ms/2,index/1,index_put/2,index_remove/2]).

enabled()->yonder_mining_config:get(enabled).
sections(W)->[I || I<-maps:values(maps:get(items,W,#{})),maps:get(type,I)=:=mine_section].
index(Items)->maps:fold(fun(_,I,A)->index_put(A,I) end,#{},Items).
index_put(A,#{type:=mine_section,tile_x:=X,tile_y:=Y,id:=Id})->A#{{X,Y}=>(maps:get({X,Y},A,#{}))#{Id=>true}};
index_put(A,_)->A.
index_remove(A,#{type:=mine_section,tile_x:=X,tile_y:=Y,id:=Id})->case maps:remove(Id,maps:get({X,Y},A,#{})) of
    V when map_size(V)=:=0->maps:remove({X,Y},A);V->A#{{X,Y}=>V} end;
index_remove(A,_)->A.
at(W,X,Y)->case maps:find(mine_tiles,W) of
    {ok,Index}->[maps:get(Id,maps:get(items,W)) || Id<-maps:keys(maps:get({X,Y},Index,#{}))];
    error->[S||S<-sections(W),maps:get(tile_x,S)=:=X,maps:get(tile_y,S)=:=Y] end.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>none} end.
skill(P,S)->maps:get(S,maps:get(skills,P,#{}),1.0).
ensure(true,_)->ok;ensure(false,E)->throw({mining,E}).
label(700)-><<"Open mine">>;label(701)-><<"Mine forward">>;label(702)-><<"Mine upward">>;
label(703)-><<"Mine downward">>;label(704)-><<"Prospect">>;label(705)-><<"Install support">>;
label(706)-><<"Repair support">>;label(707)-><<"Remove support">>;label(708)-><<"Clear rubble">>;
label(A) when A>=710,A=<716->iolist_to_binary(["Prospect for ",yonder:item_name(lists:nth(A-709,yonder_geology:minerals()))]).
duration(A,P) when A>=700,A=<703 ->
    I=selected(P),Q=case maps:get(type,I) of metal_pickaxe->yonder_craft:effective_ql(I)*yonder_metal:effectiveness(I);_->1 end,
    %% A novice with a sound 10 QL iron pick takes 15 seconds before fatigue.
    Speed=max(0.0,min(1.0,((skill(P,mining)+Q)/2-5.5)/94.5)),
    round(yonder_mining_config:get(swing_max_ms)-Speed*(yonder_mining_config:get(swing_max_ms)-yonder_mining_config:get(swing_min_ms)));
duration(708,P)->case maps:get(type,selected(P)) of metal_pickaxe->yonder_mining_config:get(clear_pick_ms);_->yonder_mining_config:get(clear_hand_ms) end;
duration(A,_) when A=:=704;A>=710,A=<716->yonder_mining_config:get(prospect_ms);
duration(_,_) -> 30000.

actions(W,P,T)->case enabled() of false->[];true->
    [{A,menu_label(P,A)} || A<-lists:seq(700,708)++lists:seq(710,716),menu_check(W,P,A,T)=:=ok] end.
menu_check(W,P,A,T) when A=:=705;A=:=706 ->
    case plan(W,P,A,T,erlang:system_time(millisecond),menu) of {ok,_}->ok;E->E end;
menu_check(W,P,A,T)->check(W,P,A,T).
menu_label(P,A) when A=:=705;A=:=706 ->
    try support_materials(P,A),label(A)
    catch throw:{mining,E}->iolist_to_binary([label(A)," - ",E]) end;
menu_label(_,A)->label(A).
support_materials(P,A)->
    Needs=case A of 705->[{log,40.0},{large_nail,0.2}];706->[{log,20.0}];_->[] end,
    lists:foldl(fun({Type,Kg},Acc)->
        try yonder_expansion:consume_type(Acc,Type,Kg)
        catch throw:{expansion,_}->throw({mining,iolist_to_binary(["missing ",yonder:item_name(Type)])}) end
    end,P,Needs).
check(W,P,A,T)->case plan(W,P,A,T,erlang:system_time(millisecond),validate) of {ok,_}->ok;E->E end.
plan(W,P,A,T,Now,Alloc)->
    try
        ensure(enabled(),<<"Mining is not enabled">>),
        I=selected(P),
        ensure(maps:get(type,I)=:=hand orelse yonder_item:damage(I)<100,<<"The tool has broken">>),
        B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
        Out=action(W,P,A,T,Now,Alloc,B),After=maps:get(player,Out),
        {ok,Out#{messages=>[{inventory,After},{skills,After},{log,maps:get(text,Out,<<"Work complete.">>)}]}}
    catch throw:{mining,E}->{error,E};throw:{expansion,E}->{error,E} end.

action(W,P,A,T,Now,Alloc,B) when A>=700,A=<703 ->
    pick(P),{Old,C,Source}=excavation(W,P,A,T,Now,Alloc),
    case status(C,Now) of
        solid->mine_swing(W,P,Old,C,Source,Now,Alloc,B);
        open->ensure(Source=/=none,<<"This entrance is already open">>),
            {mine,_,D}=T,SM=maps:get(mining,Source),CM=maps:get(mining,C),
            ensure(not maps:is_key(D,maps:get(links,SM,#{})),<<"This passage is already connected">>),
            support_plan(W,put(put(B,Source,Source#{mining=>SM#{links=>(maps:get(links,SM,#{}))#{D=>maps:get(id,C)}}}),
                C,C#{mining=>CM#{links=>(maps:get(links,CM,#{}))#{opposite(D)=>maps:get(id,Source)}}}),Now);
        rubble->throw({mining,<<"Clear the rubble first">>})
    end;
action(W,P,A,T,Now,Alloc,B) when A=:=704;A>=710,A=<716 ->
    pick(P),{X,Y,Z}=prospect_origin(W,P,T,A,Now),
    case Alloc of validate->B;_->prospect(W,P,A,{X,Y,Z},Now,B) end;
action(W,P,A,{mine,Id,_},Now,Alloc,B) when A>=705,A=<708 ->
    C=section(W,Id),ensure(reachable(W,P,C),<<"Too far away or on another floor">>),
    M=maps:get(mining,C),St=status(C,Now),
    case A of
        708->ensure(St=:=rubble,<<"There is no rubble here">>),
            put(B,C,C#{mining=>M#{status=>open,collapse_at=>Now+yonder_mining_config:get(collapse_warning_ms)}});
        _->ensure(St=:=open,<<"Supports need an open section">>),
            ensure(lists:member(maps:get(type,selected(P)),[mallet,metal_hammer]),<<"Use a mallet or metal hammer">>),
            Until=maps:get(support_until,M,0),
            ensure(case A of 705->Until=:=0;_->Until>0 end,<<"Choose an appropriate support action">>),
            P1=case Alloc of menu->P;_->support_materials(P,A) end,
            End=case A of 707->0;_->Now+yonder_mining_config:get(support_life_ms) end,
            Plan=put(B#{player=>case Alloc of validate->P;_->P1 end},C,C#{mining=>M#{support_until=>End}}),
            support_plan(W,Plan,Now)
    end;
action(_,_,_,_,_,_,_)->throw({mining,<<"Choose rock or a mine face">>}).

pick(P)->ensure(maps:get(type,selected(P))=:=metal_pickaxe,<<"Use a metal pickaxe">>).
tick(P,S)->Skills=maps:get(skills,P),P#{skills=>Skills#{S=>yonder_craft:tick_skill(skill(P,S))}}.
wear(P)->yonder_expansion:wear(P,selected(P)).
section(W,Id)->case maps:get(Id,maps:get(items,W,#{}),none) of #{type:=mine_section}=S->S;_->throw({mining,<<"Mine section is loading">>}) end.
read(B,S)->B#{read_ground=>lists:keystore(maps:get(id,S),1,maps:get(read_ground,B),{maps:get(id,S),S})}.
put(B,Old,New)->Id=maps:get(id,New),B#{expected_ground=>lists:keystore(Id,1,maps:get(expected_ground,B),{Id,Old}),
    ground=>[{put,New}|[G || G={put,I}<-maps:get(ground,B),maps:get(id,I)=/=Id]],
    events=>[{spawn,New}|[E || E={spawn,I}<-maps:get(events,B),maps:get(id,I)=/=Id]]}.

excavation(W,P,700,{mine,Id,_},Now,_)->
    S=section(W,Id),ensure(maps:get(entrance,maps:get(mining,S),false) andalso maps:get(mine_cell,P,0)=:=0
        andalso reachable(W,P,S) andalso status(S,Now)=:=solid,<<"Choose an unfinished entrance">>),{S,S,none};
excavation(W,P,700,{tile,X,Y},Now,Alloc)->
    ensure(maps:get(mine_cell,P,0)=:=0,<<"Open entrances from the surface">>),
    ensure(yonder_map:tile_reach(maps:get(x,P),maps:get(y,P),X,Y,maps:get(width,W),maps:get(height,W)),<<"Too far away">>),
    ensure(yonder_map:face_material(maps:get(corners,W),X,Y)=:=rock,<<"Choose exposed rock">>),
    Existing=[S || S<-at(W,X,Y),status(S,Now)=:=solid,
        maps:get(entrance,maps:get(mining,S),false),maps:get(source_cell,maps:get(mining,S),0)=:=0],
    case Existing of
        [S|_]->{S,S,none};
        []->
            D=direction(maps:get(yaw,P,0.0)),{DX,DY}=delta(D),
            F=yonder_map:height_at(maps:get(corners,W),X+0.5-DX*0.5,Y+0.5-DY*0.5,maps:get(width,W),maps:get(height,W)),
            Front=[yonder_map:height_at(maps:get(corners,W),X+0.5+DX*0.5+DY*Side,
                Y+0.5+DY*0.5+DX*Side,maps:get(width,W),maps:get(height,W)) || Side<-[-0.5,0.5]],
            Rise=case lists:min(Front)>=F+4 of true->0;false->-1 end,
            create(W,X,Y,round(F*10)/10,Rise,D,true,none,Now,Alloc)
    end;
excavation(W,P,A,{mine,Id,D},Now,Alloc) when A>=701,A=<703,D>=0,D<4 ->
    S=section(W,Id),ensure(reachable(W,P,S),<<"Too far away or on another floor">>),
    case status(S,Now) of solid->
        M=maps:get(mining,S),ensure(maps:get(source_cell,M,0)=:=maps:get(mine_cell,P,0) andalso maps:get(mine_cell,P,0)>0,
            <<"Work from the connecting tunnel">>),
        ensure(A=:=case maps:get(rise,M) of 1->702;-1->703;_->701 end,<<"Continue the existing excavation direction">>),
        {S,S,section(W,maps:get(mine_cell,P))};
    _->excavate_from_open(W,P,A,S,D,Now,Alloc) end;
excavation(_,_,_,_,_,_)->throw({mining,<<"Choose an exposed rock tile or tunnel wall">>}).
excavate_from_open(W,_P,A,S,D,Now,Alloc)->
    ensure(status(S,Now)=:=open,<<"Clear this section first">>),
    {DX,DY}=delta(D),X=maps:get(tile_x,S),Y=maps:get(tile_y,S),
    SM=maps:get(mining,S),ensure(maps:get(rise,SM)=:=0 orelse D rem 2=:=maps:get(dir,SM) rem 2,
        <<"Start side passages from a level section">>),
    F=floor_at(S,X+0.5+DX*0.5,Y+0.5+DY*0.5),Rise=case A of 702->1;703->-1;_->0 end,
    create(W,X+DX,Y+DY,F,Rise,D,false,S,Now,Alloc).
create(W,X,Y,F,Rise,D,Entrance,Source,Now,Alloc)->
    ensure(X>=0 andalso Y>=0 andalso X<maps:get(width,W) andalso Y<maps:get(height,W),<<"World boundary">>),
    ensure(F+min(0,Rise)>=-1000,<<"The rock is too deep to mine">>),
    Joined=[S || S<-at(W,X,Y),status(S,Now)=/=solid,Source=/=none,
        begin {DX,DY}=delta(D), abs(floor_at(S,X+0.5-DX*0.5,Y+0.5-DY*0.5)-F)<0.01 andalso
            (maps:get(rise,maps:get(mining,S))=:=0 orelse D rem 2=:=maps:get(dir,maps:get(mining,S)) rem 2) end],
    Same=Joined++[S || S<-at(W,X,Y),
        abs(maps:get(floor,maps:get(mining,S))-F)<0.01,
        maps:get(dir,maps:get(mining,S))=:=D,maps:get(rise,maps:get(mining,S))=:=Rise],
    case Same of
        [S|_]->{S,S,Source};
        []->
            {Seed,Ref}=geology(W),Geo={X,Y,yonder_geology:floor_div(min(F,F+Rise),4)},
            Deposits=yonder_geology:deposits(Seed,{X,Y,element(3,Geo)*4},Ref,maps:get(width,W),maps:get(height,W)),
            Deposit=maps:get(Geo,Deposits,#{mineral=>rock,quality=>100.0,reserve=>800}),
            {AlongX,AlongY}=delta(D),
            Faces=maps:from_list([{FD,begin {FX,FY}=delta(FD),
                FaceZ=yonder_geology:floor_div(F+Rise*(0.5+(FX*AlongX+FY*AlongY)*0.5),4),
                maps:get(mineral,maps:get({X+FX,Y+FY,FaceZ},Deposits,#{mineral=>rock})) end}||FD<-lists:seq(0,3)]),
            Approach=Entrance orelse (Source=/=none andalso maps:get(entrance,maps:get(mining,Source),false)
                andalso Rise=:= -1 andalso min_ref(W,X,Y)<max(F,F+Rise)+4),
            M=#{floor=>F,rise=>Rise,dir=>D,entrance=>Approach,geological=>Geo,
                mineral=>maps:get(mineral,Deposit),faces=>Faces,quality=>maps:get(quality,Deposit),remaining=>maps:get(reserve,Deposit),initial_reserve=>maps:get(reserve,Deposit),
                status=>solid,links=>#{},support_until=>0,collapse_at=>0,created_at=>Now,
                source_cell=>case Source of none->0;_->maps:get(id,Source) end},
            New=#{id=>case Alloc of validate->0;_->Alloc() end,type=>mine_section,material=>stone,quality=>1.0,
                weight=>1.0,damage=>0,tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,fixed=>true,mining=>M},
            ensure(Approach orelse min_ref(W,X,Y)>=max(F,F+Rise)+4,<<"Not enough rock above the ceiling">>),
            ensure(not lists:any(fun(S)->not disjoint(New,S) end,at(W,X,Y)),<<"Another tunnel or excavation occupies this rock">>),
            {absent,New,Source}
    end.
min_ref(W,X,Y)->lists:min([yonder_map:corner_rock(yonder_terrain:get({X+DX,Y+DY},maps:get(corners,W)))*0.1 || DX<-[0,1],DY<-[0,1]]).
disjoint(A,B)->maps:get(tile_x,A)=/=maps:get(tile_x,B) orelse maps:get(tile_y,A)=/=maps:get(tile_y,B) orelse
    begin {AL,AH}=bounds(A),{BL,BH}=bounds(B),AH+1=<BL orelse BH+1=<AL end.
bounds(#{mining:=#{floor:=F,rise:=R}})->{min(F,F+R),max(F,F+R)+3}.
claims(#{type:=mine_section,mining:=M}=C)->
    {L,H}=bounds(C),X=maps:get(tile_x,C),Y=maps:get(tile_y,C),
    [iolist_to_binary(io_lib:format("mine:~B:~B:~B",[X,Y,Z])) || Z<-lists:seq(floor(L),ceil(H+1)-1)]++
    [iolist_to_binary(io_lib:format("ore:~B:~B:~B",tuple_to_list(maps:get(geological,M))))];
claims(_)->[].

%% Yaw can accumulate multiple turns; rem preserves the sign of its dividend.
direction(Yaw)->((round(Yaw/(math:pi()/2)) rem 4)+4) rem 4.
delta(0)->{0,1};delta(1)->{1,0};delta(2)->{0,-1};delta(3)->{-1,0}.
opposite(D)->(D+2) rem 4.
floor_at(#{tile_x:=X,tile_y:=Y,mining:=#{floor:=F,rise:=R,dir:=D}},PX,PY)->
    {DX,DY}=delta(D),F+R*(0.5+DX*(PX-X-0.5)+DY*(PY-Y-0.5)).
status(#{mining:=#{status:=solid}},_)->solid;
status(#{mining:=#{status:=rubble}},_)->rubble;
status(#{mining:=M},Now)->case maps:get(collapse_at,M,0) of 0->open;T when T=<Now->rubble;_->open end.
reachable(W,P,C)->maps:get(mine_cell,P,0)=:=maps:get(id,C) orelse
    (maps:get(mine_cell,P,0)>0 andalso maps:get(source_cell,maps:get(mining,C),0)=:=maps:get(mine_cell,P,0)) orelse
    case maps:get(maps:get(mine_cell,P,0),maps:get(items,W,#{}),none) of
        #{mining:=M}->lists:member(maps:get(id,C),maps:values(maps:get(links,M,#{})));
        _->false end orelse
    (maps:get(mine_cell,P,0)=:=0 andalso maps:get(entrance,maps:get(mining,C),false) andalso
    abs(maps:get(x,P)-maps:get(tile_x,C)-0.5)=<1.5 andalso abs(maps:get(y,P)-maps:get(tile_y,C)-0.5)=<1.5).
can_target(W,P,{mine,Id,_})->case maps:find(Id,maps:get(items,W,#{})) of {ok,C}->reachable(W,P,C);_->false end;
can_target(_,P,{tile,_,_})->maps:get(mine_cell,P,0)=:=0;
can_target(_,P,{edge,_,_,_})->maps:get(mine_cell,P,0)=:=0;
can_target(_,P,{wall,_,_,_})->maps:get(mine_cell,P,0)=:=0;
can_target(_,P,{tree,_})->maps:get(mine_cell,P,0)=:=0;
can_target(W,P,{player,Id})->case maps:find(Id,maps:get(players,W,#{})) of {ok,I}->same_floor(P,I);_->false end;
can_target(_,_,_)->true.
same_floor(P,I)->maps:get(mine_cell,P,0)=:=maps:get(mine_cell,I,0).
locate(I,P)->I#{mine_cell=>maps:get(mine_cell,P,0),floor_z=>maps:get(floor_z,P,0.0)}.
items_reachable(W,P,I) when is_map(I)->same_floor(P,I) orelse case maps:get(maps:get(mine_cell,P,0),maps:get(items,W,#{}),none) of
    #{mining:=M}->lists:member(maps:get(mine_cell,I,0),maps:values(maps:get(links,M,#{}))) andalso
        case maps:get(maps:get(mine_cell,I,0),maps:get(items,W),none) of
            #{mining:=_}=C->status(C,erlang:system_time(millisecond))=:=open;_->false end;
    _->false end;
items_reachable(_,_,_)->false.
light_ms(#{inventory:=Items},Now)->lists:max([0|[light_ms(I,Now)||I<-Items,maps:get(type,I)=:=candle]]);
light_ms(#{lit:=true}=I,Now)->max(0,maps:get(fuel_ms,I,0)-max(0,Now-maps:get(heat_tick,I,Now)));
light_ms(_,_) -> 0.

move(W,P,X,Y,Now)->
    case enabled() orelse maps:get(mine_cell,P,0)=/=0 of false->P#{x=>X,y=>Y};true->move_ready(W,P,X,Y,Now) end.
move_ready(W,P,X,Y,Now)->
    Id=maps:get(mine_cell,P,0),Current=maps:get(Id,maps:get(items,W,#{}),none),
    case {Id,Current,Current=/=none andalso status(Current,Now)=:=rubble} of
        {N,none,_} when N>0->P;
        {_,_,true}->CX=maps:get(tile_x,Current)+0.5,CY=maps:get(tile_y,Current)+0.5,
            P#{x=>CX,y=>CY,floor_z=>floor_at(Current,CX,CY)};
        _->move_open(W,P,X,Y,Now,Id,Current)
    end.
move_open(W,P,X,Y,Now,Id,Current)->
    Candidates=[S || S<-at(W,floor(X),floor(Y)),status(S,Now)=:=open],
    Match=[S || S<-Candidates,case Current of none->
        maps:get(entrance,maps:get(mining,S),false) andalso abs(floor_at(S,X,Y)-yonder_map:height_at(maps:get(corners,W),maps:get(x,P),maps:get(y,P),maps:get(width,W),maps:get(height,W)))<0.5;
        _->maps:get(id,S)=:=Id orelse lists:member(maps:get(id,S),maps:values(maps:get(links,maps:get(mining,Current),#{}))) end],
    case Match of
        [C|_]->{SX,SY}=wall_clear(W,C,X,Y,Now),
            P#{x=>SX,y=>SY,mine_cell=>maps:get(id,C),floor_z=>floor_at(C,SX,SY)};
        [] when Id=:=0->P#{x=>X,y=>Y};
        []->case Current of
            #{mining:=#{entrance:=true}}->
                F=floor_at(Current,X,Y),Surface=yonder_map:height_at(maps:get(corners,W),X,Y,maps:get(width,W),maps:get(height,W)),
                case abs(F-Surface)<0.4 of true->P#{x=>X,y=>Y,mine_cell=>0,floor_z=>0.0};false->P end;
            _->P
        end
    end.

%% Keep the first-person near clip plane inside rock walls. Open seams and the
%% surface-facing entrance edge have no inset, so movement remains continuous.
wall_clear(W,C,X,Y,Now)->M=maps:get(mining,C),TX=maps:get(tile_x,C),TY=maps:get(tile_y,C),
    Closed=fun(D)->not ((maps:get(entrance,M,false) andalso D=:=opposite(maps:get(dir,M))) orelse
        case maps:get(maps:get(D,maps:get(links,M,#{}),0),maps:get(items,W),none) of
            none->false;N->status(N,Now)=:=open end) end,
    Pad=fun(D)->case Closed(D) of true->0.04;false->0.0 end end,
    {max(TX+Pad(3),min(TX+1-Pad(1),X)),max(TY+Pad(2),min(TY+1-Pad(0),Y))}.

support_plan(W,B,Now)->
    Changed=[I || {put,I}<-maps:get(ground,B)],All=maps:merge(maps:get(items,W),maps:from_list([{maps:get(id,I),I}||I<-Changed])),
    Affected=lists:usort(lists:append([[maps:get(id,I)|maps:values(maps:get(links,maps:get(mining,I),#{}))] || I<-Changed])),
    lists:foldl(fun(Id,A)->C=maps:get(Id,All),M=maps:get(mining,C),
        Neighbours=[maps:get(N,All) || N<-maps:values(maps:get(links,M,#{})),maps:is_key(N,All)],
        End=lists:max([maps:get(support_until,maps:get(mining,N),0)||N<-[C|Neighbours]]),
        Original=maps:get(Id,maps:get(items,W),absent),
        Warning=yonder_mining_config:get(collapse_warning_ms),
        Deadline=case End>Now of true->End+Warning;false->min(maps:get(collapse_at,M,Now+Warning),Now+Warning) end,
        St=case Original of #{mining:=#{status:=solid}}->maps:get(status,M);#{mining:=_}->status(Original,Now);_->maps:get(status,M) end,
        Updated=C#{mining=>M#{collapse_at=>Deadline,status=>St}},
        lists:foldl(fun(N,Acc)->read(Acc,maps:get(maps:get(id,N),maps:get(items,W),N)) end,
            put(A,Original,Updated),Neighbours)
    end,B,Affected).

prospect_origin(W,P,{tile,X,Y},704,_)->
    ensure(maps:get(mine_cell,P,0)=:=0,<<"Choose a mineral underground">>),
    ensure(yonder_map:face_material(maps:get(corners,W),X,Y)=:=rock,<<"Prospect exposed rock">>),
    ensure(yonder_map:tile_reach(maps:get(x,P),maps:get(y,P),X,Y,maps:get(width,W),maps:get(height,W)),<<"Too far away">>),
    {X+0.5,Y+0.5,yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W))};
prospect_origin(W,P,{mine,Id,_},A,_) when A>=710,A=<716->C=section(W,Id),ensure(reachable(W,P,C),<<"Too far away">>),
    ensure(maps:get(mine_cell,P,0)>0,<<"Search for individual minerals from inside the mine">>),
    {maps:get(x,P),maps:get(y,P),maps:get(floor_z,P,maps:get(floor,maps:get(mining,C)))};
prospect_origin(_,_,_,_,_)->throw({mining,<<"Choose an exposed rock tile or an underground mineral search">>}).
distance({X,Y,Z},{A,B,C})->math:sqrt(math:pow((X-A)*4,2)+math:pow((Y-B)*4,2)+math:pow(Z-C,2)).
prospect_text([],_,_,_)-><<"No remaining mineral deposits detected within 32 metres.">>;
prospect_text(Hits,{_,_,Z},_,704)->
    Types=lists:usort([{maps:get(mineral,D),max(0,floor((Z-CZ*4-2)/16))} || {_,{_,_,CZ},D}<-Hits]),
    iolist_to_binary(lists:join("; ",[io_lib:format("~s: ~B-~B metres below",[yonder:item_name(T),B*16,(B+1)*16]) || {T,B}<-Types]));
prospect_text([{Dist,{X,Y,Z},D}|_],{PX,PY,PZ},Skill,_)->
    Step=case Skill>=70 of true->4;false->case Skill>=30 of true->8;false->16 end end,
    N=floor(Dist/Step),DX=X+0.5-PX,DY=Y+0.5-PY,
    Bearing=case Skill>=30 of true->lists:nth(1+((round(math:atan2(DX,DY)/(math:pi()/4))+8) rem 8),[north,northeast,east,southeast,south,southwest,west,northwest]);
        false->case abs(DX)>abs(DY) of true->case DX>0 of true->east;false->west end;false->case DY>0 of true->north;false->south end end end,
    Vertical=case Z*4+2-PZ of V when V>2->above;V when V< -2->below;_->level end,
    Q=maps:get(quality,D),Quality=case Skill>=70 of true->io_lib:format("; estimated QL ~B (+/-5)",[round(Q/10)*10]);false->case Skill>=30 of true->["; ",quality_band(Q)];false->[] end end,
    iolist_to_binary(io_lib:format("~s: ~s, ~s, ~B-~B metres~s.",[yonder:item_name(maps:get(mineral,D)),Bearing,Vertical,N*Step,(N+1)*Step,Quality])).
quality_band(Q) when Q<25->"poor quality";quality_band(Q) when Q<50->"fair quality";quality_band(Q) when Q<75->"good quality";quality_band(_)->"excellent quality".
reserve_band(0)->"exhausted";reserve_band(N) when N<800->"small";reserve_band(N) when N<1600->"medium";reserve_band(_)->"large".
examine(W,_P,{mine,Id,Face})->C=section(W,Id),M=maps:get(mining,C),Now=erlang:system_time(millisecond),
    Deposit=case status(C,Now)=:=open andalso Face>=0 andalso Face<4 andalso not maps:is_key(Face,maps:get(links,M,#{})) of
        true->{DX,DY}=delta(Face),X=maps:get(tile_x,C)+DX,Y=maps:get(tile_y,C)+DY,
            case X>=0 andalso Y>=0 andalso X<maps:get(width,W) andalso Y<maps:get(height,W) of
                true->{Seed,Ref}=geology(W),Z=yonder_geology:floor_div(floor_at(C,X+0.5-DX*0.5,Y+0.5-DY*0.5),4),
                    D=yonder_geology:sample(Seed,{X,Y,Z},Ref,maps:get(width,W),maps:get(height,W)),
                    case [maps:get(mining,S)||S<-at(W,X,Y),maps:get(geological,maps:get(mining,S))=:={X,Y,Z}] of
                        [Existing|_]->Existing;_->D#{remaining=>maps:get(reserve,D)} end;
                false->M end;
        false->M end,
    iolist_to_binary(io_lib:format("Mine section: ~s. ~s, ~s. Reserve: ~s. Support: ~B days remaining. Collapse warning: ~B seconds.",
        [status(C,Now),yonder:item_name(maps:get(mineral,Deposit)),quality_band(maps:get(quality,Deposit)),
        reserve_band(maps:get(remaining,Deposit)),
        max(0,maps:get(support_until,M,0)-Now) div 86400000,
        case maps:get(warning,visual(C,Now)) of true->max(0,maps:get(collapse_at,M,0)-Now) div 1000;false->0 end]));
examine(_,_,_)-><<>>.

%% Rendering is deliberately a projection: never transmit reserves, hidden vein
%% coordinates, generation seed or the quality ceiling in the geometry stream.
visual(#{mining:=M}=I,Now)->#{floor=>maps:get(floor,M),rise=>maps:get(rise,M),dir=>maps:get(dir,M),
    entrance=>maps:get(entrance,M),status=>status(I,Now),links=>maps:get(links,M,#{}),
    supported=>maps:get(support_until,M,0)>Now,worn=>maps:get(support_until,M,0)-Now<yonder_mining_config:get(support_warning_ms),
    mineral=>maps:get(mineral,M),faces=>maps:get(faces,M,#{}),
    warning=>status(I,Now)=:=open andalso maps:get(collapse_at,M,0)-Now=<yonder_mining_config:get(collapse_warning_ms)}.

load_reference(_,none)->0;
load_reference(Key,{Seed,Pages})->
    Freed=clear_cache(Key),put({?MODULE,seed},Seed),
    put({?MODULE,reference_owner,Key},[{X,Y} || {X,Y,_}<-Pages]),
    lists:sum([begin RK={?MODULE,reference,{X,Y}},
        case get(RK) of
            undefined->put(RK,{Bin,#{Key=>true}}),byte_size(Bin)+256+96;
            {Existing,Owners}->put(RK,{Existing,Owners#{Key=>true}}),96
        end
    end || {X,Y,Bin}<-Pages])-Freed.
clear_cache(Key)->case erase({?MODULE,reference_owner,Key}) of undefined->0;Keys->
    lists:sum([begin RK={?MODULE,reference,K},case get(RK) of
        {Bin,Owners}->case maps:remove(Key,Owners) of
            O when map_size(O)=:=0->erase(RK),byte_size(Bin)+256+96;
            O->put(RK,{Bin,O}),96 end;
        _->0 end end||K<-Keys]) end.

geology(W)->
    case maps:find(geology,W) of {ok,{Seed,Ref}}->{Seed,Ref};error->
        P=case get({?MODULE,seed}) of undefined->throw({mining,<<"Geology is loading">>});V->V end,
        Ref=fun(X,Y)->
            {CX,CY,I}=yonder_ymap_stream:owner(maps:get(width,W),maps:get(height,W),trunc(X),trunc(Y)),
            case get({?MODULE,reference,{CX,CY}}) of undefined->throw({mining,<<"Nearby geology is loading">>});{Bin,_}->
                <<_:5/binary,R:32/little-signed>>=binary:part(Bin,I*9,9),R*0.1 end end,
        {P,Ref}
    end.

mine_swing(W,P,Old,C,Source,Now,Alloc,B)->
    M=maps:get(mining,C),ensure(status(C,Now)=:=solid,<<"This section is already open">>),
    Kg=min(20,maps:get(remaining,M)),Left=maps:get(remaining,M)-Kg,
    Total=initial_reserve(W,M),
    M1=M#{remaining=>Left,initial_reserve=>Total,status=>case Left of 0->open;_->solid end},
    Open=C#{mining=>M1#{collapse_at=>case Left of 0->Now+yonder_mining_config:get(collapse_warning_ms);_->0 end}},
    P1=case Alloc of validate->P;_->
        Q=yonder_craft:roll_quality(skill(P,mining),maps:get(quality,M)),
        Item=yonder_item:new(Alloc(),maps:get(mineral,M),Q,float(Kg)),
        {Seed,_}=geology(W),
        Reward=case yonder_goldsmithing:find(Seed,maps:get(geological,M),maps:get(remaining,M),Kg,Total) of
            none->yonder_player:add_item(P,Item);
            Found->Gem=maps:merge(yonder_item:new(Alloc(),rough_gem,maps:get(quality,Found),maps:get(weight,Found)),Found),
                yonder_player:add_item(yonder_player:add_item(P,Item),Gem) end,
        tick(wear(Reward),mining) end,
    Text=io_lib:format("Mined ~B kg of ~s. Reserve: ~s.",[Kg,yonder:item_name(maps:get(mineral,M)),reserve_band(Left)]),
    Progress=excavation_progress(Total,maps:get(remaining,M),Left),
    Previous=maps:from_keys([maps:get(id,I)||I<-maps:get(inventory,P)],true),
    GemText=[[" You discover a rough gem!",yonder_goldsmithing:describe(I)]||I<-maps:get(inventory,P1),maps:get(type,I)=:=rough_gem,not maps:is_key(maps:get(id,I),Previous)],
    B1=put(B#{player=>P1,text=>iolist_to_binary([Text,Progress,GemText])},Old,Open),
    case Source of none->B1;S->
        SM=maps:get(mining,S),D=maps:get(dir,M),
        %% Link only when excavation is finished, and validate the source's
        %% revision in the same transaction as the reward and destination.
        case Left of
            0->S1=S#{mining=>SM#{links=>(maps:get(links,SM,#{}))#{D=>maps:get(id,C)}}},
                N1=Open#{mining=>(maps:get(mining,Open))#{links=>#{opposite(D)=>maps:get(id,S)}}},
                support_plan(W,put(put(B1,Old,N1),S,S1),Now);
            _->read(B1,S)
        end
    end.

%% Older excavations recover their original reserve from the immutable geology.
%% Persist it with the next swing so milestones survive restarts and shared work.
initial_reserve(W,M)->case maps:find(initial_reserve,M) of
    {ok,N}->N;
    error->{Seed,Ref}=geology(W),
        D=yonder_geology:sample(Seed,maps:get(geological,M),Ref,maps:get(width,W),maps:get(height,W)),
        max(maps:get(remaining,M),maps:get(reserve,D))
end.
excavation_progress(_,_,0)-><<" The last slab breaks free, opening the passage.">>;
excavation_progress(Total,Before,After)->
    Old=(Total-Before)*5 div Total,New=(Total-After)*5 div Total,
    case New>Old of
        false-><<>>;
        true->case New of
            1-><<" A web of cracks spreads through the rock. About a fifth of the way through.">>;
            2-><<" Larger flakes break away beneath your pick. About two fifths cleared.">>;
            3-><<" Deep fractures run through the face. About three fifths cleared.">>;
            4-><<" The remaining rock sounds hollow under your blows. About four fifths cleared.">>
        end
    end.

prospect(W,P,A,{X,Y,Z},_Now,B)->
    {Seed,Ref}=geology(W),Ds=yonder_geology:deposits(Seed,{X,Y,Z},Ref,maps:get(width,W),maps:get(height,W)),
    Used=maps:from_list([{maps:get(geological,maps:get(mining,S)),maps:get(remaining,maps:get(mining,S))} || S<-sections(W)]),
    Mineral=case A of 704->all;_->lists:nth(A-709,yonder_geology:minerals()) end,
    Hits=lists:sort([{distance({X,Y,Z},{CX+0.5,CY+0.5,CZ*4+2}),C,D} ||
        {C={CX,CY,CZ},D}<-maps:to_list(Ds),maps:get(C,Used,maps:get(reserve,D))>0,
        (Mineral=:=all orelse maps:get(mineral,D)=:=Mineral),distance({X,Y,Z},{CX+0.5,CY+0.5,CZ*4+2})=<32]),
    Text=prospect_text(Hits,{X,Y,Z},skill(P,prospecting),A),
    B#{player=>tick(wear(P),prospecting),text=>Text}.
