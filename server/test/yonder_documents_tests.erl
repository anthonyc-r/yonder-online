-module(yonder_documents_tests).
-include_lib("eunit/include/eunit.hrl").
page_boundaries_test()->
    P=yonder_documents:blank(1),{Full,2000}=yonder_documents:append(P,binary:copy(<<"x">>,2000),10,10),
    ?assertThrow(_,yonder_documents:append(Full,<<"x">>,10,10)),
    {N,1}=yonder_documents:append(P,<<101,204,129>>,10,10),?assertEqual(<<195,169>>,maps:get(text,N)),
    ?assertThrow(_,yonder_documents:normalize(<<255>>)),?assertThrow(_,yonder_documents:normalize(<<0>>)),
    {E,1}=yonder_documents:append(P,<<"e">>,10,10),
    ?assertThrow(_,yonder_documents:append(E,<<204,129>>,10,10)).
legibility_test()->
    {P,_}=yonder_documents:append(yonder_documents:blank(1),binary:copy(<<"a">>,200),10,10),
    {Text,<<>>}=yonder_documents:read(P,200,0,99),?assertEqual(maps:get(text,P),Text),
    {Masked,_}=yonder_documents:read(P,20000,0,99),?assertNotEqual(Text,Masked),
    ?assertEqual({Masked,<<>>},yonder_documents:read(P,20000,0,99)),
    {Manuscript,_}=yonder_documents:append(yonder_documents:blank(2),binary:copy(<<"a">>,2000),50,50),
    ?assertEqual({maps:get(text,Manuscript),<<>>},yonder_documents:read(Manuscript,200000,0,99)),
    ?assertNotEqual({Text,<<>>},yonder_documents:read(P,200,50,99)).
