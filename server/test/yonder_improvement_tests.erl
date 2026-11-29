-module(yonder_improvement_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(Id,T,Q)->(yonder_item:new(Id,T,Q))#{last_decay_ms=>now_ms()+60000}.
p(Is,S)->(yonder_player:new(<<"improver">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0,
    skills=>maps:from_list([{K,S}||K<-yonder_catalogue:skills()])}.
w(Is)->#{width=>32,height=>32,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)])}.
plan(W,P,T,R)->yonder_improvement:plan(W,P,T,now_ms(),R).
inv(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
close(A,B)->?assert(abs(A-B)<0.000001).

skill_curve_has_low_risk_below_skill_and_diminishing_returns_above_test()->
    Low=yonder_improvement:rates(30.0,40.0,80.0),Equal=yonder_improvement:rates(40.0,40.0,80.0),
    Five=yonder_improvement:rates(45.0,40.0,80.0),Ten=yonder_improvement:rates(50.0,40.0,80.0),
    ?assert(maps:get(damage_chance,Low)<0.03),?assert(maps:get(success_chance,Low)>0.90),
    close(0.35,maps:get(success_chance,Five)),close(0.80,maps:get(damage_chance,Ten)),
    ?assert(maps:get(success_chance,Five)<0.5),?assert(maps:get(success_chance,Ten)<0.1),
    ?assert(maps:get(gain,Five)<1.0),?assert(maps:get(gain,Ten)<maps:get(gain,Five)),
    ?assert(maps:get(gain,Equal)>maps:get(gain,Five)),
    ?assert(maps:get(damage_chance,Equal)<maps:get(damage_chance,Five)).

skill_and_material_raise_gain_without_passing_either_quality_cap_test()->
    A=yonder_improvement:rates(20.0,40.0,30.0),B=yonder_improvement:rates(20.0,40.0,50.0),
    C=yonder_improvement:rates(20.0,60.0,50.0),
    ?assert(maps:get(gain,B)>maps:get(gain,A)),?assert(maps:get(gain,C)>maps:get(gain,B)),
    close(0.01,maps:get(gain,yonder_improvement:rates(40.0,100.0,40.01))),
    close(0.01,maps:get(gain,yonder_improvement:rates(99.99,100.0,100.0))),
    [?assert(maps:get(gain,yonder_improvement:rates(S+5,S,100.0))<1.0)||S<-[1.0,20.0,50.0,90.0]].

inventory_success_consumes_exact_portion_and_preserves_metadata_test()->
    M=(i(1,plank,80.0))#{weight=>2.0},I=(i(2,table,40.0))#{damage=>5,
        identity=>#{maker_name=><<"original">>},label=><<"A table">>,contents=>[i(3,rock,10.0)]},
    P=p([M,I],60.0),{ok,Plan}=plan(w([]),P,{inv,2},success),Out=inv(Plan,2),
    #{kg:=Kg,skill:=Skill}=yonder_improvement_material:spec(I),
    close(2.0-Kg,yonder_item:body_weight(inv(Plan,1))),?assert(maps:get(quality,Out)>40),
    ?assertEqual(maps:with([id,type,material,weight,damage,label,identity,contents],I),
        maps:with([id,type,material,weight,damage,label,identity,contents],Out)),
    ?assert(maps:get(Skill,maps:get(skills,maps:get(player,Plan)))>60.0),
    ?assertEqual([],maps:get(ground,Plan)).

success_and_failure_can_independently_damage_one_to_three_test()->
    P=p([i(1,stick,80.0),i(2,carved_die,30.0)],40.0),
    lists:foreach(fun(D)->
        {ok,S}=plan(w([]),P,{inv,2},{0.0,0.0,D}),
        ?assert(maps:get(quality,inv(S,2))>30.0),?assertEqual(D,yonder_item:damage(inv(S,2))),
        {ok,F}=plan(w([]),P,{inv,2},{1.0,0.0,D}),
        close(30.0,maps:get(quality,inv(F,2))),?assertEqual(D,yonder_item:damage(inv(F,2))),
        ?assert(yonder_item:body_weight(inv(F,1))<0.3)
    end,[1,2,3]),
    {ok,Dry}=plan(w([]),P,{inv,2},{1.0,1.0,1}),?assertEqual(0,yonder_item:damage(inv(Dry,2))).

validation_is_pure_and_uses_no_randomness_test()->
    P=p([i(1,stick,80.0),i(2,carved_die,30.0)],40.0),
    rand:seed(exsplus,{12,25,89}),Seed=rand:export_seed(),
    {ok,Plan}=plan(w([]),P,{inv,2},validate),
    ?assertEqual(P,maps:get(player,Plan)),?assertEqual([],maps:get(ground,Plan)),
    ?assertEqual([],maps:get(messages,Plan)),?assertEqual(Seed,rand:export_seed()),
    ?assertMatch({ok,_},yonder_improvement:signature(w([]),P,{inv,2})),?assertEqual(Seed,rand:export_seed()).

wrong_insufficient_equal_quality_self_and_decayed_material_rejected_test()->
    I=i(2,table,40.0),M=(i(1,plank,80.0))#{weight=>2.0},
    lists:foreach(fun(Mat)->?assertMatch({error,_},plan(w([]),p([Mat,I],60.0),{inv,2},success)) end,
        [M#{type=>stick},M#{quality=>40.0},M#{quality=>39.0},M#{weight=>0.001},M#{damage=>100},
         M#{quality=>50.0,damage=>60},M#{contents=>[i(5,rock,40.0)]}]),
    ?assertMatch({error,_},plan(w([]),p([i(2,stick,80.0)],60.0),{inv,2},success)),
    {error,E}=plan(w([]),p([M#{weight=>0.01},I],60.0),{inv,2},success),
    ?assertNotEqual(nomatch,binary:match(E,<<"plank">>)),?assertNotEqual(nomatch,binary:match(E,<<"0.500 kg">>)).

metal_tools_require_hot_matching_alloy_through_completion_test()->
    Now=now_ms(),Axe=(i(2,metal_axe,30.0))#{material=>copper},
    M=(i(1,metal,80.0))#{material=>copper,weight=>1.0},
    ?assertMatch({error,_},plan(w([]),p([M,Axe],60.0),{inv,2},success)),
    Hot=yonder_metal:stamp(M,1000.0,Now),P=p([Hot,Axe],60.0),
    ?assertMatch({ok,_},plan(w([]),P,{inv,2},success)),
    ?assertMatch({error,_},plan(w([]),p([Hot#{material=>iron},Axe],60.0),{inv,2},success)),
    {ok,Sig}=yonder_improvement:signature(w([]),P,{inv,2}),
    ?assertMatch({error,_},yonder_improvement:validate_signature(w([]),p([M,Axe],60.0),{inv,2},Sig)),
    ?assertMatch({error,_},yonder_improvement:plan(w([]),P,{inv,2},Now+3600000,success)).

ground_access_and_signature_revalidate_location_locks_and_progress_test()->
    I=at(i(2,table,30.0)),P=p([i(1,plank,80.0)],60.0),
    ?assertMatch({error,_},plan(w([I]),P#{x=>30.0},{item,2},success)),
    Lock=(i(3,lock,40.0))#{lock_id=>500},Locked=I#{fitted_lock=>Lock},
    ?assertMatch({error,_},plan(w([Locked]),P,{item,2},success)),
    Key=(i(4,key,40.0))#{lock_id=>500},
    ?assertMatch({ok,_},plan(w([Locked]),yonder_player:add_item(P,Key),{item,2},success)),
    {ok,Sig}=yonder_improvement:signature(w([I]),P,{item,2}),
    ?assertMatch({error,_},yonder_improvement:validate_signature(w([I#{ox=>0.6}]),P,{item,2},Sig)),
    ?assertEqual(ok,yonder_improvement:validate_signature(w([I#{last_decay_ms=>now_ms()+120000}]),P,{item,2},Sig)),
    ?assertMatch({error,_},plan(w([]),p([i(1,plank,80.0),i(2,unfinished_craft,30.0)],60.0),{inv,2},success)),
    ?assertMatch({error,_},plan(w([]),p([i(1,plank,100.0),i(2,table,100.0)],100.0),{inv,2},success)).

wattle_improvement_changes_actual_section_above_initial_primitive_cap_test()->
    S=#{type=>brush_fence,progress=>4,required=>4,quality=>20.0,damage=>5,last_decay_ms=>now_ms()+60000},
    Fence=(at(i(2,brush_fence,8.0)))#{fixed=>true,edge=>{h,10,10},slot=>{edge,{h,10,10}},construction=>S},
    P=p([i(1,stick,80.0)],60.0),
    lists:foreach(fun(T)->
        {ok,Plan}=plan(w([Fence]),P,T,success),[{put,Out}]=maps:get(ground,Plan),
        Next=maps:get(construction,Out),?assert(maps:get(quality,Next)>20.0),?assertEqual(5,yonder_item:damage(Next)),
        ?assertEqual(maps:get(id,Fence),maps:get(id,Out))
    end,[{item,2},{edge,h,10,10},{wall,h,10,10}]),
    ?assertMatch({error,_},plan(w([Fence#{construction=>S#{progress=>3}}]),P,{item,2},success)).

failed_damage_can_destroy_item_and_preserves_contents_test()->
    Child=i(3,rock,40.0),Table=(i(2,table,30.0))#{damage=>99,contents=>[Child]},
    P=p([i(1,plank,80.0),Table],60.0),{ok,Plan}=plan(w([]),P,{inv,2},{1.0,0.0,3}),
    After=maps:get(player,Plan),?assertEqual(none,yonder_player:item_by_id(After,2)),
    ?assertEqual({ok,Child},yonder_player:item_by_id(After,3)).

open_pile_member_improves_as_its_existing_world_identity_test()->
    Handles=[at(i(N,handle,20.0))||N<-lists:seq(2,5)],World=w(Handles),
    {ok,P,_}=yonder_pile:open(World,p([i(1,stick,80.0)],60.0),{pile,2}),
    T={contained,3},?assertMatch([{2161,_}],yonder_improvement:actions(World,P,T)),
    {ok,Plan}=plan(World,P,T,success),[{put,Out}]=maps:get(ground,Plan),
    ?assertEqual(3,maps:get(id,Out)),?assert(maps:get(quality,Out)>20.0),
    ?assertEqual([{3,lists:nth(2,Handles)}],maps:get(expected_ground,Plan)),
    ?assertMatch({error,_},plan(World,maps:remove(open_pile,P),T,success)).

house_wall_and_roof_change_only_the_selected_section_test()->
    Now=now_ms()+60000,
    Wall=#{type=>timber_wall,progress=>10,required=>10,quality=>30.0,damage=>5,last_decay_ms=>Now},
    Roof=Wall#{type=>wooden_roof},
    House=(at(i(2,building_plan,10.0)))#{fixed=>true,finished=>true,tiles=>[{10,10}],
        sections=>#{{h,10,10}=>Wall},roofs=>#{{10,10}=>Roof}},
    P=p([i(1,plank,80.0)],60.0),
    lists:foreach(fun({T,Field,Key,Other})->
        {ok,Plan}=plan(w([House]),P,T,success),[{put,Out}]=maps:get(ground,Plan),
        ?assert(maps:get(quality,maps:get(Key,maps:get(Field,Out)))>30.0),
        ?assertEqual(maps:get(Other,House),maps:get(Other,Out)),
        ?assertEqual(10.0,maps:get(quality,Out))
    end,[{{edge,h,10,10},sections,{h,10,10},roofs},{{tile,10,10},roofs,{10,10},sections}]),
    Broken=House#{sections=>#{{h,10,10}=>Wall#{damage=>99}}},
    {ok,Failed}=plan(w([Broken]),P,{edge,h,10,10},{1.0,0.0,3}),[{put,Ruin}]=maps:get(ground,Failed),
    ?assertMatch(#{type:=boundary_frame,ruined:=true},maps:get({h,10,10},maps:get(sections,Ruin))),
    ?assertEqual(maps:get(roofs,House),maps:get(roofs,Ruin)).
