-module(yonder_starter_tests).
-include_lib("eunit/include/eunit.hrl").

candidate() ->
    P=yonder_player:new(<<"newcomer">>,{10.0,10.0}),
    E=#{id=>yonder_identity:entity(player,1),kind=>player,owner_epoch=>1,
        container_id=>null,payload_version=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0},
    yonder_starter:attach(P,E,fun()->yonder_identity:entity(item,erlang:unique_integer([positive])) end).

kit_and_atomic_rows_test() ->
    E=candidate(),Items=maps:get(initial_items,E),
    ?assertEqual([metal_axe,metal_pickaxe,metal_shovel,candle,candle,candle,fire_drill,crafting_knife,compass,rope,book],
        [maps:get(type,I)||I<-Items]),
    ?assert(lists:all(fun(I)->maps:get(quality,I)=:=case maps:get(type,I) of book->100.0;_->10.0 end
        andalso yonder_item:damage(I)=:=0 end,Items)),
    [P|Rows]=yonder_starter:rows(E),?assertEqual(11,length(Rows)),
    ?assertNot(maps:is_key(initial_items,P)),
    ?assert(lists:all(fun(R)->maps:get(container_id,R)=:=maps:get(id,P) andalso maps:get(kind,R)=:=item end,Rows)),
    #{inventory_order:=Ids}=binary_to_term(maps:get(payload,P),[safe]),
    ?assertEqual(Ids,[maps:get(id,I)||I<-Items]),
    ?assertEqual(11,length(lists:usort(Ids))),
    [Rope]=[I||I<-Items,maps:get(type,I)=:=rope],?assertEqual(1.0,maps:get(weight,Rope)),
    ?assert(yonder_pg:valid_request({create_player_identity,<<"world">>,1,<<"newcomer">>,E})),
    ?assertEqual(370,yonder:item_type_id(compass)),
    ?assertEqual(compass,yonder:item_type_from_id(370)),
    %% A blank reconstruction remains blank; only explicit lifecycle plans grant gear.
    ?assertEqual([],maps:get(inventory,yonder_player:new(<<"existing">>))).

starter_candles_keep_three_days_of_finite_fuel_test()->
    E=candidate(),Items=maps:get(initial_items,E),
    Candles=[I||I<-Items,maps:get(type,I)=:=candle],
    ?assertEqual(3,length(Candles)),
    [Drill]=[I||I<-Items,maps:get(type,I)=:=fire_drill],
    Now=erlang:system_time(millisecond),
    lists:foreach(fun(Candle)->
        Id=maps:get(id,Candle),
        %% Verify the persisted kit, then light it through the ordinary action.
        [Row]=[R||R<-yonder_starter:rows(E),maps:get(id,R)=:=Id],
        #{item:=Saved}=binary_to_term(maps:get(payload,Row),[safe]),
        ?assertEqual(3*86400000,maps:get(fuel_ms,Saved)),
        ?assertNot(maps:get(lit,Saved)),
        P=(yonder_player:new(<<"newcomer">>))#{id=>1,inventory=>[Drill,Saved#{id=>Id}],selected=>0},
        W=#{width=>32,height=>32,items=>#{}},
        {ok,Plan}=yonder_expansion:plan(W,P,403,{inv,Id},Now,
            fun()->error(unexpected_allocation) end,success),
        {ok,Lit}=yonder_player:item_by_id(maps:get(player,Plan),Id),
        {ok,AfterTwoDays}=yonder_item:settle(Lit,Now+2*86400000),
        ?assert(maps:get(lit,AfterTwoDays)),
        ?assertEqual(86400000,maps:get(fuel_ms,AfterTwoDays)),
        {ok,BurnedOut}=yonder_item:settle(AfterTwoDays,Now+3*86400000),
        ?assertNot(maps:get(lit,BurnedOut)),
        ?assertEqual(0,maps:get(fuel_ms,BurnedOut))
    end,Candles).

