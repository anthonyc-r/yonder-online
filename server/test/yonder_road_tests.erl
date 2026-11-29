-module(yonder_road_tests).
-include_lib("eunit/include/eunit.hrl").

traffic_coalesces_and_retains_pending_pages_test()->
    {ok,S0}=yonder_ecology_cache:init([]),Key={0,0},From={self(),make_ref()},Now=1000,
    try
        {reply,ok,S1}=yonder_ecology_cache:handle_call({watch,Key},From,S0),
        [yonder_road_traffic:observe(X,0,Now)||X<-lists:seq(0,31)],
        [yonder_road_traffic:observe(X,1,Now)||X<-lists:seq(0,31)],
        yonder_road_traffic:observe(0,2,Now),
        {Flight,Key}=yonder_road_traffic:take(none,Now),
        {Key,Mask,Now,Now}=Flight,?assertEqual((1 bsl 64)-1,Mask),
        %% New observations survive the in-flight commit and a departing owner.
        yonder_road_traffic:observe(1,2,Now),
        {reply,ok,S2}=yonder_ecology_cache:handle_call({unwatch,self(),Key},From,S1),
        ?assertEqual(maps:get(charged,S0)+5120,maps:get(charged,S2)),
        yonder_road_traffic:ack(Flight),
        {noreply,S2}=yonder_ecology_cache:handle_info({traffic_drained,Key},S2),
        ?assertEqual({none,none},yonder_road_traffic:take(none,Now)),
        {Later,Key}=yonder_road_traffic:take(none,Now+1),
        ?assertMatch({Key,_,Now,_},Later),
        yonder_road_traffic:ack(Later),
        {noreply,S3}=yonder_ecology_cache:handle_info({traffic_drained,Key},S2),
        ?assertEqual(maps:get(charged,S0),maps:get(charged,S3)),
        ?assertEqual([],ets:lookup(yonder_road_traffic,Key))
    after ets:delete(yonder_ecology_cache),ets:delete(yonder_road_traffic) end.

roads_keep_foundation_and_lose_bonus_test()->
    Now=100000,S=yonder_ecology:edit(yonder_ecology:new(8,Now),0,#{cover=>10,use=>1}),
    Work=#{mask=>yonder_ecology:candidates([0]),cursor=>0,next_due=>none},
    B=binary:copy(<<1,4,128,128,0,8,0,100>>,1024),
    lists:foreach(fun({Age,Density,Speed})->
        R=yonder_ecology:advance(B,S,Work,yonder_ecology:candidates(),binary:copy(<<8>>,128),Now+Age),
        Cell=yonder_ecology:cell(maps:get(state,R),0),
        ?assertMatch(#{cover:=10,use:=1,density:=Density},Cell),
        Surface=binary:at(yonder_ecology:surface(maps:get(state,R)),0),
        ?assertEqual(Speed,yonder_terrain_traits:movement(Surface,0)),
        {ok,{1,Snapshot}}=yonder_ecology:apply_packet(none,yonder_ecology:snapshot(1,maps:get(state,R))),
        ?assertEqual(Surface,binary:at(Snapshot,0))
    end,[{0,0,1.1},{43200,1,1.05},{86400,2,1.0},{259200,2,1.0}]).

path_construction_and_clearing_test()->
    Now=erlang:system_time(millisecond),Minute=Now div 60000,
    {ok,_}=yonder_ecology_cache:init([]),
    try
        ets:insert(yonder_ecology_cache,{{0,0},{1,binary:copy(<<1>>,1024)}}),
        Road=(yonder_item:new(50,packed_dirt,50.0))#{tile_x=>10,tile_y=>10,slot=>{surface,{10,10}},fixed=>true},
        Cell=yonder_ecology:cell(yonder_ecology:new(1,Minute),330),
        W=#{items=>#{50=>Road},walls=>#{},width=>32,height=>32,
            corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-[10,11],Y<-[10,11]]),
            field_action=>#{chunk=>{0,0},index=>330,revision=>4,cell=>Cell,protected=>false}},
        P=(yonder_player:new(<<"paver">>,{10.5,10.5}))#{selected=>0,
            inventory=>[yonder_item:new(1,mallet,50.0),yonder_item:new(2,aggregate,50.0,40.0)]},
        ets:insert(yonder_ecology_cache,{{0,0},{2,binary:copy(<<138>>,1024)}}),
        ?assertNot(lists:keymember(4,1,yonder_context:actions(W,P#{selected=>none},{tile,10,10}))),
        ets:insert(yonder_ecology_cache,{{0,0},{2,binary:copy(<<10>>,1024)}}),
        ?assert(lists:keymember(4,1,yonder_context:actions(W#{items=>#{}},P#{selected=>none},{tile,10,10}))),
        ets:insert(yonder_ecology_cache,{{0,0},{3,binary:copy(<<1>>,1024)}}),
        {ok,Plan}=yonder_expansion:plan(W,P,1440,{tile,10,10},Now,fun()->error(no_new_id) end,success),
        [{put,Path}]=maps:get(ground,Plan),?assertEqual(gravel_path,maps:get(type,Path)),
        {ok,Left}=yonder_player:item_by_id(maps:get(player,Plan),2),?assertEqual(20.0,yonder_item:weight(Left)),
        [{0,0,4,[{330,Built}],Minute,_}]=maps:get(ecology,Plan),?assertMatch(#{use:=1,cover:=10},Built),
        Dense=Built#{maintained=>Minute-86400},
        W2=W#{items=>#{50=>Path},field_action=>(maps:get(field_action,W))#{cell=>Dense}},
        Broom=P#{inventory=>[yonder_item:new(3,heather_broom,50.0)]},
        ?assertMatch({error,<<"Dense growth needs a rake">>},yonder_expansion:plan(W2,Broom,1442,{tile,10,10},Now,fun()->0 end,success)),
        Rake=P#{inventory=>[yonder_item:new(4,metal_rake,50.0)]},
        {ok,Cleared}=yonder_expansion:plan(W2,Rake,1442,{tile,10,10},Now,fun()->0 end,success),
        [{0,0,4,[{330,Clean}],Minute,_}]=maps:get(ecology,Cleared),
        ?assertMatch(#{density:=0,maintained:=Minute,use:=1},Clean)
    after ets:delete(yonder_ecology_cache),ets:delete(yonder_road_traffic) end.
