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
        status=>case Remaining of 0->open;_->solid end,support_until=>0,collapse_at=>9999999999999,collapse_timing_version=>2,links=>#{}}}.
alloc()->fun()->erlang:unique_integer([positive])+10000 end.
plan_sections(Plan)->[I||{put,#{type:=mine_section}=I}<-maps:get(ground,Plan)].
surface_rock_mining_and_prospecting_test()->with_mining(fun()->
    Base=world(),Target={tile,10,10},
    lists:foreach(fun(Material)->
        Corners=maps:merge(maps:get(corners,Base),maps:from_list([
            {{X,Y},{1000,Material,1000}}||X<-[10,11],Y<-[10,11]])),
        W=Base#{corners=>Corners},
        lists:foreach(fun(Tool)->
            P=(player())#{inventory=>[yonder_item:new(2,Tool,100.0)]},
            Menu=yonder_mining:actions(W,P,Target),
            ?assertEqual({700,<<"Open mine">>},lists:keyfind(700,1,Menu)),
            ?assertEqual({704,<<"Prospect">>},lists:keyfind(704,1,Menu)),
            {ok,Plan}=yonder_mining:plan(W,P,700,Target,1000,alloc()),
            [C]=plan_sections(Plan),
            ?assert(maps:get(entrance,maps:get(mining,C))),
            ?assert(maps:get(remaining,maps:get(mining,C))<maps:get(initial_reserve,maps:get(mining,C))),
            ?assertMatch({ok,_},yonder_mining:plan(W,P,704,Target,1000,alloc()))
        end,[pickaxe,metal_pickaxe]),
        %% Carrying a pick is insufficient: it must be active, sound and in reach.
        P=player(),[Pick]=maps:get(inventory,P),
        lists:foreach(fun(Invalid)->
            Menu=yonder_mining:actions(W,Invalid,Target),
            lists:foreach(fun(A)->
                ?assertNot(lists:keymember(A,1,Menu)),
                ?assertMatch({error,_},yonder_mining:plan(W,Invalid,A,Target,1000,alloc()))
            end,[700,704])
        end,[P#{selected=>none},P#{inventory=>[Pick#{damage=>100.0}]},P#{x=>30.5}])
    end,[rock,limestone_outcrop,slate_outcrop])
end).
non_rock_surface_rejects_mining_and_prospecting_test()->with_mining(fun()->
    Base=world(),P=player(),Target={tile,10,10},
    lists:foreach(fun(Material)->
        W=Base#{corners=>maps:merge(maps:get(corners,Base),maps:from_list([
            {{X,Y},{1000,Material,990}}||X<-[10,11],Y<-[10,11]]))},
        Menu=yonder_mining:actions(W,P,Target),
        lists:foreach(fun(A)->
            ?assertNot(lists:keymember(A,1,Menu)),
            ?assertMatch({error,_},yonder_mining:plan(W,P,A,Target,1000,alloc()))
        end,[700,704])
    end,tuple_to_list(yonder_terrain_traits:names())--[rock,limestone_outcrop,slate_outcrop])
end).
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
        [C]=plan_sections(Plan),
        ?assertEqual(D,maps:get(dir,maps:get(mining,C)))
    end,[{-9,3},{-8,0},{-7,1},{-6,2},{-5,3},{-4,0},{-3,1},{-2,2},{-1,3},
        {0,0},{1,1},{2,2},{3,3},{4,0},{5,1},{8,0},{9,1}])
end).
level_section_offers_every_wall_independent_of_heading_test()->with_mining(fun()->
    C=cell(3,10,10,90.0,0),W=(world())#{items=>#{3=>C}},
    lists:foreach(fun(Yaw)->
        P=(player())#{mine_cell=>3,floor_z=>90.0,yaw=>Yaw},
        lists:foreach(fun(Face)->
            Menu=yonder_mining:actions(W,P,{mine,3,Face}),
            ?assertEqual({701,<<"Mine level">>},lists:keyfind(701,1,Menu)),
            ?assert(lists:keymember(702,1,Menu)),?assert(lists:keymember(703,1,Menu))
        end,lists:seq(0,3))
    end,[0.0,math:pi()/2,math:pi(),-math:pi()/2])
end).

