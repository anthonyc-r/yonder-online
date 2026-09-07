-module(yonder_economy_tests).
-include_lib("eunit/include/eunit.hrl").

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

pg_seam_groups_and_stale_cache_test() ->
    Id = yonder_identity:entity(item,2), Soil = yonder_item:new(Id,dirt,20.0,40.0),
    P = player([Soil]), Actor = maps:get(entity_id,P), After = P#{inventory=>[]},
    PR = row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
    IR = row(Id,item,Actor,yonder_transfer_pg:item_payload(Soil)),
    Old = {80,grass,20}, New = {81,dirt,20},
    Plan0 = yonder_economy:plan(P,After,[]),
    Plan = yonder_economy:terrain(yonder_economy:terrain(Plan0,{32,12},Old,New),{33,12},Old,New),
    Packed = binary:copy(<<80:16/little-signed,0,20:16/little-signed>>,33*33),
    C = #{width=>33,height=>33,snapshot=>Packed,overlays=>[],revision=>5},
    View = #{width=>64,height=>32,chunks=>#{{1,0}=>C}},
    {ok,{mutate,_,_,_,_,_,_,Changes,_}} = request(Plan,#{Actor=>PR,Id=>IR},View),
    [{terrain,1,0,5,[{396,_},{397,_}]}] = [T || {terrain,_,_,_,_}=T<-Changes],
    ?assert(lists:member({delete,Id},Changes)),
    Stale = C#{overlays=>[{396,5,<<79:16/little-signed,0,20:16/little-signed>>}]},
    ?assertEqual({error,terrain_cache_conflict},request(Plan,#{Actor=>PR,Id=>IR},View#{chunks=>#{{1,0}=>Stale}})),
    ?assertEqual({error,{chunk_cache_miss,{1,0}}},request(Plan,#{Actor=>PR,Id=>IR},View#{chunks=>#{}})).

player(Inv) -> (yonder_player:new(<<"owner">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Inv,selected=>0}.
row(Id,Kind,Parent,Payload) -> #{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,
    revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false}.
request(Plan,Rows,View) -> yonder_economy_pg:request(<<"world">>,1,<<"operation">>,crypto:hash(sha256,<<"command">>),Plan,Rows,View).
