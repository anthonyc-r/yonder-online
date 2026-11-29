-module(yonder_lighting_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
p(Is)->(yonder_player:new(<<"lighting-test">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
types()->[candle,rushlight,clay_lamp,metal_lantern].
lit(T,Now)->(i(2,T))#{lit=>true,fuel_ms=>60000,heat_tick=>Now-14000,
    temperature=>20.0,last_decay_ms=>Now-14000}.
plan(W,P,T,Now)->yonder_lighting:plan(W,P,1944,T,Now).
item(Plan,Id)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),Id),I.

lighting_never_exceeds_five_seconds_test()->
    P=p([]),Condition=maps:get(condition,P),
    lists:foreach(fun(Stamina)->
        ?assertEqual(5000,yonder_context:duration_ms(403,P#{condition=>Condition#{stamina=>Stamina}}))
    end,[0.0,25.0,50.0,100.0]).

all_portable_lights_keep_spent_fuel_and_identity_test()->
    Now=now_ms(),
    lists:foreach(fun(T)->Lamp=lit(T,Now),Id=maps:get(id,Lamp),P=p([Lamp]),
        ?assertEqual([{1944,<<"Extinguish">>}],yonder_lighting:actions(w([]),P,{inv,Id})),
        {ok,Plan}=plan(w([]),P,{inv,Id},Now),Out=item(Plan,Id),
        ?assertNot(maps:get(lit,Out)),?assertEqual(46000,maps:get(fuel_ms,Out)),
        ?assertEqual(Now,maps:get(heat_tick,Out)),?assertEqual(Id,maps:get(id,Out)),
        ?assertEqual(yonder_item:weight(Lamp),yonder_item:weight(Out)),
        ?assertEqual(maps:get(quality,Lamp),maps:get(quality,Out)),
        ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))),
        ?assertEqual([],maps:get(ground,Plan)),
        ?assertEqual(0,yonder_mining:light_ms(maps:get(player,Plan),Now)),
        Ground=at(Lamp),{ok,GPlan}=plan(w([Ground]),p([]),{item,Id},Now),
        [{put,GOut}]=maps:get(ground,GPlan),
        ?assertEqual(maps:remove(decay_state,at(Out)),maps:remove(decay_state,GOut)),?assertEqual([{Id,Ground}],maps:get(expected_ground,GPlan)),
        ?assertEqual([{spawn,GOut}],maps:get(events,GPlan))
    end,types()).

unlit_time_and_relighting_do_not_restore_or_spend_fuel_test()->
    Now=now_ms(),
    lists:foreach(fun(T)->Lamp=lit(T,Now),Id=maps:get(id,Lamp),
        {ok,Plan}=plan(w([]),p([Lamp]),{inv,Id},Now),Out=item(Plan,Id),
        Later=Now+3600000,{ok,Stored}=yonder_item:settle(Out,Later),
        ?assertEqual(46000,maps:get(fuel_ms,Stored)),?assertNot(maps:get(lit,Stored)),
        RelightP=(p([i(3,fire_drill),Stored]))#{selected=>0},
        {ok,Relight}=yonder_expansion:plan(w([]),RelightP,403,{inv,Id},Later,
            fun()->error(unexpected_allocation) end,success),
        Burning=item(Relight,Id),?assertEqual(46000,maps:get(fuel_ms,Burning)),
        ?assertEqual(46000,yonder_mining:light_ms(Burning,Later)),
        Burned=yonder_expansion:evolve(Burning,Later+3200),
        ?assertEqual(42800,maps:get(fuel_ms,Burned)),
        #{item:=Saved}=binary_to_term(yonder_transfer_pg:item_payload(Out),[safe]),
        ?assertNot(maps:get(lit,Saved)),?assertEqual(46000,maps:get(fuel_ms,Saved))
    end,types()).

