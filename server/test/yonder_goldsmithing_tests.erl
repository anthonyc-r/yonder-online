-module(yonder_goldsmithing_tests).
-include_lib("eunit/include/eunit.hrl").
near(A,B)->?assert(abs(A-B)<0.000001).
item(Id,T)->yonder_item:new(Id,T,80.0).
rough(Id)->G=yonder_goldsmithing:gem({fixture,Id}),maps:merge(item(Id,rough_gem),G).
player(Inv)->(yonder_player:new(<<"goldsmith">>,{10.5,10.5}))#{id=>1,entity_id=>1,inventory=>Inv,selected=>0,skills=>#{goldsmithing=>80.0,strength=>100.0}}.
time_ms()->erlang:system_time(millisecond).
plan(P,A,Id,Roll)->yonder_goldsmithing:plan(#{},P,A,{inv,Id},time_ms(),fun()->900 end,Roll).
probability_test()->
    near(0.5,math:pow(1-yonder_goldsmithing:probability(1/40),40*20)),
    near(0.5,math:pow(1-yonder_goldsmithing:probability(1/160),160*20)).
distribution_test_()->{timeout,60,fun()->
    Found=length([G||N<-lists:seq(1,5000),G<-[lists:any(fun(X)->yonder_goldsmithing:find(<<"survey">>,{N,X,0},800,800,800)=/=none end,lists:seq(1,20))],G]),
    ?assert(Found>2350 andalso Found<2650),
    Gems=[yonder_goldsmithing:gem(N)||N<-lists:seq(1,12000)],
    lists:foreach(fun(S)->Group=[I||I<-Gems,maps:get(species,maps:get(gem,I))=:=S],Count=length(Group),
        ?assert(Count>1800 andalso Count<2200),Avg=lists:sum([maps:get(quality,I)||I<-Group])/Count,?assert(Avg>48 andalso Avg<53) end,lists:seq(1,6)),
    Qs=[maps:get(quality,I)||I<-Gems],
    Ws=[math:log(yonder_item:weight(I))||I<-Gems],
    ?assert(abs(correlation(Qs,Ws))<0.04),
    lists:foreach(fun(Bin)->N=length([Q||Q<-Qs,trunc(Q/10)=:=Bin]),?assert(N>950 andalso N<1450) end,lists:seq(0,9)),
    Median=lists:nth(6000,lists:sort([yonder_item:weight(I)*5000||I<-Gems])),?assert(Median>0.9 andalso Median<1.15),
    ?assert(lists:sum(Qs)/length(Qs)>49),?assert(lists:sum(Qs)/length(Qs)<52),
    lists:foreach(fun(I)->W=yonder_item:weight(I),?assert(W>=0.00002 andalso W=<0.01),?assertNot(yonder_item:combinable(I)) end,Gems),
    ?assertEqual(yonder_goldsmithing:gem(1),yonder_goldsmithing:gem(1)),
    ?assertEqual(yonder_goldsmithing:find(1,{1,2,3},800,20,800),yonder_goldsmithing:find(1,{1,2,3},3200,80,3200))
end}.
cut_and_set_test()->
    G=rough(2),P=player([item(1,lapidary_tool),G,item(3,jewelers_pliers),item(4,crown)]),
    {ok,Cut}=plan(P,1320,2,success),P1=maps:get(player,Cut),{ok,C}=yonder_player:item_by_id(P1,2),
    ?assertEqual(cut_gem,maps:get(type,C)),near(round(yonder_item:weight(G)*0.7*1000000)/1000000,yonder_item:weight(C)),
    ?assert(maps:get(quality,C)=<min(80,maps:get(quality,G))),
    ?assertMatch({error,_},plan(P1,1320,2,success)),
    SetP=P1#{selected=>1},Before=yonder_item:weight(item(4,crown)),
    {ok,Set}=plan(SetP,1332,4,success),P2=maps:get(player,Set),{ok,Crown}=yonder_player:item_by_id(P2,4),
    ?assertEqual(none,yonder_player:item_by_id(P2,2)),?assertEqual(80.0,maps:get(quality,Crown)),
    near(Before+yonder_item:weight(C),yonder_item:weight(Crown)),?assert(maps:is_key(2,maps:get(gem_settings,Crown))),
    ?assertEqual(Crown,binary_to_term(term_to_binary(Crown))),
    G2=C#{id=>5},P3=P2#{inventory=>[G2|maps:get(inventory,P2)],selected=>0},
    ?assertMatch({error,_},plan(P3,1332,4,success)),?assertMatch({ok,_},plan(P3,1333,4,success)),
    {ok,Failed}=plan(P,1320,2,fail),{ok,F}=yonder_player:item_by_id(maps:get(player,Failed),2),
    ?assertEqual(yonder_item:weight(G),yonder_item:weight(F)),?assertEqual(5,yonder_item:damage(F)),
    {ok,FailSet}=plan(SetP,1330,4,fail),{ok,D}=yonder_player:item_by_id(maps:get(player,FailSet),2),?assertEqual(5,maps:get(damage,D)),
    ?assertEqual(none,maps:get(gem_settings,element(2,yonder_player:item_by_id(maps:get(player,FailSet),4)),none)),
    ?assertMatch({error,_},plan(SetP#{inventory=>[C,item(4,crown)],selected=>0},1330,4,success)).
cut_failure_lifecycle_test()->
    G=(rough(2))#{damage=>90},Tiny=(rough(3))#{weight=>0.000001},
    P=player([item(1,lapidary_tool),G,Tiny]),
    {ok,Failed}=plan(P,1320,2,fail),P1=maps:get(player,Failed),{ok,F}=yonder_player:item_by_id(P1,2),
    ?assertEqual(95,yonder_item:damage(F)),?assertEqual(yonder_item:weight(G),yonder_item:weight(F)),
    ?assertEqual(rough_gem,maps:get(type,F)),?assertEqual(maps:get(gem,G),maps:get(gem,F)),
    ?assertEqual(maps:get(quality,G),maps:get(quality,F)),
    {ok,Broken}=plan(P1,1320,2,fail),?assertEqual(none,yonder_player:item_by_id(maps:get(player,Broken),2)),
    {ok,TinyFailed}=plan(P,1320,3,fail),{ok,TinyF}=yonder_player:item_by_id(maps:get(player,TinyFailed),3),
    ?assertEqual(yonder_item:weight(Tiny),yonder_item:weight(TinyF)),?assertEqual(5,yonder_item:damage(TinyF)).
accessories_test()->
    Rings=[item(N,jewelry_ring)||N<-lists:seq(1,40)],P=player(Rings++[item(100,plate_left_hand),item(101,plate_head),item(102,crown)]),
    {ok,Armour}=yonder_equipment:equip(P,left_hand,100),{ok,Helmet}=yonder_equipment:equip(Armour,head,101),
    Worn=lists:foldl(fun(I,Acc)->{ok,B}=plan(Acc,1343,maps:get(id,I),success),maps:get(player,B) end,Helmet,Rings),
    E=yonder_equipment:normalize(Worn),?assertEqual(40,length(maps:get(left_fingers,maps:get(accessories,E)))),
    ?assertEqual(5,length(yonder_goldsmithing:visible(Worn))),?assertEqual(100,maps:get(left_hand,E)),
    {ok,Prior}=plan(Worn,1347,1,success),?assertMatch([{3,#{id:=1}}|_],yonder_goldsmithing:visible(maps:get(player,Prior))),
    {ok,Crown}=plan(Worn,1345,102,success),?assertEqual(101,maps:get(head,yonder_equipment:normalize(maps:get(player,Crown)))),
    {ok,_,Dropped}=yonder_player:take_id(Worn,40),?assertNot(lists:member(40,maps:get(left_fingers,maps:get(accessories,yonder_equipment:normalize(Dropped))))),
    ?assertEqual(yonder_equipment:empty(),yonder_equipment:normalize(Worn#{inventory=>[]})),
    {Hit,_}=yonder_equipment:protection(Worn,left_hand,100.0),{Expected,_}=yonder_equipment:protection(Helmet,left_hand,100.0),near(Expected,Hit),
    near(maps:get(kg,yonder_strength:load(Worn)),maps:get(kg,yonder_strength:load(P))).
metadata_test()->
    I=rough(1),Bin=yonder_goldsmithing:encode_detail(I),{D,<<>>}=yonder_goldsmithing:decode_detail(Bin),
    near(yonder_item:weight(I),maps:get(weight,D)),
    ?assertEqual(0.0,maps:get(cut_quality,maps:get(gem,D))),?assertEqual(maps:get(species,maps:get(gem,I)),maps:get(species,maps:get(gem,D))),
    ?assertEqual(error,yonder_goldsmithing:decode_detail(<<0:64,6>>)),
    Enc=yonder_proto:encode({container,9,<<"Gems">>,[I]}),
    {ok,[{container,9,_,[Received]}],<<>>}=yonder_proto:decode_frames(Enc),
    near(yonder_item:weight(I),yonder_item:weight(Received)),
    P=player([item(2,crown)]),{ok,Plan}=plan(P,1345,2,success),
    Msg=yonder_equipment:message(maps:get(player,Plan)),Equip=yonder_proto:encode(Msg),
    ?assertMatch({ok,[{equipment,_,_,_,_,[{5,#{type:=crown}}],0,0}],<<>>},yonder_proto:decode_frames(Equip)).
precious_recipe_test()->
    Anvil=item(2,small_anvil),Metal=(item(1,metal))#{temperature=>1500.0,heat_at=>time_ms(),weight=>2.0},
    P=player([Metal,Anvil]),?assertNot(lists:keymember(1310,1,yonder_expansion:actions(#{},P,{inv,2}))),
    Gold=P#{inventory=>[Metal#{material=>gold},Anvil]},
    ?assert(lists:keymember(1310,1,yonder_expansion:actions(#{},Gold,{inv,2}))),
    {ok,B}=yonder_expansion:plan(#{},Gold,1310,{inv,2},time_ms(),fun()->900 end,success),
    {ok,Out}=yonder_player:item_by_id(maps:get(player,B),900),?assertEqual(gold,yonder_item:material(Out)),
    ?assertEqual(jewelry_ring,maps:get(type,Out)).

configuration_test()->
    Old=application:get_env(yonder,goldsmithing),
    try
        application:set_env(yonder,goldsmithing,#{min_carats=>2,max_carats=>1}),
        ?assertError(invalid_goldsmithing_configuration,yonder_goldsmithing:gem(1)),
        application:set_env(yonder,goldsmithing,#{log_sigma=>0}),
        ?assertError(invalid_goldsmithing_configuration,yonder_goldsmithing:gem(1))
    after case Old of undefined->application:unset_env(yonder,goldsmithing);{ok,V}->application:set_env(yonder,goldsmithing,V) end end.

lifecycle_test()->
    G=(maps:get(gem,rough(2)))#{cut_quality=>42.0,weight=>0.000517,damage=>5,setting_quality=>50.0},
    Crown=(item(1,crown))#{gem_settings=>#{0=>G},weight=>0.300517},
    {ok,B}=plan(player([Crown]),1345,1,success),P=maps:get(player,B),
    {_,After,Corpse}=yonder_death:plan(P,20,{10,10,0.5,0.5},{10.5,10.5},time_ms(),time_ms()+1),
    ?assertEqual([],yonder_goldsmithing:visible(After)),
    [Recovered]=yonder_item:contents(Corpse),?assertEqual(Crown,Recovered),
    ?assertEqual(maps:get(gem_settings,Crown),maps:get(gem_settings,binary_to_term(term_to_binary(Recovered)))),
    ?assertEqual(gone,yonder_item:apply_damage(Crown,100)),
    {ok,_,Removed}=yonder_player:take_id(P,1),?assertEqual([],yonder_goldsmithing:visible(Removed)).

ground_setting_validation_test()->
    G=(rough(2))#{type=>cut_gem,gem=>(maps:get(gem,rough(2)))#{cut_quality=>40.0}},
    P=player([G,item(3,jewelers_pliers)]),
    O=(item(4,crown))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},W=#{width=>32,height=>32,items=>#{4=>O}},
    {ok,B}=yonder_goldsmithing:plan(W,P,1330,{item,4},time_ms(),fun()->900 end,success),
    ?assertEqual([{4,O}],maps:get(expected_ground,B)),[{put,Set}]=maps:get(ground,B),
    near(yonder_item:weight(O)+yonder_item:weight(G),yonder_item:weight(Set)),
    ?assertMatch({error,_},yonder_goldsmithing:plan(W#{items=>#{4=>Set}},P,1330,{item,4},time_ms(),fun()->900 end,success)),
    {ok,Failed}=yonder_goldsmithing:plan(W,P,1330,{item,4},time_ms(),fun()->900 end,fail),
    ?assertEqual([{4,O}],maps:get(read_ground,Failed)),
    ?assertMatch({error,_},yonder_goldsmithing:plan(W,P#{inventory=>[G]},1330,{item,4},time_ms(),fun()->900 end,success)),
    Broken=(item(3,jewelers_pliers))#{damage=>100},
    ?assertMatch({error,_},yonder_goldsmithing:plan(W,P#{inventory=>[G,Broken]},1330,{item,4},time_ms(),fun()->900 end,success)).


correlation(Xs,Ys)->
    N=length(Xs),X=lists:sum(Xs)/N,Y=lists:sum(Ys)/N,
    lists:sum([(A-X)*(B-Y)||{A,B}<-lists:zip(Xs,Ys)])/
        math:sqrt(lists:sum([math:pow(A-X,2)||A<-Xs])*lists:sum([math:pow(B-Y,2)||B<-Ys])).

reserve_distribution_test_()->{timeout,60,fun()->
    lists:foreach(fun(Total)->
        Count=length([N||N<-lists:seq(1,1000),lists:any(fun(Tile)->
            lists:any(fun(Before)->yonder_goldsmithing:find({reserve,N},{Tile,0,0},Before,20,Total)=/=none end,lists:seq(Total,20,-20))
        end,lists:seq(1,20))]),
        ?assert(Count>440 andalso Count<560)
    end,[800,3200])
end}.
