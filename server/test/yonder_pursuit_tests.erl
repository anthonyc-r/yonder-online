-module(yonder_pursuit_tests).
-include_lib("eunit/include/eunit.hrl").
world()->#{walls=>#{},expansion_walls=>#{}}.
animal()->yonder_animal:new(yonder_identity:entity(animal,1),wolf,{10.5,10.5},100000,1).
player(X,Y)->#{id=>1,x=>X,y=>Y,mine_cell=>0}.
phase(I)->maps:get(phase,maps:get(pursuit,maps:get(animal,I))).
warning_and_windup_test()->
    I=animal(),P=player(10.5,11.0),
    {Warning,stay}=yonder_pursuit:step(world(),I,[P],[],100000),?assertEqual(threaten,phase(Warning)),
    {StillWarning,stay}=yonder_pursuit:step(world(),Warning,[P],[],100500),?assertEqual(threaten,phase(StillWarning)),
    {Windup,stay}=yonder_pursuit:step(world(),Warning,[P],[],101000),?assertEqual(windup,phase(Windup)),
    {Recover,{impact,player,P}}=yonder_pursuit:step(world(),Windup,[P],[],101600),?assertEqual(recover,phase(Recover)),
    {_,{pursuit_move,_}}=yonder_pursuit:step(world(),Recover,[P],[],101850).
