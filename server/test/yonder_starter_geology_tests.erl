-module(yonder_starter_geology_tests).
-include_lib("eunit/include/eunit.hrl").

base_veins_are_unchanged_test()->
    Ref=fun(_,_) ->100.0 end,Spawn={128.5,128.5},Point={128,128,92},
    Base=yonder_geology:deposits(<<"starter">>,Point,Ref,512,512),
    Rich=yonder_geology:deposits(<<"starter">>,Point,Ref,512,512,Spawn),
    ?assertEqual(Base,maps:with(maps:keys(Base),Rich)),
    ?assertEqual(Rich,yonder_geology:deposits(<<"starter">>,Point,Ref,512,512,Spawn)),
    Added=maps:without(maps:keys(Base),Rich),
    ?assert(map_size(Added)>1000),
    ?assertEqual(lists:sort([iron_ore,copper_ore,tin_ore]),lists:usort([maps:get(mineral,D)||D<-maps:values(Added)])),
    maps:foreach(fun({X,Y,Z},D)->
        ?assert((X+0.5-128.5)*(X+0.5-128.5)+(Y+0.5-128.5)*(Y+0.5-128.5)=<64*64),
        ?assert(Z*4>=36 andalso (Z+1)*4=<100),
        ?assert(maps:get(reserve,D)>0),?assert(maps:get(quality,D)>=1.0)
    end,Added),
    Far={300,300,92},
    ?assertEqual(yonder_geology:deposits(<<"starter">>,Far,Ref,512,512),
        yonder_geology:deposits(<<"starter">>,Far,Ref,512,512,Spawn)).

common_ores_are_near_shallow_spawn_mines_test()->
    Ref=fun(_,_) ->100.0 end,
    lists:foreach(fun(Seed)->
        lists:foreach(fun({X,Y}=Spawn)->
            Ds=yonder_geology:deposits(Seed,{X,Y,92},Ref,512,512,Spawn),
            Nearby=[maps:get(mineral,D)||{{A,B,Z},D}<-maps:to_list(Ds),
                math:pow((A+0.5-X)*4,2)+math:pow((B+0.5-Y)*4,2)+math:pow(Z*4+2-92,2)=<32*32],
            [?assert(lists:member(M,Nearby))||M<-[iron_ore,copper_ore,tin_ore]]
        end,[{128.5,128.5},{135.5,135.5},{255.5,256.5}])
    end,[<<"starter">>,<<"bd99dbc9-d8a2-4b17-821e-cf1e4f54a585">>,<<"66699d5c-50ad-4741-bfac-2ffe65080bd7">>]).

block_seams_and_world_edges_test()->
    Ref=fun(X,Y)->?assert(X>=0 andalso Y>=0 andalso X<512 andalso Y<512),100.0 end,
    Spawn={256.5,256.5},Seed= <<"seam">>,
    Left=yonder_geology:deposits(Seed,{255.5,256.5,92},Ref,512,512,Spawn),
    Right=yonder_geology:deposits(Seed,{256.5,256.5,92},Ref,512,512,Spawn),
    Filter=fun(Ds)->maps:filter(fun({X,Y,Z},_)->X>=248 andalso X=<264 andalso Y>=248 andalso Y=<264 andalso Z>=10 end,Ds) end,
    ?assertEqual(Filter(Left),Filter(Right)),
    lists:foreach(fun({X,Y}=S)->
        Ds=yonder_geology:deposits(Seed,{X,Y,92},Ref,512,512,S),
        ?assert(map_size(Ds)>0)
    end,[{0.5,0.5},{511.5,511.5}]).

sloped_negative_bedrock_and_wall_sampling_agree_test()->
    Ref=fun(X,Y)-> -20.0+X*0.3+Y*0.1 end,Spawn={64.5,64.5},Seed= <<"slope">>,
    Base=yonder_geology:deposits(Seed,{64,64,-4},Ref,128,128),
    Ds=yonder_geology:deposits(Seed,{64,64,-4},Ref,128,128,Spawn),
    Added=maps:without(maps:keys(Base),Ds),
    maps:foreach(fun({X,Y,Z},_)->?assert((Z+1)*4=<Ref(X,Y)) end,Added),
    lists:foreach(fun({Cell,D})->
        ?assertEqual(D,yonder_geology:starter_sample(Seed,Cell,Ref,128,128,Spawn))
    end,lists:sublist(lists:sort(maps:to_list(Added)),100)).
