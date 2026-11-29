-module(yonder_vessel_actions).
-export([actions/3,label/1,duration/2,plan/7,drop/5,placement/4,clear/4,contribute/3,in_reach/2,collision_world/2,landing/2,landing/3]).

%% 800..804 choose a hull, 805 continue, 807 repair. 806/808/818 are retired.
%% 810..819 are passenger/control intents; 820..825 open holds.
label(A) when A>=800,A=<804->yonder:item_name(lists:nth(A-799,yonder_vessel:types()));
label(805)-><<"Continue shipbuilding">>;
label(807)-><<"Repair hull">>;
label(810)-><<"Board">>;
label(811)-><<"Disembark">>;
label(812)-><<"Take helm">>;
label(813)-><<"Leave helm">>;
label(814)-><<"Raise anchor">>;
label(815)-><<"Drop anchor">>;
label(816)-><<"Use oars">>;
label(817)-><<"Use sails">>;
label(819)-><<"Row / stop rowing">>;
label(A) when A>=820,A=<825->iolist_to_binary(io_lib:format("Open hold ~B",[A-819]));
label(A) when A>=826,A=<831->iolist_to_binary(io_lib:format("Load selected item into hold ~B",[A-825]));
label(832)-><<"Open animal feed compartment">>;
label(833)-><<"Load selected feed">>;
label(834)-><<"Load animal aboard">>;
label(835)-><<"Unload animal">>;
label(840)-><<"Deck cargo and animals">>;
label(_)-><<"Ship">>.
duration(A,P) when A=:=805;A=:=807->yonder_expansion:duration(414,P);
duration(_,_)->0.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>none,quality=>1.0} end.
builder(P)->lists:member(maps:get(type,selected(P)),[mallet,metal_hammer]).
actions(_W,P,{inv,Id})->case yonder_player:item_by_id(P,Id) of
    {ok,O}->I=selected(P),case lists:sort([maps:get(type,I),maps:get(type,O)])=:=[keel,stem_piece] andalso maps:get(id,I)=/=Id of
        true->[{A,label(A)}||A<-lists:seq(800,804)];false->[] end;
    _->[] end;
