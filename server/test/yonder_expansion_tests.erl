-module(yonder_expansion_tests).
-include_lib("eunit/include/eunit.hrl").
world(Is) -> #{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),walls=>#{},corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),width=>40,height=>40}.
p(Is) -> (yonder_player:new(<<"builder">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
i(Id,T,W) -> yonder_item:new(yonder_identity:entity(item,Id),T,80.0,float(W)).
pos(I) -> I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
action(T) -> [A|_]=[A||#{action:=A,product:=P}<-yonder_catalogue:recipes(),P=:=T],A.
alloc() -> yonder_identity:entity(item,999).
construction(P,Level) -> P#{skills=>(maps:get(skills,P))#{construction=>Level}}.

house_pieces_require_finished_plan_perimeter_test() ->
 P=construction(p([i(2,mallet,1.1),i(3,plank,100),i(4,large_nail,5),
                   i(5,brick,100),i(6,mortar,5)]),20.0),
 {ok,Started}=yonder_expansion:plan(world([]),P,410,{tile,10,10},1000,fun alloc/0,success),
 [{put,Draft}]=maps:get(ground,Started),
 {ok,Finished}=yonder_expansion:plan(world([Draft]),P,413,{tile,10,10},1000,fun alloc/0,success),
 [{put,House}]=maps:get(ground,Finished),
 lists:foreach(fun(A)->
  lists:foreach(fun({W,T})->
   ?assertNot(lists:keymember(A,1,yonder_expansion:actions(W,P,T))),
   ?assertMatch({error,_},yonder_expansion:plan(W,P,A,T,1000,fun alloc/0,success))
  end,[{world([]),{edge,h,10,10}},{world([]),{wall,h,10,10}},
       {world([Draft]),{edge,h,10,10}},
       {world([House#{finished=>false}]),{edge,h,10,10}},
       {world([House]),{edge,h,10,9}}]),
  lists:foreach(fun(T)->
   ?assert(lists:keymember(A,1,yonder_expansion:actions(world([House]),P,T))),
   {ok,Built}=yonder_expansion:plan(world([House]),P,A,T,1000,fun alloc/0,success),
   [{put,Updated}]=maps:get(ground,Built),
   ?assertEqual(maps:get(id,House),maps:get(id,Updated)),
   ?assertEqual(1,maps:get(progress,maps:get({h,10,10},maps:get(sections,Updated)))),
   ?assertEqual(ok,yonder_expansion:check(world([Updated]),maps:get(player,Built),414,T))
  end,[{edge,h,10,10},{wall,h,10,10}])
 end,lists:seq(604,610)),
 %% A shared interior edge is not a house perimeter, even with planned tiles on both sides.
 {ok,Expanded}=yonder_expansion:plan(world([Draft]),P,411,{tile,11,10},1000,fun alloc/0,success),
 [{put,TwoTiles}]=maps:get(ground,Expanded),
 {ok,Finalized}=yonder_expansion:plan(world([TwoTiles]),P,413,{tile,10,10},1000,fun alloc/0,success),
 [{put,WideHouse}]=maps:get(ground,Finalized),
 ?assertMatch({error,_},yonder_expansion:check(world([WideHouse]),P,607,{edge,v,11,10})).

standalone_boundaries_remain_buildable_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2),i(5,large_nail,0.5),
      i(6,rock,100),i(7,brick,100),i(8,mortar,5)]),
 Frame=#{type=>boundary_frame,progress=>0,required=>10,quality=>1.0,damage=>0},
 House=(pos(i(10,building_plan,20)))#{finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>Frame},roofs=>#{}},
 lists:foreach(fun(A)->
  lists:foreach(fun(T)->
   ?assert(lists:keymember(A,1,yonder_expansion:actions(world([]),P,T))),
   ?assertNot(lists:keymember(A,1,yonder_expansion:actions(world([House]),P,T))),
   ?assertMatch({error,_},yonder_expansion:check(world([House]),P,A,T))
  end,[{edge,h,10,10},{wall,h,10,10}])
 end,[600,601,602,603,611|lists:seq(620,627)]),
 lists:foreach(fun(A)->
  {ok,Built}=yonder_expansion:plan(world([]),P,A,{edge,h,10,10},1000,fun alloc/0,success),
  [{put,O}]=maps:get(ground,Built),
  ?assertEqual({h,10,10},maps:get(edge,O)),
  ?assertEqual(case A of 603->20;_->10 end,maps:get(required,maps:get(construction,O))),
  ?assertEqual(ok,yonder_expansion:check(world([O]),maps:get(player,Built),414,{edge,h,10,10}))
 end,[600,601,602,603,611]).

standalone_house_pieces_cannot_continue_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,large_nail,0.5),i(5,brick,100),i(6,mortar,5)]),
 lists:foreach(fun(Type)->
  S=#{type=>Type,progress=>1,required=>10,quality=>80.0,damage=>0},
  O=(pos(i(10,Type,20)))#{fixed=>true,edge=>{h,10,10},construction=>S},
  lists:foreach(fun(T)->
   ?assertNot(lists:keymember(414,1,yonder_expansion:actions(world([O]),P,T))),
   ?assertMatch({error,_},yonder_expansion:plan(world([O]),P,414,T,1000,fun alloc/0,success))
  end,[{edge,h,10,10},{wall,h,10,10},{item,maps:get(id,O)}])
 end,[timber_wall,stone_wall,wooden_window,stone_window,wooden_doorway,stone_doorway,
      wooden_door,wooden_roof,stone_roof]).

