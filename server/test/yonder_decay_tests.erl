-module(yonder_decay_tests).
-include_lib("eunit/include/eunit.hrl").

history_test()->
    S=#{created=>200,dissolved=>true,dissolved_at=>600},
    ?assertEqual(600.0,yonder_decay:elapsed([S],100,1000)),
    ?assertEqual(225.0,yonder_decay:elapsed([#{created=>100}],100,1000)),
    ?assertEqual(900.0,yonder_decay:elapsed([#{created=>1100}],100,1000)),
    ?assertEqual(225.0,yonder_decay:elapsed([#{created=>100},#{created=>200}],100,1000)),
    ?assertEqual(0,yonder_decay:elapsed([S],1000,100)).

protected_ground_and_nested_contents_test()->with_claim(fun()->
    T=yonder_item:decay_ms(bread),I=food(),
    gone=yonder_item:settle(at(I,16,10),1000+T),
    {ok,Protected}=yonder_item:settle(at(I,10,10),1000+T),
    {ok,Quarter}=yonder_item:settle(at(I,16,10),1000+T div 4),
    ?assertEqual(yonder_item:damage(Quarter),yonder_item:damage(Protected)),
    gone=yonder_item:settle(at(I,10,10),1000+4*T),
    Inner=(yonder_item:new(2,chest,20))#{fixed=>true,contents=>[I],last_decay_ms=>1000},
    Outer=at(Inner#{id=>3,contents=>[Inner]},10,10),
    {ok,Nested}=yonder_item:settle(Outer,1000+T),
    [Box]=yonder_item:contents(Nested),[Fresh]=yonder_item:contents(Box),
    ?assertEqual(yonder_item:damage(Protected),yonder_item:damage(Fresh)),
    ?assertNot(maps:is_key(tile_x,Fresh)),
    %% Removed items pause in inventory; unprotected ground still ages normally.
    {ok,Carried}=yonder_item:settle(Fresh,1000+2*T),
    ?assertEqual(yonder_item:damage(Fresh),yonder_item:damage(Carried)),
    gone=yonder_item:settle(at(Fresh,16,10),1000+2*T)
end).

boundary_test()->with_claim(fun()->
    ?assertEqual(1,length(yonder_decay:claims({5,5}))),
    ?assertEqual([],yonder_decay:claims({15,10})),
    ?assertEqual([],yonder_decay:claims({10,15})),
    ?assertEqual([],yonder_decay:claims({4.999,10}))
end).

frequent_ticks_preserve_fraction_test()->
    I=food(),T=yonder_item:decay_ms(bread),Claims=[#{created=>1000}],
    One=yonder_decay:age(I,1000+T,T,Claims),
    Many=lists:foldl(fun(N,A)->yonder_decay:age(A,1000+N*60000,T,Claims) end,I,lists:seq(1,T div 60000)),
    ?assertEqual(yonder_item:damage(One),yonder_item:damage(Many)),
    ?assert(yonder_item:damage(Many)>0),
    %% Repair/direct damage must override the saved fractional state.
    Repaired=yonder_decay:age(Many#{damage=>0},1000+T+1,T,Claims),
    ?assertEqual(0,yonder_item:damage(Repaired)),
    Attacked=yonder_decay:age(Many#{damage=>50},1000+T+1,T,Claims),
    ?assertEqual(50,yonder_item:damage(Attacked)).

buildings_test()->with_claim(fun()->
    T=yonder_item:decay_ms(wooden_wall),
    Wall=#{type=>wooden_wall,progress=>10,required=>10,damage=>0,last_decay_ms=>1000},
    Roof=Wall#{type=>stone_roof},
    House=(at(yonder_item:new(5,building_plan,20),10,10))#{fixed=>true,finished=>true,
        last_decay_ms=>1000,sections=>#{{h,10,10}=>Wall,{h,16,10}=>Wall},roofs=>#{{10,10}=>Roof,{16,10}=>Roof}},
    {ok,Next}=yonder_item:settle(House,1000+T),
    Sections=maps:get(sections,Next),
    ?assertEqual(boundary_frame,maps:get(type,maps:get({h,16,10},Sections))),
    ?assertEqual(true,maps:get(ruined,maps:get({h,16,10},Sections))),
    ?assertEqual(wooden_wall,maps:get(type,maps:get({h,10,10},Sections))),
    ?assert(maps:get(damage,maps:get({h,10,10},Sections))>0),
    {ok,Later}=yonder_item:settle(House,1000+yonder_item:decay_ms(stone_roof)),
    ?assert(maps:is_key({10,10},maps:get(roofs,Later))),
    ?assertNot(maps:is_key({16,10},maps:get(roofs,Later))),
    Standalone=(at(yonder_item:new(6,wooden_wall,20),10,10))#{fixed=>true,edge=>{h,10,10},construction=>Wall,last_decay_ms=>1000},
    ?assertMatch({ok,_},yonder_item:settle(Standalone,1000+T)),
    ?assertEqual(gone,yonder_item:settle(Standalone,1000+4*T)),
    %% Pre-existing immortal structures start aging on adoption, not retroactively.
    Legacy=Standalone#{construction=>maps:remove(last_decay_ms,Wall)},
    {ok,Adopted}=yonder_item:settle(Legacy,1000+100*T),
    ?assertEqual(0,maps:get(damage,maps:get(construction,Adopted)))
end).

collapsed_sections_keep_construction_history_test()->
    Now=erlang:system_time(millisecond),T=yonder_item:decay_ms(timber_wall),
    Wall=#{type=>timber_wall,progress=>10,required=>10,quality=>1.0,damage=>0,last_decay_ms=>Now},
    House=(at(yonder_item:new(5,building_plan,20),10,10))#{fixed=>true,finished=>true,
        tiles=>[{10,10}],sections=>#{{h,10,10}=>Wall,{v,10,10}=>Wall#{progress=>1}},roofs=>#{}},
    {ok,Fallen}=yonder_item:settle(House,Now+2*T),
    %% Completed walls leave an invisible gap; unfinished walls retain frames.
    [Frame]=yonder_expansion:render(Fallen,Now+2*T),?assertEqual(boundary_frame,element(1,Frame)),
    ?assertEqual(#{},yonder_expansion:blocked_edges(#{5=>Fallen})),
    Saved=yonder_expansion_storage:decode(term_to_binary(Fallen)),
    ?assertEqual(yonder_expansion:render(Fallen,Now+2*T),yonder_expansion:render(Saved,Now+2*T)),
    ?assertEqual(yonder_expansion_storage:claims(House),yonder_expansion_storage:claims(Saved)).

passive_only_test()->with_claim(fun()->
    Now=erlang:system_time(millisecond),I=(at(food(),10,10))#{last_decay_ms=>Now},
    {ok,Hit}=yonder_item:apply_damage(I,40),?assertEqual(40,yonder_item:damage(Hit)),
    Crop=I#{crop=>potato,crop_damage=>0.0,crop_at=>Now,planted_at=>Now},
    {ok,Grown}=yonder_item:settle(Crop,Now+3600000),
    ?assertEqual(2.0,maps:get(crop_damage,Grown)),
    Coin=I#{type=>silver_coin},
    {ok,Intact}=yonder_item:settle(Coin,Now+100*86400000),?assertEqual(0,yonder_item:damage(Intact))
end).

inventory_pauses_nested_food_attachments_and_ink_test()->
    Food=(food())#{damage=>12,decay_state=>{12,12.3}},
    Pen=(yonder_item:new(2,fountain_pen,50))#{last_decay_ms=>1000,
        ink_ul=>1000,ink_damage=>8,ink_last_decay_ms=>1000},
    Lock=(yonder_item:new(3,lock,50))#{last_decay_ms=>1000},
    Box=(yonder_item:new(4,chest,50))#{last_decay_ms=>1000,contents=>[Food,Pen],fitted_lock=>Lock},
    Now=1000+100*yonder_item:decay_ms(bread),
    P=(yonder_player:new(<<"carrier">>))#{inventory=>[Box],selected=>0},
    {After,[]}=yonder_player:settle_inventory(P,Now),
    [FreshBox]=maps:get(inventory,After),[FreshFood,FreshPen]=yonder_item:contents(FreshBox),
    ?assertEqual(12,yonder_item:damage(FreshFood)),
    ?assertEqual({12,12.3},maps:get(decay_state,FreshFood)),
    ?assertEqual(8,maps:get(ink_damage,FreshPen)),?assertEqual(1000,maps:get(ink_ul,FreshPen)),
    ?assertEqual(0,yonder_item:damage(maps:get(fitted_lock,FreshBox))),
    ?assertEqual(0,maps:get(selected,After)).

dropped_container_resumes_after_inventory_time_test()->
    Food=food(),Box=(yonder_item:new(2,chest,50.0))#{last_decay_ms=>1000,contents=>[Food]},
    P=(yonder_player:new(<<"carrier">>))#{inventory=>[Box],selected=>0},
    {ok,Plan}=yonder_transfer:drop(P,2,{16,10,0.5,0.5}),
    [{put,Ground}]=maps:get(ground,Plan),Now=yonder_item:last_decay_ms(Ground),
    %% Children are separate stored rows and need no writes during the drop.
    ?assertEqual([Food],yonder_item:contents(Ground)),
    Saved=binary_to_term(yonder_transfer_pg:item_payload(Ground)),
    Reloaded=(maps:get(item,Saved))#{id=>2,contents=>[Food]},
    {ok,JustDropped}=yonder_item:settle(Reloaded,Now),
    [Fresh]=yonder_item:contents(JustDropped),?assertEqual(0,yonder_item:damage(Fresh)),
    {ok,Later}=yonder_item:settle(Reloaded,Now+yonder_item:decay_ms(bread)),
    ?assertEqual([],yonder_item:contents(Later)).

old_inventory_tool_still_takes_use_damage_test()->
    I=(yonder_item:new(1,shovel,50))#{last_decay_ms=>1000,damage=>12,decay_state=>{12,12.3}},
    P=(yonder_player:new(<<"carrier">>))#{inventory=>[I],selected=>0},
    {ok,<<>>,After}=yonder_player:apply_damage(P,0,1),
    {ok,Worn}=yonder_player:item_by_id(After,1),
    ?assertEqual(13,yonder_item:damage(Worn)),?assertEqual({13,13.3},maps:get(decay_state,Worn)).

food()->(yonder_item:new(1,bread,20))#{last_decay_ms=>1000}.
at(I,X,Y)->I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
with_claim(F)->
    ets:new(yonder_civic_cache,[named_table,set]),ets:new(yonder_civic_index,[named_table,bag]),
    S=#{kind=>settlement,id=>1,x=>10,y=>10,radius=>5,created=>1000},
    ets:insert(yonder_civic_cache,{{settlement,1},S}),
    ets:insert(yonder_civic_index,{{cell,settlement,0,0},1}),
    try F() after ets:delete(yonder_civic_cache),ets:delete(yonder_civic_index) end.
