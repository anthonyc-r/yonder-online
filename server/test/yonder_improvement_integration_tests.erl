-module(yonder_improvement_integration_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(Id,Type,Q)->(yonder_item:new(Id,Type,Q))#{last_decay_ms=>now_ms()+60000}.
p(Is)->(yonder_player:new(<<"improver">>,{10.5,10.5}))#{id=>1,
    inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>40,height=>40,walls=>#{},
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),
    items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.

improvement_uses_exact_twenty_second_normal_action_test()->
    P=p([]),C=maps:get(condition,P),
    [?assertEqual(20000,yonder_context:duration_ms(2161,P#{condition=>C#{stamina=>S}}))
        ||S<-[0.0,50.0,100.0]],
    ?assertEqual(20000,yonder_expansion:duration(2161)),
    ?assertEqual(<<"Improve">>,yonder_context:action_label(2161)),
    ?assertEqual(0,yonder_expansion:group(2161)),
    ?assert(yonder_condition:stamina_drain_rate(2161)>0.0).

inventory_ground_and_contained_actions_expose_material_and_plan_test()->
    Stick=i(1,stick,80.0),Die=i(2,carved_die,20.0),Box=(i(3,chest,20.0))#{contents=>[Die]},
    Cases=[{w([]),p([Stick,Die]),{inv,2}},
        {w([at(Die)]),p([Stick]),{item,2}},
        {w([]),(p([Stick,Box]))#{open_container=>3},{contained,2}}],
    [begin
        ?assertEqual({2161,<<"Improve">>},lists:keyfind(2161,1,yonder_expansion:actions(W,P,T))),
        Description=yonder_improvement:describe(W,P,T),?assert(byte_size(Description)>0),
        ?assertNotEqual(nomatch,binary:match(Description,<<"stick">>)),
        ?assertNotEqual(nomatch,binary:match(yonder_context:examine(W,P,T),Description)),
        ?assertMatch({ok,_},yonder_expansion:plan(W,P,2161,T,now_ms(),fun()->error(unexpected_allocation) end,success))
    end||{W,P,T}<-Cases].

basic_resources_have_no_improvement_text_action_or_plan_test()->
    [begin
        Material=i(1,Type,80.0),Resource=i(2,Type,20.0),
        Box=(i(3,chest,20.0))#{contents=>[Resource]},
        Cases=[{w([]),p([Material,Resource]),{inv,2}},
            {w([at(Resource)]),p([Material]),{item,2}},
            {w([]),(p([Material,Box]))#{open_container=>3},{contained,2}}],
        [assert_not_improvable(W,P,T)||{W,P,T}<-Cases]
    end||Type<-[stick,leaf_mould,rock,log,metal,fibre,shellfish,rough_gem]].

basic_resources_in_an_open_pile_cannot_be_improved_test()->
    Resources=[at(i(N,stick,20.0))||N<-lists:seq(2,5)],W=w(Resources),
    {ok,P,_}=yonder_pile:open(W,p([i(1,stick,80.0)]),{pile,2}),
    assert_not_improvable(W,P,{contained,3}).

assert_not_improvable(W,P,T)->
    %% Ensure rejection is about eligibility, rather than an unreachable item.
    ?assertMatch(#{item:=_},yonder_improvement_target:resolve(W,P,T,now_ms())),
    ?assertEqual(<<>>,yonder_improvement:describe(W,P,T)),
    ?assertEqual(nomatch,binary:match(yonder_context:examine(W,P,T),<<"Can be improved">>)),
    ?assertNot(lists:keymember(2161,1,yonder_expansion:actions(W,P,T))),
    ?assertEqual({error,<<"This item cannot be improved">>},yonder_improvement:signature(W,P,T)),
    [begin
        ?assertEqual({error,<<"This item cannot be improved">>},
            yonder_expansion:plan(W,P,2161,T,now_ms(),fun()->error(unexpected_allocation) end,Roll))
    end||Roll<-[validate,success]].

surface_and_deck_wrappers_keep_improvement_actions_test()->
    Stick=i(1,stick,80.0),Die=i(2,carved_die,20.0),
    Table=at((i(3,table,20.0))#{surface_items=>#{1=>Die}}),
    Base=yonder_vessel:new(4,caravel,{42.0,42.0},0.0,now_ms()),V=maps:get(vessel,Base),
    Local=#{x=>0.0,y=>0.0,z=>1.85,slot=>0,death=>false},
    DeckDie=Die#{ship_id=>4,ship_local=>Local},
    Ship=Base#{vessel=>V#{launched=>true,remaining=>[],loose=>#{2=>Local}},contents=>[DeckDie]},
    Cases=[{w([Table]),p([Stick]),{surface_item,3,1,2}},
        {w([Ship]),(p([Stick]))#{ship_id=>4,ship_local=>Local},{deck_item,4,2}}],
    [begin
        ?assertEqual([{2161,<<"Improve">>}],[A||{2161,_}=A<-yonder_expansion:actions(W,P,T)]),
        Detail=yonder_improvement:describe(W,P,T),?assert(byte_size(Detail)>0),
        ?assertEqual(1,length(binary:matches(yonder_context:examine(W,P,T),Detail))),
        ?assertMatch({ok,_},yonder_expansion:plan(W,P,2161,T,now_ms(),fun()->error(unexpected_allocation) end,success))
    end||{W,P,T}<-Cases].

constructed_fence_examination_describes_its_own_material_test()->
    Stick=i(1,stick,80.0),P=p([Stick]),
    Section=#{type=>brush_fence,progress=>4,required=>4,quality=>20.0,damage=>0,last_decay_ms=>now_ms()+60000},
    Fence=at((i(2,brush_fence,20.0))#{fixed=>true,edge=>{h,10,10},
        slot=>{edge,{h,10,10}},construction=>Section}),W=w([Fence]),
    [begin
        ?assert(lists:keymember(2161,1,yonder_expansion:actions(W,P,T))),
        Detail=yonder_improvement:describe(W,P,T),?assert(byte_size(Detail)>0),
        ?assertNotEqual(nomatch,binary:match(Detail,<<"stick">>)),
        ?assertNotEqual(nomatch,binary:match(yonder_context:examine(W,P,T),Detail))
    end||T<-[{item,2},{edge,h,10,10},{wall,h,10,10}]].