continue_requires_chosen_unfinished_type_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,large_nail,0.5),i(5,small_nail,0.2)]),
 lists:foreach(fun({Type,Progress,Available})->
  S=#{type=>Type,progress=>Progress,required=>10,quality=>1.0,damage=>0},
  Roof=S#{type=>case Type of timber_wall->wooden_roof;_->Type end},
  Fence=S#{type=>case Type of timber_wall->wooden_fence;_->Type end},
  House=(pos(i(10,building_plan,20)))#{finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>S},roofs=>#{{10,10}=>Roof}},
  Object=(pos(i(11,wooden_fence,20)))#{construction=>Fence,edge=>{h,10,10}},
  lists:foreach(fun({W,T})->
   ?assertEqual(Available,lists:keymember(414,1,yonder_expansion:actions(W,P,T))),
   ?assertNot(lists:keymember(414,1,yonder_expansion:actions(W,P#{selected=>none},T))),
   Result=yonder_expansion:plan(W,P,414,T,1000,fun alloc/0,success),
   case Available of true->?assertMatch({ok,_},Result);false->?assertMatch({error,_},Result) end
  end,[{world([House]),{edge,h,10,10}},{world([House]),{wall,h,10,10}},
       {world([House]),{tile,10,10}},{world([Object]),{item,maps:get(id,Object)}}])
 end,[{boundary_frame,0,false},{boundary_frame,1,false},{timber_wall,0,true},{timber_wall,1,true},{timber_wall,10,false}]),
 ?assertNot(lists:keymember(414,1,yonder_expansion:actions(world([]),P,{edge,h,10,10}))).

previously_continued_frame_can_choose_type_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,large_nail,0.5)]),
 Frame=#{type=>boundary_frame,progress=>10,required=>10,quality=>50.0,damage=>0},
 House=(pos(i(10,building_plan,20)))#{finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>Frame},roofs=>#{}},
 {ok,Plan}=yonder_expansion:plan(world([House]),P,604,{edge,h,10,10},1000,fun alloc/0,success),
 [{put,Built}]=maps:get(ground,Plan),
 ?assertMatch(#{type:=timber_wall,progress:=1,required:=10},maps:get({h,10,10},maps:get(sections,Built))).

active_item_menu_requirements_test() ->
 Fire=pos(i(10,campfire,1)),Candle=pos(i(11,candle,1)),Pot=pos(i(12,flower_pot,1)),
 W=world([Fire,Candle,Pot]),
 lists:foreach(fun({A,T,Tool})->
  Right=i(2,Tool,1),Wrong=i(3,mallet,1),
  ?assert(lists:keymember(A,1,yonder_expansion:actions(W,p([Right,Wrong]),T))),
  ?assertNot(lists:keymember(A,1,yonder_expansion:actions(W,p([Wrong,Right]),T))),
  ?assertNot(lists:keymember(A,1,yonder_expansion:actions(W,p([]),T)))
 end,[{402,{item,maps:get(id,Fire)},log},{402,{item,maps:get(id,Fire)},charcoal},
      {403,{item,maps:get(id,Fire)},fire_drill},{403,{item,maps:get(id,Candle)},fire_drill},
      {912,{item,maps:get(id,Pot)},flower_seed}]),
 lists:foreach(fun(Ty)->
  Carcass=pos(i(13,Ty,5)),T={item,maps:get(id,Carcass)},Knife=i(2,crafting_knife,1),
  ?assert(lists:keymember(432,1,yonder_expansion:actions(world([Carcass]),p([Knife]),T))),
  lists:foreach(fun(Player)->
   ?assertNot(lists:keymember(432,1,yonder_expansion:actions(world([Carcass]),Player,T))),
   ?assertMatch({error,_},yonder_expansion:check(world([Carcass]),Player,432,T))
  end,[p([]),p([i(3,crude_knife,1),Knife]),p([i(3,mallet,1),Knife])])
 end,[rabbit_carcass,deer_carcass,wolf_carcass,bear_carcass,horse_carcass,dog_carcass]),
 ?assertNot(lists:keymember(403,1,yonder_expansion:actions(W,p([Candle]),{inv,maps:get(id,Candle)}))),
 ?assert(lists:keymember(403,1,yonder_expansion:actions(W,p([i(2,fire_drill,1),Candle]),{inv,maps:get(id,Candle)}))).

inventory_butchering_consumes_only_target_test() ->
 lists:foreach(fun(Type)->
  Knife=(i(2,crafting_knife,1))#{quality=>40.0},Carcass=i(10,Type,5),Other=i(11,Type,5),
  P=(p([Carcass,Knife,Other]))#{selected=>1},W=world([]),T={inv,maps:get(id,Carcass)},
  Ground=pos(Carcass),
  ?assertEqual(lists:keyfind(432,1,yonder_expansion:actions(world([Ground]),P,{item,maps:get(id,Ground)})),
               lists:keyfind(432,1,yonder_expansion:actions(W,P,T))),
  ?assertEqual(ok,yonder_expansion:check(W,P,432,T)),
  ?assertNot(lists:keymember(432,1,yonder_expansion:actions(W,P#{selected=>0},T))),
  ?assertMatch({error,_},yonder_expansion:check(W,P#{selected=>0},432,T)),
  lists:foreach(fun(Roll)->
   Alloc=fun()->yonder_identity:entity(item,1000+erlang:unique_integer([positive])) end,
   {ok,Plan}=yonder_expansion:plan(W,P,432,T,1000,Alloc,Roll),After=maps:get(player,Plan),
   ?assertEqual([],maps:get(ground,Plan)),?assertEqual([],maps:get(expected_ground,Plan)),
   ?assertEqual([],maps:get(read_ground,Plan)),?assertEqual([],maps:get(events,Plan)),
   ?assertEqual({ok,After},yonder_economy:apply_player(P,Plan)),
   ?assertEqual({ok,Other},yonder_player:item_by_id(After,maps:get(id,Other))),
   {ok,Active}=yonder_player:selected_item(After),?assertEqual(maps:get(id,Knife),maps:get(id,Active)),
   ?assert(yonder_item:damage(Active)>yonder_item:damage(Knife)),
   ?assert(maps:get(butchering,maps:get(skills,After))>1.0),
   Products=[I||I<-maps:get(inventory,After),lists:member(maps:get(type,I),[raw_meat,animal_pelt])],
   case Roll of
    fail->?assertEqual({ok,Carcass},yonder_player:item_by_id(After,maps:get(id,Carcass))),
      ?assertEqual([],Products),?assertEqual(ok,yonder_expansion:check(W,After,432,T));
    success->?assertEqual(none,yonder_player:item_by_id(After,maps:get(id,Carcass))),
      N=case Type of rabbit_carcass->1;_->5 end,
      ?assertEqual([{animal_pelt,float(N)},{raw_meat,N*0.3}],lists:sort([{maps:get(type,I),yonder_item:weight(I)}||I<-Products])),
      ?assertMatch({error,_},yonder_expansion:check(W,After,432,T)),
      ?assertEqual({error,revision_conflict},yonder_economy:apply_player(After,Plan))
   end
  end,[success,fail])
 end,[rabbit_carcass,deer_carcass,wolf_carcass,bear_carcass,horse_carcass,dog_carcass]).

butchering_chance_training_and_persistence_test() ->
 Knife=(i(2,crafting_knife,1))#{quality=>40.0},P=p([Knife]),
 Carcass=pos(i(10,deer_carcass,5)),W=world([Carcass]),T={item,maps:get(id,Carcass)},
 Preview=fun(Player)->{432,Label}=lists:keyfind(432,1,yonder_expansion:actions(W,Player,T)),
  [_,Percent|_]=binary:split(Label,<<"  ">>,[global]),binary_to_integer(binary:part(Percent,0,byte_size(Percent)-1)) end,
 ?assertEqual(51,Preview(P)),
 Skilled=P#{skills=>(maps:get(skills,P))#{butchering=>80.0}},
 ?assert(Preview(Skilled)>Preview(P)),
 ?assert(Preview(p([Knife#{quality=>80.0}]))>Preview(P)),
 ?assert(Preview(p([Knife#{damage=>50}]))<Preview(P)),
 ?assertEqual(Preview(P),Preview(P#{skills=>(maps:get(skills,P))#{hunting=>100.0}})),
 lists:foreach(fun(Roll)->
  {ok,Plan}=yonder_expansion:plan(W,P,432,T,1000,fun()->erlang:unique_integer([positive]) end,Roll),
  After=maps:get(player,Plan),Skills=maps:get(skills,After),
  ?assertEqual(Roll=/=validate,maps:get(butchering,Skills)>1.0),
  ?assertEqual(1.0,maps:get(hunting,Skills)),
  case Roll of fail->?assertEqual([],maps:get(ground,Plan));_->?assertEqual([{delete,maps:get(id,Carcass)}],maps:get(ground,Plan)) end
 end,[validate,success,fail]),
 %% Check actual random outcomes against the advertised skill/tool chance.
 Chance=yonder_craft:success_chance(20.5,20,100.0),?assert(Chance>=50.0),
 lists:foreach(fun(Seed)->
  rand:seed(exsplus,{Seed,2,3}),Expected=rand:uniform()*100=<Chance,
  rand:seed(exsplus,{Seed,2,3}),
  {ok,Plan}=yonder_expansion:plan(W,P,432,T,1000,fun()->erlang:unique_integer([positive]) end,roll),
  ?assertEqual(Expected,maps:get(ground,Plan)=/=[])
 end,lists:seq(1,100)),
 Legacy=P#{skills=>maps:remove(butchering,maps:get(skills,P))},
 ?assert(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(Legacy),P)),
 ?assertNot(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(Legacy),Skilled)),
 Stored=binary_to_term(yonder_transfer_pg:player_payload(Skilled),[safe]),
 ?assertEqual(80.0,maps:get(butchering,maps:get(skills,Stored))).

nails_mass_temperature_and_material_test() ->
 Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp((i(2,metal,1))#{material=>copper},900.0,Now),Anvil=pos(i(3,small_anvil,1)),
 P=p([Metal]),T={item,maps:get(id,Anvil)},A=action(small_nail),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),P,A,T,Now,fun alloc/0,success),
 [Left,Nail]=maps:get(inventory,maps:get(player,Plan)),
 ?assertEqual(copper,yonder_item:material(Nail)),?assert(abs(yonder_item:weight(Nail)-0.0228)<0.001),
 ?assert(abs(yonder_item:weight(Left)+yonder_item:weight(Nail)-1)<0.001),
 ?assertMatch({error,_},yonder_expansion:plan(world([Anvil]),P,A,T,Now+600001,fun alloc/0,success)).

failed_recipe_loses_only_attempted_fraction_test() ->
 Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp(i(2,metal,1),1200.0,Now),Anvil=pos(i(3,small_anvil,1)),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),p([Metal]),action(small_nail),{item,maps:get(id,Anvil)},Now,fun alloc/0,fail),
 [Left]=maps:get(inventory,maps:get(player,Plan)),?assertEqual(0.998,yonder_item:weight(Left)).

bootstrap_and_mallet_knife_test() ->
 Knife=i(2,crude_knife,0.15),Stick=i(3,stick,0.3),P=p([Knife,Stick]),
 ?assertEqual(ok,yonder_expansion:check(world([]),P,action(fire_drill),{inv,maps:get(id,Stick)})),
 Log=i(4,log,20),?assertMatch({error,_},yonder_expansion:check(world([]),p([Knife,Log]),action(mallet_head),{inv,maps:get(id,Log)})).

tilling_grass_and_dirt_creates_plantable_field_test() ->
 T={tile,10,10},P=p([i(2,metal_rake,1.2)]),
 lists:foreach(fun(Material)->
  W0=world([]),W=W0#{corners=>maps:map(fun(_,{H,_,R})->{H,Material,R} end,maps:get(corners,W0))},
  ?assert(lists:keymember(420,1,yonder_expansion:actions(W,P,T))),
  ?assertEqual(ok,yonder_expansion:check(W,P,420,T)),
  {ok,Plan}=yonder_expansion:plan(W,P,420,T,1000,fun alloc/0,success),
  [{put,Field}]=maps:get(ground,Plan),
  ?assertMatch(#{type:=tilled_field,fixed:=true,slot:={surface,{10,10}}},Field),
  Tilled=W#{items=>#{maps:get(id,Field)=>Field}},
  ?assertNot(lists:keymember(420,1,yonder_expansion:actions(Tilled,P,T))),
  ?assertMatch({error,_},yonder_expansion:check(Tilled,P,420,T)),
  {ok,Planted}=yonder_expansion:plan(Tilled,p([i(3,wheat_seed,0.1)]),500,T,1000,fun alloc/0,success),
  [{put,Crop}]=maps:get(ground,Planted),
  ?assertEqual(wheat,maps:get(crop,Crop))
 end,[grass,dirt]).

tilling_menu_rejects_unusable_ground_test() ->
 P=p([i(2,metal_rake,1.2)]),T={tile,10,10},Base=world([]),
 Worlds=[Base#{corners=>maps:map(fun(_,{_,_,R})->{H,M,R} end,maps:get(corners,Base))}
         ||{H,M}<-[{10,rock},{10,sand},{10,clay},{-10,grass}]]++
        [world([(pos(i(10,Type,20)))#{slot=>{surface,{10,10}}}])||Type<-[tilled_field,packed_dirt,wheat_crop,flower_bed]],
 lists:foreach(fun(W)->
  ?assertNot(lists:keymember(420,1,yonder_expansion:actions(W,P,T))),
  ?assertMatch({error,_},yonder_expansion:check(W,P,420,T))
 end,Worlds).

packing_requires_shovel_test() ->
 T={tile,10,10},W=world([]),
 ?assertMatch({ok,_},yonder_expansion:plan(W,p([i(2,shovel,1.2)]),423,T,1000,fun alloc/0,success)),
 ?assertMatch({error,_},yonder_expansion:plan(W,p([i(2,mallet,1.1)]),423,T,1000,fun alloc/0,success)).

construction_atomic_pair_and_progress_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2)]),
 {ok,Plan}=yonder_expansion:plan(world([]),P,600,{edge,h,10,10},1000,fun alloc/0,success),
 [{put,O}]=maps:get(ground,Plan),?assertMatch(#{progress:=1,required:=10},maps:get(construction,O)),
 ?assertEqual(#{},yonder_expansion:blocked_edges(#{maps:get(id,O)=>O})),
 ?assertMatch({error,_},yonder_expansion:plan(world([]),p([i(2,mallet,1.1),i(3,plank,20)]),600,{edge,h,10,10},1000,fun alloc/0,success)).

construction_stamina_timing_test() ->
 Full=p([]),Half=Full#{condition=>(yonder_condition:new())#{stamina:=50.0}},
 Empty=Full#{condition=>(yonder_condition:new())#{stamina:=0.0}},
 lists:foreach(fun(A)->
  ?assertEqual(8000,yonder_context:duration_ms(A,Full)),
  ?assertEqual(10667,yonder_context:duration_ms(A,Half)),
  ?assertEqual(16000,yonder_context:duration_ms(A,Empty)),
  ?assertEqual(3.0,yonder_condition:stamina_drain_rate(A)),
  Working=yonder_condition:set_blocked(maps:get(condition,Full),true,yonder_condition:stamina_drain_rate(A)),
  After=yonder_condition:advance(Working,8.0),
  ?assertEqual(76.0,maps:get(stamina,After)),
  Rested=yonder_condition:advance(yonder_condition:set_blocked(After,false),1.0),
  ?assert(maps:get(stamina,Rested)>maps:get(stamina,After))
 end,[414|lists:seq(600,614)++lists:seq(620,627)]),
 ?assertEqual(30000,yonder_context:duration_ms(400,Empty)),
 ?assertEqual(15000,yonder_context:duration_ms(420,Full)),
 ?assertEqual(0.0,yonder_condition:stamina_drain_rate(413)),
 ?assertEqual(0.0,yonder_condition:stamina_drain_rate(415)).

construction_skill_and_tool_speed_test() ->
 Low=p([(i(2,mallet,1.1))#{quality=>1.0}]),
 Skilled=construction(Low,80.0),GoodTool=p([i(2,mallet,1.1)]),
 Damaged=p([(i(2,mallet,1.1))#{damage=>80}]),
 lists:foreach(fun(A)->
  Base=yonder_context:duration_ms(A,Low),
  Faster=yonder_context:duration_ms(A,Skilled),
  ?assert(Faster<Base),?assertEqual(Faster,yonder_context:duration_ms(A,GoodTool)),
  ?assert(yonder_context:duration_ms(A,Damaged)>Faster),
  Tired=Skilled#{condition=>(yonder_condition:new())#{stamina:=0.0}},
  ?assertEqual(2*Faster,yonder_context:duration_ms(A,Tired))
 end,[414|lists:seq(600,614)++lists:seq(620,627)]).

construction_chance_preview_matches_execution_test() ->
 %% A roll between 20% and 30% fails for the novice, but succeeds when either
 %% construction or tool quality improves. Reset the seed for each real roll.
 Seed=construction_roll_seed(1),T={edge,h,10,10},
 lists:foreach(fun({A,Type,Mat,Kg,Fastener,FastenerKg})->
  Low=p([(i(2,mallet,1.1))#{quality=>1.0},i(3,Mat,Kg),i(4,Fastener,FastenerKg)]),
  [Tool|Materials]=maps:get(inventory,Low),
  BetterTool=Low#{inventory=>[Tool#{quality=>80.0}|Materials]},
  S=#{type=>Type,progress=>1,required=>10,quality=>80.0,damage=>0},
  O=(pos(i(10,building_plan,20)))#{finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>S},roofs=>#{}},
  Frame=O#{sections=>#{{h,10,10}=>S#{type=>boundary_frame,progress=>0}}},
  lists:foreach(fun({Action,W,Initial})->
   lists:foreach(fun({P,Succeeds})->
    {Action,Label}=lists:keyfind(Action,1,yonder_expansion:actions(W,P,T)),
    {match,[Percent]}=re:run(Label,"([0-9]+)%",[{capture,[1],binary}]),
    ?assertEqual(Succeeds,binary_to_integer(Percent)>30),
    rand:seed(exsplus,{Seed,2,3}),
    {ok,Plan}=yonder_expansion:plan(W,P,Action,T,1000,fun alloc/0,roll),
    Progress=case maps:get(ground,Plan) of []->0;[{put,Built}]->maps:get(progress,maps:get({h,10,10},maps:get(sections,Built))) end,
    ?assertEqual(Initial+case Succeeds of true->1;false->0 end,Progress)
   end,[{Low,false},{construction(Low,80.0),true},{BetterTool,true}])
  end,[{A,world([Frame]),0},{414,world([O]),1}])
 end,[{604,timber_wall,plank,20,large_nail,0.5},{605,stone_wall,brick,200,mortar,10}]).

construction_roll_seed(N) ->
 rand:seed(exsplus,{N,2,3}),R=rand:uniform(),
 case R>0.2 andalso R<0.3 of true->N;false->construction_roll_seed(N+1) end.

construction_training_and_persistence_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2)]),
 Fence=(pos(i(10,wooden_fence,20)))#{edge=>{h,10,10},construction=>#{type=>wooden_fence,progress=>1,required=>10,quality=>80.0,damage=>0}},
 lists:foreach(fun({W,Player,A,T})->
  lists:foreach(fun(Roll)->
   {ok,Plan}=yonder_expansion:plan(W,Player,A,T,1000,fun alloc/0,Roll),
   Skills=maps:get(skills,maps:get(player,Plan)),Value=maps:get(construction,Skills),
   ?assertEqual(Roll=/=validate,Value>1.0),
   case A of
    C when C=:=600;C=:=414->?assertEqual(1.0,maps:get(carpentry,Skills)),?assertEqual(1.0,maps:get(masonry,Skills));
    _->ok end
  end,[validate,success,fail])
 end,[{world([]),P,600,{edge,h,10,10}},{world([Fence]),P,414,{edge,h,10,10}},
  {world([]),p([i(2,metal_saw,1),i(3,log,20)]),action(plank),{inv,yonder_identity:entity(item,3)}},
  {world([]),p([i(2,metal_chisel,1),i(3,rock,200)]),action(brick),{inv,yonder_identity:entity(item,3)}}]),
 Legacy=P#{skills=>maps:remove(construction,maps:get(skills,P))},
 Payload=yonder_transfer_pg:player_payload(Legacy),
 ?assert(yonder_transfer_pg:player_matches(Payload,P)),
 ?assertNot(yonder_transfer_pg:player_matches(Payload,construction(P,2.0))),
 Stored=binary_to_term(yonder_transfer_pg:player_payload(construction(P,12.34)),[safe]),
 ?assertEqual(12.34,maps:get(construction,maps:get(skills,Stored))).

house_plan_construction_budget_test() ->
 W=world([]),P=p([i(2,mallet,1.1)]),T={tile,10,10},
 Do=fun(World,Player,A,Target)->yonder_expansion:plan(World,Player,A,Target,1000,fun alloc/0,success) end,
 ?assertMatch({error,_},Do(W,construction(P,4.99),410,T)),
 {ok,Start}=Do(W,construction(P,5.0),410,T),[{put,One}]=maps:get(ground,Start),
 ?assertMatch({error,_},Do(world([One]),construction(P,7.99),411,{tile,11,10})),
 {ok,Added}=Do(world([One]),construction(P,8.0),411,{tile,11,10}),
 [{put,Two}]=maps:get(ground,Added),
 ?assertMatch({error,_},Do(world([Two]),construction(P,7.99),413,T)),
 ?assertMatch({ok,_},Do(world([Two]),construction(P,8.0),413,T)),
 %% An existing over-budget plan can still be reduced or deleted.
 {ok,Reduced}=Do(world([Two]),P,412,{tile,11,10}),
 [{put,Smaller}]=maps:get(ground,Reduced),?assertEqual([{10,10}],maps:get(tiles,Smaller)),
 ?assertMatch({ok,_},Do(world([Smaller]),P,412,T)),
 %% Shared edges count once as interior, so a 2x2 house costs 4+8=12.
 Square=One#{tiles=>[{10,10},{11,10},{10,11},{11,11}]},
 ?assertMatch({error,_},Do(world([Square]),construction(P,11.99),413,T)),
 ?assertMatch({ok,_},Do(world([Square]),construction(P,12.0),413,T)).

house_plans_require_level_ground_test() ->
 W=world([]),Corners=maps:get(corners,W),P=construction(p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2)]),20.0),
 Do=fun(World,A,T)->yonder_expansion:plan(World,P,A,T,1000,fun alloc/0,success) end,
 FlatError={error,<<"Level the ground across the entire house plan first">>},
 lists:foreach(fun(XY)->
  Sloped=W#{corners=>Corners#{XY=>{11,dirt,0}}},
  ?assertEqual(FlatError,Do(Sloped,410,{tile,10,10}))
 end,[{10,10},{11,10},{10,11},{11,11}]),
 {ok,Start}=Do(W,410,{tile,10,10}),[{put,One}]=maps:get(ground,Start),
 W1=world([One]),
 SlopedAddition=W1#{corners=>Corners#{{12,10}=>{11,dirt,0}}},
 ?assertEqual(FlatError,Do(SlopedAddition,411,{tile,11,10})),
 {ok,Added}=Do(W1,411,{tile,11,10}),[{put,Two}]=maps:get(ground,Added),
 Changed=(world([Two]))#{corners=>Corners#{{12,11}=>{11,dirt,0}}},
 ?assertEqual(FlatError,Do(Changed,413,{tile,10,10})),
 ?assertMatch({ok,_},Do(Changed,412,{tile,11,10})),
 ?assertMatch({ok,_},Do(world([Two]),413,{tile,10,10})),
 %% Standalone fences can still start and continue on the same slope.
 Slope=W#{corners=>Corners#{{10,10}=>{11,dirt,0}}},
 {ok,FenceStart}=Do(Slope,600,{edge,h,10,10}),[{put,Fence}]=maps:get(ground,FenceStart),
 ?assertMatch({ok,_},Do(Slope#{items=>#{maps:get(id,Fence)=>Fence}},414,{edge,h,10,10})).

house_wall_managed_stamina_pacing_test() ->
 %% Use real contribution progress, timers, drain and idle regeneration.
 %% Force successful attempts so skill/material failure odds do not add retries.
 lists:foreach(fun({Action,Material,Amount,Fastener,FastenerAmount})->
  Edge={h,10,10},Frame=#{type=>boundary_frame,progress=>0,required=>10,quality=>1.0,damage=>0},
  House=(pos(i(10,building_plan,20)))#{fixed=>true,finished=>true,tiles=>[{10,10}],
    sections=>#{Edge=>Frame},roofs=>#{}},
  P=p([(i(2,mallet,1.1))#{quality=>1.0},i(3,Material,Amount),i(4,Fastener,FastenerAmount)]),
  {Managed,Rest,Completed}=build_wall_timing(world([House]),P,Action,10,true,0.0,0.0),
  {Continuous,+0.0,_}=build_wall_timing(world([House]),P,Action,10,false,0.0,0.0),
  ?assert(Managed>=110.0 andalso Managed=<130.0),
  ?assert(Rest>20.0),
  ?assert(Continuous>Managed+15.0),
  Built=maps:get(maps:get(id,House),maps:get(items,Completed)),
  ?assertMatch(#{progress:=10,required:=10},maps:get(Edge,maps:get(sections,Built)))
 end,[{604,plank,20,large_nail,0.5},{605,brick,200,mortar,10}]).

build_wall_timing(W,_P,_Action,0,_Manage,Seconds,Rest) -> {Seconds,Rest,W};
build_wall_timing(W,P,Action,Remaining,Manage,Seconds,Rest) ->
 C=maps:get(condition,P),
 case Manage andalso maps:get(stamina,C)<35.0 of
  true->
   Recovered=yonder_condition:advance(yonder_condition:set_blocked(C,false),1.0),
   %% Keep resting to full before the next contribution.
   build_wall_rest(W,P#{condition=>Recovered},Action,Remaining,Seconds+1.0,Rest+1.0);
  false->
   Duration=yonder_context:duration_ms(Action,P)/1000.0,
   Working=yonder_condition:set_blocked(C,true,yonder_condition:stamina_drain_rate(Action)),
   After=yonder_condition:set_blocked(yonder_condition:advance(Working,Duration),false),
   {ok,Plan}=yonder_expansion:plan(W,P#{condition=>After},Action,{edge,h,10,10},1000,fun alloc/0,success),
   [{put,House}]=maps:get(ground,Plan),
   Next=W#{items=>#{maps:get(id,House)=>House}},
   build_wall_timing(Next,maps:get(player,Plan),414,Remaining-1,Manage,Seconds+Duration,Rest)
 end.

build_wall_rest(W,P,Action,Remaining,Seconds,Rest) ->
 C=maps:get(condition,P),
 case maps:get(stamina,C)>=100.0 of
  true->build_wall_timing(W,P,Action,Remaining,true,Seconds,Rest);
  false->build_wall_rest(W,P#{condition=>yonder_condition:advance(C,1.0)},Action,Remaining,Seconds+1.0,Rest+1.0)
 end.

failed_construction_preserves_material_stacks_test() ->
 Now=erlang:system_time(millisecond),
 %% Both partial planks are needed; the spare plank must remain untouched.
 Is=[i(2,mallet,1.1),i(3,plank,1),i(4,plank,2),i(5,plank,2),
     (i(6,small_nail,0.0228))#{material=>copper}],P=p(Is),
 {ok,Plan}=yonder_expansion:plan(world([]),P,600,{edge,h,10,10},Now,fun alloc/0,fail),
 ?assertEqual([],maps:get(ground,Plan)),
 After=maps:get(player,Plan),
 lists:foreach(fun(I)->
  {ok,Left}=yonder_player:item_by_id(After,maps:get(id,I)),
  ?assertEqual(yonder_item:weight(I),yonder_item:weight(Left)),
  Hit=case maps:get(id,I)=:=yonder_identity:entity(item,5) of true->0;false->1 end,
  ?assertEqual(Hit,yonder_item:damage(Left))
 end,Is),
 %% A failure must leave enough complete nails for the next successful attempt.
 {ok,Retry}=yonder_expansion:plan(world([]),After,600,{edge,h,10,10},Now,fun alloc/0,success),
 [{put,Fence}]=maps:get(ground,Retry),?assertMatch(#{progress:=1},maps:get(construction,Fence)),
 ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Retry),yonder_identity:entity(item,6))).

failed_house_contributions_preserve_progress_test() ->
 Now=erlang:system_time(millisecond),Edge={h,10,10},
 Wall=#{type=>stone_wall,progress=>3,required=>10,quality=>75.0,damage=>4},
 Roof=#{type=>wooden_roof,progress=>2,required=>10,quality=>70.0,damage=>0},
 House=(pos(i(10,building_plan,20)))#{fixed=>true,finished=>true,tiles=>[{10,10}],
   sections=>#{Edge=>Wall},roofs=>#{{10,10}=>Roof}},
 P=p([i(2,mallet,1.1),i(3,brick,20),i(4,mortar,1),i(5,plank,2),i(6,large_nail,0.05)]),
 lists:foreach(fun({Target,Used})->
  {ok,Plan}=yonder_expansion:plan(world([House]),P,414,Target,Now,fun alloc/0,fail),
  ?assertEqual([{put,House}],maps:get(ground,Plan)),
  After=maps:get(player,Plan),
  lists:foreach(fun(I)->
   {ok,Left}=yonder_player:item_by_id(After,maps:get(id,I)),
   ?assertEqual(yonder_item:weight(I),yonder_item:weight(Left)),
   ?assertEqual(case lists:member(maps:get(type,I),[mallet|Used]) of true->1;false->0 end,yonder_item:damage(Left))
  end,maps:get(inventory,P))
 end,[{{edge,h,10,10},[brick,mortar]},{{tile,10,10},[plank,large_nail]}]),
 Complete=House#{sections=>#{Edge=>Wall#{progress=>10}},roofs=>#{}},
 {ok,FailedRoof}=yonder_expansion:plan(world([Complete]),P,613,{tile,10,10},Now,fun alloc/0,fail),
 ?assertEqual([],maps:get(ground,FailedRoof)).

failed_metal_gate_damages_only_eligible_material_test() ->
 Now=erlang:system_time(millisecond),
 Cold=(i(3,metal,3))#{material=>gold},
 Wrong=yonder_metal:stamp(i(4,metal,3),1600.0,Now),
 Gold=yonder_metal:stamp((i(5,metal,2.45))#{material=>gold},1600.0,Now),
 P=p([i(2,mallet,1.1),Cold,Wrong,Gold,i(6,large_nail,0.05)]),
 {ok,Plan}=yonder_expansion:plan(world([]),P,626,{edge,h,10,10},Now,fun alloc/0,fail),
 After=maps:get(player,Plan),
 lists:foreach(fun(I)->?assertEqual({ok,I},yonder_player:item_by_id(After,maps:get(id,I))) end,[Cold,Wrong]),
 {ok,Left}=yonder_player:item_by_id(After,maps:get(id,Gold)),
 ?assertEqual(2.45,yonder_item:weight(Left)),?assertEqual(1,yonder_item:damage(Left)).

failed_paving_preserves_material_weight_test() ->
 Now=erlang:system_time(millisecond),
 Ground=(pos(i(10,packed_dirt,20)))#{fixed=>true,slot=>{surface,{10,10}}},
 lists:foreach(fun({A,Type})->
  P=p([i(2,mallet,1.1),i(3,Type,20)]),
  {ok,Plan}=yonder_expansion:plan(world([Ground]),P,A,{tile,10,10},Now,fun alloc/0,fail),
  ?assertEqual([],maps:get(ground,Plan)),
  {ok,Left}=yonder_player:item_by_id(maps:get(player,Plan),yonder_identity:entity(item,3)),
  ?assertEqual(20.0,yonder_item:weight(Left)),?assertEqual(1,yonder_item:damage(Left))
 end,[{425,cobblestones},{426,paving_slab}]).

crop_elapsed_time_test() ->
 Crop=(pos(i(2,wheat_crop,0.2)))#{crop=>wheat,planted_at=>1000,crop_at=>1000,crop_damage=>0.0},
 Half=yonder_expansion:evolve(Crop,1000+12*3600000),?assertEqual(24.0,maps:get(crop_damage,Half)),
 ?assertEqual(yonder_expansion:evolve(Crop,1000+24*3600000),yonder_expansion:evolve(Half,1000+24*3600000)).

heat_batch_is_replay_stable_test() ->
 Ore=(i(2,iron_ore,20))#{loaded_at=>1000,batch_skill=>100.0,batch_seed=>1234},
 Fire=(pos(i(3,furnace,20)))#{lit=>true,heat_tick=>1000,temperature=>20.0,fuel_ms=>3600000,contents=>[Ore]},
 A=yonder_expansion:evolve(Fire,1000+600000),B=yonder_expansion:evolve(Fire,1000+600000),?assertEqual(A,B),
 [Out]=maps:get(contents,A),?assertEqual(metal,maps:get(type,Out)),?assert(yonder_item:weight(Out)=<1.0).

all_metals_support_forging_test() ->
 Now=erlang:system_time(millisecond),Anvil=pos(i(3,large_anvil,5)),
 lists:foreach(fun(M)->Metal=yonder_metal:stamp((i(2,metal,20))#{material=>M},1600.0,Now),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),p([Metal]),action(metal_longsword_blade),{item,maps:get(id,Anvil)},Now,fun alloc/0,success),
 Out=lists:last(maps:get(inventory,maps:get(player,Plan))),?assertEqual(M,yonder_item:material(Out)) end,yonder_metal:metals()).

small_anvil_preserves_uneven_excess_test() ->
 Now=erlang:system_time(millisecond),A=yonder_metal:stamp(i(2,metal,2),1200.0,Now),B=yonder_metal:stamp(i(3,metal,0.1),1200.0,Now),
 {ok,Plan}=yonder_expansion:plan(world([]),p([A,B]),action(small_anvil),{inv,maps:get(id,B)},Now,fun alloc/0,success),
 Inv=maps:get(inventory,maps:get(player,Plan)),?assert(abs(lists:sum([yonder_item:weight(I)||I<-Inv])-2.1)<0.001),
 ?assertEqual(1.0,yonder_item:weight(lists:last(Inv))).

all_material_gates_and_collision_test() ->
 P=p([i(2,mallet,1.1),yonder_metal:stamp((i(3,metal,20))#{material=>gold},1600.0,erlang:system_time(millisecond)),i(4,large_nail,0.5)]),
 {ok,Plan}=yonder_expansion:plan(world([]),P,626,{edge,h,10,10},1000,fun alloc/0,success),
 [{put,O}]=maps:get(ground,Plan),?assertEqual(gold,yonder_item:material(O)),
 S=maps:get(construction,O),Closed=O#{construction=>S#{progress=>10}},
 W=yonder_expansion:blocked_edges(#{1=>Closed}),
 {_,Y}=yonder_collision:move(W,{10.5,9.5},{10.5,10.5}),?assert(Y<10.0),
 Open=Closed#{construction=>(maps:get(construction,Closed))#{open=>true}},
 ?assertEqual(#{},yonder_expansion:blocked_edges(#{1=>Open})),
 {OX,OY}=yonder_collision:move(#{},{10.5,9.5},{10.5,10.5}),
 ?assert(abs(OX-10.5)<0.000001 andalso abs(OY-10.5)<0.000001).

building_frames_and_roof_dependency_test() ->
 W=world([]),P=construction(p([i(2,mallet,1.1)]),5.0),
 {ok,Start}=yonder_expansion:plan(W,P,410,{tile,10,10},1000,fun alloc/0,success),
 [{put,B}]=maps:get(ground,Start),W1=W#{items=>#{maps:get(id,B)=>B}},
 {ok,Finished}=yonder_expansion:plan(W1,P,413,{tile,10,10},1000,fun alloc/0,success),
 [{put,Frame}]=maps:get(ground,Finished),?assertEqual(4,map_size(maps:get(sections,Frame))),
 W2=W#{items=>#{maps:get(id,Frame)=>Frame}},
 ?assertMatch({error,_},yonder_expansion:plan(W2,P,613,{tile,10,10},1000,fun alloc/0,success)),
 ?assertMatch({error,_},yonder_expansion:plan(W1,P,411,{tile,12,10},1000,fun alloc/0,success)).

fractional_seeds_combine_test() ->
 A=i(2,wheat_seed,0.008),B=i(3,wheat_seed,0.008),
 {ok,Combined}=yonder_item:combine(A,B),?assertEqual(0.016,yonder_item:weight(Combined)).

foraged_crop_seeds_are_plantable_test() ->
 Field=(pos(i(10,tilled_field,20)))#{fixed=>true,slot=>{surface,{10,10}}},
 Pot=(pos(i(11,flower_pot,1)))#{soil=>true},W=world([Field,Pot]),
 rand:seed(exsplus,{17,42,91}),
 lists:foreach(fun({Crop,N})->
  Type=list_to_existing_atom(atom_to_list(Crop)++"_seed"),
  Target=case Crop of flower->{item,maps:get(id,Pot)};_->{tile,10,10} end,
  Action=case Crop of flower->912;_->500+N end,
  lists:foreach(fun(_)->
   Seed=i(2,Type,yonder_item:roll_weight(Type)),P=p([Seed]),
   ?assertEqual(0.01,yonder_item:weight(Seed)),
   ?assertEqual(ok,yonder_expansion:check(W,P,Action,Target)),
   {ok,Plan}=yonder_expansion:plan(W,P,Action,Target,erlang:system_time(millisecond),fun alloc/0,success),
   ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
   ?assertMatch([{put,_}],maps:get(ground,Plan))
  end,lists:seq(1,20))
 end,lists:zip(yonder_expansion:crops(),lists:seq(0,7))).

planting_small_seed_stacks_and_failures_test() ->
 Field=(pos(i(10,tilled_field,20)))#{fixed=>true,slot=>{surface,{10,10}}},W=world([Field]),T={tile,10,10},
 lists:foreach(fun({Crop,N})->
  Type=list_to_existing_atom(atom_to_list(Crop)++"_seed"),Action=500+N,
  lists:foreach(fun(Kg)->
   Seed=i(2,Type,Kg),P=p([Seed]),
   ?assertEqual(ok,yonder_expansion:check(W,P,Action,T)),
   {ok,Failed}=yonder_expansion:plan(W,P,Action,T,1000,fun alloc/0,fail),
   ?assertEqual([],maps:get(ground,Failed)),
   ?assertEqual([Seed],maps:get(inventory,maps:get(player,Failed))),
   {ok,Plan}=yonder_expansion:plan(W,maps:get(player,Failed),Action,T,1000,fun alloc/0,success),
   [{put,Planted}]=maps:get(ground,Plan),?assertEqual(Crop,maps:get(crop,Planted)),
   case Kg>0.01 of
    false->?assertEqual([],maps:get(inventory,maps:get(player,Plan)));
    true->[Left]=maps:get(inventory,maps:get(player,Plan)),?assertEqual(0.02,yonder_item:weight(Left))
   end
  end,[0.001,0.008,0.01,0.03])
 end,lists:zip(lists:delete(flower,yonder_expansion:crops()),lists:seq(0,6))).

planting_consumes_only_active_seed_stack_test() ->
 Field=(pos(i(10,tilled_field,20)))#{fixed=>true,slot=>{surface,{10,10}}},
 Other=(i(2,barley_seed,0.03))#{quality=>10.0},Active=(i(3,barley_seed,0.008))#{quality=>70.0},
 P=(p([Other,Active]))#{selected=>1},
 {ok,Plan}=yonder_expansion:plan(world([Field]),P,501,{tile,10,10},1000,fun alloc/0,success),
 ?assertEqual([Other],maps:get(inventory,maps:get(player,Plan))),
 [{put,Crop}]=maps:get(ground,Plan),?assertEqual(70.0,maps:get(seed_quality,Crop)).

large_plan_payload_is_bounded_test() ->
 Tiles=[{X,10}||X<-lists:seq(0,255)],B=(pos(i(2,building_plan,20)))#{tiles=>Tiles,sections=>#{},roofs=>#{},fixed=>true,finished=>false},
 %% Synthetic skill above the gameplay cap exercises the payload's hard limit.
 W0=world([B]),Corners=maps:merge(maps:get(corners,W0),maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,256),Y<-[10,11]])),
 W=W0#{width=>512,corners=>Corners},P=construction(p([i(3,mallet,1.1)]),1000.0),
 {ok,Plan}=yonder_expansion:plan(W,P,413,{tile,10,10},1000,fun alloc/0,success),
 [{put,Frame}]=maps:get(ground,Plan),?assertEqual(514,map_size(maps:get(sections,Frame))),
 Roof=#{type=>stone_roof,progress=>10,required=>10,damage=>0,quality=>80.0},
 Full=Frame#{roofs=>maps:from_list([{T,Roof}||T<-Tiles])},
 ?assert(byte_size(yonder_transfer_pg:item_payload(Full))<65536),
 ?assert(length(yonder_expansion:render(Full,1000))=<1536).

catalogue_all_recipes_are_executable_test() ->
 Now=erlang:system_time(millisecond),
 lists:foreach(fun(R)->
   TT=maps:get(tool,R),MT=maps:get(material,R),
   Tool=(yonder_metal:stamp(i(2,TT,1000),1600.0,Now))#{lock_id=>123,material=>case maps:get(precious,R,false) of true->gold;false->yonder_item:default_material(TT) end},Material=(yonder_metal:stamp(i(3,MT,1000),1600.0,Now))#{lock_id=>123},
   Extras=[i(10+N,T,1000)||{{T,_},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(1,length(maps:get(extra,R,[]))))],
   Tools=[i(100+N,T,1)||{T,N}<-lists:zip(maps:get(tools,R,[]),lists:seq(1,length(maps:get(tools,R,[]))))],
   Is=case TT of hand->[Material|Extras++Tools];_->[Tool,Material|Extras++Tools] end,
   Player=case TT of hand->(p(Is))#{selected=>none};_->p(Is) end,
   {ok,Plan}=yonder_expansion:plan(world([]),Player,maps:get(action,R),{inv,maps:get(id,Material)},Now,fun alloc/0,success),
   ?assert(lists:any(fun(I)->maps:get(type,I)=:=maps:get(product,R) end,maps:get(inventory,maps:get(player,Plan))))
 end,yonder_catalogue:recipes()).

heat_incremental_matches_restart_test() ->
 Ore=(i(2,iron_ore,20))#{loaded_at=>1000,batch_skill=>40.0,batch_seed=>12},
 Fire=(pos(i(3,furnace,20)))#{lit=>true,heat_tick=>1000,temperature=>20.0,fuel_ms=>900000,contents=>[Ore]},
 Once=yonder_expansion:evolve(Fire,901000),
 Steps=lists:foldl(fun(T,I)->yonder_expansion:evolve(I,T) end,Fire,lists:seq(31000,901000,30000)),
 [A]=maps:get(contents,Once),[B]=maps:get(contents,Steps),
 ?assertEqual(maps:with([type,material,weight,batch_attempt],A),maps:with([type,material,weight,batch_attempt],B)),
 ?assertEqual(false,maps:get(lit,Once)),?assertEqual(0,maps:get(fuel_ms,Once)).

harvest_tending_and_public_damage_test() ->
 Now=erlang:system_time(millisecond),Crop=(pos(i(2,potato_crop,0.2)))#{fixed=>true,crop=>potato,planted_at=>Now-86400000,crop_at=>Now,crop_damage=>48.0,seed_quality=>80.0},
 P=p([i(3,metal_rake,1.2)]),W=world([Crop]),T={item,maps:get(id,Crop)},
 {ok,Tend}=yonder_expansion:plan(W,P,421,T,Now,fun alloc/0,success),[{put,Healthy}]=maps:get(ground,Tend),?assertEqual(23.0,maps:get(crop_damage,Healthy)),
 put(expansion_test_alloc,1000),Alloc=fun()->N=get(expansion_test_alloc),put(expansion_test_alloc,N+1),yonder_identity:entity(item,N) end,
 {ok,Harvest}=yonder_expansion:plan(world([Healthy]),maps:get(player,Tend),422,T,Now,Alloc,success),
 Inv=maps:get(inventory,maps:get(player,Harvest)),?assert(lists:any(fun(I)->maps:get(type,I)=:=potato end,Inv)),?assert(lists:any(fun(I)->maps:get(type,I)=:=potato_seed end,Inv)),
 Chest=(pos(i(4,chest,20)))#{damage=>99},
 ?assertMatch({ok,_},yonder_expansion:plan(world([Chest]),(p([]))#{selected=>none},400,{item,maps:get(id,Chest)},Now,Alloc,success)).

storage_rejects_nesting_and_capacity_test() ->
 Now=erlang:system_time(millisecond),Chest=pos(i(2,chest,20)),Cid=maps:get(id,Chest),
 ?assertMatch({error,_},yonder_container:store(world([Chest]),p([i(3,barrel,20)]),Cid,maps:get(id,i(3,barrel,20)),Now)),
 Full=Chest#{contents=>[i(N,rock,0.2)||N<-lists:seq(10,69)]},
 ?assertMatch({error,_},yonder_container:store(world([Full]),p([i(3,rock,0.2)]),Cid,maps:get(id,i(3,rock,0.2)),Now)).

cooling_and_refueling_preserve_elapsed_heat_test() ->
 Now=erlang:system_time(millisecond),Fire=(pos(i(2,campfire,20)))#{lit=>true,heat_tick=>Now-300000,temperature=>20.0,fuel_ms=>600000,contents=>[]},
 {ok,Plan}=yonder_expansion:plan(world([Fire]),p([i(3,log,2)]),402,{item,maps:get(id,Fire)},Now,fun alloc/0,success),
 [{put,Refueled}]=maps:get(ground,Plan),?assert(abs(maps:get(temperature,Refueled)-610.0)<0.000001),
 Out=yonder_expansion:evolve(Fire,Now+300000),?assertEqual(false,maps:get(lit,Out)),
 Cold=lists:foldl(fun(T,O)->yonder_expansion:evolve(O,T) end,Out,lists:seq(Now+330000,Now+900000,30000)),
 ?assertEqual(20.0,maps:get(temperature,Cold)).

complete_furnished_house_progression_test() ->
 Now=erlang:system_time(millisecond),put(expansion_test_alloc,2000),
 Alloc=fun()->N=get(expansion_test_alloc),put(expansion_test_alloc,N+1),yonder_identity:entity(item,N) end,
 P=construction(p([i(2,mallet,1.1),i(3,plank,500),i(4,large_nail,10),i(5,brick,500),i(6,mortar,50)]),5.0),
 Step=fun(A,T,{W,P0})->{ok,Plan}=yonder_expansion:plan(W,P0,A,T,Now,Alloc,success),
   Is=lists:foldl(fun({put,I},Acc)->Acc#{maps:get(id,I)=>I};({delete,Id},Acc)->maps:remove(Id,Acc) end,maps:get(items,W),maps:get(ground,Plan)),
   {W#{items=>Is},maps:get(player,Plan)} end,
 Start=Step(413,{tile,10,10},Step(410,{tile,10,10},{world([]),P})),
 Walls=lists:foldl(fun({A,T},Acc)->First=Step(A,T,Acc),lists:foldl(fun(_,St)->Step(414,T,St) end,First,lists:seq(1,9)) end,Start,
   [{604,{edge,h,10,10}},{606,{edge,v,10,10}},{608,{edge,h,10,11}},{605,{edge,v,11,10}}]),
 RoofStart=Step(613,{tile,10,10},Walls),
 {W1,P1}=lists:foldl(fun(_,St)->Step(414,{tile,10,10},St) end,RoofStart,lists:seq(1,9)),
 [House]=maps:values(maps:get(items,W1)),?assert(lists:all(fun(S)->maps:get(progress,S)=:=10 end,maps:values(maps:get(sections,House)))),
 ?assertEqual(10,maps:get(progress,maps:get({10,10},maps:get(roofs,House)))),
 {_,P2}=Step(action(table),{inv,yonder_identity:entity(item,3)},{W1,P1}),
 ?assertEqual(table,maps:get(type,lists:last(maps:get(inventory,P2)))),
 {W2,_}=Step(415,{edge,h,10,11},{W1,P2}),
 ?assertNot(maps:is_key({h,10,11},yonder_expansion:blocked_edges(maps:get(items,W2)))).

metal_nails_contribute_whole_units_test() ->
 Now=erlang:system_time(millisecond),Nail=(i(4,small_nail,0.0228))#{material=>copper},
 {ok,Plan}=yonder_expansion:plan(world([]),p([i(2,mallet,1.1),i(3,plank,2),Nail]),600,{edge,h,10,10},Now,fun alloc/0,success),
 ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Plan),maps:get(id,Nail))).

plan_removal_and_holes_test() ->
 Now=erlang:system_time(millisecond),P=p([i(2,mallet,1.1)]),
 Line=(pos(i(3,building_plan,20)))#{fixed=>true,finished=>false,tiles=>[{9,10},{10,10},{11,10}],sections=>#{},roofs=>#{}},
 ?assertMatch({error,_},yonder_expansion:plan(world([Line]),P,412,{tile,10,10},Now,fun alloc/0,success)),
 Ring=[{X,Y}||X<-lists:seq(9,11),Y<-lists:seq(9,11),{X,Y}=/={10,10},{X,Y}=/={10,9}],
 Open=Line#{tiles=>Ring},
 ?assertMatch({error,_},yonder_expansion:plan(world([Open]),P,411,{tile,10,9},Now,fun alloc/0,success)).

server_render_states_test() ->
 Now=erlang:system_time(millisecond),Base=(pos(i(2,wooden_fence,20)))#{edge=>{h,10,10}},
 S=#{type=>wooden_fence,progress=>0,required=>10,quality=>80.0,damage=>0},
 [Frame]=yonder_expansion:render(Base#{construction=>S},Now),?assertEqual(boundary_frame,element(1,Frame)),
 ?assertEqual(-2.0,element(4,Frame)),
 [Partial]=yonder_expansion:render(Base#{construction=>S#{progress=>3}},Now),
 [Full]=yonder_expansion:render(Base#{construction=>S#{progress=>10}},Now),?assert(element(6,Partial)<element(6,Full)),
 [Open]=yonder_expansion:render(Base#{construction=>S#{progress=>10,open=>true}},Now),?assert(element(8,Open)>element(8,Full)),
 [Hurt]=yonder_expansion:render(Base#{construction=>S#{progress=>10,damage=>80}},Now),?assert(element(10,Hurt)<element(10,Full)),
 Fire=(pos(i(3,campfire,20)))#{lit=>true},?assertEqual(1,length(yonder_expansion:render(Fire,Now))).

decayed_tool_invalidates_construction_test() ->
 Now=erlang:system_time(millisecond),Mallet=(i(2,mallet,1.1))#{damage=>100},
 ?assertMatch({error,_},yonder_expansion:plan(world([]),p([Mallet,i(3,plank,20),i(4,small_nail,0.2)]),600,{edge,h,10,10},Now,fun alloc/0,success)).

failed_forging_wears_workstation_test() ->
 Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp(i(2,metal,1),1200.0,Now),Anvil=pos(i(3,small_anvil,1)),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),p([Metal]),action(small_nail),{item,maps:get(id,Anvil)},Now,fun alloc/0,fail),
 [{put,Worn}]=maps:get(ground,Plan),?assert(yonder_item:damage(Worn)>yonder_item:damage(Anvil)).

mind_awarded_for_crafting_not_preview_test() ->
 Knife=i(2,crude_knife,0.15),Stick=i(3,stick,0.3),P=p([Knife,Stick]),
 A=action(fire_drill),T={inv,maps:get(id,Stick)},Now=erlang:system_time(millisecond),
 Mind=fun(Plan)->maps:get(mind,maps:get(skills,maps:get(player,Plan))) end,
 {ok,Preview}=yonder_expansion:plan(world([]),P,A,T,Now,fun alloc/0,validate),
 {ok,Success}=yonder_expansion:plan(world([]),P,A,T,Now,fun alloc/0,success),
 {ok,Failure}=yonder_expansion:plan(world([]),P,A,T,Now,fun alloc/0,fail),
 ?assertEqual(1.0,Mind(Preview)),?assert(Mind(Success)>1.0),
 ?assertEqual(Mind(Success),Mind(Failure)).

construction_trains_mind_at_trade_cap_test() ->
 P0=p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2)]),
 P=construction(P0,100.0),
 {ok,Plan}=yonder_expansion:plan(world([]),P,600,{edge,h,10,10},1000,fun alloc/0,success),
 ?assert(maps:get(mind,maps:get(skills,maps:get(player,Plan)))>1.0).

clay_requires_own_ground_material_test() ->
    P=p([i(2,shovel,1.2)]), W=world([]), T={tile,10,10},
    ?assertNot(lists:keymember(430,1,yonder_expansion:actions(W,P,T))),
    ?assertMatch({error,_},yonder_expansion:plan(W,P,430,T,1000,fun alloc/0,success)),
    Clay=W#{corners=>maps:map(fun(_,{H,_,R})->{H,clay,R} end,maps:get(corners,W))},
    ?assert(lists:keymember(430,1,yonder_expansion:actions(Clay,P,T))),
    {ok,Plan}=yonder_expansion:plan(Clay,P,430,T,1000,fun alloc/0,success),
    ?assertEqual(clay,maps:get(type,lists:last(maps:get(inventory,maps:get(player,Plan))))).

construction_render_fraction_and_roof_height_test() ->
    Base=pos(i(50,stone_wall,20)),
    lists:foreach(fun({N,Required,Fraction})->
        S=#{type=>stone_wall,progress=>N,required=>Required},
        [Part]=yonder_expansion:render(Base#{edge=>{h,10,10},construction=>S},1000),
        ?assertEqual(stone_wall,element(1,Part)),
        ?assertEqual(Fraction,element(6,Part))
    end,[{1,10,0.1},{1,4,0.25},{1,2,0.5},{10,10,1.0}]),
    House=Base#{type=>building_plan,tiles=>[{10,10}],sections=>#{},
        roofs=>#{{10,10}=>#{type=>stone_roof,progress=>10,required=>10}}},
    [Roof]=[R || R<-yonder_expansion:render(House,1000),element(1,R)=:=stone_roof],
    ?assertEqual(2.8,element(3,Roof)).

felled_tree_keeps_source_scale_and_heading_test() ->
    I=pos(i(60,felled_tree,80)),Source=I#{felled_from=>#{scale=>192,yaw=>64}},
    [Part]=yonder_expansion:render(Source,1000),
    ?assertEqual({1.5,1.5,1.5},{element(5,Part),element(6,Part),element(7,Part)}),
    ?assert(abs(element(8,Part)-math:pi()/2)<0.0001),
    ?assertEqual([Part],yonder_expansion:render(Source#{weight=>20.0},2000)),
    <<_:32/little,108:16/little,_Item:31/binary,_Location:17/binary,1:16/little,
        22:16/little,_Position:12/binary,Sx:32/little-float,Sy:32/little-float,Sz:32/little-float,
        Heading:32/little-float,_Tail/binary>>=yonder_proto:encode({item_spawned,Source}),
    ?assertEqual({1.5,1.5,1.5},{Sx,Sy,Sz}),?assert(abs(Heading-math:pi()/2)<0.0001),
    [Legacy]=yonder_expansion:render(I,1000),?assertEqual(1.0,element(5,Legacy)).

construction_render_targets_test() ->
    S=#{type=>timber_wall,progress=>1,required=>10,quality=>80.0,damage=>0},
    Edges=[{h,10,10},{h,11,12},{v,10,11},{v,12,10}],
    House=(pos(i(10,building_plan,20)))#{finished=>true,tiles=>[{10,10},{11,10}],
        sections=>maps:from_list([{E,S}||E<-Edges]),
        roofs=>#{{11,10}=>S#{type=>wooden_roof}}},
    Parts=yonder_expansion:render(House,1000),
    Packet=yonder_proto:encode({item_spawned,House}),
    Size=length(Parts)*48,
    Encoded=binary:part(Packet,byte_size(Packet)-Size,Size),
    Targets=[case Kind of 1->{tile,X,Y};2->{edge,case Axis of 0->h;1->v end,X,Y} end
        || <<_:42/binary,Kind:8,X:16/little,Y:16/little,Axis:8>><=Encoded],
    ?assertEqual(lists:sort([{tile,10,10},{tile,11,10},{tile,11,10}]++
        [{edge,A,X,Y}||{A,X,Y}<-Edges]),lists:sort(Targets)),
    P=p([i(2,mallet,1.1),i(3,plank,20),i(4,large_nail,1)]),
    lists:foreach(fun(T)->
        ?assertEqual(ok,yonder_expansion:check(world([House]),P,414,T))
    end,[T||T={edge,_,_,_}<-Targets]).

flatten_changes_corners_not_surface_test() ->
 Ground=(pos(i(10,packed_dirt,20)))#{fixed=>true,slot=>{surface,{10,10}}},
 W0=world([Ground]),Cs=maps:get(corners,W0),W=W0#{corners=>Cs#{{10,10}=>{14,dirt,0}}},
 P=p([i(2,mallet,1.1)]),
 {ok,Plan}=yonder_expansion:plan(W,P,424,{tile,10,10},1000,fun alloc/0,success),
 ?assertEqual(4,length(maps:get(terrain,Plan))),
 ?assertEqual([{maps:get(id,Ground),Ground}],maps:get(read_ground,Plan)),
 ?assert(lists:all(fun({_,_,C})->C=:={11,dirt,0} end,maps:get(terrain,Plan))),
 [{put,After}]=maps:get(ground,Plan),?assertEqual(packed_dirt,maps:get(type,After)),
 Skills=maps:get(skills,maps:get(player,Plan)),
 ?assert(maps:get(paving,Skills)>1),?assertEqual(1.0,maps:get(carpentry,Skills)),
 {ok,Failed}=yonder_expansion:plan(W,P,424,{tile,10,10},1000,fun alloc/0,fail),
 ?assertEqual([],maps:get(terrain,Failed)),?assertEqual([],maps:get(ground,Failed)),
 ?assertMatch({error,_},yonder_expansion:plan(W0,P,424,{tile,10,10},1000,fun alloc/0,success)),
 Bedrock=W#{corners=>Cs#{{10,10}=>{14,dirt,14}}},
 ?assertMatch({error,_},yonder_expansion:plan(Bedrock,P,424,{tile,10,10},1000,fun alloc/0,success)).

paving_skill_governs_ground_work_test() ->
 Ground=(pos(i(10,packed_dirt,20)))#{fixed=>true,slot=>{surface,{10,10}}},
 P=p([i(2,mallet,1.1),i(3,cobblestones,20)]),
 {ok,Plan}=yonder_expansion:plan(world([Ground]),P,425,{tile,10,10},1000,fun alloc/0,success),
 S=maps:get(skills,maps:get(player,Plan)),
 ?assert(maps:get(paving,S)>1),?assertEqual(1.0,maps:get(masonry,S)),
 High=P#{skills=>(maps:get(skills,P))#{paving=>100.0}},
 LowLabel=proplists:get_value(425,yonder_expansion:actions(world([Ground]),P,{tile,10,10})),
 HighLabel=proplists:get_value(425,yonder_expansion:actions(world([Ground]),High,{tile,10,10})),
 ?assertNotEqual(LowLabel,HighLabel),
 LegacyPlayer=P#{skills=>maps:remove(paving,maps:get(skills,P))},
 ?assert(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(LegacyPlayer),P)),
 ?assertNot(yonder_transfer_pg:player_matches(yonder_transfer_pg:player_payload(LegacyPlayer),High)),
 ?assertEqual(#{},yonder_catalogue:item(flattened_dirt)),
 ?assertEqual(packed_dirt,yonder_catalogue:from_id(91)),
 Legacy=Ground#{type=>flattened_dirt},
 Payload=term_to_binary(#{version=>1,item=>maps:remove(id,Legacy)}),
 ?assert(yonder_transfer_pg:item_matches(Payload,yonder_item:canonical_surface(Legacy))).

heating_accepts_empty_containers_test()->
 Now=erlang:system_time(millisecond),Fire=(pos(i(20,campfire,5)))#{lit=>true,heat_tick=>Now,temperature=>500.0,fuel_ms=>600000},
 lists:foreach(fun(Type)->
  I=i(2,Type,1),{ok,Plan}=yonder_container:store(world([Fire]),p([I]),maps:get(id,Fire),maps:get(id,I),Now),
  [{put,Loaded}]=maps:get(ground,Plan),[Stored]=yonder_item:contents(Loaded),
  ?assertEqual(Type,maps:get(type,Stored)),?assertEqual(Now,maps:get(loaded_at,Stored))
 end,[ink_bottle,fountain_pen,bookcase,barrel,paper,water,rock]),
 Full=(i(2,chest,2))#{contents=>[i(3,metal,1)]},
 ?assertEqual({error,<<"Empty the container before putting it in a fire">>},yonder_container:store(world([Fire]),p([Full]),maps:get(id,Fire),maps:get(id,Full),Now)).

crafting_shortages_name_materials_test()->
 Now=erlang:system_time(millisecond),
 Tool=i(2,crafting_knife,0.2),Tiny=i(3,plank,0.1),Enough=Tiny#{weight=>1.0},
 {error,Primary}=yonder_expansion:plan(world([]),p([Tool,Tiny]),1200,{inv,maps:get(id,Tiny)},Now,fun alloc/0,validate),
 ?assertNotEqual(nomatch,binary:match(Primary,<<"plank">>)),
 {error,Extra}=yonder_expansion:plan(world([]),p([Tool,Enough]),1200,{inv,maps:get(id,Enough)},Now,fun alloc/0,validate),
 ?assertNotEqual(nomatch,binary:match(Extra,<<"fibre">>)),?assertNotEqual(nomatch,binary:match(Extra,<<"0.020 kg">>)).
