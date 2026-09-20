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
    {ok,Quarter}=yonder_item:settle(I,1000+T div 4),
    ?assertEqual(yonder_item:damage(Quarter),yonder_item:damage(Protected)),
    gone=yonder_item:settle(at(I,10,10),1000+4*T),
    Inner=(yonder_item:new(2,chest,20))#{fixed=>true,contents=>[I],last_decay_ms=>1000},
    Outer=at(Inner#{id=>3,contents=>[Inner]},10,10),
    {ok,Nested}=yonder_item:settle(Outer,1000+T),
    [Box]=yonder_item:contents(Nested),[Fresh]=yonder_item:contents(Box),
    ?assertEqual(yonder_item:damage(Protected),yonder_item:damage(Fresh)),
    ?assertNot(maps:is_key(tile_x,Fresh)),
    %% A removed item receives no persistent protection and resumes normal aging.
    gone=yonder_item:settle(Fresh,1000+2*T),
    gone=yonder_item:settle(yonder_item:strip_world(Protected),1000+2*T)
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

passive_only_test()->with_claim(fun()->
    Now=erlang:system_time(millisecond),I=(at(food(),10,10))#{last_decay_ms=>Now},
    {ok,Hit}=yonder_item:apply_damage(I,40),?assertEqual(40,yonder_item:damage(Hit)),
    Crop=I#{crop=>potato,crop_damage=>0.0,crop_at=>Now,planted_at=>Now},
    {ok,Grown}=yonder_item:settle(Crop,Now+3600000),
    ?assertEqual(2.0,maps:get(crop_damage,Grown)),
    Coin=I#{type=>silver_coin},
    {ok,Intact}=yonder_item:settle(Coin,Now+100*86400000),?assertEqual(0,yonder_item:damage(Intact))
end).

food()->(yonder_item:new(1,bread,20))#{last_decay_ms=>1000}.
at(I,X,Y)->I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
with_claim(F)->
    ets:new(yonder_civic_cache,[named_table,set]),ets:new(yonder_civic_index,[named_table,bag]),
    S=#{kind=>settlement,id=>1,x=>10,y=>10,radius=>5,created=>1000},
    ets:insert(yonder_civic_cache,{{settlement,1},S}),
    ets:insert(yonder_civic_index,{{cell,settlement,0,0},1}),
    try F() after ets:delete(yonder_civic_cache),ets:delete(yonder_civic_index) end.