ramp_explains_how_to_start_side_passage_test()->with_mining(fun()->
    C0=cell(3,10,10,90.0,0),
    lists:foreach(fun(Dir)->lists:foreach(fun(Rise)->
        C=C0#{mining=>(maps:get(mining,C0))#{dir=>Dir,rise=>Rise}},
        W=(world())#{items=>#{3=>C}},P=(player())#{mine_cell=>3,floor_z=>90.0},
        Side={mine,3,(Dir+1) rem 4},End={mine,3,Dir},
        ?assertNot(lists:keymember(701,1,yonder_mining:actions(W,P,Side))),
        ?assertMatch({_,_},binary:match(yonder_mining:examine(W,P,Side),<<"Choose Mine level">>)),
        ?assert(lists:keymember(701,1,yonder_mining:actions(W,P,End))),
        {ok,Plan}=yonder_mining:plan(W,P,701,End,1000,validate),
        [Next]=[S||S<-plan_sections(Plan),maps:get(id,S)=/=3],
        ?assertEqual(0,maps:get(rise,maps:get(mining,Next)))
    end,[-1,1]) end,lists:seq(0,3))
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
    [Ore]=[I||{put,I}<-maps:get(ground,Plan),maps:get(type,I)=:=iron_ore],
    ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Plan),maps:get(id,Ore))),
    ?assertEqual(3,maps:get(mine_cell,Ore)),?assertEqual(90.0,maps:get(floor_z,Ore)),
    ?assertEqual(maps:get(x,P1),maps:get(tile_x,Ore)+maps:get(ox,Ore)),
    ?assertEqual(maps:get(y,P1),maps:get(tile_y,Ore)+maps:get(oy,Ore)),
    ?assert(lists:member({spawn,Ore},maps:get(events,Plan))),
    ?assert(maps:get(quality,Ore)=<12.0),?assert(maps:get(quality,Ore)>=8.4),
    {4,{put,Finished}}=lists:keyfind(4,1,[{maps:get(id,I),{put,I}}||{put,I}<-maps:get(ground,Plan)]),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Finished))),
    ?assertEqual(open,yonder_mining:status(Finished,1000)),
    ?assertEqual(1000+yonder_mining_config:get(unsupported_life_ms),yonder_mining:collapse_at(Finished)),
    ?assert(lists:keymember(4,1,maps:get(expected_ground,Plan)))
end).
collapse_and_clear_preserves_depletion_test()->with_mining(fun()->
    W=world(),P=player(),C0=cell(3,10,10,90.0,0),C=C0#{mining=>(maps:get(mining,C0))#{collapse_at=>1000}},
    ?assertEqual(open,yonder_mining:status(C,999)),?assertEqual(rubble,yonder_mining:status(C,1000)),
    P1=P#{mine_cell=>3,floor_z=>90.0,inventory=>[],selected=>none},
    {ok,B}=yonder_mining:plan(W#{items=>#{3=>C}},P1,708,{mine,3,4},2000,alloc()),
    [Clear]=plan_sections(B),?assertEqual(open,yonder_mining:status(Clear,2000)),
    ?assertEqual(2000+3*86400000,yonder_mining:collapse_at(Clear)),
    ?assertEqual(open,yonder_mining:status(Clear,2000+3*86400000-1)),
    ?assertEqual(rubble,yonder_mining:status(Clear,2000+3*86400000)),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Clear))),?assertEqual([],maps:get(inventory,maps:get(player,B))),
    ?assertEqual(600000,yonder_mining:duration(708,P1))
end).

