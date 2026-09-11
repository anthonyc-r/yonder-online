-module(yonder_terrain_tests).
-include_lib("eunit/include/eunit.hrl").
canonical_packed_pages_test() ->
    lists:foreach(fun(W)->
        H=W,Last=(W-1) div 32,
        Keys=lists:usort([{0,0},{1,0},{0,1},{1,1},{Last,Last}]),
        T=lists:foldl(fun({X,Y},Acc)->
            {Cw,Ch}=yonder_ymap_stream:extent(W,H,{X,Y}),
            B= << <<(height(X*32+I,Y*32+J)):32/little-signed,0:8,0:32/little-signed>> || J<-lists:seq(0,Ch-1),I<-lists:seq(0,Cw-1) >>,
            yonder_terrain:install(Acc,X,Y,#{snapshot=>B,overlays=>[]})
        end,yonder_terrain:new(W,H),Keys),
        ?assert(yonder_terrain:bytes(T)=<5*9801),
        lists:foreach(fun({X,Y}=XY)->?assertEqual({height(X,Y),grass,0},yonder_terrain:get(XY,T)) end,
            [{0,0},{31,31},{32,32},{63,63},{W,H}]),
        Preview=yonder_terrain:put({32,32},{9,dirt,0},T),
        ?assertEqual({9,dirt,0},yonder_terrain:get({32,32},Preview)),
        ?assertEqual({height(32,32),grass,0},yonder_terrain:get({32,32},T)),
        Removed=yonder_terrain:remove(T,[{1,1}]),
        ?assertThrow({terrain_missing,{1,1}},yonder_terrain:get({32,32},Removed)),
        ?assert(yonder_terrain:bytes(Removed)<yonder_terrain:bytes(T))
    end,[8000,8192]).
height(X,Y)->40+(X+Y) rem 16.

enclosure_cold_region_test()->
    ?assertEqual({error,not_resident},yonder_map:is_enclosed(#{},5,5,32,32,fun(_,_)->false end)).

height_samples_across_pages_and_edits_test()->
    lists:foreach(fun({W,H})->
        T=lists:foldl(fun({Cx,Cy},Acc)->
            {Cw,Ch}=yonder_ymap_stream:extent(W,H,{Cx,Cy}),
            B= << <<(height(Cx*32+X,Cy*32+Y)-48):32/little-signed,0,0:32>>
                || Y<-lists:seq(0,Ch-1),X<-lists:seq(0,Cw-1) >>,
            yonder_terrain:install(Acc,Cx,Cy,#{snapshot=>B,overlays=>[]})
        end,yonder_terrain:new(W,H),[{X,Y}||X<-lists:seq(0,(W-1) div 32),Y<-lists:seq(0,(H-1) div 32)]),
        Edited=yonder_terrain:put({32,32},{-123,dirt,0},T),
        lists:foreach(fun({X,Y})->
            Expected=list_to_tuple([yonder_map:corner_height(yonder_terrain:get(K,Edited))
                || K<-[{X,Y},{X+1,Y},{X,Y+1},{X+1,Y+1}]]),
            ?assertEqual(Expected,yonder_terrain:heights(X,Y,Edited))
        end,[{X,Y}||X<-lists:seq(0,W-1),Y<-lists:seq(0,H-1)]),
        Missing=yonder_terrain:remove(Edited,[{0,0}]),
        ?assertThrow({terrain_missing,{0,0}},yonder_terrain:heights(0,0,Missing))
    end,[{32,32},{33,33},{65,34}]).
