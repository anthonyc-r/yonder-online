-module(yonder_item_identity_tests).
-include_lib("eunit/include/eunit.hrl").
timestamp()->erlang:system_time(millisecond).
i(Id,T)->yonder_item:new(Id,T,80.0).
p(Is)->(yonder_player:new(<<"Maker of Dawn">>,{10.5,10.5}))#{id=>1,entity_id=>101,inventory=>Is,selected=>0}.
marked()->yonder_item_identity:crafted(i(3,banner),p([]),timestamp()).

legibility_boundaries_and_material_test()->
    I=i(3,banner),T = <<"Dawn Company 123">>,
    ?assertEqual(T,yonder_item_identity:read(I#{quality=>70.0},maker,T)),
    ?assertEqual(<<"[illegible]">>,yonder_item_identity:read(I#{quality=>10.0},maker,T)),
    ?assertEqual(60.0,yonder_item_identity:effective_quality(I#{damage=>25})),
    ?assertEqual(60.0,yonder_item_identity:effective_quality(I#{damage=>25,material=>gold})),
    ?assertEqual(0.0,yonder_item_identity:effective_quality(I#{damage=>100})).

stable_nested_fragments_unicode_test()->
    I=i(3,banner),T=unicode:characters_to_binary("Dawn Étoile 世界 12345 é"),
    Read=fun(Q)->yonder_item_identity:read(I#{quality=>Q},{inscription,1},T) end,
    Low=Read(30.0),High=Read(60.0),
    ?assertEqual(Low,Read(30.0)),?assertNotEqual(T,Low),
    L=string:to_graphemes(unicode:characters_to_list(Low)),H=string:to_graphemes(unicode:characters_to_list(High)),
    ?assert(lists:all(fun({A,B})->A=:=16#2022 orelse A=:=B end,lists:zip(L,H))),
    ?assert(is_list(unicode:characters_to_list(Low))).

names_always_readable_test()->
    Text=unicode:characters_to_binary("Dawn Étoile 世界"),
    {ok,I}=yonder_item_identity:mark(marked(),p([]),name,Text,timestamp()),
    [begin
        Worn=I#{quality=>Q,damage=>D},
        ?assertEqual(Text,yonder_item_identity:name(Worn)),
        ?assertEqual(<<"banner [",Text/binary,"]">>,yonder_item:display_name(Worn))
    end||Q<-[1.0,10.0,40.0,70.0,100.0],D<-[0,50,99]],
    ?assertEqual(<<"banner">>,yonder_item:display_name(marked())).

editable_names_permanent_inscriptions_and_bounds_test()->
    I=marked(),P=p([]),{ok,N}=yonder_item_identity:mark(I,P,name,<<"Dawn">>,timestamp()),
    {ok,Renamed}=yonder_item_identity:mark(N,P,name,<<"Other">>,timestamp()),
    ?assertEqual(<<"Other">>,yonder_item_identity:name(Renamed)),
    Full=lists:foldl(fun(_,A)->{ok,B}=yonder_item_identity:mark(A,P,inscribe,<<"Recovered from a wreck">>,timestamp()),B end,N,lists:seq(1,3)),
    ?assertMatch({error,_},yonder_item_identity:mark(Full,P,inscribe,<<"Fourth">>,timestamp())),
    {ok,Retitled}=yonder_item_identity:mark(Full,P,name,<<"Recovered Standard">>,timestamp()),
    ?assertEqual(maps:remove(name,maps:get(identity,Full)),maps:remove(name,maps:get(identity,Retitled))),
    ?assertEqual(3,length(maps:get(inscriptions,maps:get(identity,Retitled)))),
    ?assertEqual(101,maps:get(maker,maps:get(identity,Full))),
    ?assertEqual(ok,yonder_item_identity:validate_text(name,binary:copy(<<"A">>,48))),
    ?assertMatch({error,_},yonder_item_identity:validate_text(name,binary:copy(<<"A">>,49))),
    [?assertMatch({error,_},yonder_item_identity:validate_text(inscribe,T))||T<-[<<>>,<<" \t ">>,<<"a\nb">>,<<255>>,<<"a",16#202e/utf8,"b">>]].

legacy_and_destruction_test()->
    {ok,N}=yonder_item_identity:mark(i(3,banner),p([]),name,<<"Old standard">>,timestamp()),
    D=maps:get(identity,N),?assertNot(maps:is_key(maker,D)),?assertNot(maps:is_key(created,D)),
    ?assertNot(yonder_item:can_combine(N#{type=>plank},i(4,plank))),
    ?assertNot(yonder_item:can_combine(i(4,plank),N#{type=>plank})),
    ?assertEqual(gone,yonder_item:apply_damage(N,100)),
    ?assertNot(yonder_item_identity:eligible(metal)),?assert(yonder_item_identity:eligible(clothing_torso)).

wire_privacy_and_names_test()->
    P=p([]),{ok,N}=yonder_item_identity:mark(marked(),P,name,<<"Secret Standard">>,timestamp()),
    {ok,Story}=yonder_item_identity:mark(N,P,inscribe,<<"Secret victory">>,timestamp()),I=Story#{quality=>5.0},
    Ground=I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    Side=#{offer=>[{3,I,0}],final=>false,accepted=>false},
    Bins=[yonder_proto:encode({inventory,p([I])}),yonder_proto:encode({container,9,<<"Chest">>,[I]}),
          yonder_proto:encode({item_spawned,Ground}),yonder_item_identity:describe(I),
          yonder_proto:encode({trade_state,1,1,open,<<"Partner">>,Side,Side})],
    Date=yonder_climate:format_date(maps:get(created,maps:get(identity,I))),
    [?assertEqual(nomatch,binary:match(B,S))||B<-Bins,S<-[<<"Secret victory">>,<<"Maker of Dawn">>,Date]],
    [?assertNotEqual(nomatch,binary:match(B,<<"banner [Secret Standard]">>))||B<-[lists:nth(N0,Bins)||N0<-[1,2,3,5]]],
    {ok,[{container,9,_,[Decoded]}],<<>>}=yonder_proto:decode_frames(lists:nth(2,Bins)),
    ?assertEqual(<<"banner [Secret Standard]">>,maps:get(display_name,Decoded)),
    ?assertNot(maps:is_key(identity,Decoded)).

repair_guaranteed_success_cost_and_floor_test()->
    Tool=i(2,sewing_needle),I=(marked())#{damage=>20},P=p([Tool,I]),
    Plan=fun(Player,Target,Roll)->yonder_identity_actions:plan(#{items=>#{}},Player,1402,Target,<<>>,timestamp(),Roll) end,
    {ok,A}=Plan(P,3,success),After=maps:get(player,A),{ok,Repaired}=yonder_player:item_by_id(After,3),
    ?assertEqual(19,yonder_item:damage(Repaired)),?assert(abs(maps:get(quality,Repaired)-79.9)<0.0001),
    ?assertEqual(maps:get(identity,I),maps:get(identity,Repaired)),
    {ok,Worn}=yonder_player:item_by_id(After,2),?assert(exact_damage(Worn)>0),
    Expert=P#{skills=>(maps:get(skills,P))#{repair=>100.0}},
    {ok,B}=Plan(Expert,3,success),{ok,Fine}=yonder_player:item_by_id(maps:get(player,B),3),
    ?assert(abs(maps:get(quality,Fine)-79.98)<0.0001),
    ?assert(yonder_item_identity:effective_quality(Fine)>yonder_item_identity:effective_quality(I)),
    {ok,C}=Plan(P,3,fail),{ok,Guaranteed}=yonder_player:item_by_id(maps:get(player,C),3),
    ?assertEqual(19,yonder_item:damage(Guaranteed)),
    ?assert(abs(maps:get(quality,Guaranteed)-79.9)<0.0001),
    ?assert(lists:member({log,<<"Work complete.">>},maps:get(messages,C))),
    {ok,D}=Plan(p([Tool,I#{quality=>1.0}]),3,success),{ok,Floor}=yonder_player:item_by_id(maps:get(player,D),3),
    ?assertEqual(1.0,maps:get(quality,Floor)),
    {ok,Story}=yonder_item_identity:mark(I#{quality=>70.05,damage=>1},P,inscribe,<<"Wreck recovery">>,timestamp()),
    ?assertEqual(nomatch,binary:match(yonder_item_identity:describe(Story),<<"Wreck recovery">>)),
    {ok,E}=Plan(Expert#{inventory=>[Tool,Story]},3,success),
    {ok,Revealed}=yonder_player:item_by_id(maps:get(player,E),3),
    ?assertNotEqual(nomatch,binary:match(yonder_item_identity:describe(Revealed),<<"Wreck recovery">>)),
    ?assertEqual(nomatch,binary:match(yonder_item_identity:describe(Revealed#{quality=>69.0}),<<"Wreck recovery">>)),
    ?assertMatch({error,_},Plan(P,2,success)).

permissions_and_broken_tool_test()->
    I=(marked())#{damage=>10},Tool=i(2,sewing_needle),P=p([Tool,I]),
    ?assertEqual(ok,yonder_identity_actions:validate(#{items=>#{}},P,1400,3,<<"Dawn">>,2)),
    ?assertMatch({error,_},yonder_identity_actions:validate(#{items=>#{}},P,1401,3,<<"Dawn">>,99)),
    ?assertMatch({error,_},yonder_identity_actions:plan(#{items=>#{3=>I}},p([Tool]),1402,3,<<>>,timestamp(),success)),
    ?assertMatch({error,_},yonder_identity_actions:plan(#{items=>#{}},p([Tool#{damage=>100},I]),1402,3,<<>>,timestamp(),success)),
    {ok,A}=yonder_identity_actions:plan(#{items=>#{}},p([Tool#{damage=>99,decay_state=>{99,99.49}},I]),1402,3,<<>>,timestamp(),success),
    ?assertMatch({error,_},yonder_identity_actions:validate(#{items=>#{}},maps:get(player,A),1402,3,<<>>,2)).

conceptual_naming_test()->
    I=marked(),Tool=i(2,sewing_needle),W=#{items=>#{}},P=(p([Tool,I]))#{selected=>none},
    ?assertEqual(0,yonder_identity_actions:duration(1400,P)),
    ?assert(lists:keymember(1400,1,yonder_identity_actions:actions(W,P,{inv,3}))),
    ?assertNot(lists:keymember(1401,1,yonder_identity_actions:actions(W,P,{inv,3}))),
    ?assertEqual(ok,yonder_identity_actions:validate(W,P,1400,3,<<"Dawn">>,0)),
    {ok,Plan}=yonder_identity_actions:plan(W,P,1400,3,<<"Dawn">>,timestamp(),fail),
    After=maps:get(player,Plan),{ok,Named}=yonder_player:item_by_id(After,3),
    ?assertEqual(<<"Dawn">>,yonder_item_identity:name(Named)),
    ?assertEqual(maps:get(skills,P),maps:get(skills,After)),
    ?assertEqual(maps:get(condition,P),maps:get(condition,After)),
    ?assertEqual({ok,Tool},yonder_player:item_by_id(After,2)),
    ?assertEqual(yonder_item:damage(I),yonder_item:damage(Named)),
    ?assertEqual(maps:get(quality,I),maps:get(quality,Named)),
    ?assertEqual(ok,yonder_identity_actions:validate(W,After,1400,3,<<"Replacement">>,0)),
    ?assert(lists:keymember(1400,1,yonder_identity_actions:actions(W,After,{inv,3}))),
    ?assertMatch({error,_},yonder_identity_actions:validate(W,P,1400,3,<<>>,0)),
    ?assertMatch({error,_},yonder_identity_actions:validate(W,p([]),1400,3,<<"Dawn">>,0)).

craft_banner_and_keel_attribution_test()->
    Needle=i(2,sewing_needle),Cloth=(i(4,garment_cloth))#{weight=>1.0},Thread=(i(5,thread))#{weight=>0.02},
    P=p([Needle,Cloth,Thread]),
    {ok,Plan}=yonder_expansion:plan(#{items=>#{},width=>64,height=>64},P,1403,{inv,4},timestamp(),fun()->3 end,success),
    {ok,Banner}=yonder_player:item_by_id(maps:get(player,Plan),3),
    ?assertEqual(banner,maps:get(type,Banner)),?assertEqual(101,maps:get(maker,maps:get(identity,Banner))),
    ?assertNot(yonder_item:combinable(Banner)),
    Hull=yonder_item_identity:keel(yonder_vessel:new(9,rowboat,{42.0,42.0},0.0,timestamp()),P),
    ?assertNot(maps:is_key(created,maps:get(identity,Hull))),
    Finished=yonder_item_identity:completed(Hull,123456),
    ?assertEqual(123456,maps:get(created,maps:get(identity,Finished))),
    ?assertEqual(Finished,yonder_item_identity:completed(Finished,999999)).

transfer_and_container_preserve_test()->
    I=marked(),D=maps:get(identity,I),P=p([I]),
    {ok,Drop}=yonder_transfer:drop(P,3,{10,10,0.5,0.5}),[{put,G}]=maps:get(ground,Drop),
    ?assertEqual(D,maps:get(identity,G)),
    {ok,Take}=yonder_transfer:take_ground(#{width=>64,height=>64,items=>#{3=>G}},p([]),G),
    {ok,Recovered}=yonder_player:item_by_id(maps:get(player,Take),3),?assertEqual(D,maps:get(identity,Recovered)),
    Corpse=yonder_item:make_corpse(7,<<"Company keeper">>,[I],timestamp()),
    [Stored]=yonder_item:contents(Corpse),?assertEqual(D,maps:get(identity,Stored)),
    Payload=yonder_transfer_pg:item_payload(I),#{item:=Saved}=binary_to_term(Payload,[safe]),
    ?assertEqual(D,maps:get(identity,Saved)).

identity_command_roundtrip_test()->
    Command={identity,1401,3,2,<<"Recovered">>},
    ?assert(yonder_proto:durable_command(Command)),
    ?assertMatch({ok,[{command,_,_,Command}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Command))).

history_uses_fictional_dates_test()->
    Epoch=1767225600000,Now=Epoch+24*yonder_climate:day_length_ms(),
    I=yonder_item_identity:crafted(i(3,banner),p([]),Epoch),
    {ok,Marked}=yonder_item_identity:mark(I,p([]),inscribe,<<"Recovered">>,Now),
    History=yonder_item_identity:describe(Marked),
    ?assertNotEqual(nomatch,binary:match(History,<<"Created: 1 Thaw, 0 CE">>)),
    ?assertNotEqual(nomatch,binary:match(History,<<"1 Seed, 0 CE">>)),
    ?assertEqual(nomatch,binary:match(History,<<"2026">>)),
    Hidden=yonder_item_identity:describe(Marked#{quality=>5.0}),
    ?assertEqual(nomatch,binary:match(Hidden,<<"Thaw">>)),
    ?assertEqual(nomatch,binary:match(Hidden,<<"Seed">>)),
    ?assertEqual(Epoch,maps:get(created,maps:get(identity,Marked))).

equipped_traded_stored_and_buried_test()->
    I=marked(),D=maps:get(identity,I),P=p([I]),
    {ok,Equipped}=yonder_equipment:equip(P,main_hand,3),
    {ok,Held}=yonder_player:item_by_id(Equipped,3),?assertEqual(D,maps:get(identity,Held)),
    Other=(p([]))#{id=>2,entity_id=>102},
    {Empty,Received}=yonder_trade:exchange(Equipped,Other,#{sides=>#{1=>#{offer=>[{3,I,0}]},2=>#{offer=>[]}}},fun()->99 end),
    ?assertEqual([],maps:get(inventory,Empty)),
    {ok,Traded}=yonder_player:item_by_id(Received,3),?assertEqual(D,maps:get(identity,Traded)),
    Chest=i(9,chest),
    {ok,Stored}=yonder_container:store(#{items=>#{}},p([Chest,I]),9,3,timestamp()),
    {ok,Taken}=yonder_transfer:take_carried(maps:get(player,Stored),9,3),
    {ok,Recovered}=yonder_player:item_by_id(maps:get(player,Taken),3),?assertEqual(D,maps:get(identity,Recovered)),
    Corpse=(yonder_item:make_corpse(7,<<"Keeper">>,[I],timestamp()))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    Buried=yonder_economy:bury(p([]),p([]),Corpse,Corpse),[Saved]=maps:get(bury,Buried),
    {ok,Uncovered}=yonder_economy:unearth(yonder_economy:plan(p([]),p([]),[]),Saved,timestamp(),0),
    [{put,Found}]=maps:get(ground,Uncovered),[Relic]=yonder_item:contents(Found),
    ?assertEqual(D,maps:get(identity,Relic)).

vessel_cargo_preserves_history_test()->
    I=marked(),Ship=yonder_vessel:new(9,rowboat,{42.0,42.0},0.0,timestamp()),V=maps:get(vessel,Ship),
    Hold=(i(30,ship_hold))#{contents=>[],fixed=>true,hold_capacity=>20,ship_id=>9},
    Ready=Ship#{vessel=>V#{launched=>true,holds=>[30]},contents=>[Hold]},W=#{items=>#{9=>Ready}},
    {ok,Load}=yonder_container:store(W,p([I]),30,3,timestamp()),[{put,Loaded}]=maps:get(ground,Load),
    {ok,Take}=yonder_vessel_cargo:take(W#{items=>#{9=>Loaded}},maps:get(player,Load),30,3),
    {ok,Recovered}=yonder_player:item_by_id(maps:get(player,Take),3),
    ?assertEqual(maps:get(identity,I),maps:get(identity,Recovered)).

ship_access_and_disabled_hull_test()->
    Tool=i(2,mallet),P=p([Tool]),Ship=yonder_vessel:new(9,rowboat,{42.0,42.0},0.0,timestamp()),V=maps:get(vessel,Ship),
    Ready=Ship#{quality=>80.0,damage=>100,vessel=>V#{launched=>true,remaining=>[]}},
    Validate=fun(S,Player)->yonder_identity_actions:validate(#{items=>#{9=>S}},Player,1402,9,<<>>,2) end,
    ?assertEqual(ok,Validate(Ready,P)),
    ?assertMatch({error,_},Validate(Ship,P)),
    ?assertMatch({error,_},Validate(Ready#{vessel=>V#{launched=>true,speed=>1.0}},P)),
    ?assertMatch({error,_},Validate(Ready#{vessel=>V#{launched=>true,helm=>2}},P)),
    ?assertMatch({error,_},Validate(Ready,P#{x=>0.0,y=>0.0})),
    Lock=(i(11,lock))#{lock_id=>11},Locked=Ready#{fitted_lock=>Lock},
    ?assertMatch({error,_},Validate(Locked,P)),
    ?assertEqual(ok,Validate(Locked,P#{inventory=>[Tool,(i(12,key))#{lock_id=>11}]})),
    {ok,Repair}=yonder_identity_actions:plan(#{items=>#{9=>Ready}},P,1402,9,<<>>,timestamp(),success),
    [{put,Fixed}]=maps:get(ground,Repair),?assertEqual(99,yonder_item:damage(Fixed)).

assembled_tools_credit_final_crafter_test()->
    Blade=yonder_item_identity:crafted(i(4,crafting_knife_blade),(p([]))#{username=><<"Smith">>},timestamp()),
    P=p([Blade,(i(5,handle))#{weight=>0.1}]),
    {ok,Plan}=yonder_expansion:plan(#{items=>#{},width=>64,height=>64},P,267,{inv,5},timestamp(),fun()->3 end,success),
    {ok,Knife}=yonder_player:item_by_id(maps:get(player,Plan),3),
    ?assertEqual(<<"Maker of Dawn">>,maps:get(maker_name,maps:get(identity,Knife))),
    [?assert(yonder_item_identity:eligible(T))||T<-[paper_mould,fountain_pen,jewelry_ring,clothing_head,plate_head]],
    ?assertEqual(<<"\nMaker: unknown. Created: unknown.">>,yonder_item_identity:describe(i(6,metal_hammer))).

all_reusable_tools_offer_direct_repair_test()->
    Tools=[crude_knife,shovel,hatchet,mallet,rope_spindle,fire_drill,crafting_knife,
        metal_hammer,metal_hatchet,metal_chisel,metal_sickle,metal_shears,metal_shovel,
        metal_pickaxe,metal_rake,metal_axe,metal_saw,fishing_rod,watering_can,sewing_needle,
        paper_mould,fountain_pen,key_mold,lockpicks,lapidary_tool,jewelers_pliers,
        heather_broom,compass,oar,small_anvil,large_anvil,crucible,loom],
    Now=4102444800000,W=#{items=>#{}},
    lists:foreach(fun(T)->
        ?assert(is_integer(yonder:item_type_id(T))),
        I=(i(3,T))#{damage=>20,last_decay_ms=>Now},P=(p([I]))#{selected=>none},
        ?assertNotEqual(none,yonder_item_identity:tool_repair_skill(I)),
        ?assert(lists:keymember(1402,1,yonder_identity_actions:actions(W,P,{inv,3}))),
        ?assertEqual(ok,yonder_identity_actions:validate(W,P,1402,3,<<>>,0)),
        {ok,Plan}=yonder_identity_actions:plan(W,P,1402,3,<<>>,Now,success),
        {ok,Repaired}=yonder_player:item_by_id(maps:get(player,Plan),3),
        ?assertEqual(19,yonder_item:damage(Repaired)),?assert(maps:get(quality,Repaired)<80.0)
    end,Tools),
    %% Raw materials, unfinished parts and ordinary objects never gain a
    %% tool repair action just because they can appear in a crafting recipe.
    lists:foreach(fun(T)->
        I=(i(3,T))#{damage=>20,last_decay_ms=>Now},P=(p([I]))#{selected=>none},
        ?assertEqual(none,yonder_item_identity:tool_repair_skill(I)),
        ?assertNot(lists:keymember(1402,1,yonder_identity_actions:actions(W,P,{inv,3})))
    end,[rock,stick,metal,metal_hammer_head,crafting_knife_blade,paper,bread,chair,clothing_torso]),
    ?assertNot(yonder_item_identity:eligible(compass)).

direct_tool_repair_ignores_unrelated_activation_and_preserves_contents_test()->
    Now=4102444800000,W=#{items=>#{}},
    I=(i(3,fountain_pen))#{damage=>20,last_decay_ms=>Now,ink_ul=>120,ink_ql=>65.0},
    Other=(i(2,rock))#{damage=>7,last_decay_ms=>Now},
    lists:foreach(fun(Selection)->
        P=(p([Other,I]))#{selected=>Selection},
        ?assertEqual(ok,yonder_identity_actions:validate(W,P,1402,3,<<>>,999)),
        {ok,Plan}=yonder_identity_actions:plan(W,P,1402,3,<<>>,Now,success),
        After=maps:get(player,Plan),{ok,Repaired}=yonder_player:item_by_id(After,3),
        ?assertEqual(19,yonder_item:damage(Repaired)),
        ?assertEqual(maps:with([ink_ul,ink_ql],I),maps:with([ink_ul,ink_ql],Repaired)),
        ?assertEqual({ok,Other},yonder_player:item_by_id(After,2)),
        ?assertEqual(Selection,maps:get(selected,After))
    end,[none,0,1]),
    Stone=(i(3,crafting_knife))#{material=>stone,damage=>10,last_decay_ms=>Now},
    ?assertEqual(ok,yonder_identity_actions:validate(W,(p([Stone]))#{selected=>0},1402,3,<<>>,3)).

direct_tool_repair_time_quality_guaranteed_success_and_completion_test()->
    Now=4102444800000,W=#{items=>#{}},I=(i(3,metal_hammer))#{damage=>3,quality=>5.0,last_decay_ms=>Now},
    P0=(p([I]))#{selected=>none},P=P0#{skills=>(maps:get(skills,P0))#{repair=>100.0}},
    {ok,#{interval:=Step,total_ms:=Total,remaining:=3}}=yonder_identity_actions:repair_timing(W,P,3),
    ?assertEqual(3*Step,Total),
    {After,Elapsed}=lists:foldl(fun(Roll, {Before,Ms})->
        {ok,Plan}=yonder_identity_actions:plan(W,Before,1402,3,<<>>,Now,Roll),
        {maps:get(player,Plan),Ms+Step}
    end,{P,0},[success,fail,roll]),
    ?assertEqual(Total,Elapsed),
    {ok,Repaired}=yonder_player:item_by_id(After,3),
    ?assertEqual(0,yonder_item:damage(Repaired)),?assert(abs(maps:get(quality,Repaired)-4.94)<0.000001),
    ?assertNot(lists:keymember(1402,1,yonder_identity_actions:actions(W,After,{inv,3}))),
    ?assertMatch({error,_},yonder_identity_actions:validate(W,After,1402,3,<<>>,0)),
    ?assertMatch({error,_},yonder_identity_actions:plan(W,After,1402,3,<<>>,Now,success)),
    FloorP=P#{inventory=>[I#{damage=>1,quality=>1.0}]},
    {ok,FloorPlan}=yonder_identity_actions:plan(W,FloorP,1402,3,<<>>,Now,success),
    {ok,Floor}=yonder_player:item_by_id(maps:get(player,FloorPlan),3),?assertEqual(1.0,maps:get(quality,Floor)),
    ?assertMatch({error,_},yonder_identity_actions:plan(W,P#{inventory=>[I#{damage=>100}]},1402,3,<<>>,Now,success)).

ground_tool_repair_revalidates_access_and_persists_root_test()->
    Now=4102444800000,I=(i(3,heather_broom))#{damage=>10,last_decay_ms=>Now,
        tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    P=(p([]))#{selected=>none},W=#{width=>32,height=>32,items=>#{3=>I}},
    ?assert(lists:keymember(1402,1,yonder_identity_actions:actions(W,P,{item,3}))),
    {ok,Plan}=yonder_identity_actions:plan(W,P,1402,3,<<>>,Now,success),
    ?assertEqual([{3,I}],maps:get(expected_ground,Plan)),
    [{put,Repaired}]=maps:get(ground,Plan),?assertEqual(9,yonder_item:damage(Repaired)),
    ?assertEqual(10,maps:get(tile_x,Repaired)),?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    lists:foreach(fun({World,Player})->
        ?assertMatch({error,_},yonder_identity_actions:plan(World,Player,1402,3,<<>>,Now,success))
    end,[{W,P#{x=>30.0}},{W,P#{mine_cell=>9}},
        {W#{items=>#{3=>I#{fixed=>true}}},P},{W#{items=>#{3=>I#{ship_id=>4}}},P},
        {W#{items=>#{3=>I#{fitted_lock=>(i(7,lock))#{lock_id=>7}}}},P},
        {W#{items=>#{}},P}]).

repair_duration_depends_on_body_damage_skill_and_stamina_test()->
    Now=4102444800000,I=(i(3,metal_hammer))#{damage=>10,last_decay_ms=>Now},P=(p([I]))#{selected=>none},
    Time=fun(Player)->{ok,T}=yonder_identity_actions:repair_timing(#{items=>#{}},Player,3),maps:get(total_ms,T) end,
    Base=Time(P),
    ?assert(Time(P#{inventory=>[I#{weight=>20.0}]})>Base),
    ?assertEqual(Base*2,Time(P#{inventory=>[I#{damage=>20}]})),
    ?assert(Time(P#{skills=>(maps:get(skills,P))#{repair=>100.0}})<Base),
    ?assertEqual(Base,Time(P#{skills=>(maps:get(skills,P))#{blacksmithing=>100.0}})),
    ?assert(Time(P#{condition=>(maps:get(condition,P))#{stamina=>0.0}})>Base),
    ?assertEqual(Base,Time(P#{inventory=>[I#{contents=>[(i(4,rock))#{weight=>100.0}]}]})),
    ?assertMatch({error,_},yonder_identity_actions:repair_timing(#{items=>#{}},P#{inventory=>[I#{damage=>0}]},3)).


repair_trains_only_repair_across_materials_test()->
    Now=4102444800000,W=#{items=>#{}},
    lists:foreach(fun({Type,ToolType})->
        I=(i(3,Type))#{damage=>10,last_decay_ms=>Now},
        Tool=(i(2,ToolType))#{last_decay_ms=>Now},
        P=p([Tool,I]),Before=maps:get(skills,P),
        {ok,Plan}=yonder_identity_actions:plan(W,P,1402,3,<<>>,Now,success),
        After=maps:get(skills,maps:get(player,Plan)),
        ?assert(maps:get(repair,After)>maps:get(repair,Before)),
        ?assertEqual(maps:remove(repair,Before),maps:remove(repair,After)),
        %% Craft mastery alone must not improve the repair's quality retention.
        Master=P#{skills=>maps:map(fun(repair,S)->S;(_,_) ->100.0 end,Before)},
        {ok,MasterPlan}=yonder_identity_actions:plan(W,Master,1402,3,<<>>,Now,success),
        {ok,NoviceItem}=yonder_player:item_by_id(maps:get(player,Plan),3),
        {ok,MasterItem}=yonder_player:item_by_id(maps:get(player,MasterPlan),3),
        ?assertEqual(maps:get(quality,NoviceItem),maps:get(quality,MasterItem))
    end,[{metal_hammer,rock},{crude_knife,rock},{watering_can,rock},{crucible,rock},
        {banner,sewing_needle},{leather_torso,sewing_needle},{plate_torso,metal_hammer},
        {jewelry_ring,jewelers_pliers},{table,mallet}]).

repair_skill_defaults_persistence_and_wire_test()->
    P=p([]),?assertEqual(1.0,maps:get(repair,maps:get(skills,P))),
    Legacy=P#{skills=>maps:remove(repair,maps:get(skills,P))},
    ?assert(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(Legacy),P)),
    Trained=P#{skills=>(maps:get(skills,P))#{repair=>42.25,blacksmithing=>75.0}},
    Body=binary_to_term(yonder_transfer_pg:player_payload(Trained),[safe]),
    ?assertEqual(42.25,maps:get(repair,maps:get(skills,Body))),
    ?assertEqual(75.0,maps:get(blacksmithing,maps:get(skills,Body))),
    ?assertMatch(<<66:32/little,112:16/little,_:60/binary,4225:16/little,100:16/little>>,
        yonder_proto:encode({skills,Trained})).

baskets_can_be_renamed_without_a_tool_and_keep_contents_test()->
    Now=timestamp(),
    lists:foreach(fun(Type)->
        Basket=(i(3,Type))#{contents=>[i(4,blackberry)]},P=(p([Basket]))#{selected=>none},
        ?assert(lists:keymember(1400,1,yonder_identity_actions:actions(#{},P,{inv,3}))),
        {ok,Plan}=yonder_identity_actions:plan(#{},P,1400,3,<<"Harvest">>,Now,success),
        {ok,Named}=yonder_player:item_by_id(maps:get(player,Plan),3),
        ?assertEqual(<<"Harvest">>,yonder_item_identity:name(Named)),
        ?assertEqual(yonder_item:contents(Basket),yonder_item:contents(Named)),
        ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))),
        ?assertNotEqual(nomatch,binary:match(yonder_proto:encode({inventory,maps:get(player,Plan)}),<<"Harvest">>)),
        ?assertMatch({error,_},yonder_identity_actions:plan(#{},P,1400,3,binary:copy(<<"x">>,49),Now,success))
    end,[reed_basket,twig_basket,reed_table_basket]).

ground_basket_naming_checks_reach_and_lock_test()->
    Now=timestamp(),Basket=(i(3,reed_basket))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    P=(p([]))#{selected=>none},W=#{width=>32,height=>32,items=>#{3=>Basket}},
    ?assert(lists:keymember(1400,1,yonder_identity_actions:actions(W,P,{item,3}))),
    {ok,Plan}=yonder_identity_actions:plan(W,P,1400,3,<<"Seed store">>,Now,success),
    ?assertEqual([{3,Basket}],maps:get(expected_ground,Plan)),
    [{put,Named}]=maps:get(ground,Plan),?assertEqual(<<"Seed store">>,yonder_item_identity:name(Named)),
    ?assertMatch({error,_},yonder_identity_actions:plan(W,P#{x=>30.0},1400,3,<<"Far">>,Now,success)),
    Locked=Basket#{fitted_lock=>(i(7,lock))#{lock_id=>7}},
    ?assertMatch({error,_},yonder_identity_actions:plan(W#{items=>#{3=>Locked}},P,1400,3,<<"Locked">>,Now,success)),
    ?assertMatch({error,_},yonder_identity_actions:plan(#{},(p([i(3,stick)])),1400,3,<<"Material">>,Now,success)).

contained_basket_naming_preserves_parent_and_children_test()->
    Now=timestamp(),Basket=(i(3,twig_basket))#{contents=>[i(4,blackberry)]},
    OriginalRock=i(8,rock),OriginalBowl=i(9,wooden_bowl),
    Chest=(i(6,chest))#{contents=>[OriginalRock,Basket,OriginalBowl]},
    P=(p([Chest]))#{selected=>none,open_container=>6},
    ?assert(lists:keymember(1400,1,yonder_identity_actions:actions(#{},P,{contained,3}))),
    ?assertEqual(ok,yonder_identity_actions:validate(#{},P,1400,3,<<"Harvest">>,none)),
    {ok,Plan}=yonder_identity_actions:plan(#{},P,1400,3,<<"Harvest">>,Now,success),
    ?assertEqual([],maps:get(ground,Plan)),?assertEqual([],maps:get(expected_ground,Plan)),
    {ok,Parent}=yonder_player:item_by_id(maps:get(player,Plan),6),
    [Rock,Named,Bowl]=yonder_item:contents(Parent),
    ?assertEqual(maps:remove(contents,Chest),maps:remove(contents,Parent)),
    ?assertEqual([8,3,9],[maps:get(id,I)||I<-[Rock,Named,Bowl]]),
    ?assertEqual(<<"Harvest">>,yonder_item_identity:name(Named)),
    ?assertEqual(yonder_item:contents(Basket),yonder_item:contents(Named)),
    ?assertEqual([OriginalRock,OriginalBowl],[Rock,Bowl]),
    ?assertEqual([{container,6,Parent}],maps:get(events,Plan)),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))).

contained_ground_basket_naming_uses_stored_root_cas_test()->
    Now=timestamp(),Basket=(i(3,reed_basket))#{contents=>[i(4,blackberry)]},
    Current=(i(6,chest))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,contents=>[Basket],damage=>1},
    Stored=Current#{damage=>0},W=#{width=>32,height=>32,items=>#{6=>Current},stored_items=>#{6=>Stored}},
    P=(p([]))#{selected=>none,open_container=>6},
    {ok,Plan}=yonder_identity_actions:plan(W,P,1400,3,<<"Seeds">>,Now,success),
    ?assertEqual([{6,Stored}],maps:get(expected_ground,Plan)),
    ?assertEqual([{6,Stored}],maps:get(read_ground,Plan)),
    [{put,Parent}]=maps:get(ground,Plan),[Named]=yonder_item:contents(Parent),
    ?assertEqual(maps:remove(contents,Current),maps:remove(contents,Parent)),
    ?assertEqual(<<"Seeds">>,yonder_item_identity:name(Named)),
    ?assertEqual(3,maps:get(id,Named)),?assertEqual(yonder_item:contents(Basket),yonder_item:contents(Named)),
    ?assertEqual([{spawn,Parent},{container,6,Parent}],maps:get(events,Plan)).

contained_basket_naming_rechecks_open_source_and_permissions_test()->
    Now=timestamp(),Basket=i(3,reed_table_basket),
    Chest=(i(6,chest))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,contents=>[Basket]},
    W=#{width=>32,height=>32,items=>#{6=>Chest}},P=(p([]))#{selected=>none,open_container=>6},
    Rename=fun(World,Player)->yonder_identity_actions:plan(World,Player,1400,3,<<"Seeds">>,Now,success) end,
    ?assertMatch({ok,_},Rename(W,P)),
    ?assertMatch({error,_},Rename(W,P#{open_container=>none})),
    ?assertMatch({error,_},Rename(W,P#{open_container=>7})),
    ?assertMatch({error,_},Rename(W,P#{x=>30.0})),
    ?assertMatch({error,_},Rename(W,P#{mine_cell=>99})),
    ?assertMatch({error,_},Rename(W#{items=>#{6=>Chest#{contents=>[]}}},P)),
    Lock=(i(7,lock))#{lock_id=>7},
    ?assertMatch({error,_},Rename(W#{items=>#{6=>Chest#{fitted_lock=>Lock}}},P)),
    ?assertMatch({error,_},Rename(#{},P#{inventory=>[Chest#{fitted_lock=>Lock}]})),
    ?assertMatch({error,_},Rename(W#{items=>#{6=>Chest#{contents=>[Basket#{fitted_lock=>Lock}]}}},P)),
    Trap=(i(11,trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+10000}},
    ?assertMatch({error,_},Rename(W#{items=>#{6=>Chest#{fitted_trap=>Trap}}},P)),
    ?assertMatch({error,_},Rename(W#{items=>#{6=>Chest#{contents=>[Basket#{fitted_trap=>Trap}]}}},P)),
    ?assertMatch({error,_},Rename(W#{items=>#{6=>Chest#{contents=>[i(3,stick)]}}},P)),
    %% The added basket label action must not broaden furniture's ground menu.
    ?assertNot(lists:keymember(1400,1,yonder_identity_actions:actions(W,P,{item,6}))).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