unsupported_collapse_warning_and_config_test()->with_mining(fun()->
    Grace=yonder_mining_config:get(unsupported_life_ms),Warn=yonder_mining_config:get(collapse_warning_ms),
    ?assertEqual(3*86400000,Grace),?assertEqual(600000,Warn),
    Now=erlang:system_time(millisecond),C0=cell(3,10,10,90.0,0),
    C=C0#{mining=>(maps:get(mining,C0))#{collapse_at=>Now+Grace}},
    ?assertEqual(open,yonder_mining:status(C,Now+Grace-1)),
    ?assertEqual(rubble,yonder_mining:status(C,Now+Grace)),
    ?assertNot(maps:get(warning,yonder_mining:visual(C,Now+Grace-Warn-1))),
    ?assert(maps:get(warning,yonder_mining:visual(C,Now+Grace-Warn))),
    ?assertNot(maps:get(warning,yonder_mining:visual(C,Now+Grace))),
    lists:foreach(fun({Ms,Text})->
        Section=C#{mining=>(maps:get(mining,C))#{collapse_at=>Now+Ms}},
        Description=yonder_mining:examine((world())#{items=>#{3=>Section}},player(),{mine,3,4}),
        ?assertMatch({_,_},binary:match(Description,Text))
    end,[{Grace,<<"3 days">>},{2*3600000,<<"2 hours">>},{5*60000,<<"5 minutes">>}]),
    application:set_env(yonder,mining,#{enabled=>true,unsupported_life_ms=>4*86400000,collapse_warning_ms=>300000}),
    %% The old lifetime is a historical constant, independent of today's warning setting.
    Legacy=C#{mining=>maps:remove(collapse_timing_version,(maps:get(mining,C))#{collapse_at=>Now+600000})},
    ?assertEqual(Now+4*86400000,yonder_mining:collapse_at(Legacy))
end).

legacy_collapse_upgrade_is_immediate_and_idempotent_test()->with_mining(fun()->
    Now=erlang:system_time(millisecond),Grace=yonder_mining_config:get(unsupported_life_ms),
    Source0=cell(3,10,10,90.0,0),Next0=cell(4,10,11,90.0,0),OldAt=Now-60000,
    Source=Source0#{mining=>(maps:get(mining,Source0))#{links=>#{0=>4}}},
    Legacy=Next0#{mining=>maps:remove(collapse_timing_version,(maps:get(mining,Next0))#{
        collapse_at=>OldAt,links=>#{2=>3},visual_at=>Now-120000})},
    Deadline=OldAt+Grace-600000,
    ?assertEqual(Deadline,yonder_mining:collapse_at(Legacy)),
    ?assertEqual(open,yonder_mining:status(Legacy,Now)),
    ?assertEqual(open,maps:get(status,yonder_mining:visual(Legacy,Now))),
    ?assertNot(maps:get(warning,yonder_mining:visual(Legacy,Now))),
    %% No settlement/DB write is needed before an old cached passage is usable.
    Items=#{3=>Source,4=>Legacy},World=(world())#{items=>Items,mine_tiles=>yonder_mining:index(Items)},
    P=(player())#{y=>10.99,mine_cell=>3,floor_z=>90.0},
    ?assertEqual(4,maps:get(mine_cell,yonder_mining:move(World,P,10.5,11.01,Now))),
    Updated=yonder_expansion:evolve(Legacy,Now),
    ?assertEqual(2,maps:get(collapse_timing_version,maps:get(mining,Updated))),
    ?assertEqual(Deadline,maps:get(collapse_at,maps:get(mining,Updated))),
    Reloaded=binary_to_term(term_to_binary(Updated),[safe]),
    ?assertEqual(Reloaded,yonder_mining:upgrade_collapse(Reloaded)),
    ?assertEqual(Deadline,yonder_mining:collapse_at(yonder_expansion:evolve(Reloaded,Now+3600000))),
    ?assertEqual(open,yonder_mining:status(Legacy,Deadline-1)),
    ?assertEqual(rubble,yonder_mining:status(Legacy,Deadline)),
    ?assertEqual(rubble,yonder_mining:status(yonder_expansion:evolve(Reloaded,Deadline),Deadline)),
    Rubble=Legacy#{mining=>(maps:get(mining,Legacy))#{status=>rubble}},
    ?assertEqual(rubble,yonder_mining:status(Rubble,Now)),
    ?assertEqual(OldAt,yonder_mining:collapse_at(yonder_expansion:evolve(Rubble,Now))),
    ?assertEqual(rubble,yonder_mining:status(yonder_expansion:evolve(Rubble,Now),Now)),
    Unscheduled=Legacy#{mining=>(maps:get(mining,Legacy))#{collapse_at=>0}},
    ?assertEqual(0,yonder_mining:collapse_at(yonder_expansion:evolve(Unscheduled,Now))),
    ?assertEqual(open,yonder_mining:status(Unscheduled,Now+Grace))
end).

removing_support_grants_three_days_test()->with_mining(fun()->
    Now=erlang:system_time(millisecond),Life=yonder_mining_config:get(support_life_ms),
    Grace=yonder_mining_config:get(unsupported_life_ms),C0=cell(3,10,10,90.0,0),
    C=C0#{mining=>(maps:get(mining,C0))#{support_until=>Now+Life,collapse_at=>Now+Life+Grace}},
    P=(player())#{mine_cell=>3,floor_z=>90.0,inventory=>[yonder_item:new(2,mallet,80.0)]},
    {ok,B}=yonder_mining:plan((world())#{items=>#{3=>C}},P,707,{mine,3,4},Now,alloc()),
    [Removed]=plan_sections(B),
    ?assertEqual(Now+Grace,yonder_mining:collapse_at(Removed)),
    ?assertEqual(0,maps:get(support_until,maps:get(mining,Removed))),
    ?assertNot(maps:get(warning,yonder_mining:visual(Removed,Now)))
end).

occupied_entrance_can_be_cleared_without_reconnecting_test()->with_mining(fun()->
    Now=erlang:system_time(millisecond),C0=cell(3,10,10,100.0,0),Next0=cell(4,10,11,100.0,160),
    C=C0#{mining=>(maps:get(mining,C0))#{entrance=>true,collapse_at=>Now-1,visual_at=>Now-1000}},
    Next=Next0#{mining=>(maps:get(mining,Next0))#{source_cell=>3}},
    Items=#{3=>C,4=>Next},W=(world())#{items=>Items,mine_tiles=>yonder_mining:index(Items)},
    P=(player())#{x=>10.5,y=>10.6,mine_cell=>3,floor_z=>100.0,inventory=>[],selected=>none},
    Trapped=yonder_mining:move(W,P,10.5,9.99,Now),
    ?assertEqual(3,maps:get(mine_cell,Trapped)),?assertEqual(10.5,maps:get(y,Trapped)),
    Target={mine,3,4},
    ?assert(yonder_mining:can_target(W,Trapped,Target)),
    ?assertMatch({708,<<"Clear rubble">>},lists:keyfind(708,1,yonder_mining:actions(W,Trapped,Target))),
    {ok,Plan}=yonder_mining:plan(W,Trapped,708,Target,Now,alloc()),
    [Cleared]=plan_sections(Plan),
    ?assert(lists:member({spawn,Cleared},maps:get(events,Plan))),
    ?assertEqual(open,yonder_mining:status(Cleared,Now)),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Cleared))),
    W1=W#{items=>Items#{3=>Cleared}},
    Escaped=yonder_mining:move(W1,maps:get(player,Plan),10.5,9.99,Now+1),
    ?assertEqual(0,maps:get(mine_cell,Escaped)),?assertEqual(9.99,maps:get(y,Escaped)),
    ?assertEqual(160,maps:get(remaining,maps:get(mining,maps:get(4,maps:get(items,W1)))))
end).