actions(W,P,{contained,Id})->actions(W,P,{item,Id});
actions(W,P,{item,Id})->case maps:get(Id,maps:get(items,W,#{}),none) of
    #{animal_owner:=Owner}->case Owner=:=maps:get(entity_id,P) of true->[{835,label(835)}];false->[] end;
    #{animal:=A}=Animal->case maps:get(owner,A)=:=maps:get(entity_id,P) of
        false->[];true->case maps:get(ship_id,Animal,0) of
            0->case candidate_ship(W,P,Animal) of none->[];_->[{834,label(834)}] end;
            _->[{835,label(835)}] end end;
    #{vessel:=V}=I->
        Build=case maps:get(launched,V) of false->case builder(P) of true->[805];false->[] end;true->[] end,
        Repair=[], %% Shared progressive Repair action (1402).
        Board=case maps:get(launched,V) orelse yonder_vessel:next_requirement(I)=:=none of false->[];true->case maps:get(ship_id,P,0)=:=Id of
            false->[810];true->[811]++case maps:get(helm,V) of 0->[812];H when H=:=map_get(id,P)->[813,case maps:get(anchored,V) of true->814;false->815 end]++case maps:get(rowing,yonder_vessel:spec(maps:get(type,I))) of true->[816]++case maps:get(type,I) of rowboat->[];_->[817] end;false->[] end;_->[] end
        end end,
        Holds=case maps:get(launched,V) of false->[];true->lists:seq(820,819+length(maps:get(holds,V))) end,
        Animals=case maps:get(launched,V) andalso maps:get(animals,yonder_vessel:spec(maps:get(type,I)))>0 of true->[832];false->[] end,
        Row=case maps:get(ship_id,P,0)=:=Id andalso maps:get(rowing,yonder_vessel:spec(maps:get(type,I))) of true->[819];false->[] end,
        [{A,label(A)}||A<-Build++Repair++Board++Holds++Animals++Row++case maps:get(launched,V) of true->[840];false->[] end];
    _->[] end;
actions(_,_,_)->[].

%% Debug grants (including older grants) are ordinary inventory items until
%% dropped. The hull and its holds are created in the same inventory transaction.
drop(W,P,Id,Pose,Alloc)->
    case yonder_transfer:drop(P,Id,Pose) of
        {error,_}=Error->Error;
        {ok,Plan}->try
            ensure(maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=0,
                <<"Disembark and return to the surface before placing a boat">>),
            [{put,Item}]=maps:get(ground,Plan),T=maps:get(type,Item),
            ensure(yonder_vessel:is_vessel(T) andalso not maps:is_key(vessel,Item),
                <<"That boat cannot be deployed">>),
            {Tx,Ty,Ox,Oy}=Pose,M=yonder_map:tile_metres(),Yaw=maps:get(yaw,P,0.0),
            Now=yonder_item:last_decay_ms(Item),
            Proposed=yonder_vessel:new(Id,T,{(Tx+Ox)*M,(Ty+Oy)*M},Yaw,Now),
            CW=collision_world(W,none),
            Hull=case yonder_vessel:sweep(Proposed,Proposed,fun(X,Y,D)->clear(CW,X,Y,D) end) of
                true->Proposed;
                false->case placement(W,P,T,Yaw) of
                    none->throw({expansion,<<"Not enough clear space to place this boat">>});
                    {X,Y,A}->yonder_vessel:new(Id,T,{X,Y},A,Now)
                end
            end,
            V=maps:get(vessel,Hull),
            Ship=complete((maps:merge(grounded(W,Hull),maps:with([identity,quality,material,weight,damage,last_decay_ms],Item)))#{vessel=>V#{remaining=>[]}},Now,Alloc),
            Base=yonder_economy:plan(P,maps:get(player,Plan),maps:get(messages,Plan)),
            {ok,(maps:merge(Base,maps:remove(move,Plan)))#{expansion=>true,read_ground=>[],
                ground=>[{put,Ship}],events=>[{spawn,Ship}]}}
        catch throw:{expansion,E}->{error,E} end
    end.

plan(W,P,A,T,Now,Alloc,Roll)->
    try
        ensure(lists:keymember(A,1,actions(W,P,T)),<<"That ship action is not available">>),
        B=(yonder_economy:plan(P,P,[]))#{expansion=>true,vessel_action=>true,vessel_control=>lists:member(A,[810,811,812,813,814,815,816,817]),read_ground=>[],now=>Now},
        N=perform(W,P,A,T,Now,Alloc,Roll,B),After=maps:get(player,N),
        Expected=[{Id,case Old of absent->absent;_->maps:get(Id,maps:get(stored_items,W,maps:get(items,W)),Old) end}||{Id,Old}<-maps:get(expected_ground,N)],
        {ok,N#{expected_ground=>Expected,messages=>maps:get(messages,N,[])++[{inventory,After},{skills,After},{log,maps:get(text,N,<<"Ship updated.">>)}]}}
    catch throw:{expansion,E}->{error,E} end.
perform(W,P,A,{inv,Id},Now,Alloc,_Roll,B) when A>=800,A=<804->
    {ok,O}=yonder_player:item_by_id(P,Id),I=selected(P),Type=lists:nth(A-799,yonder_vessel:types()),
    Pose=case maps:get(vessel_preview,P,none) of
        #{pose:=PreviewPose}->PreviewPose;
        _->placement(W,P,Type,maps:get(yaw,P,0.0)) end,
    ensure(Pose=/=none,<<"Find enough clear space for this hull">>),
    {X,Y,Yaw}=Pose,
    Proposed=yonder_vessel:new(0,Type,{X,Y},Yaw,Now),CW=collision_world(W,none),
    ensure(in_reach(P,Proposed) andalso
        yonder_vessel:sweep(Proposed,Proposed,fun(CX,CY,_)->placement_clear(CW,CX,CY) end),<<"The previewed placement is no longer clear or reachable">>),
    P1=maps:remove(vessel_preview,consume_component(consume_component(P,I),O)),
    %% The two particular selected components must still exist and be complete.
    ensure(yonder_item:weight(I)>=yonder_item:default_weight(maps:get(type,I)) andalso
        yonder_item:weight(O)>=yonder_item:default_weight(maps:get(type,O)),<<"Use two complete components">>),
    Ship=(grounded(W,yonder_vessel:new(Alloc(),Type,{X,Y},Yaw,Now)))#{quality=>(maps:get(quality,I)+maps:get(quality,O))/2},
    put(B#{player=>P1,text=><<"The keel is laid. Add framework with a mallet or hammer.">>},absent,yonder_item_identity:keel(Ship,P));
perform(W,P,A,{contained,Id},Now,Alloc,Roll,B)->perform(W,P,A,{item,Id},Now,Alloc,Roll,B);
perform(W,P,834,{item,Id},Now,_Alloc,_Roll,_B)->yonder_vessel_animals:load(W,P,maps:get(Id,maps:get(items,W)),Now);
perform(W,P,835,{item,Id},Now,_Alloc,_Roll,_B)->yonder_vessel_animals:unload(W,P,maps:get(Id,maps:get(items,W)),Now);
perform(W,P,A,{item,Id},Now,Alloc,Roll,B)->
    I=maps:get(Id,maps:get(items,W)),
    ensure(in_reach(P,I),<<"Too far from the ship">>),
    ensure(not (A>=820 andalso A=<840) orelse yonder_lock:allowed(P,I),<<"You need a matching key">>),
    case A of
        805->{P1,N}=case yonder_vessel:next_requirement(I) of
                 none->{P,I};_ ->contribute(P,I,Roll) end,
             put(B#{player=>P1},I,complete(N,Now,Alloc));
        _ when A>=820,A=<825->H=lists:nth(A-819,yonder_item:contents(I)),Hid=maps:get(id,H),
            B#{player=>P#{open_container=>Hid},settled_inventory=>true,messages=>[{container,Hid,yonder_item:display_name(H),yonder_item:contents(H)}]};
        _ when A>=826,A=<831->H=lists:nth(A-825,yonder_item:contents(I)),yonder_vessel_cargo:load(W,P,I,H);
        832->F=hd([C||C<-yonder_item:contents(I),maps:get(type,C)=:=animal_feeder]),
             B#{player=>P#{open_container=>maps:get(id,F)},settled_inventory=>true,messages=>[{container,maps:get(id,F),<<"Animal feed">>,yonder_item:contents(F)}]};
        833->F=hd([C||C<-yonder_item:contents(I),maps:get(type,C)=:=animal_feeder]),yonder_vessel_cargo:load(W,P,I,F);
        840->B#{player=>P#{open_container=>Id},settled_inventory=>true,messages=>[{container,Id,<<"Deck cargo and animals">>,[C||C<-yonder_item:contents(I),maps:is_key(ship_local,C)]}]};
        _->passenger(W,P,A,complete(I,Now,Alloc),B)
    end.
contribute(P,I,Roll)->
    ensure(builder(P),<<"Use a mallet or metal hammer">>),
    Requirement=yonder_vessel:next_requirement(I),
    ensure(Requirement=/=none,<<"All materials are already fitted">>),
    {K,N}=Requirement,
    Materials=case K of planking->[{plank,2.0},{large_nail,0.1}];_->[{K,yonder_item:default_weight(K)}] end,
    Spent=lists:foldl(fun({T,Kg},Acc)->yonder_expansion:consume_type(Acc,T,Kg) end,P,Materials),
    Tool=selected(P),Skills=maps:get(skills,P),Skill=maps:get(construction,Skills,1.0),
    RemainingWeights=maps:from_list([{maps:get(id,Q),yonder_item:weight(Q)}||Q<-maps:get(inventory,Spent)]),
    MaterialItems=[Q||Q<-maps:get(inventory,P),yonder_item:weight(Q)>maps:get(maps:get(id,Q),RemainingWeights,0.0)+0.000001],
    MaterialQuality=lists:sum([yonder_craft:effective_ql(Q)||Q<-MaterialItems])/max(1,length(MaterialItems)),
    S=yonder_vessel:spec(maps:get(type,I)),Chance=yonder_craft:success_chance((Skill+yonder_craft:effective_ql(Tool))/2,maps:get(difficulty,S),MaterialQuality),
    Success=case Roll of validate->true;success->true;fail->false;roll->rand:uniform()*100=<Chance end,
    P0=case Success of true->Spent;false->damage_materials(P,Materials) end,
    P1=yonder_expansion:wear(P0,Tool),V=maps:get(vessel,I),
    After=P1#{skills=>Skills#{construction=>yonder_craft:tick_skill(construction,Skill)}},
    case Success of
        false->{After,I};
        true->Remaining=lists:keyreplace(K,1,maps:get(remaining,V),{K,N-1}),
            Count=maps:get(contributions,V,0),Quality=(maps:get(quality,I)*(Count+2)+min(MaterialQuality,(Skill+yonder_craft:effective_ql(Tool))/2))/(Count+3),
            {After,I#{quality=>Quality,vessel=>V#{remaining=>Remaining,contributions=>Count+1}}}
    end.
damage_materials(P,Ms)->lists:foldl(fun({T,Kg},Acc)->
    {Out,_}=lists:foldl(fun(I,{P0,Need})->
        case maps:get(type,I)=:=T andalso Need>0 of false->{P0,Need};true->
            Weight=yonder_item:weight(I),
            P1=case yonder_item:apply_damage(I,1) of
                {ok,Next}->{ok,Q}=yonder_player:replace_id(P0,maps:get(id,I),Next),Q;
                {scrap,Next}->{ok,Q}=yonder_player:replace_id(P0,maps:get(id,I),Next),Q;
                gone->{ok,_,Q}=yonder_player:take_id(P0,maps:get(id,I)),Q end,
            {P1,Need-Weight} end
    end,{Acc,Kg},maps:get(inventory,Acc)),Out end,P,Ms).
passenger(W,P,A,#{vessel:=V,type:=T,id:=_Id}=I,B)->
    ensure(not lists:member(A,[814,815,816,817]) orelse yonder_lock:allowed(P,I),<<"You need a matching key">>),
    S=yonder_vessel:spec(T),Pid=maps:get(id,P),Ps=maps:get(passengers,V),Stopped=abs(maps:get(speed,V))<0.05,
    case A of
        810->
             ensure(Stopped andalso maps:get(ship_id,P,0)=:=0,<<"The ship must stop before boarding">>),
             ensure(map_size(Ps)<maps:get(people,S),<<"No passenger places available">>),
             Used=[maps:get(slot,Q)||Q<-maps:values(Ps)],Slot=hd(lists:seq(0,maps:get(people,S)-1)--Used),
             X=case Slot rem 2 of 0-> -0.35;_->0.35 end,Y=(Slot div 2)*0.7,
             {ok,Z}=yonder_vessel:deck_height(I,X,Y),
             Aft=#{x=>X,y=>Y,z=>Z,slot=>Slot,rowing=>false},
             CanHelm=maps:get(helm,V)=:=0 andalso yonder_lock:allowed(P,I),
             Station=case CanHelm of true->helm_station(I,Aft);false->Aft end,
             Helm=case CanHelm of true->Pid;false->maps:get(helm,V) end,
             put(B#{player=>attach(P,I,Station)},I,I#{vessel=>V#{helm=>Helm,passengers=>Ps#{Pid=>Station}}});
        811->ensure(Stopped,<<"Stop before disembarking">>),
             {X,Y}=case landing(W,I,80.0+maps:get(kg,yonder_strength:load(P))) of
                 none->yonder_vessel:local_to_world(I,maps:get(beam,S)/2+0.8,0.0);
                 Landing->Landing end,
             detach(B,P,I,X,Y);
        812->ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
             ensure(maps:get(helm,V)=:=0 andalso yonder_vessel:ready(I),<<"The helm is occupied or the hull disabled">>),
             Local=maps:get(Pid,Ps),
             Station=helm_station(I,Local),
             put(B#{player=>attach(P,I,Station),vessel_station=>true},I,
                 I#{vessel=>V#{helm=>Pid,passengers=>Ps#{Pid=>Station}}});
        813->put(B,I,I#{vessel=>V#{helm=>0}});
        814->ensure(yonder_vessel:ready(I),<<"Repair the hull first">>),put(B,I,I#{vessel=>V#{anchored=>false}});
        815->ensure(Stopped,<<"Stop before anchoring">>),put(B,I,I#{vessel=>V#{anchored=>true}});
        816->put(B,I,yonder_vessel:set_mode(I,rowing));
        817->put(B,I,yonder_vessel:set_mode(I,sailing));
        819->Q=maps:get(Pid,Ps),Next=Q#{rowing=>not maps:get(rowing,Q,false)},
            put(B#{player=>P#{ship_local=>Next}},I,I#{vessel=>V#{passengers=>Ps#{Pid=>Next}}})
    end.
attach(P,I,A)->{X,Y}=yonder_vessel:local_to_world(I,maps:get(x,A),maps:get(y,A)),M=yonder_map:tile_metres(),
    P#{ship_id=>maps:get(id,I),ship_local=>A,x=>X/M,y=>Y/M,z=>yonder_vessel:base_z(I)+maps:get(z,A),mine_cell=>0,locomotion=>#{mode=>walking,z=>yonder_vessel:base_z(I)+maps:get(z,A),vx=>0.0,vy=>0.0,vz=>0.0,peak=>0.0}}.
detach(B,P,#{id:=Id,vessel:=V}=I,X,Y)->
    M=yonder_map:tile_metres(),Pid=maps:get(id,P),
    V1=V#{passengers=>maps:remove(Pid,maps:get(passengers,V))},
    N=case maps:get(helm,V)=:=Pid of true->I#{vessel=>V1#{helm=>0,anchored=>true,speed=>0.0}};false->I#{vessel=>V1} end,
    Z=maps:get(z,P,yonder_map:height_to_m(yonder_map:water_height())),
    put(B#{player=>P#{ship_id=>0,ship_local=>#{},x=>X/M,y=>Y/M,z=>Z,mine_cell=>0,locomotion=>#{mode=>falling,z=>Z,vx=>0.0,vy=>0.0,vz=>0.0,peak=>Z}},detached_ship=>Id},I,N).
put(B,Old,New)->Id=maps:get(id,New),
    B#{expected_ground=>maps:get(expected_ground,B)++[{Id,Old}],ground=>maps:get(ground,B)++[{put,New}],
        events=>maps:get(events,B)++[{spawn,New}]}.

helm_station(#{type:=T}=I,Local)->
    Y=case T of rowboat-> -0.8;small_sailing_boat-> -2.0;caravel-> -5.7;carrack-> -8.5;galleon-> -10.0 end,
    {ok,Z}=yonder_vessel:deck_height(I,0.0,Y),Local#{x=>0.0,y=>Y,z=>Z}.

complete(#{vessel:=#{launched:=true}}=I,_,_)->I;
complete(#{id:=Id,type:=T,vessel:=V}=I,Now,Alloc)->
    case yonder_vessel:next_requirement(I) of
        none->Holds=[(yonder_item:new(Alloc(),ship_hold,10.0,1.0))#{fixed=>true,ship_id=>Id,hold_capacity=>C,contents=>[],last_decay_ms=>Now}||C<-yonder_vessel:hold_capacities(T)],
            Feed=case maps:get(animals,yonder_vessel:spec(T))>0 of false->[];true->[(yonder_item:new(Alloc(),animal_feeder,10.0,1.0))#{fixed=>true,ship_id=>Id,hold_capacity=>60,contents=>[],last_decay_ms=>Now}] end,
            Fid=case Feed of []->0;[F]->maps:get(id,F) end,
            yonder_item_identity:completed(I#{vessel=>V#{launched=>true,holds=>[maps:get(id,H)||H<-Holds],feed=>Fid},contents=>Holds++Feed},Now);
        _->I
    end.

ensure(true,_)->ok;ensure(false,E)->throw({expansion,E}).
in_reach(P,I)->
    M=yonder_map:tile_metres(),{X,Y}=yonder_vessel:world_to_local(I,maps:get(x,P)*M,maps:get(y,P)*M),S=yonder_vessel:spec(maps:get(type,I)),
    Base=yonder_vessel:base_z(I),
    Z=case P of #{locomotion:=#{z:=LZ}}->LZ;_->maps:get(z,P,Base) end,
    %% Passengers can reach their own deck even on tall vessels. Boarding and
    %% shore access must also be within reach of the hull vertically.
    HeightReach=maps:get(ship_id,P,0)=:=maps:get(id,I) orelse abs(Z-Base)=<M,
    maps:get(mine_cell,P,0)=:=0 andalso HeightReach andalso
        abs(X)=<maps:get(beam,S)/2+M andalso abs(Y)=<maps:get(length,S)/2+M.
placement(W,P,T,Yaw)->
    S=yonder_vessel:spec(T),M=yonder_map:tile_metres(),PX=maps:get(x,P)*M,PY=maps:get(y,P)*M,
    D=maps:get(beam,S)/2+1.5,
    CW=collision_world(W,none),
    Poses=[{PX+math:cos(Yaw)*D*Side,PY-math:sin(Yaw)*D*Side,Yaw}||Side<-[1,-1]],
    case [Pose||{X,Y,A}=Pose<-Poses,I<-[yonder_vessel:new(0,T,{X,Y},A,0)],yonder_vessel:sweep(I,I,fun(CX,CY,_)->placement_clear(CW,CX,CY) end)] of
        [H|_]->H;_->none end.
placement_clear(W,X,Y)->
    M=yonder_map:tile_metres(),TX=X/M,TY=Y/M,
    TX>=0 andalso TY>=0 andalso TX<maps:get(width,W) andalso TY<maps:get(height,W) andalso
    not yonder_environment:thick(maps:get(ice,yonder_environment_cache:cell(TX,TY))) andalso
    not maps:is_key({floor(TX),floor(TY)},maps:get(vessel_obstacles,W,#{})) andalso wall_clear(W,TX,TY).
grounded(W,I)->
    M=yonder_map:tile_metres(),
    Heights=[yonder_map:height_at(maps:get(corners,W),X/M,Y/M,maps:get(width,W),maps:get(height,W))||{X,Y}<-yonder_vessel:footprint(I)],
    Draft=maps:get(draft,yonder_vessel:spec(maps:get(type,I))),
    I#{floor_z=>max(yonder_map:height_to_m(yonder_map:water_height()),lists:max(Heights)+Draft)}.
clear(W,X,Y,D)->
    M=yonder_map:tile_metres(),
    placement_clear(W,X,Y) andalso not yonder_environment:thick(maps:get(ice,yonder_environment_cache:cell(X/M,Y/M))) andalso
    try yonder_map:height_to_m(yonder_map:water_height())-yonder_map:height_at(maps:get(corners,W),X/M,Y/M,maps:get(width,W),maps:get(height,W))>=D
    catch _:_ ->false end.
landing(W,I)->landing(W,I,120.0).
landing(W,I,Kg)->
    S=yonder_vessel:spec(maps:get(type,I)),B=maps:get(beam,S)/2,
    Points=[yonder_vessel:local_to_world(I,Side*(B+Step),0.0)||Step<-[0.5,1.0,2.0,3.0],Side<-[1,-1]],
    M=yonder_map:tile_metres(),
    case [P||{X,Y}=P<-Points,X>=0,Y>=0,X/M<maps:get(width,W),Y/M<maps:get(height,W),
         safe_land(W,X,Y,maps:get(deck,S),Kg)] of [H|_]->H;_->none end.

consume_component(P,I)->
    Id=maps:get(id,I),Kg=yonder_item:default_weight(maps:get(type,I)),
    ensure(yonder_item:weight(I)+0.000001>=Kg,<<"Use complete keel and stem components">>),
    Left=yonder_item:weight(I)-Kg,
    case Left<yonder_item:min_weight(I) of
        true->{ok,_,N}=yonder_player:take_id(P,Id),N;
        false->{ok,N}=yonder_player:replace_id(P,Id,I#{weight=>Left}),N
    end.

safe_land(W,X,Y,Deck,Kg)->
    M=yonder_map:tile_metres(),TX=X/M,TY=Y/M,
    try
        true=TX>=0 andalso TY>=0 andalso TX<maps:get(width,W) andalso TY<maps:get(height,W),
        Z=yonder_map:height_at(maps:get(corners,W),TX,TY,maps:get(width,W),maps:get(height,W)),
        Water=yonder_map:height_to_m(yonder_map:water_height()),
        Ice=maps:get(ice,yonder_environment_cache:cell(TX,TY)),
        (Z>=Water orelse yonder_environment:holds(Ice,Kg,0.0)) andalso Z=<Water+Deck+0.6 andalso wall_clear(W,TX,TY)
    catch _:_ -> false end.
wall_clear(W,X,Y)->
    Walls=maps:merge(maps:get(walls,W,#{}),maps:get(expansion_walls,W,#{})),
    Tx=floor(X),Ty=floor(Y),Pad=0.1,
    not ((X-Tx<Pad andalso maps:is_key({v,Tx,Ty},Walls)) orelse
        (Tx+1-X<Pad andalso maps:is_key({v,Tx+1,Ty},Walls)) orelse
        (Y-Ty<Pad andalso maps:is_key({h,Tx,Ty},Walls)) orelse
        (Ty+1-Y<Pad andalso maps:is_key({h,Tx,Ty+1},Walls))).
collision_world(W,Ignore)->
    Cells=maps:fold(fun(Id,I,Acc)->
        case Id=:=Ignore orelse maps:get(ship_id,I,0)>0 orelse maps:get(mine_cell,I,0)=/=0 of
            true->Acc;
            false->case I of
                #{vessel:=_}->M=yonder_map:tile_metres(),
                    maps:merge(Acc,maps:from_keys([{floor(X/M),floor(Y/M)}||{X,Y}<-yonder_vessel:footprint(I)],true));
                #{fixed:=true,tiles:=Tiles}->maps:merge(Acc,maps:from_keys(Tiles,true));
                #{fixed:=true,tile_x:=X,tile_y:=Y}->Acc#{{X,Y}=>true};
                _->Acc
            end
        end
    end,#{},maps:get(items,W,#{})),
    TreeCells=maps:fold(fun(_,T,A)->case T of #{tile_x:=X,tile_y:=Y}->A#{{X,Y}=>true};_->A end end,Cells,maps:get(trees,W,#{})),
    W#{vessel_obstacles=>TreeCells}.

candidate_ship(W,P,A)->yonder_vessel_animals:candidate(W,P,A).
