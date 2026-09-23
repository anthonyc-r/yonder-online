-module(yonder_heat_tests).
-include_lib("eunit/include/eunit.hrl").
item(T)->(yonder_item:new(10,T,50.0))#{last_decay_ms=>1000,loaded_at=>1000}.
fire(Type,I,T,Fuel)->(yonder_item:new(20,Type,50.0))#{last_decay_ms=>1000,
    lit=>true,heat_tick=>1000,temperature=>T,fuel_ms=>Fuel,contents=>[I]}.

heat_indicator_protocol_test()->
    lists:foreach(fun(Mat)->
        Threshold=maps:get(working,yonder_metal:properties(Mat)),
        Metal=(yonder_item:new(30,metal,50.0,1.0,Mat))#{temperature=>1200.0,render_temperature=>Threshold},
        Stone=item(rock),
        Packet=yonder_proto:encode({container,20,<<"Furnace">>,[Metal,Stone]}),
        {ok,[{container,20,<<"Furnace">>,[Hot,Ambient]}],<<>>}=yonder_proto:decode_frames(Packet),
        ?assertEqual(Threshold,maps:get(render_temperature,Hot)),
        ?assertEqual(round(Threshold),maps:get(working_temperature,Hot)),
        ?assertEqual(20.0,maps:get(render_temperature,Ambient)),
        ?assertEqual(0,maps:get(working_temperature,Ambient)),
        %% Cooling must change the container's wire view, including reaching ambient.
        Cold=Metal#{render_temperature=>20.0},
        ?assertNotEqual(Packet,yonder_proto:encode({container,20,<<"Furnace">>,[Cold,Stone]})),
        Inv=yonder_proto:encode({inventory,#{selected=>none,inventory=>[Metal]}}),
        <<_:47/binary,T:32/little-float,W:16/little>>=Inv,
        ?assertEqual(Threshold,T),?assertEqual(round(Threshold),W)
    end,yonder_metal:metals()).

paper_burns_in_each_heat_source_test()->
    lists:foreach(fun(Source)->lists:foreach(fun(Type)->
        F=fire(Source,item(Type),500.0,600000),
        {ok,Half}=yonder_item:settle(F,31000),[Page]=yonder_item:contents(Half),
        ?assertEqual(50,yonder_item:damage(Page)),
        {ok,Done}=yonder_item:settle(Half,61000),?assertEqual([],yonder_item:contents(Done)),
        {ok,Offline}=yonder_item:settle(F,61000),?assertEqual([],yonder_item:contents(Offline))
    end,[paper,trade_contract,reference_copy,book,book_binding]) end,[campfire,furnace,brick_oven]).

heat_ramp_and_loading_time_test()->
    F=fire(campfire,item(paper),20.0,600000),
    [Cold]=yonder_item:contents(yonder_expansion:evolve(F,61000)),?assertEqual(0,yonder_item:damage(Cold)),
    [Hot]=yonder_item:contents(yonder_expansion:evolve(F,151000)),
    ?assertEqual(round((150000-210/(1180/600000))/600),yonder_item:damage(Hot)),
    Later=fire(furnace,(item(paper))#{loaded_at=>51000},500.0,600000),
    [Recent]=yonder_item:contents(yonder_expansion:evolve(Later,61000)),?assertEqual(17,yonder_item:damage(Recent)).

cooling_fire_and_removal_test()->
    F=fire(campfire,item(paper),240.0,0),
    Once=yonder_expansion:evolve(F,61000),
    Steps=lists:foldl(fun(N,A)->yonder_expansion:evolve(A,N) end,F,lists:seq(11000,61000,10000)),
    [A]=yonder_item:contents(Once),[B]=yonder_item:contents(Steps),
    ?assertEqual(yonder_item:damage(A),yonder_item:damage(B)),?assert(yonder_item:damage(A)>0),
    %% Taking a hot item out neither erases damage nor restarts its clock.
    Stamp=yonder_metal:stamp((item(paper))#{burn_at=>1000},240.0,1000),
    {ok,Loose}=yonder_item:settle(Stamp,61000),?assertEqual(yonder_item:damage(A),yonder_item:damage(Loose)),
    ?assertEqual({ok,Loose},yonder_item:settle(Loose,61000)),
    Cool=yonder_heat:cool(Loose,601000),?assertEqual(yonder_item:damage(Loose),yonder_item:damage(Cool)).

restart_and_small_steps_test()->
    F=fire(furnace,item(paper),220.0,15000),
    Once=yonder_expansion:evolve(F,51000),
    Steps=lists:foldl(fun(N,A)->yonder_expansion:evolve(binary_to_term(term_to_binary(A)),N) end,F,lists:seq(1100,51000,100)),
    [A]=yonder_item:contents(Once),[B]=yonder_item:contents(Steps),
    ?assertEqual(yonder_item:damage(A),yonder_item:damage(B)),
    {_,AD}=maps:get(decay_state,A),{_,BD}=maps:get(decay_state,B),?assert(abs(AD-BD)<0.000001),
    ?assertEqual(Once,yonder_expansion:evolve(Once,51000)).

nonflammable_items_heat_without_burning_test()->
    lists:foreach(fun(T)->
        F=fire(furnace,item(T),1600.0,600000),
        {ok,Done}=yonder_item:settle(F,61000),[Out]=yonder_item:contents(Done),
        ?assertEqual(T,maps:get(type,Out)),?assertEqual(0,yonder_item:damage(Out)),
        ?assertEqual(1600.0,yonder_metal:temperature(Out,61000))
    end,[rock,metal,silver_coin,gold_coin,copper_coin,ink_bottle,water,ink]).

flammable_materials_test()->
    lists:foreach(fun(T)->
        F=fire(furnace,item(T),1600.0,600000),
        {ok,Done}=yonder_item:settle(F,61000),?assertEqual([],yonder_item:contents(Done))
    end,[plank,fibre,thread,rope,garment_cloth,clothing_head,padded_torso,leather_left_hand,leather_sheet,bookcase,fountain_pen]).

no_direct_document_destruction_test()->
    I=item(trade_contract),P=(yonder_player:new(<<"Reader">>))#{id=>1,inventory=>[I]},
    ?assertNot(lists:keymember(1146,1,yonder_document_actions:actions(#{},P,{inv,10}))),
    ?assertEqual(none,yonder_document_actions:context_request(#{},P,1146,{inv,10})),
    ?assertEqual({error,<<"Burn documents in a campfire, furnace or oven">>},yonder_document_actions:plan(#{},P,7,10,0,<<>>,#{},1000)).
