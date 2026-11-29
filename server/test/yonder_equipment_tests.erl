-module(yonder_equipment_tests).
-include_lib("eunit/include/eunit.hrl").
-define(DAY,86400000).
p(S,Kg)->yonder_strength:refresh((yonder_player:new(<<"test">>,{0.0,0.0}))#{skills=>#{strength=>S},inventory=>[yonder_item:new(1,rock,100.0,Kg)]}).
near(A,B)->?assert(abs(A-B)<0.00001).
capacity_test()->
    lists:foreach(fun(S)->M=1+(S-1)/99,Low=15*M,High=60*M,
        near(1.0,yonder_strength:speed(p(S,Low))),near(0.5,yonder_strength:speed(p(S,(Low+High)/2))),
        near(0.0,yonder_strength:speed(p(S,High))),near(0.0,yonder_strength:speed(p(S,High+1))),
        {L,H}=yonder_strength:limits(p(S,1)),near(Low,L),near(High,H)
    end,[1,20,100]).
training_test()->
    P=(p(1,37.5))#{strength_effort=>0.0,strength_trained_at=>1000,strength_decay_at=>1000},
    A=yonder_strength:travel(P,199,true),near(99.5,maps:get(strength_effort,A)),
    {No,0.0}=yonder_strength:training(A,2000),?assertEqual(1000,maps:get(strength_trained_at,No)),
    {Yes,100.0}=yonder_strength:training(yonder_strength:travel(A,3,true),3000),
    near(1.0,maps:get(strength_effort,Yes)),?assert(yonder_strength:skill(Yes)>1),
    ?assertEqual(3000,maps:get(strength_trained_at,Yes)),
    ?assertEqual(P,yonder_strength:travel(P,20,false)),?assertEqual(P,yonder_strength:travel(P,0,true)),
    Capped=(p(100,120))#{strength_effort=>100.25,strength_trained_at=>1000,strength_decay_at=>1000},
    {C,100.0}=yonder_strength:training(Capped,5000),near(100.0,yonder_strength:skill(C)),
    near(0.25,maps:get(strength_effort,C)),?assertEqual(5000,maps:get(strength_trained_at,C)).
decay_test()->
    Start=100000,Base=(p(50,0.1))#{strength_trained_at=>Start,strength_decay_at=>Start},
    near(50,yonder_strength:skill(yonder_strength:decay(Base,Start+7*?DAY))),
    D=yonder_strength:decay(Base,Start+8*?DAY),near(49.9,yonder_strength:skill(D)),
    near(49.9,yonder_strength:skill(yonder_strength:decay(D,Start+8*?DAY))),
    near(49.9,yonder_strength:skill(yonder_strength:decay(D,Start+6*?DAY))),
    near(20,yonder_strength:skill(yonder_strength:decay(Base,Start+10000*?DAY))),
    lists:foreach(fun(S)->Low=Base#{skills=>#{strength=>S}},near(S,yonder_strength:skill(yonder_strength:decay(Low,Start+10000*?DAY))) end,[1,19.9,20]),
    Legacy=maps:without([strength_trained_at,strength_decay_at],Base),
    near(50,yonder_strength:skill(yonder_strength:decay(Legacy,Start+10000*?DAY))).
independent_equipment_test()->
    Items=[yonder_item:new(Id,Type,100.0,Kg)||{Id,Type,Kg}<-[{1,leather_left_hand,0.3},{2,leather_right_hand,0.3},{3,crafting_knife,0.2},{4,plate_left_hand,0.84}]],
    P=(yonder_player:new(<<"wearer">>,{0.0,0.0}))#{inventory=>Items},
    {ok,A}=yonder_equipment:equip(P,left_hand,1),{ok,B}=yonder_equipment:equip(A,right_hand,2),
    {ok,C}=yonder_equipment:equip(B,main_hand,3),{ok,D}=yonder_equipment:equip(C,left_hand,4),
    ?assertEqual(#{left_hand=>4,right_hand=>2,main_hand=>3},maps:with([left_hand,right_hand,main_hand],yonder_equipment:normalize(D))),
    ?assertEqual(Items,maps:get(inventory,D)),?assertMatch({error,_},yonder_equipment:equip(D,left_arm,4)),
    near(maps:get(kg,yonder_strength:load(yonder_strength:refresh(P))),maps:get(kg,yonder_strength:load(yonder_strength:refresh(D)))),
    {ok,Empty}=yonder_equipment:equip(D,left_hand,0),?assertEqual(0,maps:get(left_hand,yonder_equipment:normalize(Empty))),
    ?assertEqual(0,maps:get(left_hand,yonder_equipment:normalize(D#{inventory=>[]}))).
armour_test()->
    lists:foreach(fun({Type,Rate})->I=yonder_item:new(1,Type,100.0,1.0),
        P=(yonder_player:new(<<"armour">>,{0.0,0.0}))#{inventory=>[I],equipment=>#{torso=>1}},
        {Hit,_}=yonder_equipment:protection(P,torso,100.0),near(100*(1-Rate),Hit),
        {Uncovered,_}=yonder_equipment:protection(P,left_arm,100.0),near(100,Uncovered),
        {Damaged,_}=yonder_equipment:protection(P#{inventory=>[I#{damage=>50}]},torso,100.0),near(100*(1-Rate*0.5),Damaged),
        {Broken,_}=yonder_equipment:protection(P#{inventory=>[I#{damage=>100}]},torso,100.0),near(100,Broken)
    end,[{clothing_torso,0.0},{padded_torso,0.2},{leather_torso,0.35},{chainmail_torso,0.5},{plate_torso,0.65}]).
concurrent_progress_test()->
    P=(p(10,40))#{id=>1,entity_id=>1,session=>self(),strength_effort=>103.5},
    {After,Spent}=yonder_strength:training(P,erlang:system_time(millisecond)),
    Current=P#{strength_effort=>108.75,x=>2.0},
    {ok,Applied}=yonder_economy:apply_player(Current,yonder_economy:plan(P,After,[])),
    near(108.75,maps:get(strength_effort,Applied)),near(8.75,maps:get(strength_effort,Applied)-Spent),
    near(2.0,maps:get(x,Applied)),?assert(yonder_strength:skill(Applied)>10).

legacy_payload_test()->
    P=yonder_player:new(<<"old">>,{0.0,0.0}),
    Body=binary_to_term(yonder_transfer_pg:player_payload(P)),
    Old=maps:without([strength_trained_at,strength_decay_at],Body#{equipment=>#{main_hand=>0,off_hand=>0},skills=>maps:without([strength,clothmaking,leatherworking],maps:get(skills,P))}),
    Legacy=maps:without([strength_trained_at,strength_decay_at],P#{skills=>(maps:get(skills,P))#{strength=>1.0}}),
    ?assert(yonder_transfer_pg:player_matches(term_to_binary(Old),Legacy)).

leather_lifecycle_test()->
    Now=4102444800000,
    Hide=(yonder_item:new(1,scraped_hide,80.0,1.0))#{last_decay_ms=>Now},
    Bark=(yonder_item:new(2,tanning_bark,40.0,0.2))#{last_decay_ms=>Now},
    Water=(yonder_item:new(3,water,20.0,1.0))#{last_decay_ms=>Now},
    Bucket=(yonder_item:new(4,barrel,80.0))#{contents=>[Water],last_decay_ms=>Now},
    Vat=(yonder_item:new(10,tanning_vat,80.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,last_decay_ms=>Now},
    P0=yonder_player:new(<<"tanner">>,{10.5,10.5}),
    P=P0#{id=>1,inventory=>[Hide,Bark,Bucket],selected=>0,skills=>(maps:get(skills,P0))#{leatherworking=>100.0}},
    W=#{width=>40,height=>40,items=>#{10=>Vat}},Alloc=fun()->900 end,
    {ok,Plan}=yonder_apparel:plan(W,P,1101,{item,10},Now,Alloc,success),
    [{put,Processing}]=maps:get(ground,Plan),Batch=maps:get(apparel_batch,Processing),
    ?assertEqual(Now+6*3600000,maps:get(due,Batch)),?assert(maps:get(quality,Batch)=<(80+8+20)/2.2),
    ?assertNot(maps:is_key(ready,maps:get(apparel_batch,yonder_apparel:evolve(Processing,Now+6*3600000-1)))),
    Restarted=binary_to_term(term_to_binary(Processing)),Ready=yonder_apparel:evolve(Restarted,Now+6*3600000),
    ?assertEqual(maps:get(quality,Batch),maps:get(quality,maps:get(apparel_batch,Ready))),
    W1=W#{items=>#{10=>Ready}},P1=maps:get(player,Plan),
    {ok,Collected}=yonder_apparel:plan(W1,P1,1102,{item,10},Now+6*3600000,Alloc,success),
    [{put,Empty}]=maps:get(ground,Collected),?assertNot(maps:is_key(apparel_batch,Empty)),
    P2=maps:get(player,Collected),{ok,Wet}=yonder_player:item_by_id(P2,900),?assertEqual(wet_leather,maps:get(type,Wet)),
    ?assertMatch({error,_},yonder_apparel:plan(W#{items=>#{10=>Empty}},P2,1102,{item,10},Now+6*3600000,Alloc,success)),
    {ok,Failed}=yonder_apparel:plan(W,P,1101,{item,10},Now,Alloc,fail),
    ?assertEqual([],maps:get(ground,Failed)),PF=maps:get(player,Failed),{ok,HF}=yonder_player:item_by_id(PF,1),
    near(1.0,yonder_item:weight(HF)),?assertEqual(1,yonder_item:damage(HF)),
    {ok,BF}=yonder_player:item_by_id(PF,2),near(0.2,yonder_item:weight(BF)),?assertEqual(1,yonder_item:damage(BF)),
    {ok,CanF}=yonder_player:item_by_id(PF,4),?assertEqual(0,yonder_item:damage(CanF)),near(1.0,yonder_water:volume(CanF)),
    [WF]=yonder_item:contents(CanF),?assertEqual(1,yonder_item:damage(WF)),
    Rack=(yonder_item:new(11,drying_rack,80.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,last_decay_ms=>Now},
    DryP=P2#{inventory=>[Wet],selected=>0},DryW=W#{items=>#{11=>Rack}},
    {ok,Drying}=yonder_apparel:plan(DryW,DryP,1103,{item,11},Now+6*3600000,Alloc,success),
    [{put,DryRack}]=maps:get(ground,Drying),DB=maps:get(apparel_batch,DryRack),
    ?assertEqual(Now+8*3600000,maps:get(due,DB)),?assertEqual(leather_sheet,maps:get(product,DB)),
    ?assert(maps:get(quality,DB)=<maps:get(quality,Wet)),
    {ok,DryFailed}=yonder_apparel:plan(DryW,DryP,1103,{item,11},Now+6*3600000,Alloc,fail),
    ?assertEqual([],maps:get(ground,DryFailed)),
    {ok,WetF}=yonder_player:item_by_id(maps:get(player,DryFailed),900),
    near(yonder_item:weight(Wet),yonder_item:weight(WetF)),?assertEqual(1,yonder_item:damage(WetF)).

outfit_mass_and_quality_test()->
    Now=4102444800000,
    lists:foreach(fun({Family,Mass})->
        near(Mass,lists:sum([maps:get(weight,yonder_catalogue:item(list_to_atom(atom_to_list(Family)++"_"++atom_to_list(Part))))||Part<-yonder_equipment:slots()]))
    end,[{clothing,2},{padded,6},{leather,10},{chainmail,18},{plate,28}]),
    lists:foreach(fun(Action)->R=yonder_catalogue:recipe(Action),
        Make=fun(Id,T,Kg,Q)->(yonder_item:new(Id,T,Q,Kg))#{last_decay_ms=>Now} end,
        Tool=Make(1,maps:get(tool,R),1.0,100.0),Main=Make(2,maps:get(material,R),20.0,10.0),
        {Extras,_}=lists:mapfoldl(fun({T,Kg},Id)->{Make(Id,T,Kg,10.0),Id+1} end,3,maps:get(extra,R,[])),
        P0=yonder_player:new(<<"tailor">>,{0.0,0.0}),Cutters=[Make(100+N,Ty,0.2,100.0)||{N,Ty}<-lists:zip(lists:seq(1,length(maps:get(tools,R,[]))),maps:get(tools,R,[]))],P=P0#{inventory=>[Tool,Main|Extras++Cutters],selected=>0,skills=>maps:map(fun(_,_) -> 100.0 end,maps:get(skills,P0))},
        {ok,Plan}=yonder_craft_test_support:complete(#{},
            yonder_expansion:plan(#{},P,Action,{inv,2},Now,fun()->900 end,success),Now,success),
        {ok,Out}=yonder_player:item_by_id(maps:get(player,Plan),900),
        ?assertEqual(maps:get(product,R),maps:get(type,Out)),?assert(maps:get(quality,Out)=<10),
        near(maps:get(weight,yonder_catalogue:item(maps:get(product,R))),yonder_item:weight(Out)),
        {ok,Failed}=yonder_expansion:plan(#{},P,Action,{inv,2},Now,fun()->900 end,fail),
        ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Failed),900))
    end,lists:seq(1020,1069)++lists:seq(1500,1519)).

wide_equipment_protocol_test()->
    Items=[yonder_item:new(100+N,yonder:item_type_from_id(282+N),100.0)||N<-lists:seq(0,9)],
    P=(yonder_player:new(<<"plate">>,{0.0,0.0}))#{id=>42,owner_epoch=>3,appearance_revision=>10,inventory=>Items,equipment=>maps:from_list(lists:zip(yonder_equipment:slots(),[maps:get(id,I)||I<-Items]))},
    Message=yonder_equipment:message(P),Wire=yonder_proto:encode(Message),?assertEqual(191,byte_size(Wire)),
    {ok,[{equipment,42,3,10,Rows,[],0,0}],<<>>}=yonder_proto:decode_frames(Wire),
    ?assertEqual([maps:with([id,type,material,quality,damage],I)||I<-Items],[I||{_,I}<-Rows]),
    {ok,[{burden_state,B}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({burden,yonder_strength:refresh(P)})),
    near(28,maps:get(kg,B)),
    lists:foreach(fun(N)->Command={combat,N,100,100},?assert(yonder_proto:durable_command(Command)),?assertMatch({ok,[{command,_,0,Command}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Command))) end,lists:seq(7,18)).

nested_load_and_recovery_test()->
    Rock=yonder_item:new(3,rock,50.0,60.0),
    Inner=(yonder_item:new(2,barrel,50.0,3.0))#{contents=>[Rock]},
    Outer=(yonder_item:new(1,chest,50.0,4.0))#{contents=>[Inner]},
    P=yonder_strength:refresh((yonder_player:new(<<"carrier">>,{10.5,10.5}))#{inventory=>[Outer],selected=>0}),
    near(67,maps:get(kg,yonder_strength:load(P))),near(0,yonder_strength:speed(P)),
    {ok,Dropped}=yonder_transfer:drop(P,1,{10,10,0.5,0.5}),
    After=yonder_strength:refresh(maps:get(player,Dropped)),near(0,maps:get(kg,yonder_strength:load(After))),near(1,yonder_strength:speed(After)).

bark_projection_test()->
    Now=4102444800000,A=yonder_identity:entity(player,1),TId=yonder_identity:entity(tree,2),
    KnifeId=yonder_identity:entity(item,3),BarkId=yonder_identity:entity(item,4),
    Knife=(yonder_item:new(KnifeId,crafting_knife,80.0))#{last_decay_ms=>Now},
    Base=yonder_player:new(<<"bark gatherer">>,{10.5,10.5}),P=Base#{id=>1,entity_id=>A,inventory=>[Knife],selected=>0},
    Tree=yonder_wood:ensure_stats(#{id=>TId,type=>0,stage=>2,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,yaw=>0,scale=>128,planted_ms=>0}),
    W=#{width=>32,height=>32,trees=>#{TId=>Tree}},
    {ok,Plan}=yonder_apparel:plan(W,P,1100,{tree,TId},Now,fun()->BarkId end,success),
    Row=fun(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false} end,
    Rows=#{A=>Row(A,player,null,yonder_transfer_pg:player_payload(P)),TId=>Row(TId,tree,null,term_to_binary(Tree,[deterministic])),KnifeId=>Row(KnifeId,item,A,yonder_transfer_pg:item_payload(Knife)),BarkId=>absent},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_economy_pg:request(<<"world">>,1,<<"op">>,crypto:hash(sha256,<<"bark">>),Plan,Rows,#{}),
    ?assert(lists:member({TId,1,1},Locks)),
    [Payload]=[Body||{put,#{id:=Id,payload:=Body}}<-Writes,Id=:=TId],
    NewTree=binary_to_term(Payload),?assertEqual(Now,maps:get(bark_at,NewTree)),
    ?assertMatch({error,_},yonder_apparel:plan(W#{trees=>#{TId=>NewTree}},maps:get(player,Plan),1100,{tree,TId},Now+1,fun()->BarkId+1 end,success)).

death_preserves_training_and_loot_test()->
    I=yonder_item:new(1,plate_torso,100.0),P0=yonder_player:new(<<"mortal">>,{10.5,10.5}),
    P=P0#{inventory=>[I],equipment=>#{torso=>1},strength_effort=>12.75,strength_trained_at=>1000,strength_decay_at=>2000},
    {Plan,After,Corpse}=yonder_death:plan(P,10,{10,10,0.5,0.5},{12.0,12.0},3000,4000),
    ?assertEqual([I],yonder_item:contents(Corpse)),?assertEqual(yonder_equipment:empty(),maps:get(equipment,After)),
    ?assertEqual(12.75,maps:get(strength_effort,After)),?assertEqual(1000,maps:get(strength_trained_at,After)),
    Stored=binary_to_term(yonder_transfer_pg:player_snapshot_payload(maps:get(player,Plan))),
    ?assertEqual(12.75,maps:get(strength_effort,maps:get(life_state,Stored))),
    ?assertEqual(2000,maps:get(strength_decay_at,Stored)).

old_carried_armour_still_protects_test()->
    Now=erlang:system_time(millisecond),I=(yonder_item:new(1,plate_torso,100.0))#{last_decay_ms=>Now-yonder_item:decay_ms(plate_torso)},
    P=(yonder_player:new(<<"old armour">>,{0.0,0.0}))#{inventory=>[I],equipment=>#{torso=>1}},
    {Hit,After}=yonder_equipment:protection(P,torso,100.0),near(35,Hit),
    {ok,Worn}=yonder_player:item_by_id(After,1),?assert(exact_damage(Worn)>0 andalso exact_damage(Worn)<1),
    ?assertEqual(1,maps:get(torso,yonder_equipment:normalize(After))).

climate_equipment_protocol_test()->
    lists:foreach(fun(Base)->
        Items=[yonder_item:new(100+N,yonder:item_type_from_id(Base+N),80.0)||N<-lists:seq(0,9)],
        P=(yonder_player:new(<<"climate">>,{0.0,0.0}))#{id=>42,inventory=>Items,
            equipment=>maps:from_list(lists:zip(yonder_equipment:slots(),[maps:get(id,I)||I<-Items]))},
        {ok,[{equipment,42,0,0,Rows,[],0,0}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode(yonder_equipment:message(P))),
        ?assertEqual([maps:get(type,I)||I<-Items],[maps:get(type,I)||{_,I}<-Rows]),
        ?assert(yonder_equipment:insulation(P)>10),
        [begin near(0,yonder_equipment:reduction(I)),?assertMatch({_,clothmaking},yonder_item_identity:repair_spec(I)) end||I<-Items]
    end,[371,381]).

foraged_knife_clothing_test()->
    Now=erlang:system_time(millisecond),
    Items=[yonder_item:new(Id,T,50.0,Kg)||{Id,T,Kg}<-[{1,rock,1.0},{2,flint,0.15},{3,handle,0.1},{4,fibre,0.9}]],
    P=(yonder_player:new(<<"forager">>,{0.0,0.0}))#{inventory=>Items,selected=>0},
    {ok,BladePlan}=yonder_expansion:plan(#{},P,1524,{inv,2},Now,fun()->9 end,success),
    WithBlade=maps:get(player,BladePlan),{ok,BladeIndex}=yonder_player:item_index(WithBlade,9),
    {ok,KnifePlan}=yonder_expansion:plan(#{},WithBlade#{selected=>BladeIndex},267,{inv,3},Now,fun()->10 end,success),
    P1=maps:get(player,KnifePlan),{ok,Knife}=yonder_player:item_by_id(P1,10),
    ?assertEqual(crafting_knife,maps:get(type,Knife)),?assertEqual(stone,yonder_item:material(Knife)),
    {ok,KnifeIndex}=yonder_player:item_index(P1,10),P2=P1#{selected=>KnifeIndex},
    {ok,ClothingPlan}=yonder_craft_test_support:complete(#{},
        yonder_expansion:plan(#{},P2,1501,{inv,4},Now,fun()->11 end,success),Now,success),
    {ok,Shirt}=yonder_player:item_by_id(maps:get(player,ClothingPlan),11),
    ?assertEqual(plant_clothing_torso,maps:get(type,Shirt)),
    ?assert(exact_damage(element(2,yonder_player:item_by_id(maps:get(player,ClothingPlan),10)))>0).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