closed_gate_and_search_test()->
    I=animal(),P=player(11.2,10.5),W=world(),
    {Seen,_}=yonder_pursuit:step(W,I,[P],[],100000),
    Closed=W#{walls=>#{{v,11,10}=>wooden_wall}},
    {Search,{pursuit_move,{11.2,10.5}}}=yonder_pursuit:step(Closed,Seen,[P#{x=>12.2}],[],101000),
    ?assertEqual(search,phase(Search)),
    {Return,_}=yonder_pursuit:step(Closed,Search,[],[],109001),?assertEqual(return,phase(Return)).
retained_target_and_deadline_test()->
    I=animal(),P=player(11.0,10.5),
    {A,_}=yonder_pursuit:step(world(),I,[P],[],100000),
    {B,_}=yonder_pursuit:step(world(),A,[P,(player(10.6,10.5))#{id=>2}],[],101000),
    ?assertEqual({player,1},maps:get(target,maps:get(pursuit,maps:get(animal,B)))),
    Provoked=yonder_pursuit:provoke(B,2,{10.6,10.5},120000),
    ?assertEqual({player,1},maps:get(target,maps:get(pursuit,maps:get(animal,Provoked)))),
    ?assertEqual(160000,maps:get(until,maps:get(pursuit,maps:get(animal,Provoked)))),
    {Away,_}=yonder_pursuit:step(world(),Provoked,[P#{x=>12.0}],[],159999),
    {Return,_}=yonder_pursuit:step(world(),Away,[P#{x=>12.0}],[],160001),?assertEqual(return,phase(Return)),
    ?assertEqual(chase,phase(yonder_pursuit:provoke(Return,1,{11.0,10.5},160002))).
chase_catches_runner_test()->
    I=animal(),Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    W=#{walls=>#{},width=>64,height=>64,corners=>Corners,items=>#{},items_by_chunk=>#{}},
    {_,Hits}=lists:foldl(fun(N,{Current,Count})->
        %% Exhausted runner moves at 0.8 m/s; the wolf starts 16 metres away.
        P=player(14.5+N*0.05,10.5),
        case yonder_animal_sim:step(W,Current,[P],100000+N*250) of
            {move,_,Next}->{Next,Count};{miss,_,Next,_,_}->{Next,Count};{attack,_,Next,player,_,_}->{Next,Count+1};none->{Current,Count} end
    end,{I,0},lists:seq(0,40)),
    ?assert(Hits>0).
new_life_is_not_attacked_test()->
    P=(player(11.0,10.5))#{combat_life=>7},
    {A,_}=yonder_pursuit:step(world(),animal(),[P],[],100000),
    {B,_}=yonder_pursuit:step(world(),A,[P],[],101000),
    {Search,_}=yonder_pursuit:step(world(),B,[P#{combat_life=>8}],[],101600),
    ?assertEqual(search,phase(Search)).

restart_cancels_even_a_recent_windup_test()->
    I=yonder_pursuit:runtime(animal(),7),P=player(11.0,10.5),
    {A,_}=yonder_pursuit:step(world(),I,[P],[],100000),
    {B,_}=yonder_pursuit:step(world(),A,[P],[],101000),
    ?assertEqual(B,yonder_pursuit:runtime(B,7)),
    Restarted=yonder_pursuit:runtime(B,8),
    ?assertEqual(maps:get(health,maps:get(animal,B)),maps:get(health,maps:get(animal,Restarted))),
    {Warning,stay}=yonder_pursuit:step(world(),Restarted,[P],[],101600),
    ?assertEqual(threaten,phase(Warning)).

restart_discards_legacy_threat_test()->
    I=animal(),A=maps:get(animal,I),
    Legacy=I#{animal=>A#{threat=>{{11.0,10.5},100000}}},
    ?assertEqual(I#{animal=>A#{combat_runtime=>8}},yonder_pursuit:runtime(Legacy,8)).

attacking_skips_an_existing_warning_test()->
    {A,_}=yonder_pursuit:step(world(),animal(),[player(11.0,10.5)],[],100000),
    ?assertEqual(chase,phase(yonder_pursuit:provoke(A,1,{11.0,10.5},100100))).

in_range_attacks_do_not_require_facing_test()->
    P=player(10.5,11.0),
    {A,_}=yonder_pursuit:step(world(),animal(),[P],[],100000),
    {B,_}=yonder_pursuit:step(world(),A,[P],[],101000),
    {Recover,{impact,player,_}}=yonder_pursuit:step(world(),B,[P#{y=>10.0}],[],101600),
    ?assertEqual(recover,phase(Recover)).

melee_respects_terrain_and_gate_test()->
    Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,4),Y<-lists:seq(0,4)]),
    W=#{width=>4,height=>4,corners=>Corners,walls=>#{},expansion_walls=>#{}},
    ?assert(yonder_animal_sim:attack_clear(W,{1.5,1.5},{2.1,1.5})),
    ?assertNot(yonder_animal_sim:attack_clear(W#{walls=>#{{v,2,1}=>wooden_wall}},{1.5,1.5},{2.1,1.5})),
    ?assertNot(yonder_animal_sim:attack_clear(W#{corners=>Corners#{{2,1}=>{-20,grass,20}}},{1.5,1.5},{2.1,1.5})),
    ?assertNot(yonder_animal_sim:attack_clear(W#{corners=>Corners#{{2,1}=>{180,grass,20}}},{1.5,1.5},{2.1,1.5})).


nearby_opponent_keeps_fighting_after_chase_deadline_test()->
    I=animal(),P=player(11.0,10.5),
    A=yonder_pursuit:provoke(I,1,{11.0,10.5},100000),
    {B,stay}=yonder_pursuit:step(world(),A,[P],[],160001),
    ?assertEqual(windup,phase(B)).


leaving_reach_reports_a_miss_test()->
    P=player(11.0,10.5),
    A=yonder_pursuit:provoke(animal(),1,{11.0,10.5},100000),
    {Windup,stay}=yonder_pursuit:step(world(),A,[P],[],100000),
    {Recovered,{miss,player,_}}=yonder_pursuit:step(world(),Windup,[P#{x=>12.0}],[],100600),
    ?assertEqual(recover,phase(Recovered)).


nearby_opponent_keeps_fighting_beyond_leash_test()->
    A=yonder_pursuit:provoke(animal(),1,{11.0,10.5},100000),
    Moved=yonder_animal:locate(A,{60.0,10.5}),
    Nearby=yonder_pursuit:provoke(Moved,1,{60.5,10.5},100100),
    {B,stay}=yonder_pursuit:step(world(),Nearby,[player(60.5,10.5)],[],100100),
    ?assertEqual(windup,phase(B)).

guard_patrol_walks_without_slowing_pursuit_test()->
    ets:new(yonder_civic_cache,[named_table,set]),
    try
        ets:insert(yonder_civic_cache,{{tower,77},#{kind=>tower,id=>77,parent=>1,
            active=>true,x=>16.0,y=>16.0,radius=>16}}),
        Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
        W=(world())#{width=>32,height=>32,corners=>Corners,items=>#{},items_by_chunk=>#{}},
        Base=yonder_animal:new(yonder_identity:entity(animal,777),guard,{16.0,16.0},100000,1),
        A=maps:get(animal,Base),Genes=(maps:get(genes,A))#{speed=>{0,0}},
        Guard=yonder_pursuit:runtime(Base#{animal=>A#{tower=>77,genes=>Genes,ai_at=>100000}},0),
        {_,{patrol_move,Goal}}=yonder_pursuit:step(W,Guard,[],[],100250),
        %% The next old fifteen-second boundary no longer redirects the patrol.
        ?assertMatch({_,{patrol_move,Goal}},yonder_pursuit:step(W,Guard,[],[],115250)),
        {move,_,Walked}=yonder_animal_sim:step(W,Guard,[],100250),
        ?assert(abs(0.35-travelled_metres(Guard,Walked))<0.00001),
        %% A nearby hostile creature still provokes a full-speed chase.
        Wolf=yonder_animal:new(yonder_identity:entity(animal,778),wolf,{20.0,16.0},100000,2),
        Chase=yonder_pursuit:provoke_target(Guard,{animal,maps:get(id,Wolf)},0,{20.0,16.0},100000),
        CombatW=W#{items=>#{maps:get(id,Wolf)=>Wolf},items_by_chunk=>#{{0,0}=>#{maps:get(id,Wolf)=>true}}},
        {move,_,Ran}=yonder_animal_sim:step(CombatW,Chase,[],100250),
        ?assert(abs(1.375-travelled_metres(Guard,Ran))<0.00001)
    after ets:delete(yonder_civic_cache) end.

travelled_metres(I,J)->
    {X,Y}=yonder_animal:position(I),{A,B}=yonder_animal:position(J),
    math:sqrt((X-A)*(X-A)+(Y-B)*(Y-B))*yonder_map:tile_metres().
