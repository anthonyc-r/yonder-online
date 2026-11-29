-module(yonder_command_revision_tests).
-include_lib("eunit/include/eunit.hrl").

aging_and_stale_references_test() ->
    Item=#{id=>1,type=>stick,damage=>0.0,last_decay_ms=>100,weight=>1.0},
    Before=#{selected=>0,skills=>#{foraging=>1.0},inventory=>[Item]},
    Aged=Before#{inventory=>[Item#{damage=>0.01,last_decay_ms=>200,decay_state=>{0,0.01}}]},
    Plan=#{settled_inventory=>true,before=>Before,player=>Aged},
    ?assertEqual(7,yonder_command_revision:advance(7,9,Plan)),
    ?assertEqual(9,yonder_command_revision:expected(7,7,9)),
    ?assertEqual(6,yonder_command_revision:expected(6,7,9)),
    ?assertEqual(10,yonder_command_revision:expected(10,7,9)),
    ?assertEqual(0,yonder_command_revision:expected(0,7,9)),
    %% Foreground writes, disappearance, transformation and a changed tool all
    %% fence older input, even if the resulting inventory has the same size.
    ?assertEqual(9,yonder_command_revision:advance(7,9,maps:remove(settled_inventory,Plan))),
    [begin
        Floor=yonder_command_revision:advance(7,9,Plan#{player=>After}),
        ?assertEqual(9,Floor),?assertEqual(7,yonder_command_revision:expected(7,Floor,9))
    end || After<-[Before#{inventory=>[]},Before#{selected=>none},
        Before#{inventory=>[Item#{type=>scrap}]},Before#{inventory=>[Item#{id=>2}]},
        Before#{inventory=>[Item#{weight=>0.5}]}]],
    Container=Item#{id=>2,contents=>[Item]},
    Nested=Before#{inventory=>[Container]},
    ?assertEqual(7,yonder_command_revision:advance(7,9,Plan#{before=>Nested,
        player=>Nested#{inventory=>[Container#{contents=>[Item#{damage=>1.0}]}]}})),
    ?assertEqual(9,yonder_command_revision:advance(7,9,Plan#{before=>Nested,
        player=>Nested#{inventory=>[Container#{contents=>[]}]}})).

only_claim_queries_hold_admission_test() ->
    Base=yonder_commands:new(),Command=#{actor=>1,id=>one},
    Active=yonder_commands:activate(Base,{{1,one},Command}),
    ?assertNot(yonder_commands:claiming_actor(Active,1)),
    Claim=Active#{queries=>#{make_ref()=>#{context=>#{phase=>claim,command=>Command}}}},
    ?assert(yonder_commands:claiming_actor(Claim,1)),
    ?assertNot(yonder_commands:claiming_actor(Claim,2)).