candle_initial_fuel_is_granted_only_when_absent_test()->
    Now=now_ms(),Candle=(i(2,candle))#{last_decay_ms=>Now},Id=maps:get(id,Candle),
    Light=fun(I)->yonder_expansion:plan(w([]),(p([i(3,fire_drill),I]))#{selected=>0},
        403,{inv,Id},Now,fun()->error(unexpected_allocation) end,success) end,
    {ok,First}=Light(Candle),?assertEqual(3600000,maps:get(fuel_ms,item(First,Id))),
    ?assertMatch({error,<<"That candle has burned out">>},Light(Candle#{fuel_ms=>0,lit=>false})),
    {ok,Remaining}=Light(Candle#{fuel_ms=>12345,lit=>false}),
    ?assertEqual(12345,maps:get(fuel_ms,item(Remaining,Id))).

only_intact_burning_owned_or_reachable_lights_are_allowed_test()->
    Now=now_ms(),Lamp=lit(clay_lamp,Now),Id=maps:get(id,Lamp),Ground=at(Lamp),
    [?assertMatch({error,_},plan(w([Ground]),p([]),T,Now))
        ||T<-[{inv,Id},{item,999},{contained,Id},{surface_item,9,0,Id},{tile,10,10}]],
    [?assertEqual([],yonder_lighting:actions(w([]),p([Bad]),{inv,Id}))
        ||Bad<-[Lamp#{lit=>false},Lamp#{fuel_ms=>0},Lamp#{heat_tick=>Now-60001},
            Lamp#{damage=>100},Lamp#{type=>candleholder},Lamp#{type=>stone_hearth},
            Lamp#{type=>campfire},Lamp#{type=>furnace},Lamp#{type=>brick_oven}]],
    [?assertMatch({error,_},plan(w([]),p([Bad]),{inv,Id},Now))
        ||Bad<-[Lamp#{lit=>false},Lamp#{fuel_ms=>0},Lamp#{heat_tick=>Now-60001},
            Lamp#{damage=>100},Lamp#{type=>stone_hearth}]],
    ?assertMatch({error,_},plan(w([Ground]),(p([]))#{x=>30.0},{item,Id},Now)),
    ?assertMatch({error,_},plan(w([Ground#{mine_cell=>42}]),p([]),{item,Id},Now)).

access_is_checked_again_after_menu_admission_test()->
    Now=now_ms(),L=(i(3,lock))#{lock_id=>123},
    Lamp=(at(lit(metal_lantern,Now)))#{fitted_lock=>L},Id=maps:get(id,Lamp),
    Key=(i(4,key))#{lock_id=>123},P=p([Key]),
    ?assertMatch([_],yonder_lighting:actions(w([Lamp]),P,{item,Id})),
    ?assertMatch({ok,_},plan(w([Lamp]),P,{item,Id},Now)),
    ?assertEqual([],yonder_lighting:actions(w([Lamp]),p([]),{item,Id})),
    ?assertMatch({error,<<"You need a matching key">>},plan(w([Lamp]),p([]),{item,Id},Now)).

stored_parent_precondition_and_remaining_carried_light_test()->
    Now=now_ms(),Old=at(lit(candle,Now)),Id=maps:get(id,Old),
    {ok,Current}=yonder_item:settle(Old,Now),W=(w([Current]))#{stored_items=>#{Id=>Old}},
    {ok,Plan}=plan(W,p([]),{item,Id},Now),
    ?assertEqual([{Id,Old}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Id,Old}],maps:get(read_ground,Plan)),
    Other=(lit(rushlight,Now))#{id=>maps:get(id,i(5,rushlight)),fuel_ms=>30000},
    {ok,Carried}=plan(w([]),p([yonder_item:strip_world(Old),Other]),{inv,Id},Now),
    ?assertEqual(16000,yonder_mining:light_ms(maps:get(player,Carried),Now)),
    ?assertEqual(Other,item(Carried,maps:get(id,Other))).

normal_action_and_surface_wrapper_preserve_children_test()->
    Now=now_ms(),Lamp=lit(clay_lamp,Now),Other=(lit(rushlight,Now))#{id=>maps:get(id,i(4,rushlight))},
    Table=(at(i(3,table)))#{surface_items=>#{1=>Lamp,2=>Other}},
    Parent=maps:get(id,Table),Child=maps:get(id,Lamp),Target={surface_item,Parent,1,Child},
    P=p([]),?assertEqual(1000,yonder_context:duration_ms(1944,P)),
    ?assertEqual(0,yonder_expansion:group(1944)),
    ?assert(lists:keymember(1944,1,yonder_expansion:actions(w([Table]),P,Target))),
    {ok,Plan}=yonder_expansion:plan(w([Table]),P,1944,Target,Now,
        fun()->error(unexpected_allocation) end,success),
    [{put,After}]=maps:get(ground,Plan),
    Props=maps:get(surface_items,After),Out=maps:get(1,Props),LitOther=maps:get(2,Props),
    ?assertEqual(Child,maps:get(id,Out)),?assertNot(maps:get(lit,Out)),
    ?assertEqual(46000,maps:get(fuel_ms,Out)),?assertEqual(46000,maps:get(fuel_ms,LitOther)),
    ?assert(maps:get(lit,LitOther)),?assertEqual(Parent,maps:get(id,After)),
    ?assert(yonder_surface:light_deadline(After)>Now),
    ?assertMatch({error,_},yonder_expansion:plan(w([After]),P,1944,Target,Now,
        fun()->error(unexpected_allocation) end,success)),
    Second={surface_item,Parent,2,maps:get(id,Other)},
    {ok,SecondPlan}=yonder_expansion:plan(w([After]),P,1944,Second,Now,
        fun()->error(unexpected_allocation) end,success),
    [{put,Dark}]=maps:get(ground,SecondPlan),
    ?assertEqual(0,yonder_surface:light_deadline(Dark)),
    ?assertEqual(0,yonder_surface:light_interval(Dark,Now)),
    ?assertNot(maps:is_key(surface_light_until,yonder_lock:payload(Dark))),
    ?assertEqual([Child,maps:get(id,Other)],[maps:get(id,C)||C<-yonder_surface:items(Dark)]),
    Replaced=After#{surface_items=>Props#{1=>Lamp#{id=>maps:get(id,i(6,clay_lamp))}}},
    ?assertMatch({error,_},yonder_expansion:plan(w([Replaced]),P,1944,Target,Now,
        fun()->error(unexpected_allocation) end,success)).