limits_test()->
    Expected=[{1,1,0,20,10},{10,10,0,40,20},{20,50,0,80,40},{40,100,1,160,50},{50,1000,10,1000,70},{100,10000,1000,10000,100}],
    lists:foreach(fun({Q,S,G,W,M})->L=yonder_documents:limits(Q),?assertEqual(S,maps:get(silver,L)),?assertEqual(G,maps:get(gold,L)),?assertEqual(float(W),float(maps:get(weight,L))),?assertEqual(float(M),float(maps:get(quality,L))) end,Expected),
    ?assertEqual(257,maps:get(gold,yonder_documents:limits(75))),
    ?assertMatch(#{kind:=coins},yonder_documents:terms(10,#{kind=>coins,silver=>5,copper=>500})),
    ?assertThrow(_,yonder_documents:terms(10,#{kind=>coins,silver=>6,copper=>500})),
    ?assertThrow(_,yonder_documents:terms(20,#{kind=>coins,gold=>1})),
    ?assertThrow(_,yonder_documents:terms(10,#{kind=>coins,silver=>1.5})).
forgery_test()->
    ?assert(abs(yonder_documents:forge_chance(50,10)-0.5)<1.0e-10),
    ?assert(abs(yonder_documents:forge_chance(100,100)-0.05)<1.0e-10),
    P=yonder_documents:contract(yonder_documents:blank(1),42,<<"Alder">>,1,#{kind=>coins,silver=>1}),
    ?assertEqual({maps:get(text,P),<<>>},yonder_documents:read(P,200,0,7)),
    Bad=yonder_documents:forge(P,2,50,1.0,0),
    ?assertEqual({maps:get(text,P),<<>>},yonder_documents:read(Bad,200,0,7)),
    {_,Clue}=yonder_documents:read(Bad,200,0,42),?assert(byte_size(Clue)>0),
    Good=yonder_documents:forge(P,3,100,0.0,0),?assertEqual({maps:get(text,P),<<>>},yonder_documents:read(Good,200,0,42)),
    ?assertEqual(5,yonder_civic:penalty(forgery)).
finite_ink_test()->
    Bottle=#{type=>ink_bottle,quality=>50,ink_ul=>100000,ink_ql=>50},
    Pen=#{type=>fountain_pen,quality=>50,ink_ul=>1000,ink_ql=>10},
    {B,N}=yonder_documents:refill(Bottle,Pen),?assertEqual(99000,maps:get(ink_ul,B)),?assertEqual(30.0,maps:get(ink_ql,N)),
    ?assertEqual(0,maps:get(ink_ul,yonder_documents:spend(N,2000))),?assertThrow(_,yonder_documents:spend(N,2001)),
    ?assertThrow(_,yonder_documents:refill(B,N)).
training_partition_test()->
    P=yonder_player:new(<<"scribe">>),A=yonder_documents:train(P,2000),
    B=lists:foldl(fun(_,V)->yonder_documents:train(V,1) end,P,lists:seq(1,2000)),
    ?assert(abs(maps:get(writing,maps:get(skills,A))-maps:get(writing,maps:get(skills,B)))<1.0e-9).
quality_decay_epoch_test()->
    Key={yonder_decay,quality_epoch},Old=persistent_term:get(Key,undefined),
    try persistent_term:put(Key,2000),
        Low=#{quality=>1.0,damage=>0,last_decay_ms=>1000},High=Low#{quality=>100.0},
        Before=yonder_decay:age(Low,2000,100000,[]),
        persistent_term:put(Key,infinity),Legacy=yonder_decay:age(Low,2000,100000,[]),
        ?assertEqual(Before,Legacy),persistent_term:put(Key,2000),
        L=yonder_decay:age(Low,20000,100000,[]),H=yonder_decay:age(High,20000,100000,[]),?assert(maps:get(damage,L)>maps:get(damage,H)),
        Split=yonder_decay:age(yonder_decay:age(Low,2000,100000,[]),20000,100000,[]),?assertEqual(maps:get(damage,L),maps:get(damage,Split))
    after case Old of undefined->persistent_term:erase(Key);_->persistent_term:put(Key,Old) end end.
large_document_wire_test()->
    Wire=yonder_proto:encode_client({document,1,12,13,binary:copy(<<240,159,152,128>>,2000)}),
    ?assertMatch({ok,[{command,_,_,{document,1,12,13,_}}],<<>>},yonder_proto:decode_frames(Wire)).

unicode_byte_boundary_test()->
    Four = <<240,159,152,128>>,Full=binary:copy(Four,2000),
    ?assertEqual(8000,byte_size(yonder_documents:normalize(Full))),
    ?assertThrow(_,yonder_documents:normalize(binary:copy(Four,2001))),
    ?assertThrow(_,yonder_documents:normalize(binary:copy(<<"a">>,8193))),
    ?assertThrow(_,yonder_documents:normalize(<<240,159>>)).
copper_and_interpolation_test()->
    lists:foreach(fun({Q,C})->?assertEqual(C,maps:get(copper,yonder_documents:limits(Q))) end,
        [{1,100},{10,1000},{20,5000},{40,10000},{50,100000},{100,1000000}]),
    ?assertEqual(30,maps:get(silver,yonder_documents:limits(15))),
    ?assertEqual(3250,maps:get(silver,yonder_documents:limits(75))),
    ?assertThrow(_,yonder_documents:terms(50,#{kind=>coins,copper=>100000,silver=>1})),
    ?assertThrow(_,yonder_documents:terms(50,#{kind=>item,type=>rock,material=>stone,quality=>71,weight=>1})),
    ?assertThrow(_,yonder_documents:terms(50,#{kind=>item,type=>rock,material=>stone,quality=>70,weight=>1001})).
coin_combine_test()->
    A=(yonder_item:new(1,gold_coin,50.0,0.02))#{coins=>2},B=A#{id=>2,coins=>3,weight=>0.03},
    {ok,C}=yonder_item:combine(A,B),?assertEqual(5,yonder_documents:coin_count(C)),?assertEqual(0.05,yonder_item:weight(C)),
    ?assertNot(yonder_item:can_combine(A,B#{type=>silver_coin})),
    lists:foreach(fun(T)->?assertEqual(0,yonder_item:decay_ms(T)) end,[copper_coin,silver_coin,gold_coin]).
trade_projection_test()->
    Note=yonder_item:new(101,paper,50.0),Coins=(yonder_item:new(102,gold_coin,50.0,0.1))#{coins=>10},
    A=(yonder_player:new(<<"A">>))#{id=>1,inventory=>[Note]},B=(yonder_player:new(<<"B">>))#{id=>2,inventory=>[Coins]},
    T=#{sides=>#{1=>#{offer=>[{101,Note,0}]},2=>#{offer=>[{102,Coins,3}]}}},
    {AN,BN}=yonder_trade:exchange(A,B,T,fun()->103 end),
    ?assertEqual(none,yonder_player:item_by_id(AN,101)),?assertMatch({ok,_},yonder_player:item_by_id(BN,101)),
    ?assertEqual(3,lists:sum([yonder_documents:coin_count(I)||I<-maps:get(inventory,AN)])),
    ?assertEqual(7,lists:sum([yonder_documents:coin_count(I)||I<-maps:get(inventory,BN)])),
    ?assertError(_,yonder_trade:exchange(A#{inventory=>[Note#{damage=>1}]},B,T,fun()->103 end)),
    Gift=T#{sides=>#{1=>#{offer=>[{101,Note,0}]},2=>#{offer=>[]}}},
    {_,Recipient}=yonder_trade:exchange(A,B,Gift,fun()->103 end),?assertEqual(2,length(maps:get(inventory,Recipient))),
    ?assert(yonder_trade:valid_budget(T)).
reserved_contents_test()->
    ets:new(yonder_trade,[named_table,set]),
    try
        Child=yonder_item:new(4,book,50.0),Box=(yonder_item:new(3,bookcase,50.0))#{contents=>[Child]},
        P=(yonder_player:new(<<"Trader">>))#{id=>1,inventory=>[Box]},
        T=#{sides=>#{1=>#{offer=>[{3,Box,0}]}}},ets:insert(yonder_trade,{1,#{trade=>T}}),
        ?assert(yonder_trade:guard(#{before=>P,player=>P})),
        ?assertNot(yonder_trade:guard(#{before=>P,player=>P#{inventory=>[Box#{contents=>[]}]}})),
        ?assertNot(yonder_trade:guard(#{before=>P,player=>P#{inventory=>[]}})),
        ?assert(yonder_trade:guard(#{before=>P,player=>P#{inventory=>[Box#{last_decay_ms=>10}]}}))
    after ets:delete(yonder_trade) end.
ink_decay_test()->
    Key={yonder_decay,quality_epoch},Old=persistent_term:get(Key,undefined),
    try persistent_term:put(Key,1),
        I=#{ink_ul=>1000,ink_ql=>50.0,ink_last_decay_ms=>1},
        Mid=yonder_documents:age_ink(I,604800001,[]),?assert(yonder_documents:ink_quality(Mid)<50),
        End=yonder_documents:age_ink(Mid,1209600001,[]),?assertEqual(0,maps:get(ink_ul,End))
    after case Old of undefined->persistent_term:erase(Key);_->persistent_term:put(Key,Old) end end.
bookcase_spill_test()->
    Page=yonder_item:new(2,paper,50.0),Bookcase=(yonder_item:new(1,bookcase,50.0))#{contents=>[Page],tile_x=>3,tile_y=>4},
    ?assert(yonder_item:is_container(Bookcase)),?assertNot(yonder_item:is_container(book)),
    [Spilled]=yonder_expansion:spill_contents(Bookcase),?assertEqual(2,maps:get(id,Spilled)),?assertEqual(3,maps:get(tile_x,Spilled)).

binding_bounds_test()->
    P=(yonder_player:new(<<"Binder">>))#{id=>1},
    TooMany=iolist_to_binary(lists:join(<<",">>,[integer_to_binary(N)||N<-lists:seq(1,101)])),
    ?assertEqual({error,<<"Choose 2–100 distinct pages">>},yonder_document_actions:plan(#{},P,5,0,0,TooMany,#{},1)),
    ?assertEqual({error,<<"Choose 2–100 distinct pages">>},yonder_document_actions:plan(#{},P,5,0,0,<<"2,2">>,#{},1)).
trade_floor_and_death_test()->
    A=#{id=>1,x=>10.5,y=>10.5,z=>8.0},B=A#{id=>2},
    ?assert(yonder_trade:near(A,B)),?assertNot(yonder_trade:near(A,B#{z=>12.0})),
    ?assertNot(yonder_trade:near(A,B#{awaiting_respawn=>true})),?assertNot(yonder_trade:near(A,B#{mine_cell=>7})).

printing_preserves_bound_page_damage_test()->
    {Page,_}=yonder_documents:append(yonder_documents:blank(2),binary:copy(<<"secret">>,30),50,50),
    Source=(yonder_item:new(2,book,50.0))#{document=>#{pages=>2,characters=>20000,page_damage=>[90,0]}},
    Paper=yonder_item:new(3,paper,100.0),Bottle=(yonder_item:new(4,ink_bottle,100.0))#{ink_ul=>100000,ink_ql=>100.0},
    Press=yonder_item:new(5,printing_press,100.0),P=(yonder_player:new(<<"Printer">>))#{id=>1,inventory=>[Source,Paper,Bottle,Press]},
    {ok,Plan}=yonder_document_actions:plan(#{},P,10,2,5,<<"3">>,Page,1),
    [{documents,[{save,3,0,Copy}]}]=maps:get(civic,Plan),
    {Permitted,_}=yonder_documents:read(Page,20000,90,0),
    ?assertNotEqual(maps:get(text,Page),Permitted),?assertEqual(Permitted,maps:get(text,Copy)).
