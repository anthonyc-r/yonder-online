-module(yonder_mind_tests).
-include_lib("eunit/include/eunit.hrl").

capacity_test() ->
    ?assertEqual(1,yonder_mind:capacity(#{skills=>#{}})),
    [?assertEqual(C,yonder_mind:capacity(#{skills=>#{mind=>M}})) ||
     {M,C}<-[{1,1},{10,10},{30,30},{50,50},{99.99,99},{100,100},{150,100},{-10,1}]].

new_player_attributes_test()->
    P=yonder_player:new(<<"newcomer">>),Skills=maps:get(skills,P),
    ?assertEqual(10.0,maps:get(mind,Skills)),
    ?assertEqual(10.0,maps:get(strength,Skills)),
    ?assertEqual(10,yonder_mind:capacity(P)),
    ?assertEqual(1.0,maps:get(foraging,Skills)).

progression_pacing_test() ->
    Fresh=yonder_player:new(<<"learner">>),P=Fresh#{skills=>(maps:get(skills,Fresh))#{mind=>1.0}},
    {To30,P30}=advance(P,30.0,0),
    ?assert(To30>12000 andalso To30<14000),
    ?assert(mind(P30)>=30.0),
    P100=P#{skills=>(maps:get(skills,P))#{mind=>100.0}},
    ?assertEqual(P100,yonder_mind:gain(P100)),
    Legacy=P#{skills=>maps:remove(mind,maps:get(skills,P))},
    ?assert(mind(yonder_mind:gain(Legacy))>1.0).
advance(P,Target,N) ->
    case mind(P)>=Target of true->{N,P};false->advance(yonder_mind:gain(P),Target,N+1) end.
mind(P)->maps:get(mind,maps:get(skills,P)).

craft_attempts_and_persistence_test() ->
    Knife=yonder_item:new(1,crude_knife,50.0),Stick=yonder_item:new(2,stick,50.0,1.0),
    P=(yonder_player:new(<<"learner">>))#{inventory=>[Knife,Stick],selected=>0},
    ?assertEqual(ok,yonder_craft:can_craft(P,20,2)),
    {ok,success,Success,_,_}=yonder_craft:try_craft(P,20,2,success),
    {ok,fail,Failure,_}=yonder_craft:try_craft(P,20,2,fail),
    ?assertEqual(mind(Success),mind(Failure)),
    ?assert(mind(Success)>mind(P)),
    ?assertMatch({error,_},yonder_craft:try_craft(P,20,999,success)),
    Stored=binary_to_term(yonder_transfer_pg:player_payload(Success)),
    ?assertEqual(mind(Success),maps:get(mind,maps:get(skills,Stored))),
    ?assertEqual(<<4:32/little,140:16/little,50,50>>,yonder_proto:encode({action_queued,50,50})).

completed_crafting_does_not_receive_a_second_award_test()->
    Knife=yonder_item:new(1,crude_knife,50.0),Stick=yonder_item:new(2,stick,50.0,1.0),
    P=(yonder_player:new(<<"learner">>))#{inventory=>[Knife,Stick],selected=>0},
    {ok,success,Success,_,_}=yonder_craft:try_craft(P,20,2,success),
    {ok,fail,Failure,_}=yonder_craft:try_craft(P,20,2,fail),
    lists:foreach(fun(After)->
        Plan=yonder_mind:complete(yonder_economy:plan(P,After,[]),#{kind=>job}),
        ?assertEqual(mind(yonder_mind:gain(P)),mind(maps:get(player,Plan))),
        ?assertEqual(Plan,yonder_mind:complete(Plan,#{kind=>job}))
    end,[Success,Failure]).

completed_mining_and_lighting_train_mind_once_test()->
    Now=erlang:system_time(millisecond),
    P=(yonder_player:new(<<"miner">>,{10.5,10.5}))#{id=>1,selected=>0,mine_cell=>3,
        inventory=>[yonder_item:new(2,metal_pickaxe,50.0)]},
    Cell=fun(Id,Y,Left)->#{id=>Id,type=>mine_section,tile_x=>10,tile_y=>Y,
        mining=>#{floor=>90.0,rise=>0,dir=>0,entrance=>false,source_cell=>3,
            geological=>{10,Y,22},mineral=>rock,quality=>100.0,remaining=>Left,
            initial_reserve=>800,status=>case Left of 0->open;_->solid end,
            links=>#{},support_until=>0,collapse_at=>Now+600000}} end,
    W=#{width=>32,height=>32,items=>#{3=>Cell(3,10,0),4=>Cell(4,11,800)},
        geology=>{<<"mind-mining">>,fun(_,_) ->100.0 end}},
    {ok,Mining}=yonder_mining:plan(W,P,701,{mine,4,0},Now,fun()->100 end),
    Mined=yonder_mind:complete(Mining,#{kind=>job}),
    ?assertEqual(mind(yonder_mind:gain(P)),mind(maps:get(player,Mined))),
    ?assertEqual(Mined,yonder_mind:complete(Mined,#{kind=>job})),
    {ok,Applied}=yonder_economy:apply_player(P,Mined),
    ?assertMatch({error,revision_conflict},yonder_economy:apply_player(Applied,Mined)),
    #{skills:=SavedSkills}=binary_to_term(yonder_transfer_pg:player_payload(Applied),[safe]),
    ?assertEqual(mind(Applied),maps:get(mind,SavedSkills)),
    Candle=yonder_item:new(5,candle,50.0),Drill=yonder_item:new(6,fire_drill,50.0),
    Lighter=P#{inventory=>[Drill,Candle]},
    {ok,Lighting}=yonder_expansion:plan(W,Lighter,403,{inv,5},Now,fun()->error(allocation) end,success),
    Lit=yonder_mind:complete(Lighting,#{kind=>job}),
    ?assertEqual(mind(yonder_mind:gain(Lighter)),mind(maps:get(player,Lit))),
    ?assertEqual(maps:get(player,Lit),proplists:get_value(skills,maps:get(messages,Lit))).

completed_transfer_applies_and_persists_mind_test()->
    Item=yonder_item:new(2,rock,50.0),
    P=(yonder_player:new(<<"learner">>))#{id=>1,inventory=>[Item],selected=>0},
    {ok,Raw}=yonder_transfer:drop(P,2,{10,10,0.5,0.5}),
    Plan=yonder_mind:complete(Raw,#{kind=>transfer}),
    {ok,After}=yonder_transfer:apply_player(P,Plan),
    ?assertEqual(mind(yonder_mind:gain(P)),mind(After)),
    ?assertMatch({error,revision_conflict},yonder_transfer:apply_player(After,Plan)),
    ?assertEqual(Plan,yonder_mind:complete(Plan)),
    ?assertMatch({error,_},yonder_transfer:drop(P,999,{10,10,0.5,0.5})).

preparation_cancellation_and_background_work_do_not_train_test()->
    P=yonder_player:new(<<"learner">>),Plan=yonder_economy:plan(P,P,[]),
    [?assertEqual(Plan,yonder_mind:complete(Plan,C))||C<-[#{kind=>sip},#{kind=>settlement},
        #{kind=>climbing},#{kind=>consume,mode=>cancel},#{kind=>logout}]],
    [?assertEqual(Continued,yonder_mind:complete(Continued,#{kind=>call}))
        ||Next<-[{resume,request,0},{forage,10,10},{error,<<"Rejected">>},{give,item}],
          Continued<-[Plan#{continuation=>Next}]],
    Done=yonder_mind:complete(Plan,#{kind=>consume,mode=>complete}),
    ?assertEqual(mind(yonder_mind:gain(P)),mind(maps:get(player,Done))).