starter_book_is_readable_and_uses_private_document_rows_test()->
    E=candidate(),[Book]=[I||I<-maps:get(initial_items,E),maps:get(type,I)=:=book],Id=maps:get(id,Book),
    [{save,Id,0,Page}]=yonder_starter:documents(E),Text=maps:get(text,Page),
    ?assert(byte_size(Text)=<2000),
    ?assertEqual({Text,<<>>},yonder_documents:read(Page,byte_size(Text),0.0,1)),
    ?assertEqual(byte_size(Text),maps:get(characters,maps:get(document,Book))),
    ?assertNot(maps:is_key(text,Book)),?assertNot(maps:is_key(text,maps:get(document,Book))),
    [?assertNotEqual(nomatch,binary:match(Text,Need))||Need<-[<<"activate">>,<<"right-click">>,<<"Forage">>,
        <<"Open mine">>,<<"iron">>,<<"Eat">>,<<"Drink">>,<<"Press R">>,<<"Press X to auto-walk">>,<<"Mind">>,
        <<"construct buildings">>,<<"activate a mallet or metal hammer">>,<<"choose Plan">>]],
    P=(yonder_player:new(<<"reader">>))#{id=>1,inventory=>[Book]},
    ?assert(lists:keymember(1120,1,yonder_document_actions:actions(#{},P,{inv,Id}))),
    ?assertMatch({document_view,Id,1,1,_,100.0,0,Text,<<>>},
        yonder_document_actions:view(#{},P,Id,1,Page,0)).

guide_opens_only_for_the_initial_character_login_test() ->
    E=candidate(),Items=maps:get(initial_items,E),
    {ok,Life}=yonder_checkpoints:restore(1,E#{revision=>1},none),
    [Book]=[I||I<-Items,maps:get(type,I)=:=book],Id=maps:get(id,Book),
    ?assertEqual(Id,maps:get(starter_guide,Life)),
    P=maps:merge(yonder_player:new(<<"newcomer">>),maps:remove(version,Life)),
    Joined=P#{entity_id=>maps:get(id,E),inventory=>Items},
    {After,[View]}=yonder_starter:first_login(Joined),
    ?assertMatch({document_view,Id,1,1,_,100.0,2,_,<<>>},View),
    ?assertEqual(0,maps:get(starter_guide,After)),
    ?assertEqual({After,[]},yonder_starter:first_login(After)),
    Checkpoint=#{generation=>1,owner_epoch=>1,entity_revision=>1,
        payload=>yonder_checkpoints:payload(After)},
    {ok,Restored}=yonder_checkpoints:restore(1,E#{revision=>1},Checkpoint),
    Rejoined=maps:merge(Joined,maps:remove(version,Restored)),
    ?assertEqual({Rejoined,[]},yonder_starter:first_login(Rejoined)),
    Legacy=maps:remove(starter_guide,Joined),
    ?assertEqual({Legacy,[]},yonder_starter:first_login(Legacy)),
    ?assertMatch({#{starter_guide:=0},[]},yonder_starter:first_login(Joined#{inventory=>[]})).

invalid_inventory_references_test() ->
    E=candidate(),[I|Rest]=maps:get(initial_items,E),
    ?assertNot(yonder_starter:valid(maps:remove(initial_items,E))),
    ?assertNot(yonder_starter:valid(E#{initial_items=>[I,I|Rest]})),
    ?assertNot(yonder_starter:valid(E#{initial_items=>Rest})).

compass_directions_and_movement_test() ->
    I=yonder_item:new(1,compass,10.0),P=yonder_player:new(<<"navigator">>),
    Names=[<<"north">>,<<"northeast">>,<<"east">>,<<"southeast">>,<<"south">>,<<"southwest">>,<<"west">>,<<"northwest">>],
    lists:foreach(fun(N)->
        D=lists:nth(1+((N rem 8)+8) rem 8,Names),
        ?assertEqual(<<"\nThe compass needle settles. You are facing ",D/binary,".">>,
            yonder_compass:describe(I,P#{yaw=>N*math:pi()/4}))
    end,lists:seq(-16,16)),
    ?assertEqual(<<"\nStand still to let the compass needle settle.">>,yonder_compass:describe(I,P#{moving=>true})),
    ?assertEqual(<<"\nStand still to let the compass needle settle.">>,yonder_compass:describe(I,P#{locomotion=>#{mode=>falling}})),
    ?assertEqual(<<>>,yonder_compass:describe(I#{type=>rock},P)),
    Examine=yonder_context:examine(#{},P#{inventory=>[I],yaw=>math:pi()/2},{inv,1}),
    ?assertNotEqual(nomatch,binary:match(Examine,<<"facing east.">>)).
