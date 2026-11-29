-module(yonder_sundial_tests).
-include_lib("eunit/include/eunit.hrl").

i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
p()->(yonder_player:new(<<"reader">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),
    inventory=>[],selected=>none,locomotion=>#{z=>0.0}}.
w(Hour,Is)->C=yonder_climate:set_hour(yonder_climate:set_weather(yonder_climate:new(32,32),clear),Hour),
    #{width=>32,height=>32,corners=>maps:from_list([{{X,Y},{0,dirt,0}}||X<-[10,11],Y<-[10,11]]),climate=>C,items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
        items_by_chunk=>#{{0,0}=>maps:from_list([{maps:get(id,I),true}||I<-Is])}}.
read(W,P,T)->{ok,S}=yonder_sundial:start(W,P,T),
    yonder_sundial:plan(W,P,T,S,erlang:system_time(millisecond)).

climate_offsets_set_the_reading_without_item_changes_test()->
    I=at(i(2,sundial)),Id=maps:get(id,I),P=p(),
    lists:foreach(fun({H,Text})->W=w(H,[I]),{ok,Plan}=read(W,P,{item,Id}),
        ?assertEqual([{log,Text}],maps:get(messages,Plan)),
        ?assertEqual([],maps:get(ground,Plan)),?assertEqual([],maps:get(expected_ground,Plan)),
        ?assertEqual([{Id,I}],maps:get(read_ground,Plan)),
        ?assertEqual(maps:get(inventory,P),maps:get(inventory,maps:get(player,Plan)))
    end,[{9.1,<<"The sundial's shadow suggests about 09:00.">>},
        {12.0,<<"The sundial's shadow suggests about 12:00.">>},
        {16.7,<<"The sundial's shadow suggests about 17:00.">>}]).

time_and_weather_are_rechecked_at_completion_test()->
    I=at(i(2,sundial)),Id=maps:get(id,I),T={item,Id},P=p(),W=w(10,[I]),
    {ok,S}=yonder_sundial:start(W,P,T),Now=erlang:system_time(millisecond),
    W2=W#{climate=>yonder_climate:set_hour(maps:get(climate,W),15.1)},
    {ok,Plan}=yonder_sundial:plan(W2,P,T,S,Now),
    ?assertEqual(<<"The sundial's shadow suggests about 15:00.">>,maps:get(text,Plan)),
    Night=W#{climate=>yonder_climate:set_hour(maps:get(climate,W),23)},
    ?assertMatch({error,_},yonder_sundial:plan(Night,P,T,S,Now)),
    Storm=W#{climate=>yonder_climate:set_weather(maps:get(climate,W),fog,255)},
    ?assertMatch({error,_},yonder_sundial:plan(Storm,P,T,S,Now)).

darkness_and_obscuring_weather_do_not_report_time_test()->
    I=at(i(2,sundial)),T={item,maps:get(id,I)},P=p(),
    [?assertMatch({error,_},yonder_sundial:start(w(H,[I]),P,T))||H<-[0,5.9,18.1,23]],
    W=w(12,[I]),
    [?assertMatch({error,_},yonder_sundial:start(W#{climate=>yonder_climate:set_weather(maps:get(climate,W),K,255)},P,T))
        ||K<-[rain,snow,fog]],
    ?assertMatch({ok,_},yonder_sundial:start(W#{climate=>yonder_climate:set_weather(maps:get(climate,W),wind,255)},P,T)),
    ?assertEqual([{1951,<<"Read sundial">>}],yonder_sundial:actions(w(0,[I]),P,T)).

roof_checks_use_the_dials_tile_and_chunk_test()->
    I=at(i(2,sundial)),T={item,maps:get(id,I)},P=p(),
    Roof=#{progress=>10,required=>10,damage=>0},Building=(at(i(3,table)))#{roofs=>#{{10,10}=>Roof}},
    W=w(12,[I,Building]),
    ?assertMatch({error,<<"The roof keeps sunlight off the sundial">>},yonder_sundial:start(W,P,T)),
    lists:foreach(fun(B)->?assertMatch({ok,_},yonder_sundial:start(w(12,[I,B]),P,T)) end,
        [Building#{roofs=>#{{10,10}=>Roof#{progress=>9}}},Building#{roofs=>#{{10,10}=>Roof#{damage=>100}}},
         Building#{roofs=>#{{11,10}=>Roof}},Building#{mine_cell=>4}]),
    %% An unrelated, unindexed building must not trigger a world-wide scan.
    ?assertMatch({ok,_},yonder_sundial:start(W#{items_by_chunk=>#{}},P,T)).

exact_ground_source_access_and_pose_are_required_test()->
    I=at(i(2,sundial)),Id=maps:get(id,I),T={item,Id},P=p(),W=w(12,[I]),
    {ok,S}=yonder_sundial:start(W,P,T),Now=erlang:system_time(millisecond),
    lists:foreach(fun(Bad)->?assertMatch({error,_},yonder_sundial:plan(w(12,[Bad]),P,T,S,Now)) end,
        [I#{ox=>0.6},I#{yaw=>1.0},I#{type=>rock},I#{damage=>100},I#{tile_x=>25},I#{ship_id=>9}]),
    Underground=I#{mine_cell=>7,floor_z=>-10.0},
    ?assertMatch({error,_},yonder_sundial:start(w(12,[Underground]),P#{mine_cell=>7,locomotion=>#{z=>-10.0}},T)),
    ?assertEqual([],yonder_sundial:actions(W,P#{inventory=>[I]},{inv,Id})),
    [?assertMatch({error,_},yonder_sundial:plan(W,BadP,T,S,Now))||BadP<-[P#{pending_death=>true},P#{awaiting_respawn=>true}]],
    Lock=(i(3,lock))#{lock_id=>7},Locked=I#{fitted_lock=>Lock},
    ?assertMatch({error,_},yonder_sundial:start(w(12,[Locked]),P,T)),
    ?assertMatch({ok,_},yonder_sundial:start(w(12,[Locked]),P#{inventory=>[(i(4,key))#{lock_id=>7}]},T)).

read_transaction_locks_the_dial_without_deleting_it_test()->
    I=at(i(2,sundial)),Id=maps:get(id,I),P=p(),Actor=maps:get(entity_id,P),
    {ok,Plan}=read(w(12,[I]),P,{item,Id}),
    Rows=#{Actor=>row(Actor,player,yonder_transfer_pg:player_payload(P)),Id=>row(Id,item,yonder_transfer_pg:item_payload(I))},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows),
    ?assertEqual(lists:sort([Actor,Id]),lists:sort([K||{K,_,_}<-Locks])),
    ?assertEqual([Actor],[K||{put,#{id:=K}}<-Writes]),
    ?assertEqual([], [D||{delete,_}=D<-Writes]),
    Changed=Rows#{Id=>(maps:get(Id,Rows))#{payload=>yonder_transfer_pg:item_payload(I#{ox=>0.6})}},
    ?assertMatch({error,_},request(Plan,Changed)).
row(Id,K,Payload)->#{id=>Id,kind=>K,container_id=>null,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"sundial">>,crypto:hash(sha256,<<"sundial">>),Plan,Rows,#{}).
