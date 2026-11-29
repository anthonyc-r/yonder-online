-module(yonder_table_crafts_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(N,T)->(yonder_item:new(N,T,80.0))#{last_decay_ms=>4102444800000}.
i(N,T,Kg)->(i(N,T))#{weight=>float(Kg)}.
p(Is)->(yonder_player:new(<<"tablecrafter">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
plan(P,A,Roll)->yonder_expansion:plan(w([]),P,A,{inv,2},now_ms(),fun()->999 end,Roll).
made(Plan)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),999),I.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
fixture(A)->
    R=yonder_catalogue:recipe(A),Tool=maps:get(tool,R),Forge=maps:get(forge,R,false),
    Primary=i(2,maps:get(material,R),case Forge of true->5.0;false->maps:get(consume_kg,R) end),
    Input=case Forge of true->yonder_metal:stamp(i(1,Tool,maps:get(consume_kg,R)),1000.0,now_ms());false->i(1,Tool) end,
    Extras=[i(N,T,Kg)||{{T,Kg},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(3,2+length(maps:get(extra,R,[]))))],
    P=p(case Tool of hand->[Primary]++Extras;_->[Input,Primary]++Extras end),
    P#{selected=>case Tool of hand->none;_->0 end,skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))}.

append_only_catalogue_and_all_recipe_mass_test()->
    Types=yonder_table_crafts:types(),?assertEqual(8,length(Types)),
    ?assertEqual(74,yonder_proto:protocol_version()),
    ?assertEqual(lists:seq(500,507),[yonder_catalogue:type_id(T)||T<-Types]),
    ?assertEqual(Types,[yonder_catalogue:from_id(Id)||Id<-lists:seq(500,507)]),
    ?assertEqual(Types,[maps:get(product,yonder_catalogue:recipe(A))||A<-lists:seq(2000,2007)]),
    As=[A||#{action:=A}<-yonder_catalogue:recipes()],?assertEqual(length(As),length(lists:usort(As))),
    lists:foreach(fun(A)->P=fixture(A),R=yonder_catalogue:recipe(A),
        ?assert(lists:keymember(A,1,yonder_expansion:actions(w([]),P,{inv,2}))),
        ?assertEqual(1,yonder_expansion:group(A)),?assert(yonder_context:duration_ms(A,P)>=15000),
        {ok,Plan}=plan(P,A,success),Out=made(Plan),
        ?assertEqual(maps:get(product,R),maps:get(type,Out)),
        ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001),
        ?assert(abs(yonder_item:weight(Out)-yonder_item:default_weight(maps:get(type,Out)))<0.000001),
        {ok,Failed}=plan(P,A,fail),After=maps:get(player,Failed),
        ?assertEqual(none,yonder_player:item_by_id(After,999)),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertMatch({ok,_},plan(After,A,success))
    end,lists:seq(2000,2007)),
    {ok,Spoon}=plan(fixture(2000),2000,success),?assertEqual(pine,yonder_item:material(made(Spoon))).

recipes_revalidate_selected_tool_and_exact_ingredients_test()->
    lists:foreach(fun(A)->P=fixture(A),R=yonder_catalogue:recipe(A),
        Without=P#{inventory=>[I||I<-maps:get(inventory,P),maps:get(id,I)=/=2]},
        ?assertMatch({error,_},plan(Without,A,success)),
        Short=P#{inventory=>[case maps:get(id,I) of 2 when A=/=2007->I#{weight=>maps:get(consume_kg,R)/2};_->I end||I<-maps:get(inventory,P)]},
        case A of 2007->ok;_->?assertMatch({error,_},plan(Short,A,success)) end,
        case maps:get(tool,R) of hand->ok;_->?assertMatch({error,_},plan(P#{selected=>none},A,success)) end,
        case maps:get(extra,R,[]) of []->ok;_->
            ?assertMatch({error,_},plan(P#{inventory=>[I||I<-maps:get(inventory,P),maps:get(id,I)=/=3]},A,success)) end
    end,lists:seq(2000,2007)).

all_eight_metals_preserve_material_mass_and_quality_test()->
    ?assertEqual(8,length(yonder_metal:metals())),
    lists:foreach(fun(M)->P0=fixture(2007),D=maps:get(density,yonder_metal:properties(M)),
        P=P0#{inventory=>[case maps:get(id,I) of 1->I#{material=>M,weight=>0.3*D,quality=>80.0};_->I end||I<-maps:get(inventory,P0)]},
        {ok,Plan}=plan(P,2007,validate),Out=made(Plan),
        ?assertEqual(M,yonder_item:material(Out)),
        ?assert(abs(yonder_item:weight(Out)-0.3*D)<0.000001),
        ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001),
        ?assert(abs(maps:get(quality,Out)-min(100.0,80*maps:get(effectiveness,yonder_metal:properties(M))))<0.000001),
        ?assert(yonder_metal:temperature(Out,now_ms())>100),
        ?assertEqual(500000,yonder_fluids:capacity(Out)),
        {ok,Failed}=plan(P,2007,fail),?assert(abs(mass(P)-mass(maps:get(player,Failed)))<0.000001),
        Cold=P#{inventory=>[case maps:get(id,I) of 1->yonder_metal:stamp(I,20.0,now_ms());_->I end||I<-maps:get(inventory,P)]},
        ?assertMatch({error,<<"The metal is too cold to work">>},plan(Cold,2007,success))
    end,yonder_metal:metals()).

food_nutrition_never_exceeds_consumed_ingredients_test()->
    lists:foreach(fun(A)->R=yonder_catalogue:recipe(A),T=maps:get(product,R),
        Parts=[{maps:get(material,R),maps:get(consume_kg,R)}|maps:get(extra,R,[])],
        Out=yonder_condition:food(T),?assert(yonder_condition:is_food(T)),
        lists:foreach(fun(K)->Available=lists:sum([case yonder_condition:food(Kind) of
            none->0;Def->maps:get(K,Def)*Kg/yonder_item:default_weight(Kind) end||{Kind,Kg}<-Parts]),
            ?assert(maps:get(K,Out)=<Available+0.000001)
        end,[hunger_reduction,hydration,nutrition]),
        ?assertEqual(86400000,yonder_item:decay_ms(T)),
        C=(yonder_condition:new())#{hunger=>5.0,thirst=>0.0},
        {ok,Cons,Ms}=yonder_condition:consume_plan(C,T,yonder_item:default_weight(T),80.0),?assert(Ms>0),
        {After,Used}=yonder_condition:sip(C,Cons,100.0),
        ?assertEqual(0.0,maps:get(hunger,After)),?assert(maps:get(mass_left,Used)>0),
        ?assert(maps:get(mass_left,Used)<yonder_item:default_weight(T))
    end,[2005,2006]).

food_carries_exact_oldest_used_age_and_low_quality_test()->
    Now=now_ms(),Epoch=persistent_term:get({yonder_decay,quality_epoch},absent),
    persistent_term:put({yonder_decay,quality_epoch},0),
    try lists:foreach(fun(A)->P0=fixture(A),
        %% The last consumed herb or berry controls age; unrelated older food does not.
        OldId=case A of 2005->3;2006->5 end,
        P=P0#{inventory=>[case maps:get(id,I) of
            OldId->I#{quality=>1.0,damage=>40,decay_state=>{40,40.2},last_decay_ms=>Now};
            _->I#{quality=>100.0,last_decay_ms=>Now} end||I<-maps:get(inventory,P0)]++
            [(i(50,blackberry,0.1))#{quality=>1.0,damage=>90,last_decay_ms=>Now}]},
        {ok,Old}=yonder_player:item_by_id(P,OldId),
        {ok,Plan}=plan(P,A,success),Out=made(Plan),?assertEqual(1.0,maps:get(quality,Out)),
        ?assertEqual(40,yonder_item:damage(Out)),{40,Exact}=maps:get(decay_state,Out),
        ?assert(Exact>=40.2),?assert(Exact<40.21),
        {ok,Unused}=yonder_player:item_by_id(maps:get(player,Plan),50),?assertEqual(90,yonder_item:damage(Unused)),
        lists:foreach(fun(Minutes)->At=Now+Minutes*60000,
            case yonder_item:settle(Old,At) of gone->?assertEqual(gone,yonder_item:settle(Out,At));
                {ok,X}->{ok,Y}=yonder_item:settle(Out,At),?assert(yonder_item:damage(Y)>=yonder_item:damage(X)) end
        end,[30,60,120,240]),
        {ok,Failed}=plan(P,A,fail),{ok,Left}=yonder_player:item_by_id(maps:get(player,Failed),OldId),
        ?assertEqual(yonder_item:weight(Old),yonder_item:weight(Left)),
        ?assertEqual(41,yonder_item:damage(Left)),
        {41,FailedExact}=maps:get(decay_state,Left),?assert(abs(FailedExact-41.2)<0.01)
    end,[2005,2006])
    after case Epoch of absent->persistent_term:erase({yonder_decay,quality_epoch});_->persistent_term:put({yonder_decay,quality_epoch},Epoch) end end.

raw_or_spoiled_meal_ingredients_reject_test()->
    P0=fixture(2006),
    Raw=P0#{inventory=>[case maps:get(id,I) of 3->I#{type=>mushroom};_->I end||I<-maps:get(inventory,P0)]},
    ?assertMatch({error,_},plan(Raw,2006,success)),
    Spoiled=P0#{inventory=>[case maps:get(id,I) of 5->I#{damage=>100,last_decay_ms=>now_ms()-3*86400000};_->I end||I<-maps:get(inventory,P0)]},
    ?assertMatch({error,_},plan(Spoiled,2006,success)).

prepared_food_and_salt_storage_filters_capacity_and_rows_test()->
    lists:foreach(fun({T,Kind,Cap})->C=i(1,T),Cargo=i(2,Kind,Cap),P=p([C,Cargo]),
        ?assert(yonder_item:is_container(C)),
        {ok,Plan}=yonder_container:store(w([]),P,1,2,now_ms()),
        After=maps:get(player,Plan),{ok,Full}=yonder_player:item_by_id(After,1),
        ?assertEqual([Cargo],yonder_item:contents(Full)),?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertNot(yonder_water:can_store(Full,i(3,Kind,0.001))),
        [?assertNot(yonder_water:can_store(C,i(3,Bad)))||Bad<-[water,ink,raw_meat,mushroom,rock,ceramic_mug]],
        Lots=C#{contents=>[i(N,Kind,0.001)||N<-lists:seq(100,159)]},
        ?assertMatch({error,<<"Containers hold at most 60 items">>},yonder_container:store(w([]),p([Lots,i(2,Kind,0.001)]),1,2,now_ms()))
    end,[{reed_table_basket,berry_bread,3.0},{clay_salt_cellar,salt,0.5}]),
    [?assert(yonder_water:can_store(i(1,reed_table_basket),i(2,T)))||T<-[bread,cooked_fish,cooked_mushroom,mushroom_bread]],
    ?assertNot(yonder_water:can_store(i(1,reed_table_basket),i(2,salt))),
    ?assertNot(yonder_water:can_store(i(1,clay_salt_cellar),i(2,bread))).

finite_vessels_fill_pour_and_drink_without_losing_identities_test()->
    Now=now_ms(),lists:foreach(fun({T,Ul})->C=i(2,T),
        ?assert(yonder_item:is_container(C)),?assertEqual(Ul,yonder_fluids:capacity(C)),
        ?assertEqual(Ul/1000000,yonder_water:capacity(C)),
        {ok,Full}=yonder_water:fill(C,fun()->3 end,Now),?assertEqual(Ul,yonder_fluids:volume(Full)),
        ?assertNot(yonder_water:can_fill(Full)),?assertNot(yonder_water:can_store(C,i(4,rock))),
        {Empty,Bowl,Ul}=yonder_fluids:pour(Full,i(4,wooden_bowl),water,fun()->5 end,Now),
        ?assertEqual(2,maps:get(id,Empty)),?assertEqual([],yonder_item:contents(Empty)),
        ?assertEqual(Ul,yonder_fluids:volume(Bowl)),
        ?assertThrow(<<"Different fluids cannot be mixed">>,yonder_fluids:pour(Full,(i(4,wooden_bowl))#{ink_ul=>1},water,fun()->5 end,Now)),
        P0=p([Full]),P=P0#{condition=>(maps:get(condition,P0))#{thirst=>100.0}},
        ?assert(lists:keymember(1946,1,yonder_context:actions(w([]),P,{inv,2}))),
        {ok,water,Cons,_}=yonder_drinking:start(w([]),P,{inv,2},Now),
        {ok,Drank,Rest}=yonder_drinking:step(w([]),P,Cons,100.0,Now),
        {ok,Drained}=yonder_player:item_by_id(maps:get(player,Drank),2),
        ?assertEqual(0.0,maps:get(mass_left,Rest)),?assertEqual([],yonder_item:contents(Drained)),
        ?assertEqual(Ul,yonder_fluids:volume(Full)-yonder_fluids:volume(Drained)),
        ?assert(maps:get(thirst,maps:get(condition,maps:get(player,Drank)))<100.0)
    end,[{ceramic_mug,350000},{metal_tankard,500000}]).

napkin_inherits_and_accepts_existing_dyes_test()->
    P0=fixture(2004),P=P0#{inventory=>[case maps:get(id,I) of 2->I#{dye=>1};_->I end||I<-maps:get(inventory,P0)]},
    {ok,Craft}=plan(P,2004,success),Napkin=made(Craft),?assertEqual(1,maps:get(dye,Napkin)),
    ?assert(yonder_dye:dyeable(folded_napkin)),
    {ok,Dyed}=yonder_expansion:plan(w([]),p([i(1,red_dye,1),Napkin]),1431,{inv,999},now_ms(),fun()->1000 end,success),
    ?assertEqual(3,maps:get(dye,made(Dyed))),?assertEqual(yonder_item:weight(Napkin),yonder_item:weight(made(Dyed))).

all_props_are_static_placeable_and_containers_keep_children_test()->
    lists:foreach(fun(T)->C=i(3,T),Table=at(i(2,table)),Now=now_ms(),
        ?assertEqual(1,length(yonder_expansion:render(C,Now))),
        ?assertEqual(0,yonder_gardening:next_due(C,Now)),
        ?assertNot(yonder_trap:needs_job(C)),?assertNot(yonder_primitive:needs_decay_job(C)),
        {ok,Plan}=yonder_expansion:plan(w([Table]),p([C]),1940,{item,2},Now,fun()->999 end,success),
        [{put,Placed}]=maps:get(ground,Plan),
        [{Part,Slot,3,0}]=yonder_surface:render_entries(Placed,Now),?assertEqual(T,element(1,Part)),
        ?assertEqual(0.728028,element(3,Part)),?assertEqual(0,yonder_surface:light_interval(Placed,Now)),
        Target={surface_item,2,Slot,3},Actions=yonder_expansion:actions(w([Placed]),p([]),Target),
        ?assert(lists:keymember(1941,1,Actions)),
        ?assertEqual(lists:member(T,[reed_table_basket,clay_salt_cellar]),lists:keymember(6,1,Actions)),
        ?assertEqual(yonder_condition:is_food(T),lists:keymember(1945,1,Actions)),
        {ok,Taken}=yonder_expansion:plan(w([Placed]),p([]),1941,Target,Now,fun()->999 end,success),
        {ok,Returned}=yonder_player:item_by_id(maps:get(player,Taken),3),?assertEqual(C,Returned)
    end,yonder_table_crafts:types()),
    lists:foreach(fun({T,Kind})->Child=(i(3,T))#{contents=>[i(4,Kind,0.1)]},Table=at(i(2,table)),
        {ok,PlacedPlan}=yonder_expansion:plan(w([Table]),p([Child]),1940,{item,2},now_ms(),fun()->999 end,success),
        [{put,Placed}]=maps:get(ground,PlacedPlan),[{_,Slot,3,0}]=yonder_surface:render_entries(Placed,now_ms()),
        Target={surface_item,2,Slot,3},
        ?assertNotEqual(nomatch,binary:match(yonder_surface:examine(w([Placed]),p([]),Target),<<"Open it on furniture">>)),
        ?assertMatch({error,_},yonder_container:store(w([Placed]),p([i(5,Kind,0.1)]),3,5,now_ms())),
        {ok,Taken}=yonder_expansion:plan(w([Placed]),p([]),1941,Target,now_ms(),fun()->999 end,success),
        After=maps:get(player,Taken),{ok,Recovered}=yonder_player:item_by_id(After,3),
        ?assertEqual(Child,Recovered),?assert(lists:keymember(6,1,yonder_context:actions(w([]),After,{inv,3})))
    end,[{reed_table_basket,berry_bread},{clay_salt_cellar,salt}]).

maker_and_inventory_repair_use_existing_tools_test()->
    lists:foreach(fun({A,Tool})->{ok,Craft}=plan(fixture(A),A,success),I=made(Craft),
        ?assert(maps:is_key(identity,I)),P=p([i(1,Tool),I#{damage=>10}]),
        {ok,Named}=yonder_identity_actions:plan(w([]),P,1400,999,<<"Table setting">>,now_ms(),success),
        ?assertEqual(<<"Table setting">>,yonder_item_identity:name(made(Named))),
        {ok,Repaired}=yonder_identity_actions:plan(w([]),maps:get(player,Named),1402,999,<<>>,now_ms(),success),
        ?assertEqual(9,yonder_item:damage(made(Repaired)))
    end,[{2000,crude_knife},{2001,crude_knife},{2004,sewing_needle},{2007,metal_hammer}]).
