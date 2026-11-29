-module(yonder_economy_tests).
-include_lib("eunit/include/eunit.hrl").

large_inventory_settlement_test() ->
    Inv = [(yonder_item:new(yonder_identity:entity(item,N),shovel,20.0))#{last_decay_ms=>1000}
        || N<-lists:seq(1,69)],
    P = player(Inv), Actor = maps:get(entity_id,P),
    Rows = maps:from_list([{Actor,row(Actor,player,null,yonder_transfer_pg:player_payload(P))}|
        [{maps:get(id,I),row(maps:get(id,I),item,Actor,yonder_transfer_pg:item_payload(I))} || I<-Inv]]),
    {P1,[]} = yonder_player:settle_inventory(P,2000),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}} = request(yonder_economy:plan(P,P1,[]),Rows,#{}),
    ?assertEqual(33,length(Locks)), ?assertEqual(33,length(Writes)),
    {P2,[]} = yonder_player:settle_inventory(P1,3000),
    {P3,[]} = yonder_player:settle_inventory(P2,4000),
    ?assertEqual([maps:get(id,I) || I<-Inv],[maps:get(id,I) || I<-maps:get(inventory,P3)]),
    ?assert(lists:all(fun(I)->yonder_item:last_decay_ms(I)>1000 end,maps:get(inventory,P3))),
    ?assertEqual(maps:get(selected,P),maps:get(selected,P3)).

settlement_counts_container_descendants_test() ->
    Items = [(yonder_item:new(N,rock,20.0))#{last_decay_ms=>1000} || N<-lists:seq(1,40)],
    Container = yonder_item:make_corpse(100,<<"owner">>,lists:sublist(Items,20),1000),
    {P,[]} = yonder_player:settle_inventory(player([Container|lists:nthtail(20,Items)]),2000),
    [C|Rest] = maps:get(inventory,P),
    Changed = [I || I<-[C|yonder_item:contents(C)++Rest],yonder_item:last_decay_ms(I)=:=2000],
    ?assertEqual(32,length(Changed)).

apply_preserves_runtime_but_fences_economy_test() ->
    P = player([]), Skills = (maps:get(skills,P))#{digging=>4.0},
    Plan = yonder_economy:plan(P,P#{skills=>Skills},[]),
    Current = P#{x=>12.0,condition=>#{stamina=>40.0},busy=>none},
    {ok,Applied} = yonder_economy:apply_player(Current,Plan),
    ?assertEqual(12.0,maps:get(x,Applied)),
    ?assertEqual(#{stamina=>40.0},maps:get(condition,Applied)),
    ?assertEqual(Skills,maps:get(skills,Applied)),
    ?assertEqual({error,stale_player},yonder_economy:apply_player(Current#{id=>2},Plan)),
    ?assertEqual({error,revision_conflict},yonder_economy:apply_player(Current#{skills=>Skills},Plan)).

unearth_identity_decay_and_budget_test() ->
    Child = yonder_item:new(2,rock,20.0), P = player([]),
    Plan = yonder_economy:plan(P,P,[]),
    Old = (yonder_item:make_corpse(1,<<"owner">>,[Child],1000))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    {ok,Fresh} = yonder_economy:unearth(Plan,Old,1000,3),
    [{put,#{id:=1,contents:=[#{id:=2}]}}] = maps:get(ground,Fresh),
    {ok,Bones} = yonder_economy:unearth(Plan,Old#{damage=>60.0},1000,3),
    ?assertEqual([3,2],[maps:get(id,I) || {put,I}<-maps:get(ground,Bones)]),
    {ok,Gone} = yonder_economy:unearth(Plan,Old#{damage=>100.0},1000,3),
    ?assertEqual([],maps:get(ground,Gone)), ?assertEqual(1,length(maps:get(buried,Gone))),
    Large = Old#{damage=>60.0,contents=>lists:duplicate(61,Child)},
    ?assertMatch({error,_},yonder_economy:unearth(Plan,Large,1000,3)).

pg_projection_requires_explicit_new_identity_test() ->
    Id = yonder_identity:entity(item,2), Item = yonder_item:new(Id,dirt,20.0,20.0),
    P = player([]), Actor = maps:get(entity_id,P), PR = row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
    Plan = yonder_economy:plan(P,yonder_player:add_item(P,Item),[]),
    ?assertEqual({error,{cache_miss,Id}},request(Plan,#{Actor=>PR},#{})),
    {ok,{mutate,_,_,_,_,_,Locks,Changes,_}} = request(Plan,#{Actor=>PR,Id=>absent},#{}),
    ?assert(lists:member({Id,0,0},Locks)),
    ?assertEqual(2,length(Changes)),
    ?assertEqual({error,identity_conflict},request(Plan,#{Actor=>PR,Id=>PR},#{})).

quarry_ground_output_is_atomic_with_tool_and_terrain_test()->
    PickId=yonder_identity:entity(item,20),RockId=yonder_identity:entity(item,21),
    Pick=yonder_item:new(PickId,metal_pickaxe,50.0),P=player([Pick]),Actor=maps:get(entity_id,P),
    Corners=maps:from_list([{{X,Y},{100,rock,100}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    W=#{width=>32,height=>32,items=>#{},corners=>Corners},
    {ok,Plan}=yonder_quarry:plan(W,P,{tile,10,10},1000,fun()->RockId end),
    Rows=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        PickId=>row(PickId,item,Actor,yonder_transfer_pg:item_payload(Pick)),RockId=>absent},
    Chunk=#{width=>33,height=>33,snapshot=>binary:copy(<<100:32/little-signed,4,100:32/little-signed>>,33*33),
        overlays=>[],revision=>1},
    View=#{width=>32,height=>32,chunks=>#{{0,0}=>Chunk}},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows,View),
    ?assert(lists:member({RockId,0,0},Locks)),
    [RockRow]=[R||{put,#{id:=Id}=R}<-Writes,Id=:=RockId],
    ?assertEqual(null,maps:get(container_id,RockRow)),
    #{item:=Rock}=binary_to_term(maps:get(payload,RockRow),[safe]),
    ?assertEqual(maps:get(x,P),maps:get(tile_x,Rock)+maps:get(ox,Rock)),
    ?assertEqual(maps:get(y,P),maps:get(tile_y,Rock)+maps:get(oy,Rock)),
    ?assertEqual(1,length([T||{terrain,_,_,_,_}=T<-Writes])),
    ?assertEqual(1,length([T||{quarry,_,_,_,_}=T<-Writes])).

pg_seam_groups_and_stale_cache_test() ->
    lists:foreach(fun pg_seam_groups_and_stale_cache/1, [{80,81,20},{100000,99999,-10000},{-9000,-9001,-10000}]).

pg_seam_groups_and_stale_cache({OldH,NewH,RockH}) ->
    Id = yonder_identity:entity(item,2), Soil = yonder_item:new(Id,dirt,20.0,40.0),
    P = player([Soil]), Actor = maps:get(entity_id,P), After = P#{inventory=>[]},
    PR = row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
    IR = row(Id,item,Actor,yonder_transfer_pg:item_payload(Soil)),
    Old = {OldH,grass,RockH}, New = {NewH,dirt,RockH},
    Plan0 = yonder_economy:plan(P,After,[]),
    Plan = yonder_economy:terrain(yonder_economy:terrain(Plan0,{32,12},Old,New),{33,12},Old,New),
    Packed = binary:copy(<<OldH:32/little-signed,0,RockH:32/little-signed>>,33*33),
    C = #{width=>33,height=>33,snapshot=>Packed,overlays=>[],revision=>5},
    View = #{width=>64,height=>32,chunks=>#{{1,0}=>C}},
    {ok,{mutate,_,_,_,_,_,_,Changes,_}} = request(Plan,#{Actor=>PR,Id=>IR},View),
    [{terrain,1,0,5,[{396,_},{397,_}]}] = [T || {terrain,_,_,_,_}=T<-Changes],
    ?assert(lists:member({delete,Id},Changes)),
    %% Flatten uses the expansion transaction: its terrain writes must be
    %% committed and revision-checked together with tool/skill changes.
    Expansion=Plan#{expansion=>true,read_ground=>[]},
    {ok,{mutate,_,_,_,_,_,_,ExpansionWrites,_}}=request(Expansion,#{Actor=>PR,Id=>IR},View),
    ?assertEqual([T || {terrain,_,_,_,_}=T<-Changes],[T || {terrain,_,_,_,_}=T<-ExpansionWrites]),
    Stale = C#{overlays=>[{396,5,<<(OldH-1):32/little-signed,0,RockH:32/little-signed>>}]},
    ?assertEqual({error,terrain_cache_conflict},request(Plan,#{Actor=>PR,Id=>IR},View#{chunks=>#{{1,0}=>Stale}})),
    ?assertEqual({error,terrain_cache_conflict},request(Expansion,#{Actor=>PR,Id=>IR},View#{chunks=>#{{1,0}=>Stale}})),
    ?assertEqual({error,{chunk_cache_miss,{1,0}}},request(Plan,#{Actor=>PR,Id=>IR},View#{chunks=>#{}})).

player(Inv) -> (yonder_player:new(<<"owner">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Inv,selected=>0}.
row(Id,Kind,Parent,Payload) -> #{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,
    revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false}.
request(Plan,Rows,View) -> yonder_economy_pg:request(<<"world">>,1,<<"operation">>,crypto:hash(sha256,<<"command">>),Plan,Rows,View).

wall_owner_and_burial_projection_test() ->
    ItemId = yonder_identity:entity(item,20), WallId = yonder_identity:entity(wall,21),
    Item = yonder_item:new(ItemId,wooden_wall,40.0),
    P = player([Item]), Actor = maps:get(entity_id,P),
    {ok,_,After} = yonder_player:take_selected(P),
    Edge = {v,64,31}, Plan = yonder_economy:place_wall(P,After,{Edge,wooden_wall,40.0}),
    Rows = #{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        ItemId=>row(ItemId,item,Actor,yonder_transfer_pg:item_payload(Item)),WallId=>absent},
    View = #{width=>64,height=>32,wall_ids=>#{Edge=>WallId}},
    {ok,{mutate,_,_,_,_,_,Locks,Changes,_}} = request(Plan,Rows,View),
    ?assert(lists:member({WallId,0,0},Locks)), ?assert(lists:member({delete,ItemId},Changes)),
    [Wall] = [R || {put,#{kind:=wall}=R}<-Changes],
    ?assertEqual(<<"wall:v:64:31">>,maps:get(spatial_key,Wall)),
    ?assertEqual(1,maps:get(chunk_x,Wall)), ?assertEqual(0,maps:get(chunk_y,Wall)),
    ?assertEqual(null,maps:get(container_id,Wall)),
    ?assertEqual({error,{cache_miss,WallId}},request(Plan,maps:remove(WallId,Rows),View)),
    %% New lifecycle fields cannot be silently discarded by the PG adapter.
    Buried = (yonder_item:make_corpse(22,<<"owner">>,[],1000))#{tile_x=>10,tile_y=>10},
    Bury = yonder_economy:bury(P,P,Buried,Buried),
    ?assertEqual({error,{cache_miss,22}},request(Bury,Rows,View)).

wood_projection_fences_tree_and_ground_test() ->
    P = player([]), Actor = maps:get(entity_id,P), TId = yonder_identity:entity(tree,10),
    FId = yonder_identity:entity(item,11),
    T = yonder_wood:ensure_stats(#{id=>TId,type=>0,stage=>2,tile_x=>32,tile_y=>12,ox=>0.5,oy=>0.5,yaw=>0,scale=>128,planted_ms=>0}),
    F = (yonder_item:new(FId,felled_tree,40.0,40.0))#{tile_x=>32,tile_y=>12,ox=>0.7,oy=>0.5},
    Plan = (yonder_economy:plan(P,P,[]))#{trees=>[{T,T#{stage=>4}}],expected_ground=>[{FId,absent}],ground=>[{put,F}]},
    Rows = #{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        TId=>row(TId,tree,null,term_to_binary(T,[deterministic])),FId=>absent},
    {ok,{mutate,_,_,_,_,_,Locks,Changes,_}} = request(Plan,Rows,#{}),
    ?assert(lists:member({TId,1,1},Locks)), ?assert(lists:member({FId,0,0},Locks)),
    [Ground] = [R || {put,#{kind:=item}=R}<-Changes],
    ?assertEqual(1,maps:get(chunk_x,Ground)), ?assertEqual(null,maps:get(container_id,Ground)),
    ?assertEqual({error,{cache_miss,TId}},request(Plan,maps:remove(TId,Rows),#{})),
    C = (yonder_item:make_corpse(FId,<<"owner">>,[],1000))#{tile_x=>32,tile_y=>12},
    ?assertEqual({error,lifecycle_projection_required},request(Plan#{ground=>[{put,C}]},Rows,#{})).


cooldown_projection_and_limits_test() ->
    P = player([]), A = maps:get(entity_id,P),
    Rows = #{A=>row(A,player,null,yonder_transfer_pg:player_payload(P))},
    Plan = (yonder_economy:plan(P,P,[]))#{cooldowns=>[{{10,12},none,1000}]},
    ?assertEqual({error,{cooldown_cache_miss,{10,12}}},request(Plan,Rows,#{cooldowns=>#{}})),
    {ok,{mutate,_,_,_,_,_,_,Changes,_}} = request(Plan,Rows,#{cooldowns=>#{{10,12}=>absent}}),
    ?assert(lists:member({cooldown,forage,10,12,0,1000},Changes)),
    Cached = #{cooldowns=>#{{10,12}=>#{revision=>8,until_ms=>900}}},
    ?assertEqual({error,cooldown_cache_conflict},request(Plan,Rows,Cached)),
    {ok,{mutate,_,_,_,_,_,_,Next,_}} = request(Plan#{cooldowns=>[{{10,12},900,2000}]},Rows,Cached),
    ?assert(lists:member({cooldown,forage,10,12,8,2000},Next)),
    ?assert(yonder_pg:valid_request({expire_cooldowns,<<"world">>,1,1000,128})),
    ?assertNot(yonder_pg:valid_request({expire_cooldowns,<<"world">>,1,1000,129})).


condition_snapshot_does_not_require_static_runtime_test() ->
    P = player([]), A = maps:get(entity_id,P),
    PR = row(A,player,null,yonder_transfer_pg:player_snapshot_payload(P)),
    Advanced = P#{x=>12.0,condition=>(maps:get(condition,P))#{hunger=>40.0}},
    After = Advanced#{condition=>(maps:get(condition,Advanced))#{hunger=>20.0}},
    {ok,{mutate,_,_,_,_,_,_,[{put,Next}],_}} = request(yonder_economy:plan(Advanced,After,[]),#{A=>PR},#{}),
    #{life_state:=#{x:=12.0,condition:=#{hunger:=20.0}}} = binary_to_term(maps:get(payload,Next),[safe]),
    ?assert(yonder_transfer_pg:player_matches(maps:get(payload,Next),After)),
    ?assertNot(yonder_transfer_pg:player_matches(maps:get(payload,Next),After#{skills=>#{}})).

large_container_single_child_change_test()->
    Children=[(yonder_item:new(yonder_identity:entity(item,N),rock,20.0))#{last_decay_ms=>1000}||N<-lists:seq(2,104)],
    Bag=yonder_item:make_corpse(yonder_identity:entity(item,105),<<"owner">>,Children,1000),
    P=player([Bag]),Actor=maps:get(entity_id,P),Bid=maps:get(id,Bag),
    [First|Rest]=Children,Changed=Bag#{contents=>[First#{damage=>10}|Rest]},
    Next=P#{inventory=>[Changed]},
    Rows=maps:from_list([{Actor,row(Actor,player,null,yonder_transfer_pg:player_payload(P))},
        {Bid,row(Bid,item,Actor,yonder_transfer_pg:item_payload(Bag))},
        {maps:get(id,First),row(maps:get(id,First),item,Bid,yonder_transfer_pg:item_payload(First))}]),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(yonder_economy:plan(P,Next,[]),Rows,#{}),
    ?assertEqual(3,length(Locks)),?assertEqual(3,length(Writes)).


pvp_atomic_projection_test()->
    A=player([]),Aid=maps:get(entity_id,A),Bid=yonder_identity:entity(player,2),
    B=A#{id=>2,entity_id=>Bid,username=><<"victim">>},
    {ok,Hurt}=yonder_condition:apply_damage(maps:get(condition,B),left_hand,12.0,#{type=>wound}),
    Attack=(yonder_economy:plan(A,yonder_combat:gain(A,weaponry),[]))#{expansion=>true},
    Plan=(yonder_economy:plan(B,(yonder_combat:gain(B,defence))#{condition=>Hurt},[]))#{expansion=>true,pvp_attacker=>Attack},
    Rows=#{Aid=>row(Aid,player,null,yonder_transfer_pg:player_snapshot_payload(A)),
        Bid=>row(Bid,player,null,yonder_transfer_pg:player_snapshot_payload(B))},
    {ok,{mutate,_,Bid,_,_,_,Locks,Writes,_}=Q}=request(Plan,Rows,#{}),
    ?assertEqual(lists:sort([Aid,Bid]),[Id||{Id,_,_}<-Locks]),
    ?assertEqual(2,length(Writes)),
    [Saved]=[binary_to_term(maps:get(payload,R),[safe])||{put,#{id:=Id}=R}<-Writes,Id=:=Bid],
    ?assertEqual(12.0,yonder_condition:total_damage(maps:get(condition,maps:get(life_state,Saved)))),
    ?assertMatch({error,_},request(Plan,maps:remove(Aid,Rows),#{})),
    ?assertMatch({error,_},request(Plan#{pvp_attacker=>yonder_economy:plan(B,B,[])},Rows,#{})),
    Token=crypto:strong_rand_bytes(32),
    ?assert(yonder_pg:valid_request({combat_owner,Aid,{{0,0},Token},{live_mutate,Q}})),
    ?assertNot(yonder_pg:valid_request({combat_owner,Bid,{{0,0},Token},{live_mutate,Q}})),
    ?assertNot(yonder_pg:valid_request({combat_owner,Aid,{{0,0},<<>>},{live_mutate,Q}})),
    ?assertNot(yonder_pg:valid_request({combat_owner,Aid,{{0,0},Token},{live_mutate,setelement(8,Q,[])}})).
