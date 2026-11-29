-module(yonder_field_tests).
-include_lib("eunit/include/eunit.hrl").

soil(Cover,Fertility,Use,Age,Moisture)->
    Now=1000000,Cell=(yonder_ecology:cell(yonder_ecology:new(1,Now-Age),0))#{fertility=>Fertility,use=>Use},
    #{field_action=>#{chunk=>{0,0},index=>330,revision=>7,cell=>Cell,
        baseline=><<1,4,128,128,0,Cover,0,100>>,protected=>false,moisture=>Moisture,at=>Now}}.

yield_and_fallow_test()->
    ?assertEqual(1.0,yonder_field:yield(#{},wheat)),
    ?assertEqual(1.25,yonder_field:yield(soil(17,0,3,0,128),wheat)),
    ?assertEqual(1.25,yonder_field:yield(soil(17,0,3,0,128),flax)),
    ?assertEqual(1.0,yonder_field:yield(soil(17,0,3,0,128),potato)),
    ?assertEqual(0.8,yonder_field:yield(soil(8,0,3,0,0),wheat)),
    ?assertEqual(0.8,yonder_field:yield(soil(8,0,3,0,255),wheat)),
    ?assertEqual(0.8,yonder_field:yield(soil(8,-100,3,43200,128),wheat)),
    ?assertEqual(0.9,yonder_field:yield(soil(8,-100,2,43200,128),wheat)),
    ?assert(yonder_field:yield(soil(8,-100,2,6*43200,128),wheat)>0.99).

fertility_changes_share_the_action_revision_test()->
    W=soil(17,-30,3,0,128),Now=1000000,
    #{ecology:=[{0,0,7,[{330,C}],Now,_}]}=yonder_field:apply(#{player=>unchanged},W,harvest,Now*60000),
    ?assertMatch(#{use:=2,fertility:=-35,maintained:=Now,density:=0},C),
    #{ecology:=[{0,0,7,[{330,F}],Now,_}]}=yonder_field:apply(#{},W,compost,Now*60000),
    ?assertMatch(#{use:=3,fertility:=-5},F),
    ?assertThrow({expansion,_},yonder_field:apply(#{},W#{field_action=>(maps:get(field_action,W))#{protected=>true}},till,Now*60000)),
    ?assertEqual(#{unchanged=>true},yonder_field:apply(#{unchanged=>true},#{},harvest,Now*60000)).

field_overgrowth_and_crop_protection_test()->
    Now=100000,Month=43200,
    S=yonder_ecology:edit(yonder_ecology:new(8,Now),0,#{cover=>1,use=>2}),
    B=binary:copy(<<1,4,128,128,0,8,0,100>>,1024),
    Work=#{mask=>yonder_ecology:candidates([0]),cursor=>0,next_due=>none},
    Run=fun(State,Age,Protected)->yonder_ecology:advance(B,State,Work,Protected,binary:copy(<<8>>,128),Now+Age) end,
    Empty=yonder_ecology:candidates(),
    ?assertMatch(#{cover:=1,density:=0,use:=2},yonder_ecology:cell(maps:get(state,Run(S,Month-1,Empty)),0)),
    ?assertMatch(#{cover:=1,density:=1,use:=2},yonder_ecology:cell(maps:get(state,Run(S,Month,Empty)),0)),
    ?assertMatch(#{cover:=1,density:=2,use:=2},yonder_ecology:cell(maps:get(state,Run(S,2*Month,Empty)),0)),
    ?assertMatch(#{cover:=8,use:=0},yonder_ecology:cell(maps:get(state,Run(S,3*Month,Empty)),0)),
    ?assertMatch(#{cover:=1,use:=2},yonder_ecology:cell(maps:get(state,Run(S,6*Month,yonder_ecology:candidates([0]))),0)),
    Planted=yonder_ecology:edit(S,0,#{use=>3}),
    ?assertMatch(#{cover:=1,use:=3,density:=0},yonder_ecology:cell(maps:get(state,Run(Planted,6*Month,Empty)),0)),
    ?assertEqual(1,binary:at(yonder_ecology:surface(Planted),0)),
    ?assert(yonder_ecology:valid(Planted)).

foreground_read_reservation_lifetime_test()->
    {ok,S0}=yonder_ecology_cache:init([]),
    try
        Key={self(),{1,4}},Ref=make_ref(),Charge=maps:get(charged,S0),
        Pending=S0#{charged=>Charge+4096,actions=>#{Key=>#{expires=>erlang:monotonic_time(millisecond)+3000}},action_reads=>#{Ref=>Key}},
        {noreply,Ready}=yonder_ecology_cache:handle_info({yonder_db,Ref,{ok,#{cell=>small}}},Pending),
        ?assertEqual(Charge+4096,maps:get(charged,Ready)),
        {reply,{ready,{ok,#{cell:=small}}},Consumed}=yonder_ecology_cache:handle_call({action,{1,4},0,0,1},{self(),make_ref()},Ready),
        ?assertEqual(Charge,maps:get(charged,Consumed)),
        ?assertEqual(#{},maps:get(action_reads,Consumed)),
        Expired=Pending#{actions=>#{Key=>#{expires=>erlang:monotonic_time(millisecond)-1}}},
        {noreply,Released}=yonder_ecology_cache:handle_info({yonder_db,Ref,{ok,#{cell=>small}}},Expired),
        ?assertEqual(Charge,maps:get(charged,Released)),
        {noreply,TooBig}=yonder_ecology_cache:handle_info({yonder_db,Ref,{ok,binary:copy(<<0>>,2000)}},Pending),
        {reply,{ready,{error,read_size_budget}},_}=yonder_ecology_cache:handle_call({action,{1,4},0,0,1},{self(),make_ref()},TooBig)
    after ets:delete(yonder_ecology_cache) end.

grazing_suppresses_young_cover_and_woodland_without_region_activation_test()->
    Now=100000,S=yonder_ecology:edit(yonder_ecology:new(9,Now-43200),0,#{density=>1,harvest_due=>Now+1440}),
    B=binary:copy(<<1,4,128,128,0,9,0,100>>,1024),
    Work=#{mask=>yonder_ecology:candidates([0]),cursor=>0,next_due=>none},
    Empty=yonder_ecology:candidates(),
    R=yonder_ecology:advance(B,S,Work,Empty,binary:copy(<<9>>,128),Now,64,
        {yonder_ecology_trees:new(),<<0:4096>>,yonder_ecology:candidates([0])}),
    ?assertMatch(#{density:=0,maintained:=Now,suitable_since:=0},yonder_ecology:cell(maps:get(state,R),0)),
    ?assertEqual(Now+10080,maps:get(due,R)).
