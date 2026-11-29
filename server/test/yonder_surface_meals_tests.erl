-module(yonder_surface_meals_tests).
-include_lib("eunit/include/eunit.hrl").
now_ms()->erlang:system_time(millisecond).
i(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,80.0).
p()->(yonder_player:new(<<"table-diner">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),
    condition=>(yonder_condition:new())#{hunger=>80.0,thirst=>80.0}}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
table(C)->(at(i(2,table)))#{surface_items=>#{1=>C}}.
w(I)->#{width=>32,height=>32,items=>#{maps:get(id,I)=>I}}.
t(I,C)->{surface_item,maps:get(id,I),1,maps:get(id,C)}.
start(I,C,P,A,Now)->yonder_surface:consume_start(w(I),P,A,t(I,C),Now).
step(I,P,Cons,Dt,Now)->yonder_surface:consume_step(w(I),P,Cons,Dt,Now).
root(Plan)->[I]=[I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=maps:get(id,i(2,table))],I.
close(A,B)->?assert(abs(A-B)<1.0e-7).

thirteen_foods_fit_and_offer_eat_test()->
    Now=now_ms(),[begin Food=i(3,T),I=at(i(2,trestle_table)),P=(p())#{inventory=>[Food],selected=>0},
        {ok,Placed}=yonder_surface:plan(w(I),P,1940,{item,maps:get(id,I)},Now,fun()->999 end,success),
        Parent=root(Placed),[C]=yonder_surface:items(Parent),[{Slot,_}]=maps:to_list(maps:get(surface_items,Parent)),
        Target={surface_item,maps:get(id,Parent),Slot,maps:get(id,C)},
        ?assert(lists:keymember(1945,1,yonder_surface:actions(w(Parent),p(),Target))),
        ?assertEqual(2,length(yonder_expansion:render(Parent,Now)))
    end||T<-[blackberry,bread,cooked_meat,stew,cooked_fish,cooked_shellfish,cooked_mushroom,
        berry_nut_ration,date_nut_ration,mushroom_salad,vegetable_salad,herbed_fish,travel_ration]].

bite_matches_existing_nutrition_and_preserves_food_identity_test()->
    Now=now_ms(),C=(i(3,stew))#{damage=>15},I=table(C),P=p(),
    {ok,stew,Cons,Ms}=start(I,C,P,1945,Now),?assert(Ms>1000),
    {ok,Plan,Next}=step(I,P,Cons,1.0,Now),[Food]=yonder_surface:items(root(Plan)),
    {ok,Ref,_}=yonder_condition:consume_plan(maps:get(condition,P),stew,yonder_item:weight(C),yonder_craft:effective_ql(C)),
    Used=yonder_item:weight(C)-yonder_item:weight(Food),
    {Expected,Consumed}=yonder_condition:sip(maps:get(condition,P),Ref#{mass_rate=>Used},1.0),
    [close(maps:get(K,Expected),maps:get(K,maps:get(condition,maps:get(player,Plan))))||K<-[hunger,thirst,malnutrition,nutrition_reserve]],
    close(maps:get(mass_left,Consumed),yonder_item:weight(Food)),close(maps:get(mass_left,Next),yonder_item:weight(Food)),
    ?assertEqual(maps:get(id,C),maps:get(id,Food)),?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))),
    ?assertEqual([],maps:get(messages,Plan)).

