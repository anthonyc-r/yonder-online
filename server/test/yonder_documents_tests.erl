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
beginner_note_test()->
    Text = <<"Meet me by the gate">>,
    Paper=yonder_item:new(10,paper,1.0),
    Pen=(yonder_item:new(11,fountain_pen,1.0))#{ink_ul=>2000,ink_ql=>1.0},
    P=(yonder_player:new(<<"Beginner">>))#{id=>1,inventory=>[Pen,Paper],selected=>0},
    ?assertEqual(1.0,maps:get(writing,maps:get(skills,P))),
    {ok,Plan}=yonder_document_actions:plan(#{},P,1,10,11,Text,yonder_documents:blank(10),erlang:system_time(millisecond)),
    [{documents,[{save,10,0,Page}]}]=maps:get(civic,Plan),
    ?assertEqual({Text,<<>>},yonder_documents:read(Page,byte_size(Text),0,99)),
    {Full,50}=yonder_documents:append(yonder_documents:blank(2),binary:copy(<<"a">>,50),1,1),
    ?assertEqual({maps:get(text,Full),<<>>},yonder_documents:read(Full,50,0,99)),
    ?assertEqual(1.0,yonder_documents:requirement(50)),
    ?assert(yonder_documents:requirement(51)>1.0),
    ?assertEqual(5.5,yonder_documents:requirement(125)),
    ?assertEqual(10.0,yonder_documents:requirement(200)),
    ?assertEqual(50.0,yonder_documents:requirement(20000)),
    ?assertNotEqual({maps:get(text,Full),<<>>},yonder_documents:read(Full,50,50,99)),
    {Long,_}=yonder_documents:append(Full,binary:copy(<<"a">>,150),1,1),
    Masked=yonder_documents:read(Long,200,0,99),
    ?assertNotEqual({maps:get(text,Long),<<>>},Masked),
    ?assertEqual(Masked,yonder_documents:read(binary_to_term(term_to_binary(Long)),200,0,99)),
    ?assertNotEqual({Text,<<>>},yonder_documents:read(Page,20000,0,99)).
limits_test()->
    Expected=[{1,1,0,20,10},{10,10,0,40,20},{20,50,0,80,40},{40,100,1,160,50},{50,1000,10,1000,70},{100,10000,1000,10000,100}],
    lists:foreach(fun({Q,S,G,W,M})->L=yonder_documents:limits(Q),?assertEqual(S,maps:get(silver,L)),?assertEqual(G,maps:get(gold,L)),?assertEqual(float(W),float(maps:get(weight,L))),?assertEqual(float(M),float(maps:get(quality,L))) end,Expected),
    ?assertEqual(257,maps:get(gold,yonder_documents:limits(75))),
    ?assertMatch(#{kind:=coins},yonder_documents:terms(10,#{kind=>coins,silver=>5,copper=>500})),
    ?assertThrow(_,yonder_documents:terms(10,#{kind=>coins,silver=>6,copper=>500})),
    ?assertThrow(_,yonder_documents:terms(20,#{kind=>coins,gold=>1})),
    ?assertThrow(_,yonder_documents:terms(10,#{kind=>coins,silver=>1.5})).
contract_limit_errors_test()->
    lists:foreach(fun(Q)->L=yonder_documents:limits(Q),
        Cases=[{#{kind=>coins,gold=>maps:get(gold,L)+1},iolist_to_binary(io_lib:format("~B copper, ~B silver or ~B gold",[maps:get(copper,L),maps:get(silver,L),maps:get(gold,L)]))},
            {#{kind=>item,type=>paper,material=>none,quality=>1,weight=>maps:get(weight,L)+1},iolist_to_binary(io_lib:format("at most ~.3f kg",[float(maps:get(weight,L))]))}],
        lists:foreach(fun({Terms,Limit})->
            Error=try yonder_documents:terms(Q,Terms) of _->error(expected_rejection) catch throw:E->E end,
            ?assertNotEqual(nomatch,binary:match(Error,<<"paper, ink and Lawkeeper">>)),
            ?assertNotEqual(nomatch,binary:match(Error,Limit))
        end,Cases)
    end,[1,50,100]).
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
    Binding=yonder_item:new(10,book_binding,50.0),
    Page=(yonder_item:new(11,paper,50.0))#{document=>#{pages=>1,characters=>5,revision=>1}},
    P=(yonder_player:new(<<"Binder">>))#{id=>1,inventory=>[Binding,Page],selected=>0},
    {ok,Plan}=yonder_document_actions:plan(#{},P,5,10,11,<<>>,#{},1),
    [{documents,[{bind_page,10,11,1}]}]=maps:get(civic,Plan),After=maps:get(player,Plan),
    ?assertEqual(none,yonder_player:item_by_id(After,11)),
    {ok,Bound}=yonder_player:item_by_id(After,10),?assertEqual(1,maps:get(pages,maps:get(document,Bound))),
    ?assertNot(yonder_item:is_container(Bound)),
    {ok,Sealed}=yonder_document_actions:plan(#{},After,18,10,0,<<>>,#{},1),
    ?assertMatch({ok,#{type:=book}},yonder_player:item_by_id(maps:get(player,Sealed),10)),
    Full=Binding#{document=>#{pages=>100,characters=>500,page_damage=>lists:duplicate(100,0)}},
    ?assertEqual({error,<<"A binding holds at most 100 pages">>},yonder_document_actions:plan(#{},P#{inventory=>[Full,Page]},5,10,11,<<>>,#{},1)),
    ?assertMatch({error,_},yonder_document_actions:plan(#{},P#{inventory=>[Binding,Page#{type=>trade_contract}]},5,10,11,<<>>,#{},1)),
    ?assertMatch({error,_},yonder_document_actions:plan(#{},P,18,10,0,<<>>,#{},1)).

context_material_selection_test()->
    Water=yonder_item:new(3,water,100.0,1.0),Can=(yonder_item:new(2,barrel,50.0))#{contents=>[Water]},
    Fibre=yonder_item:new(4,fibre,50.0,1.0),Coal=yonder_item:new(5,charcoal,50.0,1.0),
    P=(yonder_player:new(<<"Maker">>))#{id=>1,inventory=>[Can,Fibre,Coal],open_container=>2,selected_water=>{2,3},selected=>none},
    ?assertEqual({8,3,4},yonder_document_actions:context_request(#{},P,1123,{inv,4})),
    ?assertEqual({9,5,3},yonder_document_actions:context_request(#{},P,1122,{inv,5})),
    Reverse=P#{selected_water=>none,selected=>1},
    ?assertEqual({8,3,4},yonder_document_actions:context_request(#{},Reverse,1123,{contained,3})),
    ?assertEqual(none,yonder_document_actions:context_request(#{},Reverse,1122,{contained,3})),
    ?assertEqual(2,yonder_expansion:group(1122)),?assertEqual(2,yonder_expansion:group(1123)),
    ?assertEqual([],yonder_document_actions:actions(#{},P#{selected_water=>none}, {inv,2})).

handwriting_copy_test()->
    {Text,_}=yonder_documents:append(yonder_documents:blank(2),binary:copy(<<"hidden">>,30),50,50),
    Source=(yonder_item:new(2,paper,50.0))#{damage=>90,document=>#{pages=>1,characters=>180}},
    Blank=yonder_item:new(3,paper,100.0),Pen=(yonder_item:new(4,fountain_pen,100.0))#{ink_ul=>2000,ink_ql=>100.0},
    P=(yonder_player:new(<<"Copier">>))#{id=>1,inventory=>[Source,Blank,Pen],selected=>2},
    {ok,Plan}=yonder_document_actions:plan(#{},P,17,2,3,<<"1">>,Text,1),
    [{documents,[{save,3,0,Copy}]}]=maps:get(civic,Plan),
    {Visible,_}=yonder_documents:read(Text,180,90,0),?assertEqual(Visible,maps:get(text,Copy)),
    {ok,Spent}=yonder_player:item_by_id(maps:get(player,Plan),4),?assertEqual(1820,maps:get(ink_ul,Spent)),
    ?assertMatch({error,_},yonder_document_actions:plan(#{},P,17,2,3,<<"2">>,Text,1)),
    ?assertMatch({error,_},yonder_document_actions:plan(#{},P#{selected=>none},17,2,3,<<"1">>,Text,1)).

trade_floor_and_death_test()->
    A=#{id=>1,x=>10.5,y=>10.5,z=>8.0},B=A#{id=>2},
    ?assert(yonder_trade:near(A,B)),?assertNot(yonder_trade:near(A,B#{z=>12.0})),
    ?assertNot(yonder_trade:near(A,B#{awaiting_respawn=>true})),?assertNot(yonder_trade:near(A,B#{mine_cell=>7})).

printing_preserves_bound_page_damage_test()->
    {Page,_}=yonder_documents:append(yonder_documents:blank(2),binary:copy(<<"secret">>,30),50,50),
    Source=(yonder_item:new(2,book,50.0))#{document=>#{pages=>2,characters=>20000,page_damage=>[90,0]}},
    Paper=yonder_item:new(3,paper,100.0),Bottle=(yonder_item:new(4,ink_bottle,100.0))#{ink_ul=>100000,ink_ql=>100.0},
    Press=yonder_item:new(5,printing_press,100.0),P=(yonder_player:new(<<"Printer">>))#{id=>1,inventory=>[Source,Paper,Bottle,Press],selected=>0},
    {ok,Plan}=yonder_document_actions:plan(#{},P,10,2,5,<<"3">>,Page,1),
    [{documents,[{save,3,0,Copy}]}]=maps:get(civic,Plan),
    {Permitted,_}=yonder_documents:read(Page,20000,90,0),
    ?assertNotEqual(maps:get(text,Page),Permitted),?assertEqual(Permitted,maps:get(text,Copy)).

missing_ink_materials_test()->
    Water=yonder_item:new(3,water,100.0,1.0),Can=(yonder_item:new(2,barrel,50.0))#{contents=>[Water]},
    Coal=yonder_item:new(5,charcoal,50.0,0.1),Bottle=yonder_item:new(6,ink_bottle,50.0),
    P=(yonder_player:new(<<"Maker">>))#{id=>1,inventory=>[Can,Coal,Bottle],open_container=>2,selected_water=>{2,3},selected=>none},
    Now=erlang:system_time(millisecond),
    {error,Dough}=yonder_document_actions:plan(#{},P,9,5,3,<<>>,#{},Now),
    ?assertNotEqual(nomatch,binary:match(Dough,<<"dough">>)),?assertNotEqual(nomatch,binary:match(Dough,<<"0.010 kg">>)),
    LittleCan=Can#{contents=>[Water#{weight=>0.01}]},
    {error,Dry}=yonder_document_actions:plan(#{},P#{inventory=>[LittleCan,Coal,Bottle]},9,5,3,<<>>,#{},Now),
    ?assertNotEqual(nomatch,binary:match(Dry,<<"water">>)),?assertNotEqual(nomatch,binary:match(Dry,<<"0.080 L">>)),
    TinyCoal=Coal#{weight=>0.001},
    {error,Carbon}=yonder_document_actions:plan(#{},P#{inventory=>[Can,TinyCoal,Bottle]},9,5,3,<<>>,#{},Now),
    ?assertNotEqual(nomatch,binary:match(Carbon,<<"charcoal">>)).

failed_material_preparation_keeps_mass_and_damages_inputs_test()->
    Now=4102444800000,
    Make=fun(Id,T,Kg)->(yonder_item:new(Id,T,50.0,Kg))#{last_decay_ms=>Now} end,
    Water=Make(3,water,0.4),SpareWater=Make(8,water,0.6),
    Can=(Make(2,barrel,5.0))#{contents=>[Water,SpareWater],tile_x=>0,tile_y=>0,ox=>0.5,oy=>0.5},
    lists:foreach(fun({Op,Type,Kg,Skill,Where})->
        Main=Make(4,Type,Kg),Spare=Make(9,Type,Kg),Dough=Make(7,dough,0.01),Bottle=Make(6,ink_bottle,0.2),
        P0=yonder_player:new(<<"Maker">>,{0.5,0.5}),
        P=P0#{id=>1,inventory=>[Main,Spare,Dough,Bottle]++case Where of carried->[Can];ground->[] end,
            open_container=>2,selected_water=>{2,3}},
        W=#{width=>32,height=>32,items=>case Where of carried->#{};ground->#{2=>Can} end},
        {Id,Aux}=case Op of 8->{3,4};9->{4,3} end,
        rand:seed(exsplus,{1,2,3}),
        {ok,Plan}=yonder_document_actions:plan(W,P,Op,Id,Aux,<<>>,#{},Now),
        After=maps:get(player,Plan),{ok,Damaged}=yonder_player:item_by_id(After,4),
        ?assertEqual(Kg,yonder_item:weight(Damaged)),?assertEqual(1,yonder_item:damage(Damaged)),
        ?assertEqual({ok,Spare},yonder_player:item_by_id(After,9)),
        {ok,AfterDough}=yonder_player:item_by_id(After,7),?assertEqual(0.01,yonder_item:weight(AfterDough)),
        ?assertEqual(case Op of 8->0;9->1 end,yonder_item:damage(AfterDough)),
        ?assertEqual({ok,Bottle},yonder_player:item_by_id(After,6)),
        NextCan=case Where of
            carried->{ok,C}=yonder_player:item_by_id(After,2),?assertEqual([],maps:get(ground,Plan)),C;
            ground->[{put,C}]=maps:get(ground,Plan),?assertEqual([{2,Can}],maps:get(expected_ground,Plan)),C end,
        ?assertEqual(1.0,yonder_water:volume(NextCan)),?assertEqual(0,yonder_item:damage(NextCan)),
        [Used,Unused]=yonder_item:contents(NextCan),?assertEqual(1,yonder_item:damage(Used)),?assertEqual(SpareWater,Unused),
        ?assertEqual({2,3},maps:get(selected_water,After)),
        ?assert(maps:get(Skill,maps:get(skills,After))>maps:get(Skill,maps:get(skills,P))),
        ?assert(lists:member({log,<<"The attempt failed; the materials were damaged.">>},maps:get(messages,Plan)))
    end,[{Op,Type,Kg,Skill,Where}||{Op,Type,Kg,Skill}<-[{8,fibre,0.1,clothmaking},{9,charcoal,0.01,writing}],Where<-[carried,ground]]).
