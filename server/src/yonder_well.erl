-module(yonder_well).
-export([actions/3,plan/7,complete/1,evolve/2,changed/2,revision/1,render/1,describe/1]).

%% Ten ordinary masonry contributions: one standard stone brick and 1 kg of
%% mortar each. The completed well stores 100 litres and recovers 1 L/minute.
%% Its reservoir keeps a durable child identity even when empty, so lazy
%% evolution never allocates an item or resurrects a deleted database row.
-define(CAPACITY_UL,100000000).
-define(REFILL_MS,60000).

complete(#{type:=well,well:=#{complete:=true}})->true;
complete(_)->false.
revision(I)->maps:get(revision,maps:get(well,I,#{}),0).

actions(W,P,T)->try
    _=tool(P),ensure(maps:get(mine_cell,P,0)=:=0,<<"Build on the surface">>),
    ensure(yonder_context:can_examine(W,P,T),<<"Move within reach">>),
    case T of
        {tile,X,Y}->placement(W,X,Y),[{2154,<<"Well">>}];
        {item,Id}->I=maps:get(Id,maps:get(items,W),#{}),
            ensure(maps:get(type,I,none)=:=well andalso not complete(I),<<"Choose an unfinished well">>),
            ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
            [{2155,<<"Continue">>}];
        _->[]
    end
    catch throw:{expansion,_}->[] end.

plan(W,P,A,T,Now,Alloc,Roll)->try
    ensure(lists:keymember(A,1,actions(W,P,T)),<<"That well construction action is not available">>),
    Tool=tool(P),ensure(alive(Tool,Now),<<"The selected tool has decayed">>),
    {Old,I}=case T of
        {tile,X,Y}->{absent,(yonder_item:new(Alloc(),well,1.0))#{fixed=>true,
            tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,last_decay_ms=>Now,
            well=>#{progress=>0,quality_mass=>0.0,complete=>false},contents=>[]}};
        {item,Id}->Found=maps:get(Id,maps:get(items,W)),
            ensure(alive(Found,Now),<<"The well has decayed">>),{Found,Found}
    end,
    Consumed=yonder_expansion:consume_type(yonder_expansion:consume_type(P,brick,20.0),mortar,1.0),
    Q=material_quality(P,Consumed),Skills=maps:get(skills,P),Skill=maps:get(construction,Skills,1.0),
    Chance=yonder_craft:success_chance((Skill+yonder_craft:effective_ql(Tool))/2,20,Q),
    Success=case Roll of validate->true;success->true;fail->false;roll->rand:uniform()*100=<Chance end,
    Used=case Success of true->Consumed;false->yonder_expansion:damage_attempted_materials(P,Consumed) end,
    Worn=yonder_expansion:wear(Used,Tool),
    After=case Roll of validate->Worn;_->yonder_mind:gain(Worn#{skills=>Skills#{construction=>yonder_craft:tick_skill(construction,Skill)}}) end,
    Base=(yonder_economy:plan(P,After,[]))#{expansion=>true,read_ground=>[],now=>Now},
    Plan=case Success of
        false->Base#{text=><<"Construction failed; the materials were damaged.">>};
        true->Meta=maps:get(well,I),Step=maps:get(progress,Meta)+1,
            AddedQ=case Roll of validate->min(Skill,Q);_->yonder_craft:roll_quality(Skill,Q) end,
            QM=maps:get(quality_mass,Meta)+AddedQ*21,Done=Step>=10,
            Built=I#{quality=>QM/(Step*21),well=>Meta#{progress=>Step,quality_mass=>QM,complete=>Done}},
            Next=case Done of
                false->Built;
                true->Water=(yonder_item:new(Alloc(),water,100.0,100.0))#{last_decay_ms=>Now},
                    Built#{contents=>[Water],well=>(maps:get(well,Built))#{water_id=>maps:get(id,Water),refill_at=>Now,refill_remainder=>0,revision=>0}}
            end,
            Id1=maps:get(id,I),Expected=case Old of absent->absent;_->maps:get(Id1,maps:get(stored_items,W,#{}),Old) end,
            Base#{expected_ground=>[{Id1,Expected}],ground=>[{put,Next}],events=>[{spawn,Next}],
                text=>case Done of true-><<"The well is complete. Activate a vessel and draw water, or open the well to pour its water.">>;
                    false->iolist_to_binary(io_lib:format("You build the well: ~B / 10 contributions.",[Step])) end}
    end,
    {ok,Plan#{messages=>[{inventory,After},{skills,After},{log,maps:get(text,Plan)}]}}
    catch throw:{expansion,E}->{error,E} end.

evolve(#{type:=well,well:=#{complete:=true,water_id:=Id,refill_at:=Last}=Meta}=I,Now) when Now>Last->
    case yonder_item:content_by_id(I,Id) of
        {ok,Water}->
            Elapsed=max(0,Now-Last),Units=Elapsed*1000000+maps:get(refill_remainder,Meta,0),
            Have=yonder_fluids:volume(I),Added=min(max(0,?CAPACITY_UL-Have),Units div ?REFILL_MS),
            Full=Have+Added>=?CAPACITY_UL,
            %% Groundwater is fresh while in the well; extracted water follows
            %% normal decay. A full well never banks surplus refill time.
            Volume=yonder_fluids:volume(Water),Quality=case Volume+Added of
                0->100.0;Total->(Volume*yonder_craft:effective_ql(Water)+Added*100.0)/Total end,
            N=(maps:without([decay_state,decay_resume_ms],Water))#{weight=>(Volume+Added)/1000000,
                quality=>Quality,damage=>0,last_decay_ms=>Now},
            I#{contents=>[case maps:get(id,C)=:=Id of true->N;false->C end||C<-yonder_item:contents(I)],
                well=>Meta#{refill_at=>max(Last,Now),refill_remainder=>case Full of true->0;false->Units rem ?REFILL_MS end}};
        none->I
    end;
evolve(I,_)->I.

changed(#{type:=well,well:=#{water_id:=Id}}=Old,New)->
    Contents=case yonder_item:content_by_id(New,Id) of
        {ok,_}->yonder_item:contents(New);
        none->{ok,Water}=yonder_item:content_by_id(Old,Id),[Water#{weight=>0.0}|yonder_item:contents(New)]
    end,
    New#{contents=>Contents,well=>(maps:get(well,New))#{revision=>revision(Old)+1}};
changed(_,New)->New.

render(I)->[{well,0.0,0.0,0.0,1.0,max(0.1,maps:get(progress,maps:get(well,I,#{}),10)/10),1.0,0.0,1.0,1.0,1.0}].
describe(#{type:=well}=I)->case complete(I) of
    true-><<" Refills naturally at 1 litre per minute, up to 100 litres. Activate a water vessel and Draw water, or open the well and drag its water into a vessel.">>;
    false->io_lib:format(" Well construction: ~B / 10 contributions. Each contribution needs 20 kg of stone brick and 1 kg of mortar.",
        [maps:get(progress,maps:get(well,I,#{}),0)]) end;
describe(_)->[].

material_quality(P,Consumed)->
    Left=maps:from_list([{maps:get(id,I),yonder_item:weight(I)}||I<-maps:get(inventory,Consumed)]),
    lists:sum([(yonder_item:weight(I)-maps:get(maps:get(id,I),Left,0.0))*yonder_craft:effective_ql(I)||I<-maps:get(inventory,P)])/21.
tool(P)->case yonder_player:selected_item(P) of
    {ok,#{type:=Ty}=I} when Ty=:=mallet;Ty=:=metal_hammer->I;
    _->throw({expansion,<<"Activate a mallet or metal hammer">>}) end.
placement(W,X,Y)->
    ensure(yonder_map:tile_in_map(X,Y,maps:get(width,W),maps:get(height,W)) andalso
        yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W))>=0,<<"Choose dry ground">>),
    ensure(lists:all(fun(I)->not maps:get(fixed,I,false) orelse maps:is_key(animal,I) orelse
        abs(maps:get(tile_x,I,-100)-X)>1 orelse abs(maps:get(tile_y,I,-100)-Y)>1 end,maps:values(maps:get(items,W))),<<"Choose an unoccupied site">>).
alive(I,Now)->case yonder_item:settle(I,Now) of {ok,Next}->maps:get(type,Next)=:=maps:get(type,I);_->false end.
ensure(true,_)->ok;ensure(false,E)->throw({expansion,E}).
