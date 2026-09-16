-module(yonder_combat).
%% Pure rules. Positions are tile units; all configured distances are metres.
-export([cfg/1,weapon/1,reach/1,equipment/1,equipped/2,equip/3,attack_item/1,blocking_item/1,
         cost/1,windup/1,recovery/1,phase_id/1,stance_id/1,
         skill/2,gain/2,hit_chance/2,roll/2,body_part/1,player_damage/2,animal_skill/1,
         protection/2,name/1,verb/1,report/6,player_clear/4]).

cfg(K) ->
    D=default(K), V=maps:get(K,application:get_env(yonder,combat,#{}),D),
    Limit=case K of budget->256;_->max(1000,D*10) end,
    case is_number(V) andalso V>0 andalso V=<Limit andalso (not is_integer(D) orelse is_integer(V)) of
        true->V;false->error({invalid_combat_config,K,V}) end.
default(spear_reach_m)->3.0;
default(melee_reach_m)->2.0;
default(knife_reach_m)->1.0;
default(animal_reach_m)->3.0;
default(tick_ms)->50;
default(budget)->64;
default(cycle_ms)->2500;
default(windup_ms)->600;
default(stamina)->8;
default(disconnect_ms)->30000;
default(repath_ms)->1000;
default(wolf_notice_m)->24;
default(wolf_warn_ms)->1000;
default(wolf_chase_ms)->60000;
default(wolf_leash_m)->160;
default(wolf_search_ms)->8000;
default(bear_notice_m)->18;
default(bear_warn_ms)->2000;
default(bear_chase_ms)->30000;
default(bear_leash_m)->80;
default(bear_search_ms)->5000;
default(wolf_windup_ms)->600;
default(bear_windup_ms)->1000.

weapon(T)->lists:member(T,[wooden_spear,hatchet,metal_hatchet,metal_axe,metal_longsword,crafting_knife]).
reach(hand)->1.0;
reach(wooden_spear)->cfg(spear_reach_m);
reach(crafting_knife)->cfg(knife_reach_m);
reach(T)->case weapon(T) of true->cfg(melee_reach_m);false->0.0 end.
%% Holding is independent of an item's combat capabilities.
equipment(P)->
    E=maps:get(equipment,P,#{}),
    Main=valid_item(P,maps:get(main_hand,E,0)),
    Off=valid_item(P,maps:get(off_hand,E,0)),
    #{main_hand=>Main,off_hand=>case Off=:=Main of true->0;false->Off end}.
valid_item(P,Id)->
    case yonder_player:item_by_id(P,Id) of
        {ok,#{type:=T}=I}->case yonder_item:settle(I) of {ok,#{type:=T}}->Id;_->0 end;
        _->0
    end.
equip(P,Slot,Id) when Slot=:=main_hand;Slot=:=off_hand->
    case Id=:=0 orelse valid_item(P,Id)=:=Id of
        false->{error,<<"That item is no longer available to hold">>};
        true->
            E=equipment(P),Other=case Slot of main_hand->off_hand;off_hand->main_hand end,
            Moved=case maps:get(Other,E)=:=Id of true->E#{Other=>0};false->E end,
            {ok,P#{equipment=>Moved#{Slot=>Id}}}
    end;
equip(_,_,_)->{error,<<"That item cannot be equipped on this body part">>}.
equipped(P,Slot)->
    case yonder_player:item_by_id(P,maps:get(Slot,equipment(P))) of {ok,I}->I;_->#{id=>0,type=>hand} end.
attack_item(P)->
    I=equipped(P,main_hand),
    case weapon(maps:get(type,I)) of true->I;false->#{id=>0,type=>hand} end.
blocking_item(P)->
    case equipped(P,off_hand) of
        #{type:=wooden_shield}=Shield->Shield;
        _->attack_item(P)
    end.
cost(_)->cfg(stamina).
windup(_)->round(cfg(windup_ms)).
recovery(_)->round(max(1,cfg(cycle_ms)-cfg(windup_ms))).
phase_id(charging)->1;phase_id(resolving)->3;phase_id(idle)->0;phase_id(ready)->1;phase_id(windup)->2;phase_id(recover)->3;
phase_id(threaten)->4;phase_id(chase)->5;phase_id(search)->6;phase_id(return)->7;phase_id(_)->0.
stance_id(attack)->0;stance_id(guard)->1;stance_id(disengage)->2;stance_id(_)->0.


%% Skills affect accuracy strongly, damage modestly. Equipment is the main
%% damage multiplier; material applies to the entire weapon, not just quality.
skill(P,K)->max(1.0,min(100.0,maps:get(K,maps:get(skills,P,#{}),1.0))).
gain(P,K)->S=maps:get(skills,P,#{}),P#{skills=>S#{K=>yonder_craft:tick_skill(skill(P,K))}}.
hit_chance(Offence,Defence)->max(0.05,min(0.95,0.65+(Offence-Defence)*0.007)).
%% Stable per committed swing, independent of scheduling and admission retries.
roll(Key,Tag)->erlang:phash2({Key,Tag},1000000)/1000000.0.
body_part(Key)->Parts=yonder_condition:body_parts(),lists:nth(1+trunc(roll(Key,part)*length(Parts)),Parts).
player_damage(P,#{type:=hand})->3.0*(0.8+skill(P,weaponry)*0.004);
player_damage(P,I)->
    Base=case maps:get(type,I) of wooden_spear->16.0;hatchet->14.0;crafting_knife->12.0;
        metal_hatchet->20.0;metal_axe->26.0;metal_longsword->30.0 end,
    Q=max(1.0,min(100.0,maps:get(quality,I))),
    Base*(0.25+Q/100.0)*(1.0-yonder_item:damage(I)/100.0)*
        yonder_metal:effectiveness(I)*(0.8+skill(P,weaponry)*0.004).
animal_skill(I)->maps:get(combat_skill,yonder_animal:spec(maps:get(type,I))).
protection(P,Hit)->
    Item=blocking_item(P),
    Rate=case maps:get(type,Item) of hand->0.0;wooden_shield->0.5;_->0.12 end,
    Quality=case maps:get(id,Item) of 0->0.0;_->min(1.0,yonder_craft:effective_ql(Item)/100.0) end,
    Block=Hit*Rate*(0.4+0.6*Quality)*(0.5+skill(P,defence)/200.0),
    Spent=min(max(0.0,maps:get(stamina,maps:get(condition,P))),Block),
    {max(0.0,Hit-Spent),Spent,Spent<Block}.
name(#{animal:=A,type:=T})->case maps:get(name,A,<<>>) of <<>>-><<C,Rest/binary>>=yonder:item_name(T),<<(C-32),Rest/binary>>;N->N end;
name(P)->maps:get(username,P,<<"Player">>).
verb(#{animal:=_,type:=T})->case T of guard-><<"strikes">>;horse-><<"kicks">>;deer-><<"kicks">>;_-><<"bites">> end;
verb(#{type:=hand})-><<"punches">>;
verb(_)-><<"strikes">>.
report(Attacker,Verb,Victim,Part,Hit,Dead)->
    Result=case Hit>0 of true->io_lib:format(" for ~.1f damage.",[Hit]);false->" but misses." end,
    iolist_to_binary([name(Attacker)," ",Verb," ",name(Victim),"'s ",
        yonder_condition:part_display_name(Part),Result,
        case Dead of true->[" ",name(Victim)," dies."];false->[] end]).

%% Players can stand on slopes and in water that wildlife navigation rejects.
%% Test the actual melee segment, not whether an animal could walk this tile.
player_clear(W,{X,Y}=From,{TX,TY}=To,Reach)->
    Metres=yonder_map:tile_metres(),
    Inside=lists:all(fun({PX,PY})->PX>=0 andalso PY>=0 andalso
        PX<maps:get(width,W) andalso PY<maps:get(height,W) end,[From,To]),
    Inside andalso yonder_map:in_range(From,To,Reach/Metres) andalso begin
        Walls=maps:merge(maps:get(walls,W,#{}),maps:get(expansion_walls,W,#{})),
        yonder_map:in_range(yonder_collision:move(Walls,From,To),To,0.001) andalso begin
            Corners=maps:get(corners,W),Width=maps:get(width,W),Height=maps:get(height,W),
            Z=yonder_map:surface_z(Corners,X,Y,Width,Height),
            TZ=yonder_map:surface_z(Corners,TX,TY,Width,Height),
            yonder_map:dist2(From,To)*Metres*Metres+(TZ-Z)*(TZ-Z)=<Reach*Reach andalso begin
                %% Sample at most 40 cm apart at torso height. A ridge between
                %% two close endpoints still blocks an attack through the ground.
                Steps=max(1,ceil(max(abs(TX-X),abs(TY-Y))/0.1)),
                Steps=<32 andalso lists:all(fun(N)->
                    T=N/Steps,
                    yonder_map:height_at(Corners,X+(TX-X)*T,Y+(TY-Y)*T,Width,Height)=<Z+(TZ-Z)*T+1.0
                end,lists:seq(0,Steps))
            end
        end
    end.
