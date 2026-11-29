-module(yonder_guard_patrol_tests).
-include_lib("eunit/include/eunit.hrl").

guard(N,Pos)->yonder_animal:new(yonder_identity:entity(animal,N),guard,Pos,100000,N).
home(Guards)->#{kind=>tower,id=>77,x=>16.0,y=>16.0,radius=>16,
    active=>true,guards=>[maps:get(id,I)||I<-Guards]}.

full_garrison_has_distinct_patrol_goals_test()->
    %% Deliberately choose IDs that all collided in the old modulo-four route.
    Guards=[guard(N*4,{16.0,16.0})||N<-lists:seq(1,10)],H=home(Guards),
    lists:foreach(fun(Now)->
        Goals=[yonder_guard_patrol:goal(I,H,Now)||I<-Guards],
        ?assertEqual(10,length(lists:usort(Goals))),
        ?assert(lists:all(fun({A,B})->A=:=B orelse metres(A,B)>10 end,[{A,B}||A<-Goals,B<-Goals]))
    end,[100000,120000,180000]).

spawns_use_ten_distinct_positions_and_skip_occupied_slots_test()->
    H=home([]),Points=[yonder_guard_patrol:spawn(H,N,[])||N<-lists:seq(1,10)],
    ?assertEqual(10,length(lists:usort(Points))),
    Living=[guard(N,lists:nth(N,Points))||N<-lists:seq(1,9)],
    Replacement=yonder_guard_patrol:spawn(H,1,Living),
    ?assertEqual(lists:nth(10,Points),Replacement).

overlapping_patrols_separate_through_normal_movement_test()->
    ets:new(yonder_civic_cache,[named_table,set]),
    try
        G1=guard(101,{16.0,16.0}),G2=guard(105,{16.0,16.0}),
        H=home([G1,G2]),ets:insert(yonder_civic_cache,{{tower,77},H}),
        Attach=fun(I)->I#{animal=>(maps:get(animal,I))#{tower=>77,ai_at=>100000}} end,
        A=Attach(G1),B=Attach(G2),
        Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
        W=#{walls=>#{},expansion_walls=>#{},width=>32,height=>32,corners=>Corners,
            items=>#{maps:get(id,A)=>A,maps:get(id,B)=>B},
            items_by_chunk=>#{{0,0}=>#{maps:get(id,A)=>true,maps:get(id,B)=>true}}},
        {move,_,MovedA}=yonder_animal_sim:step(W,A,[],100250),
        {move,_,MovedB}=yonder_animal_sim:step(W,B,[],100250),
        ?assert(metres(yonder_animal:position(MovedA),yonder_animal:position(MovedB))>0.5),
        %% Ordinary movement stays unchanged once neighbours are clear.
        Goal={20.0,20.0},
        ?assertEqual(Goal,yonder_guard_patrol:separate(A,Goal,[yonder_animal:locate(B,{16.3,16.0})]))
    after ets:delete(yonder_civic_cache) end.

metres({X,Y},{A,B})->math:sqrt((X-A)*(X-A)+(Y-B)*(Y-B))*yonder_map:tile_metres().