mine_visual_snapshot_tracks_state_without_clock_only_churn_test()->
    C0=cell(3,10,10,100.0,0),Warn=yonder_mining_config:get(collapse_warning_ms),
    At=1000000,C=C0#{mining=>(maps:get(mining,C0))#{collapse_at=>At+Warn+100,visual_at=>At}},
    Same=yonder_expansion:evolve(C,At+50),Warning=yonder_expansion:evolve(C,At+101),
    ?assertEqual(yonder_mining:visual_snapshot(C),yonder_mining:visual_snapshot(Same)),
    ?assertNotEqual(yonder_mining:visual_snapshot(C),yonder_mining:visual_snapshot(Warning)),
    Rubble=yonder_expansion:evolve(Warning,At+Warn+100),
    ?assertNotEqual(yonder_mining:visual_snapshot(Warning),yonder_mining:visual_snapshot(Rubble)),
    Hidden=Rubble#{mining=>(maps:get(mining,Rubble))#{remaining=>0,quality=>99.0,geological=>{9,9,9}}},
    ?assertEqual(yonder_mining:visual_snapshot(Rubble),yonder_mining:visual_snapshot(Hidden)).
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
    [C]=plan_sections(A),Id=maps:get(id,C),
    {ok,B}=yonder_mining:plan(W#{items=>#{Id=>C}},maps:get(player,A),700,{mine,Id,0},Now+1,alloc()),
    [C1]=plan_sections(B),?assertEqual(Id,maps:get(id,C1)),
    ?assertEqual(maps:get(remaining,maps:get(mining,C))-40,maps:get(remaining,maps:get(mining,C1)))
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
    Life=yonder_mining_config:get(support_life_ms),Grace=yonder_mining_config:get(unsupported_life_ms),
    ?assertEqual(Now+Life,maps:get(support_until,maps:get(mining,Supported))),
    ?assertEqual(open,yonder_mining:status(Next,Now+Life+Grace-1)),
    ?assertEqual(rubble,yonder_mining:status(Next,Now+Life+Grace)),
    ?assertEqual(0,maps:get(remaining,maps:get(mining,Next))),
    %% Collapse can be cleared from the neighbouring section without a tool.
    Later=Now+Life+Grace,Hand=P#{inventory=>[],selected=>none},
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
    [C]=plan_sections(B),?assertEqual(0,maps:get(rise,maps:get(mining,C))),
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

starter_ore_can_be_prospected_and_mined_without_rerolling_old_sections_test()->with_mining(fun()->
    Spawn={64.5,64.5},Ref=fun(_,_) ->100.0 end,W0=(world())#{spawn=>Spawn},
    Base=yonder_geology:deposits(<<"fixture">>,{64,64,92},Ref,128,128),
    Ds=yonder_geology:deposits(<<"fixture">>,{64,64,92},Ref,128,128,Spawn),
    [{Geo={X,Y,Z},D}|_]=lists:sort([{G,V}||{G={A,B,_},V}<-maps:to_list(maps:without(maps:keys(Base),Ds)),
        A>56,A<72,B>56,B<72,maps:get(mineral,V)=:=iron_ore]),
    Source=cell(3,X,Y-1,Z*4.0,0),W=W0#{items=>#{3=>Source}},
    P=(player())#{mine_cell=>3,x=>X+0.5,y=>Y-0.5,floor_z=>Z*4.0},
    Shown=yonder_mining:project_faces(W,Source),
    ?assertEqual(iron_ore,maps:get(0,maps:get(faces,maps:get(mining,Shown)))),
    ?assertEqual(maps:get(mining,Source),maps:remove(faces,maps:get(mining,Shown))),
    ?assertMatch({_,_},binary:match(yonder_mining:examine(W,P,{mine,3,0}),<<"iron ore">>)),
    {ok,Prospect}=yonder_mining:plan(W,P,710,{mine,3,4},1000,alloc()),
    ?assertEqual(nomatch,binary:match(maps:get(text,Prospect),<<"No remaining">>)),
    {ok,Mined}=yonder_mining:plan(W,P,701,{mine,3,0},1000,alloc()),
    [New]=plan_sections(Mined),NM=maps:get(mining,New),
    ?assertEqual(Geo,maps:get(geological,NM)),?assertEqual(iron_ore,maps:get(mineral,NM)),
    ?assertEqual(maps:get(reserve,D)-20,maps:get(remaining,NM)),
    ?assertEqual(maps:get(quality,D),maps:get(quality,NM)),
    ?assert(lists:any(fun({put,I})->maps:get(type,I)=:=iron_ore end,maps:get(ground,Mined))),
    %% A pre-update rock excavation at the same coordinate remains rock.
    Old0=cell(4,X,Y,Z*4.0,400),
    Old=Old0#{mining=>(maps:get(mining,Old0))#{mineral=>rock,dir=>0,initial_reserve=>800}},
    SavedWall=yonder_mining:project_faces(W#{items=>#{3=>Source,4=>Old}},Source),
    ?assertEqual(rock,maps:get(0,maps:get(faces,maps:get(mining,SavedWall)))),
    {ok,Continued}=yonder_mining:plan(W#{items=>#{3=>Source,4=>Old}},P,701,{mine,3,0},1000,alloc()),
    [Rock]=plan_sections(Continued),
    ?assertMatch(#{mineral:=rock,remaining:=360},maps:get(mining,Rock)),
    %% Prospecting must not advertise new iron where saved rock/depletion wins.
    Nearby=yonder_geology:deposits(<<"fixture">>,{X+0.5,Y-0.5,Z*4.0},Ref,128,128,Spawn),
    Saved=maps:from_list([{N,begin {A,B,CZ}=G,C=cell(N,A,B,CZ*4.0,400),
        C#{mining=>(maps:get(mining,C))#{mineral=>rock}} end}||{N,G}<-lists:zip(
            lists:seq(100,99+map_size(Nearby)),maps:keys(Nearby))]),
    {ok,NoIron}=yonder_mining:plan(W#{items=>Saved#{3=>Source}},P,710,{mine,3,4},1000,alloc()),
    ?assertMatch({_,_},binary:match(maps:get(text,NoIron),<<"No remaining">>))
end).

repair_cancels_warning_without_resurrecting_rubble_test()->with_mining(fun()->
    W=world(),C0=cell(3,10,10,90.0,0),Now=100000,
    C=C0#{mining=>(maps:get(mining,C0))#{support_until=>Now-1,collapse_at=>Now+1000}},
    P=(player())#{mine_cell=>3,floor_z=>90.0,inventory=>[yonder_item:new(2,mallet,80.0),yonder_item:new(5,log,50.0,20.0)]},
    {ok,B}=yonder_mining:plan(W#{items=>#{3=>C}},P,706,{mine,3,4},Now,alloc()),
    [Repaired]=plan_sections(B),?assertNot(maps:get(warning,yonder_mining:visual(Repaired,Now))),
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
    [C]=plan_sections(B),Id=maps:get(id,C),
    {ok,Next}=yonder_mining:plan(W#{items=>#{Id=>C}},P#{yaw=>math:pi()},700,{tile,10,10},2000,alloc()),
    [After]=plan_sections(Next),
    ?assertEqual(Id,maps:get(id,After)),
    ?assertEqual(maps:get(remaining,maps:get(mining,C))-40,maps:get(remaining,maps:get(mining,After)))
end).

excavation_fifths_and_breakthrough_test()->with_mining(fun()->
    W=world(),Source=cell(4,10,10,90.0,0),C0=cell(3,10,11,90.0,800),
    C=C0#{mining=>(maps:get(mining,C0))#{mineral=>rock,initial_reserve=>800,source_cell=>4}},
    P=(player())#{mine_cell=>4,floor_z=>90.0},
    lists:foldl(fun(N,Current)->
        {ok,B}=yonder_mining:plan(W#{items=>#{3=>Current,4=>Source}},P,701,{mine,4,0},N*1000,alloc()),
        Text=maps:get(text,B),
        Milestone=binary:match(Text,<<"fifth">>)=/=nomatch,
        ?assertEqual(N rem 4=:=0 andalso N<20,Milestone),
        ?assertEqual(N=:=20,binary:match(Text,<<"opening the passage">>)=/=nomatch),
        [Stone]=[I||{put,#{type:=rock}=I}<-maps:get(ground,B)],
        ?assertEqual(40.0,yonder_item:weight(Stone)),
        [After]=[I || {put,I}<-maps:get(ground,B),maps:get(id,I)=:=3],
        ?assertEqual(800-N*40,maps:get(remaining,maps:get(mining,After))),
        ?assertEqual(800,maps:get(initial_reserve,maps:get(mining,After))),After
    end,C,lists:seq(1,20))
end).

faster_stone_preserves_legacy_depletion_and_ore_yield_test()->with_mining(fun()->
    W=world(),Source=cell(4,10,10,90.0,0),C0=cell(3,10,11,90.0,60),
    P=(player())#{mine_cell=>4,floor_z=>90.0},
    lists:foreach(fun({Mineral,Expected})->
        %% Legacy sections omit initial_reserve; recover it without replenishing.
        C=C0#{mining=>(maps:get(mining,C0))#{mineral=>Mineral,source_cell=>4}},
        {ok,Plan}=yonder_mining:plan(W#{items=>#{3=>C,4=>Source}},P,701,{mine,4,0},1000,alloc()),
        [Yield]=[I||{put,I}<-maps:get(ground,Plan),maps:get(type,I)=:=Mineral],
        ?assertEqual(float(Expected),yonder_item:weight(Yield)),
        [After]=[I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=3],
        ?assertEqual(60-Expected,maps:get(remaining,maps:get(mining,After)))
    end,[{rock,40},{iron_ore,20}])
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
            [G]=[I||{put,I}<-maps:get(ground,B),maps:get(type,I)=:=rough_gem],
            ?assertEqual(Expected,maps:with([type,quality,weight,gem],G))
        end,lists:seq(1,2))
    end,[{M0,Q,T}||M0<-[rock|yonder_geology:minerals()],Q<-[1.0,100.0],T<-[1.0,100.0]])
end).
