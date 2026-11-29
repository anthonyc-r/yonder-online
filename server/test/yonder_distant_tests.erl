-module(yonder_distant_tests).
-include_lib("eunit/include/eunit.hrl").

bounded_128km_grid_test()->
    lists:foreach(fun({W,H,S})->
        G=yonder_distant:new(W,H),
        ?assertEqual(S,maps:get(stride,G)),
        ?assert(maps:get(sx,G)*maps:get(sy,G)=<513*513),
        Updated=yonder_distant:update(G,W,H,{123,clay,0}),
        ?assertEqual({123,clay},array:get(maps:get(sx,G)*maps:get(sy,G)-1,maps:get(corners,Updated)))
    end,[{8192,8192,16},{8193,8193,32},{32000,32000,64},{32768,32768,64},{65535,33,128}]).

large_shared_samples_and_tree_density_test()->
    G=yonder_distant:new(32768,32768),#{sx:=Sx,sy:=Sy}=G,
    Shared=yonder_distant:shared(G,array:new(Sx*Sy,{default,0})),
    Chunk=#{width=>32,height=>32,snapshot=>binary:copy(<<250:32/little,2,100:32/little>>,1024),overlays=>[],revision=>1},
    try
        ok=yonder_distant:install_tree_counts(Shared,2,2,{1,{17,18,19,20}}),
        ?assertMatch([{_,_,17}],ets:lookup(yonder_distant_shared,Sx+1)),
        %% Unsampled 32-tile chunks cannot overwrite a sampled forest density.
        Revision=ets:lookup(yonder_distant_shared,revision),
        ok=yonder_distant:install_tree_counts(Shared,3,3,{2,{200,200,200,200}}),
        ?assertEqual(Revision,ets:lookup(yonder_distant_shared,revision)),
        ?assertMatch([{_,_,17}],ets:lookup(yonder_distant_shared,Sx+1)),
        ok=yonder_distant:install_shared(Shared,2,2,#{chunk=>Chunk,tree_counts=>{3,{23,99,99,99}}}),
        ?assertMatch([{_,{250,sand},23}],ets:lookup(yonder_distant_shared,Sx+1)),
        Page=yonder_distant:page(Shared,shared,0),
        ?assertMatch(#{stride:=64,sx:=513,sy:=513,count:=1024,more:=true},Page),
        ?assertEqual(23,binary:at(maps:get(occupancy,Page),Sx+1)),
        ?assertEqual(513*513+1,ets:info(yonder_distant_shared,size))
    after ets:delete(yonder_distant_shared) end.