last_bite_deletes_food_without_spilling_replacement_test()->
    Now=now_ms(),Food=i(3,blackberry),I=table(Food),P=p(),
    {ok,blackberry,Cons,_}=start(I,Food,P,1945,Now),{ok,Plan,Next}=step(I,P,Cons,1000.0,Now),
    ?assertEqual([],yonder_surface:items(root(Plan))),?assertEqual(0.0,maps:get(mass_left,Next)),
    ?assertEqual(1,length(maps:get(ground,Plan))),?assertEqual(1,length(maps:get(events,Plan))),
    Actor=maps:get(entity_id,P),Rows=rows(I,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    ?assert(lists:member({delete,maps:get(id,Food)},Writes)),
    ?assertNot(lists:any(fun({put,R})->maps:get(id,R)=:=maps:get(id,Food);(_)->false end,Writes)).

finite_water_uses_exact_stack_and_keeps_empty_cup_test()->
    Now=now_ms(),Water=(i(4,water))#{quality=>20.0,weight=>0.05},Other=(i(5,water))#{quality=>100.0,weight=>0.01},
    Cup=(i(3,wooden_cup))#{contents=>[Water,Other]},I=table(Cup),P=p(),
    {ok,water,Cons,_}=start(I,Cup,P,1946,Now),{ok,Plan,Next}=step(I,P,Cons,100.0,Now),
    [KeptCup]=yonder_surface:items(root(Plan)),?assertEqual(maps:get(id,Cup),maps:get(id,KeptCup)),
    ?assertEqual([Other],yonder_item:contents(KeptCup)),?assertEqual(0.0,maps:get(mass_left,Next)),
    After=maps:get(player,Plan),{ok,water,Cons2,_}=start(root(Plan),KeptCup,After,1946,Now),
    {ok,Drained,_}=step(root(Plan),After,Cons2,100.0,Now),[Empty]=yonder_surface:items(root(Drained)),
    ?assertEqual([],yonder_item:contents(Empty)),?assertEqual(maps:get(id,Cup),maps:get(id,Empty)),
    ?assertMatch({error,_},start(root(Drained),Empty,maps:get(player,Drained),1946,Now)).

tiny_water_source_is_exhausted_without_losing_other_rows_test()->
    Now=now_ms(),Water=(i(4,water))#{weight=>0.000001},Other=(i(5,water))#{weight=>0.000003},
    Cup=(i(3,wooden_cup))#{contents=>[Water,Other]},I=table(Cup),P=p(),
    {ok,water,Cons,_}=start(I,Cup,P,1946,Now),{ok,Plan,Next}=step(I,P,Cons,1.0,Now),
    [Kept]=yonder_surface:items(root(Plan)),?assertEqual([Other],yonder_item:contents(Kept)),
    ?assertEqual(0.0,maps:get(mass_left,Next)),
    close(0.000001*maps:get(hydration_per_kg,Cons),80.0-maps:get(thirst,maps:get(condition,maps:get(player,Plan)))).

partial_drink_conserves_water_and_hydration_test()->
    Now=now_ms(),{ok,Cup}=yonder_water:fill(i(3,wooden_cup),fun()->maps:get(id,i(4,water)) end,Now),
    I=table(Cup),P=p(),{ok,water,Cons,_}=start(I,Cup,P,1946,Now),{ok,Plan,Next}=step(I,P,Cons,1.0,Now),
    [Remaining]=yonder_surface:items(root(Plan)),Used=yonder_water:volume(Cup)-yonder_water:volume(Remaining),
    close(Used,maps:get(mass_left,Cons)-maps:get(mass_left,Next)),?assert(Used>0),
    NewCondition=maps:get(condition,maps:get(player,Plan)),
    close(Used*maps:get(hydration_per_kg,Cons),80.0-maps:get(thirst,NewCondition)).

fullness_missing_floor_reach_and_keys_revalidated_test()->
    Now=now_ms(),Food=i(3,bread),I=table(Food),P=p(),
    ?assertMatch({error,<<"You're not hungry">>},start(I,Food,P#{condition=>(maps:get(condition,P))#{hunger=>0.0}},1945,Now)),
    {ok,bread,Cons,_}=start(I,Food,P,1945,Now),
    ?assertMatch({error,_},step(I,P#{x=>20.0},Cons,1.0,Now)),
    ?assertMatch({error,_},step(I#{mine_cell=>5},P,Cons,1.0,Now)),
    ?assertMatch({error,_},step(I#{surface_items=>#{}},P,Cons,1.0,Now)),
    ?assertMatch({error,_},step(I#{surface_items=>#{1=>i(9,bread)}},P,Cons,1.0,Now)),
    ?assertMatch({error,_},step(I#{fitted_lock=>(i(8,lock))#{lock_id=>8}},P,Cons,1.0,Now)).

shared_serving_changes_cancel_instead_of_restoring_old_mass_test()->
    Now=now_ms(),Food=i(3,bread),I=table(Food),P=p(),{ok,bread,Cons,_}=start(I,Food,P,1945,Now),
    {ok,First,Next}=step(I,P,Cons,1.0,Now),
    ?assertMatch({error,<<"That serving has changed">>},step(root(First),P,Cons,1.0,Now)),
    ?assertMatch({ok,_,_},step(root(First),maps:get(player,First),Next,1.0,Now)),
    OneUnitGone=I#{surface_items=>#{1=>Food#{weight=>yonder_item:weight(Food)-0.000001}}},
    ?assertMatch({error,<<"That serving has changed">>},step(OneUnitGone,P,Cons,1.0,Now)).

freshness_is_settled_and_never_refreshed_test()->
    Now=now_ms(),Food=(i(3,bread))#{damage=>20,decay_state=>{20,20.4},last_decay_ms=>Now-10000},I=table(Food),P=p(),
    {ok,bread,Cons,_}=start(I,Food,P,1945,Now),{ok,Plan,_}=step(I,P,Cons,1.0,Now),[Kept]=yonder_surface:items(root(Plan)),
    ?assert(yonder_item:damage(Kept)>=20),{_,Age}=maps:get(decay_state,Kept),?assert(Age>=20.4),
    ?assertMatch({error,_},step(I#{surface_items=>#{1=>Food#{damage=>100}}},P,Cons,1.0,Now)),
    Cup=(i(3,wooden_cup))#{ink_ul=>250000,ink_ql=>100.0},?assertMatch({error,_},start(table(Cup),Cup,P,1946,Now)).

one_parent_transaction_rejects_stale_consumption_test()->
    Now=now_ms(),Food=i(3,bread),I=table(Food),P=p(),Actor=maps:get(entity_id,P),
    Rows=rows(I,null,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))}),
    {ok,bread,Cons,_}=start(I,Food,P,1945,Now),{ok,Plan,_}=step(I,P,Cons,1.0,Now),
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows),
    ?assertEqual(3,length(Locks)),?assertEqual(3,length(Writes)),
    Changed=lists:foldl(fun({put,R},Acc)->Acc#{maps:get(id,R)=>R#{revision=>maps:get(revision,R)+1}} end,Rows,Writes),
    ?assertMatch({error,_},request(Plan,Changed)).
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
rows(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"meal">>,crypto:hash(sha256,<<"meal">>),Plan,Rows,#{}).
