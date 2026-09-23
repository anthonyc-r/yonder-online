-module(yonder_mining_tests).
-include_lib("eunit/include/eunit.hrl").

with_mining(F)->Old=application:get_env(yonder,mining),application:set_env(yonder,mining,#{enabled=>true}),
    try F() after case Old of undefined->application:unset_env(yonder,mining);{ok,V}->application:set_env(yonder,mining,V) end end.
world()->#{width=>128,height=>128,corners=>maps:from_list([{{X,Y},{1000,rock,1000}}||X<-lists:seq(0,128),Y<-lists:seq(0,128)]),
    items=>#{},geology=>{<<"fixture">>,fun(_,_) ->100.0 end}}.
player()->P=yonder_player:new(<<"miner">>,{10.5,10.1}),
    P#{id=>1,entity_id=>1,selected=>0,inventory=>[yonder_item:new(2,metal_pickaxe,100.0)],yaw=>0.0}.
cell(Id,X,Y,F,Remaining)->#{id=>Id,type=>mine_section,material=>stone,quality=>1.0,damage=>0,weight=>1.0,fixed=>true,
    tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,mining=>#{floor=>F,rise=>0,dir=>0,entrance=>false,
        geological=>{X,Y,floor(F/4)},quality=>12.0,mineral=>iron_ore,remaining=>Remaining,
        status=>case Remaining of 0->open;_->solid end,support_until=>0,collapse_at=>9999999999999,links=>#{}}}.
alloc()->fun()->erlang:unique_integer([positive])+10000 end.
support_menu_reports_first_missing_material_test()->with_mining(fun()->
    C=cell(3,10,10,90.0,0),W=(world())#{items=>#{3=>C}},T={mine,3,4},
    P=(player())#{mine_cell=>3,floor_z=>90.0},
    Logs=yonder_item:new(5,log,50.0,40.0),Nails=yonder_item:new(6,large_nail,50.0,0.2),
    lists:foreach(fun(Tool)->
        Hammer=yonder_item:new(2,Tool,50.0),
        lists:foreach(fun({Materials,Missing})->
            Builder=P#{inventory=>[Hammer|Materials]},
            {705,Label}=lists:keyfind(705,1,yonder_mining:actions(W,Builder,T)),
            case Missing of
                none->?assertEqual(<<"Install support">>,Label),?assertEqual(ok,yonder_mining:check(W,Builder,705,T));
                _->Error=iolist_to_binary(["missing ",yonder:item_name(Missing)]),
                    ?assertEqual(iolist_to_binary(["Install support - ",Error]),Label),
                    ?assertEqual({error,Error},yonder_mining:check(W,Builder,705,T))
            end
        end,[{[],log},{[Nails],log},{[Logs#{weight=>39.0},Nails],log},
             {[Logs],large_nail},{[Logs,Nails#{weight=>0.1}],large_nail},{[Logs,Nails],none}]),
        %% The tool must be active, not merely carried with the materials.
        ?assertNot(lists:keymember(705,1,yonder_mining:actions(W,P#{inventory=>[Logs,Hammer,Nails]},T)))
    end,[mallet,metal_hammer]),
    Supported=C#{mining=>(maps:get(mining,C))#{support_until=>9999999999999}},
    Builder=P#{inventory=>[yonder_item:new(2,mallet,50.0)]},
    SupportedWorld=W#{items=>#{3=>Supported}},
    ?assertNot(lists:keymember(705,1,yonder_mining:actions(SupportedWorld,Builder,T))),
    ?assertMatch({706,_},lists:keyfind(706,1,yonder_mining:actions(SupportedWorld,Builder,T))),
    lists:foreach(fun(Section)->
        ?assertNot(lists:keymember(705,1,yonder_mining:actions(W#{items=>#{3=>Section}},Builder,T)))
    end,[cell(3,10,10,90.0,20),C#{mining=>(maps:get(mining,C))#{status=>rubble}}])
end).
entrance_direction_wraps_yaw_test()->with_mining(fun()->
    W=world(),P=player(),Target={tile,10,10},
    lists:foreach(fun({Turns,D})->
        Miner=P#{yaw=>Turns*(math:pi()/2)},
        ?assert(lists:keymember(700,1,yonder_mining:actions(W,Miner,Target))),
        {ok,Plan}=yonder_mining:plan(W,Miner,700,Target,1000,validate),
        [{put,C}]=maps:get(ground,Plan),
        ?assertEqual(D,maps:get(dir,maps:get(mining,C)))
    end,[{-9,3},{-8,0},{-7,1},{-6,2},{-5,3},{-4,0},{-3,1},{-2,2},{-1,3},
        {0,0},{1,1},{2,2},{3,3},{4,0},{5,1},{8,0},{9,1}])
end).
deterministic_veins_test()->
    Ref=fun(_,_) ->100.0 end,
    A=yonder_geology:neighbourhood(<<"fixed">>,{0,0,0},Ref,128,128),
    ?assertEqual(A,yonder_geology:neighbourhood(<<"fixed">>,{0,0,0},Ref,128,128)),
    ?assertEqual(lists:sort(yonder_geology:minerals()),lists:usort([maps:get(mineral,D)||D<-maps:values(A)])),
    lists:foreach(fun(M)->Cs=[C||{C,D}<-maps:to_list(A),maps:get(mineral,D)=:=M],
        ?assert(length(Cs)>=4),?assert(length(Cs)=<24),
        ?assertEqual(length(Cs),map_size(flood([hd(Cs)],maps:from_keys(Cs,true),#{})))
    end,yonder_geology:minerals()).
flood([],_,Seen)->Seen;
flood([C={X,Y,Z}|Rest],All,Seen)->case maps:is_key(C,Seen) orelse not maps:is_key(C,All) of
    true->flood(Rest,All,Seen);false->flood([{X+1,Y,Z},{X-1,Y,Z},{X,Y+1,Z},{X,Y-1,Z},{X,Y,Z+1},{X,Y,Z-1}|Rest],All,Seen#{C=>true}) end.
depth_improves_distribution_test()->lists:foreach(fun(N)->U=N/1000,
    ?assert(yonder_geology:quality(U,128)>=yonder_geology:quality(U,0)),
    ?assert(yonder_geology:reserve(U,128)>=yonder_geology:reserve(U,0)) end,lists:seq(1,999)).
quality_and_final_swing_test()->with_mining(fun()->
    W=world(),P=player(),S=cell(3,10,10,90.0,0),C=cell(4,10,11,90.0,20),
    P1=P#{mine_cell=>3,floor_z=>90.0,skills=>(maps:get(skills,P))#{mining=>100.0}},
    {ok,Plan}=yonder_mining:plan(W#{items=>#{3=>S,4=>C}},P1,701,{mine,3,0},1000,alloc()),
    [Ore]=[I||I<-maps:get(inventory,maps:get(player,Plan)),maps:get(type,I)=:=iron_ore],
    ?assert(maps:get(quality,Ore)=<12.0),?assert(maps:get(quality,Ore)>=8.4),
    {4,{put,Finished}}=lists:keyfind(4,1,[{maps:get(id,I),{put,I}}||{put,I}<-maps:get(ground,Plan)]),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Finished))),
    ?assertEqual(open,yonder_mining:status(Finished,1000)),
    ?assert(lists:keymember(4,1,maps:get(expected_ground,Plan)))
end).
collapse_and_clear_preserves_depletion_test()->with_mining(fun()->
    W=world(),P=player(),C0=cell(3,10,10,90.0,0),C=C0#{mining=>(maps:get(mining,C0))#{collapse_at=>1000}},
    ?assertEqual(open,yonder_mining:status(C,999)),?assertEqual(rubble,yonder_mining:status(C,1000)),
    P1=P#{mine_cell=>3,floor_z=>90.0,inventory=>[],selected=>none},
    {ok,B}=yonder_mining:plan(W#{items=>#{3=>C}},P1,708,{mine,3,4},2000,alloc()),
    [{put,Clear}]=maps:get(ground,B),?assertEqual(open,yonder_mining:status(Clear,2000)),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Clear))),?assertEqual([],maps:get(inventory,maps:get(player,B))),
    ?assertEqual(600000,yonder_mining:duration(708,P1))
end).
geometry_and_floor_isolation_test()->
    A=cell(3,10,10,90.0,0),B=cell(4,10,10,95.0,0),
    ?assertEqual([],yonder_mining:claims(A)--(yonder_mining:claims(A)--yonder_mining:claims(B))),
    ?assertNot(yonder_mining:same_floor(#{mine_cell=>3},#{mine_cell=>4})),
    Ramp=A#{mining=>(maps:get(mining,A))#{rise=>-1}},
    ?assertEqual(90.0,yonder_mining:floor_at(Ramp,10.5,10.0)),
    ?assertEqual(89.0,yonder_mining:floor_at(Ramp,10.5,11.0)).
wire_projection_hides_geology_test()->
    I=cell(3,10,10,90.0,20),V=yonder_mining:visual(I,1000),
    lists:foreach(fun(K)->?assertNot(maps:is_key(K,V)) end,[geological,quality,remaining,vein]),
    ?assert(is_binary(yonder_proto:encode({item_spawned,I}))).
checkpoint_keeps_floor_test()->
    P=(player())#{mine_cell=>99,floor_z=>12.5},
    Saved=binary_to_term(yonder_checkpoints:payload(P)),
    ?assertEqual(99,maps:get(mine_cell,Saved)),?assertEqual(12.5,maps:get(floor_z,Saved)).

unfinished_entrance_can_be_resumed_test()->with_mining(fun()->
    W=world(),P=player(),Now=erlang:system_time(millisecond),
    {ok,A}=yonder_mining:plan(W,P,700,{tile,10,10},Now,alloc()),
    [{put,C}]=maps:get(ground,A),Id=maps:get(id,C),
    {ok,B}=yonder_mining:plan(W#{items=>#{Id=>C}},maps:get(player,A),700,{mine,Id,0},Now+1,alloc()),
    [{put,C1}]=maps:get(ground,B),?assertEqual(Id,maps:get(id,C1)),
    ?assertEqual(maps:get(remaining,maps:get(mining,C))-20,maps:get(remaining,maps:get(mining,C1)))
end).

junction_does_not_duplicate_ore_test()->with_mining(fun()->
    W=world(),P=(player())#{mine_cell=>3,floor_z=>90.0},S=cell(3,10,10,90.0,0),C0=cell(4,10,11,90.0,0),
    C=C0#{mining=>(maps:get(mining,C0))#{dir=>1}},
    {ok,B}=yonder_mining:plan(W#{items=>#{3=>S,4=>C}},P,701,{mine,3,0},1000,alloc()),
    ?assertEqual(maps:get(inventory,P),maps:get(inventory,maps:get(player,B))),
    [S1]=[I||{put,I}<-maps:get(ground,B),maps:get(id,I)=:=3],
    ?assertEqual(4,maps:get(0,maps:get(links,maps:get(mining,S1))))
end).

support_lifetime_and_collapse_are_independent_of_ore_test()->with_mining(fun()->
    W=world(),P0=player(),S0=cell(3,10,10,90.0,0),C0=cell(4,10,11,90.0,0),
    S=S0#{mining=>(maps:get(mining,S0))#{links=>#{0=>4}}},
    C=C0#{mining=>(maps:get(mining,C0))#{links=>#{2=>3}}},
    P=P0#{mine_cell=>3,floor_z=>90.0,inventory=>[yonder_item:new(2,mallet,80.0),
        yonder_item:new(5,log,50.0,40.0),yonder_item:new(6,large_nail,50.0,0.2)]},
    Now=1000,{ok,B}=yonder_mining:plan(W#{items=>#{3=>S,4=>C}},P,705,{mine,3,4},Now,alloc()),
    Cells=maps:from_list([{maps:get(id,I),I}||{put,I}<-maps:get(ground,B)]),
    Supported=maps:get(3,Cells),Next=maps:get(4,Cells),
    Life=yonder_mining_config:get(support_life_ms),Warning=yonder_mining_config:get(collapse_warning_ms),
    ?assertEqual(Now+Life,maps:get(support_until,maps:get(mining,Supported))),
    ?assertEqual(open,yonder_mining:status(Next,Now+Life+Warning-1)),
    ?assertEqual(rubble,yonder_mining:status(Next,Now+Life+Warning)),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Next))),
    %% Collapse can be cleared from the neighbouring section without a tool.
    Later=Now+Life+Warning,Hand=P#{inventory=>[],selected=>none},
    ?assertMatch({ok,_},yonder_mining:plan(W#{items=>Cells},Hand,708,{mine,4,2},Later,alloc()))
end).

indexed_movement_stays_on_connected_floor_test()->with_mining(fun()->
    W=world(),S0=cell(3,10,10,90.0,0),C0=cell(4,10,11,90.0,0),Upper=cell(5,10,11,95.0,0),
    S=S0#{mining=>(maps:get(mining,S0))#{links=>#{0=>4}}},
    C=C0#{mining=>(maps:get(mining,C0))#{links=>#{2=>3}}},Items=#{3=>S,4=>C,5=>Upper},
    P=(player())#{y=>10.99,mine_cell=>3,floor_z=>90.0},World=W#{items=>Items,mine_tiles=>yonder_mining:index(Items)},
    M=yonder_mining:move(World,P,10.5,11.01,1000),?assertEqual(4,maps:get(mine_cell,M)),
    ?assertEqual(90.0,maps:get(floor_z,M)),
    ?assertEqual(P,yonder_mining:move(World,P,11.01,10.99,1000))
end).

shared_reference_residency_test()->
    Bin=binary:copy(<<1000:32/little-signed,4,1000:32/little-signed>>,1024),
    D1=yonder_mining:load_reference({0,0},{<<"seed">>,[{0,0,Bin}]}),
    D2=yonder_mining:load_reference({1,0},{<<"seed">>,[{0,0,Bin}]}),
    ?assertEqual(96,D2),
    F1=yonder_mining:clear_cache({0,0}),?assertEqual(96,F1),
    F2=yonder_mining:clear_cache({1,0}),?assertEqual(D1+D2,F1+F2).

large_network_movement_uses_tile_index_test()->with_mining(fun()->
    %% The owner may retain many floors across a large network. A movement step
    %% reads only its destination tile, never the resident item collection.
    Is=maps:from_list([{N,cell(N,N rem 128,N div 128,90.0,0)}||N<-lists:seq(1,10000)]),
    W=(world())#{items=>Is,mine_tiles=>yonder_mining:index(Is)},C=maps:get(129,Is),
    P=(player())#{x=>1.4,y=>1.4,mine_cell=>129,floor_z=>90.0},
    {_,R0}=process_info(self(),reductions),
    lists:foreach(fun(_)->M=yonder_mining:move(W,P,1.5,1.5,1000),?assertEqual(maps:get(id,C),maps:get(mine_cell,M)) end,lists:seq(1,1000)),
    {_,R1}=process_info(self(),reductions),?assert(R1-R0<500000)
end).

slope_entrance_and_swing_pacing_test()->with_mining(fun()->
    W=world(),P=player(),Corners=maps:merge(maps:get(corners,W),#{{10,11}=>{1050,rock,1050},{11,11}=>{1050,rock,1050}}),
    {ok,B}=yonder_mining:plan(W#{corners=>Corners},P,700,{tile,10,10},1000,alloc()),
    [{put,C}]=maps:get(ground,B),?assertEqual(0,maps:get(rise,maps:get(mining,C))),
    ?assertEqual(15000,yonder_mining:duration(701,P#{inventory=>[yonder_item:new(2,metal_pickaxe,1.0)]})),
    Expert=P#{skills=>(maps:get(skills,P))#{mining=>100.0}},
    ?assertEqual(7500,yonder_mining:duration(701,Expert)),
    ?assertEqual(nomatch,binary:match(maps:get(text,B),<<"kg remains">>))
end).

prospecting_is_stable_and_ignores_depletion_test()->with_mining(fun()->
    W=world(),Ref=fun(_,_) ->100.0 end,
    Ds=yonder_geology:deposits(<<"fixture">>,{32,32,90},Ref,128,128),
    [{Geo={X,Y,Z},D}|_]=[{G,V}||{G,V}<-maps:to_list(Ds),maps:get(mineral,V)=:=iron_ore],
    C0=cell(3,X,Y,Z*4.0,0),C=C0#{mining=>(maps:get(mining,C0))#{geological=>Geo}},
    P=(player())#{mine_cell=>3,x=>X+0.5,y=>Y+0.5,floor_z=>Z*4.0,skills=>#{mining=>100.0,prospecting=>70.0}},
    WW=W#{items=>#{3=>C}},
    Nearby=yonder_geology:deposits(<<"fixture">>,{X+0.5,Y+0.5,Z*4.0},Ref,128,128),
    Depleted=maps:from_list([{N,begin {A,B,E}=G,I=cell(N,A,B,E*4.0,0),I#{mining=>(maps:get(mining,I))#{geological=>G}} end}
        || {N,G}<-lists:zip(lists:seq(100,99+map_size(Nearby)),maps:keys(Nearby))]),
    {ok,Empty}=yonder_mining:plan(WW#{items=>maps:merge(Depleted,#{3=>C})},P,710,{mine,3,4},1000,alloc()),
    ?assertMatch({_,_},binary:match(maps:get(text,Empty),<<"No remaining">>)),
    Live=C#{mining=>(maps:get(mining,C))#{remaining=>maps:get(reserve,D),status=>solid}},
    {ok,A}=yonder_mining:plan(WW#{items=>#{3=>Live}},P,710,{mine,3,4},1000,alloc()),
    {ok,B}=yonder_mining:plan(WW#{items=>#{3=>Live}},P,710,{mine,3,4},2000,alloc()),
    ?assertEqual(maps:get(text,A),maps:get(text,B)),
    ?assertMatch({_,_},binary:match(maps:get(text,A),<<"estimated QL">>))
end).

repair_cancels_warning_without_resurrecting_rubble_test()->with_mining(fun()->
    W=world(),C0=cell(3,10,10,90.0,0),Now=100000,
    C=C0#{mining=>(maps:get(mining,C0))#{support_until=>Now-1,collapse_at=>Now+1000}},
    P=(player())#{mine_cell=>3,floor_z=>90.0,inventory=>[yonder_item:new(2,mallet,80.0),yonder_item:new(5,log,50.0,20.0)]},
    {ok,B}=yonder_mining:plan(W#{items=>#{3=>C}},P,706,{mine,3,4},Now,alloc()),
    [{put,Repaired}]=maps:get(ground,B),?assertNot(maps:get(warning,yonder_mining:visual(Repaired,Now))),
    ?assertEqual(Now+yonder_mining_config:get(support_life_ms),maps:get(support_until,maps:get(mining,Repaired))),
    ?assertMatch({error,_},yonder_mining:plan(W#{items=>#{3=>C}},P,706,{mine,3,4},Now+1001,alloc()))
end).

reference_page_churn_is_bounded_test()->
    Bin=binary:copy(<<1000:32/little-signed,4,1000:32/little-signed>>,1024),
    Final=lists:foldl(fun(N,Resident)->
        Pages=[{N+X,Y,Bin}||X<-lists:seq(0,8),Y<-lists:seq(0,8)],
        Added=yonder_mining:load_reference({N,100},{<<"churn">>,Pages}),
        ?assert(Resident+Added<100*(byte_size(Bin)+500)),
        Freed=case N of 0->0;_->yonder_mining:clear_cache({N-1,100}) end,
        Resident+Added-Freed
    end,0,lists:seq(0,127)),
    ?assertEqual(Final,yonder_mining:clear_cache({127,100})).

geology_region_seam_is_canonical_test()->
    Ref=fun(_,_) ->100.0 end,
    Left=yonder_geology:deposits(<<"seam">>,{255,32,80},Ref,512,128),
    Right=yonder_geology:deposits(<<"seam">>,{256,32,80},Ref,512,128),
    Filter=fun(M)->maps:filter(fun({X,_,_},_)->X>=248 andalso X=<264 end,M) end,
    ?assertEqual(Filter(Left),Filter(Right)).

underground_drop_death_and_spill_preserve_floor_test()->
    P=(player())#{mine_cell=>3,floor_z=>90.0},
    {ok,Drop}=yonder_transfer:drop(P,2,{10,10,0.5,0.5}),
    [{put,Item}]=maps:get(ground,Drop),
    ?assertEqual(3,maps:get(mine_cell,Item)),?assertEqual(90.0,maps:get(floor_z,Item)),
    ?assertMatch({error,_},yonder_transfer:take_ground(world(),P#{mine_cell=>4},Item)),
    {_,Respawn,Corpse}=yonder_death:plan(P,55,{10,10,0.5,0.5},{2.5,2.5},1000,1000000),
    ?assertEqual(0,maps:get(mine_cell,Respawn)),?assertEqual(3,maps:get(mine_cell,Corpse)),
    [Spilled]=yonder_expansion:spill_contents(Corpse),
    ?assertEqual(3,maps:get(mine_cell,Spilled)),?assertEqual(90.0,maps:get(floor_z,Spilled)),
    ?assertEqual(2,maps:get(id,Spilled)).

mining_timer_baseline_and_stamina_test()->with_mining(fun()->
    P=(player())#{inventory=>[yonder_item:new(2,metal_pickaxe,10.0)]},
    C=maps:get(condition,P),
    lists:foreach(fun(A)->
        ?assertEqual(15000,yonder_context:duration_ms(A,P#{condition=>C#{stamina=>100.0}})),
        ?assertEqual(20000,yonder_context:duration_ms(A,P#{condition=>C#{stamina=>50.0}})),
        ?assertEqual(30000,yonder_context:duration_ms(A,P#{condition=>C#{stamina=>0.0}}))
    end,lists:seq(700,703)),
    Expert=P#{skills=>#{mining=>100.0},inventory=>[yonder_item:new(2,metal_pickaxe,100.0)]},
    ?assertEqual(7500,yonder_mining:duration(700,Expert))
end).

hidden_entrance_resumes_after_turning_test()->with_mining(fun()->
    W=world(),P=player(),
    {ok,B}=yonder_mining:plan(W,P,700,{tile,10,10},1000,alloc()),
    [{put,C}]=maps:get(ground,B),Id=maps:get(id,C),
    {ok,Next}=yonder_mining:plan(W#{items=>#{Id=>C}},P#{yaw=>math:pi()},700,{tile,10,10},2000,alloc()),
    [{put,After}]=maps:get(ground,Next),
    ?assertEqual(Id,maps:get(id,After)),
    ?assertEqual(maps:get(remaining,maps:get(mining,C))-20,maps:get(remaining,maps:get(mining,After)))
end).

excavation_fifths_and_breakthrough_test()->with_mining(fun()->
    W=world(),Source=cell(4,10,10,90.0,0),C0=cell(3,10,11,90.0,800),
    C=C0#{mining=>(maps:get(mining,C0))#{mineral=>rock,initial_reserve=>800,source_cell=>4}},
    P=(player())#{mine_cell=>4,floor_z=>90.0},
    lists:foldl(fun(N,Current)->
        {ok,B}=yonder_mining:plan(W#{items=>#{3=>Current,4=>Source}},P,701,{mine,4,0},N*1000,alloc()),
        Text=maps:get(text,B),
        Milestone=binary:match(Text,<<"fifth">>)=/=nomatch,
        ?assertEqual(N rem 8=:=0 andalso N<40,Milestone),
        ?assertEqual(N=:=40,binary:match(Text,<<"opening the passage">>)=/=nomatch),
        [After]=[I || {put,I}<-maps:get(ground,B),maps:get(id,I)=:=3],
        ?assertEqual(800,maps:get(initial_reserve,maps:get(mining,After))),After
    end,C,lists:seq(1,40))
end).

%% Use a fixed discovery cell to prove all geology minerals and mining/tool
%% quality combinations project the same independent gem through real mining.
gem_quality_independence_test()->with_mining(fun()->
    S=cell(3,10,10,90.0,0),C0=cell(4,10,11,90.0,20),
    M=(maps:get(mining,C0))#{initial_reserve=>800},
    Geo=maps:get(geological,M),
    Seed=hd([N||N<-lists:seq(1,10000),yonder_goldsmithing:find(N,Geo,20,20,800)=/=none]),
    W=(world())#{geology=>{Seed,fun(_,_) ->100.0 end}},
    Expected=yonder_goldsmithing:find(Seed,Geo,20,20,800),
    lists:foreach(fun({Mineral,Skill,ToolQl})->
        C=C0#{mining=>M#{mineral=>Mineral,quality=>ToolQl}},
        P=(player())#{mine_cell=>3,floor_z=>90.0,inventory=>[yonder_item:new(2,metal_pickaxe,ToolQl)],skills=>#{mining=>Skill}},
        State=W#{items=>#{3=>S,4=>C}},
        lists:foreach(fun(_)->
            {ok,B}=yonder_mining:plan(State,P,701,{mine,3,0},1000,alloc()),
            [G]=[I||I<-maps:get(inventory,maps:get(player,B)),maps:get(type,I)=:=rough_gem],
            ?assertEqual(Expected,maps:with([type,quality,weight,gem],G))
        end,lists:seq(1,2))
    end,[{M0,Q,T}||M0<-[rock|yonder_geology:minerals()],Q<-[1.0,100.0],T<-[1.0,100.0]])
end).
