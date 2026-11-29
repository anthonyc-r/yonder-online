-module(yonder_primitive_tests).
-include_lib("eunit/include/eunit.hrl").

world(Is) -> #{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),walls=>#{},
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),width=>40,height=>40}.
player(Is) -> (yonder_player:new(<<"camper">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
item(Id,T,Kg) -> yonder_item:new(Id,T,1.0,float(Kg)).
at(I) -> I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
alloc() -> 999.
time_ms() -> erlang:system_time(millisecond).
builder() -> player([item(1,mallet,1.1),item(2,stick,40),item(3,fibre,5)]).
house() -> (at(item(10,building_plan,20)))#{fixed=>true,finished=>true,tiles=>[{10,10}],roofs=>#{},
    sections=>maps:from_list([{E,#{type=>boundary_frame,progress=>0,required=>10,quality=>1.0,damage=>0}}
        ||E<-[{h,10,10},{h,10,11},{v,10,10},{v,11,10}]])}.
build(W,P,A,T) ->
    {ok,Plan}=yonder_expansion:plan(W,P,A,T,time_ms(),fun alloc/0,success),
    [{put,O}]=maps:get(ground,Plan),{O,maps:get(player,Plan)}.
complete(W,P,A,T) ->
    {O,P1}=build(W,P,A,T),
    lists:foldl(fun(_,{I,Player})->build(world([I]),Player,414,T) end,{O,P1},lists:seq(1,3)).

camp_crafts_use_small_foraged_sticks_test() ->
    lists:foreach(fun(A)->
        R=yonder_catalogue:recipe(A),
        P=player([item(1,crude_knife,0.15),item(2,log,10),item(3,fibre,1)]++
            [item(N,stick,0.3)||N<-lists:seq(4,12)]),
        Target=case maps:get(material,R) of stick->4;_->2 end,
        Menus=yonder_expansion:actions(world([]),P,{inv,Target}),
        {A,Label}=lists:keyfind(A,1,Menus),?assertNotEqual(nomatch,binary:match(Label,<<"75%">>)),
        ?assertEqual(15000,yonder_expansion:duration(A)),
        Now=time_ms(),
        {ok,Plan}=yonder_craft_test_support:complete(world([]),
            yonder_expansion:plan(world([]),P,A,{inv,Target},Now,fun alloc/0,success),Now,success),
        {ok,Made}=yonder_player:item_by_id(maps:get(player,Plan),999),
        ?assertEqual(maps:get(product,R),maps:get(type,Made)),
        ?assertEqual(1.0,maps:get(quality,Made)),
        {ok,Tool}=yonder_player:item_by_id(maps:get(player,Plan),1),?assert(exact_damage(Tool)>0),
        Expert=P#{skills=>maps:map(fun(_,_) -> 100.0 end,maps:get(skills,P)),
            inventory=>[I#{quality=>100.0}||I<-maps:get(inventory,P)]},
        {ok,High}=yonder_craft_test_support:complete(world([]),
            yonder_expansion:plan(world([]),Expert,A,{inv,Target},Now,fun alloc/0,success),Now,success),
        {ok,Capped}=yonder_player:item_by_id(maps:get(player,High),999),?assertEqual(10.0,maps:get(quality,Capped))
    end,lists:seq(1450,1455)).

shortage_failure_and_wrong_tool_test() ->
    P=player([item(1,crude_knife,0.15),item(2,log,10)]),
    {error,Why}=yonder_expansion:check(world([]),P,1450,{inv,2}),
    ?assertNotEqual(nomatch,binary:match(Why,<<"fibre">>)),
    ?assertMatch({error,_},yonder_expansion:check(world([]),P#{selected=>1},1450,{inv,2})),
    Ready=P#{inventory=>maps:get(inventory,P)++[item(3,fibre,1)]},
    {ok,Failed}=yonder_expansion:plan(world([]),Ready,1450,{inv,2},time_ms(),fun alloc/0,fail),
    After=maps:get(player,Failed),?assertEqual(none,yonder_player:item_by_id(After,999)),
    {ok,Log}=yonder_player:item_by_id(After,2),?assertEqual(10.0,yonder_item:weight(Log)),
    ?assertEqual(1,yonder_item:damage(Log)).

fences_and_gates_are_quick_and_collide_test() ->
    lists:foreach(fun(A)->
        T={edge,h,10,10},P=builder(),
        ?assertEqual(8000,yonder_expansion:duration(A,P)),
        {O,After}=complete(world([]),P,A,T),S=maps:get(construction,O),
        ?assertEqual(4,maps:get(required,S)),?assertEqual(4,maps:get(progress,S)),
        ?assert(maps:get(last_decay_ms,S)>0),
        ?assert(maps:is_key({h,10,10},yonder_expansion:blocked_edges(maps:get(items,world([O]))))),
        ?assertNot(lists:keymember(414,1,yonder_expansion:actions(world([O]),After,T))),
        case A of
            1461->{Opened,_}=build(world([O]),After,415,T),
                ?assertEqual(#{},yonder_expansion:blocked_edges(maps:get(items,world([Opened]))));
            _->ok
        end,
        ?assertEqual(gone,yonder_item:settle(O,time_ms()+121*3600000))
    end,[1460,1461]).

wattle_house_and_roof_test() ->
    P=builder(),H=house(),
    ?assertMatch({error,_},yonder_expansion:check(world([]),P,1462,{edge,h,10,10})),
    ?assertMatch({error,_},yonder_expansion:check(world([H]),P,1460,{edge,h,10,10})),
    ?assertMatch({error,_},yonder_expansion:check(world([H]),P,1465,{tile,10,10})),
    {Walls,After}=lists:foldl(fun({A,{Axis,X,Y}},{I,Player})->
        complete(world([I]),Player,A,{edge,Axis,X,Y}) end,{H,P},
        [{1462,{h,10,10}},{1463,{h,10,11}},{1464,{v,10,10}},{1462,{v,11,10}}]),
    {Roofed,_}=complete(world([Walls]),After,1465,{tile,10,10}),
    Parts=yonder_expansion:render(Roofed,time_ms()),
    Packet=yonder_proto:encode({item_spawned,Roofed}),Size=length(Parts)*48,
    Encoded=binary:part(Packet,byte_size(Packet)-Size,Size),
    [{415,1,10,10}]=[{Ty,Kind,X,Y}|| <<Ty:16/little,_:40/binary,Kind:8,X:16/little,Y:16/little,_:8>><=Encoded,Ty=:=415],
    ?assertEqual(true,maps:get(primitive_house,Roofed)),
    ?assert(yonder_primitive:needs_decay_job(Roofed)),
    ?assertEqual(4,maps:get(progress,maps:get({10,10},maps:get(roofs,Roofed)))),
    ?assertEqual(gone,yonder_item:settle(Roofed,time_ms()+121*3600000)),
    Durable=#{type=>stone_wall,progress=>10,required=>10,quality=>80.0,damage=>0},
    Mixed=yonder_primitive:prepare(Roofed#{sections=>(maps:get(sections,Roofed))#{{h,10,10}=>Durable}},time_ms()),
    ?assertEqual(false,maps:get(primitive_house,Mixed)),
    ?assertMatch({ok,_},yonder_item:settle(Mixed,time_ms()+121*3600000)).

six_brush_fences_reach_seven_to_eight_construction_test() ->
    P=builder(),T={edge,h,10,10},Skill=fun(Player)->maps:get(construction,maps:get(skills,Player)) end,
    ?assertEqual(1.0,Skill(P)),
    {ok,Preview}=yonder_expansion:plan(world([]),P,1460,T,time_ms(),fun alloc/0,validate),
    ?assertEqual(Skill(P),Skill(maps:get(player,Preview))),
    After=lists:foldl(fun(_,Player)->
        {Fence,Next}=complete(world([]),Player,1460,T),
        ?assertEqual(4,maps:get(progress,maps:get(construction,Fence))),Next
    end,P,lists:seq(1,6)),
    ?assert(Skill(After)>=7.0),?assert(Skill(After)=<8.0),
    ?assertEqual(maps:without([construction,mind],maps:get(skills,P)),
                 maps:without([construction,mind],maps:get(skills,After))),
    {ok,Failed}=yonder_expansion:plan(world([]),P,1460,T,time_ms(),fun alloc/0,fail),
    ?assert(Skill(maps:get(player,Failed))>Skill(P)).

completed_construction_examines_as_item_with_section_quality_test()->
    Now=time_ms(),P=player([]),
    lists:foreach(fun({Type,{_,_,_,_,Required}})->
        S=#{type=>Type,progress=>Required,required=>Required,quality=>7.5,damage=>2,last_decay_ms=>Now},
        Root=(at(item(50,Type,3)))#{quality=>1.0,damage=>0,edge=>{h,10,10},construction=>S},
        Targets=[{item,50},{edge,h,10,10},{wall,h,10,10}],
        lists:foreach(fun(T)->
            Text=examine(world([Root]),P,T,Now),
            ?assertNotEqual(nomatch,binary:match(Text,yonder:item_name(Type))),
            ?assertNotEqual(nomatch,binary:match(Text,<<"QL 7.5, damage 2">>)),
            ?assertEqual(nomatch,binary:match(Text,<<"contributions">>)),
            ?assertEqual(nomatch,binary:match(Text,<<"Temporary construction">>))
        end,Targets),
        Partial=Root#{construction=>S#{progress=>Required-1}},
        ?assertNotEqual(nomatch,binary:match(examine(world([Partial]),P,{item,50},Now),<<"contributions">>))
    end,yonder_expansion:structure_specs()).

open_gates_and_doors_keep_their_edge_hinge_fixed_test()->
    Now=time_ms(),
    lists:foreach(fun(Type)->lists:foreach(fun(Axis)->
        S=#{type=>Type,progress=>4,required=>4,quality=>10.0,damage=>0},
        Edge={Axis,10,10},Root=(at(item(50,Type,3)))#{edge=>Edge,construction=>S},
        [{Type,Cx,_,Cy,_,_,_,ClosedYaw,_,_,_}]=yonder_expansion:render(Root,Now),
        OpenRoot=Root#{construction=>S#{open=>true}},
        [Open={Type,Ox,_,Oy,_,_,_,OpenYaw,_,_,_}]=yonder_expansion:render(OpenRoot,Now),
        Half=case Type of wooden_door->0.48;_->2.0 end,
        ?assert(abs((Cx-Half*math:cos(ClosedYaw))-(Ox-Half*math:cos(OpenYaw)))<0.000001),
        ?assert(abs((Cy+Half*math:sin(ClosedYaw))-(Oy+Half*math:sin(OpenYaw)))<0.000001),
        ?assert(abs(OpenYaw-ClosedYaw-math:pi()/2)<0.000001),
        ?assert(abs(Ox-Cx)>0.4),?assert(abs(Oy-Cy)>0.4),
        ?assert(maps:is_key(Edge,yonder_expansion:blocked_edges(#{50=>Root}))),
        ?assertEqual(#{},yonder_expansion:blocked_edges(#{50=>OpenRoot})),
        House=(house())#{sections=>#{Edge=>S#{open=>true}}},
        ?assertEqual([Open],yonder_expansion:render(House,Now)),
        ?assertEqual(Edge,yonder_expansion:open_section_edge(House,Type,Ox,Oy)),
        Encoded=yonder_proto:encode({item_spawned,House}),
        <<2,10:16/little,10:16/little,WireAxis:8>>=binary:part(Encoded,byte_size(Encoded)-6,6),
        ?assertEqual(case Axis of h->0;v->1 end,WireAxis),
        {ok,ClosedPlan}=yonder_expansion:plan(world([OpenRoot]),player([]),415,{item,50},Now,fun alloc/0,success),
        [{put,ClosedAgain}]=maps:get(ground,ClosedPlan),
        ?assertEqual(yonder_expansion:render(Root,Now),yonder_expansion:render(ClosedAgain,Now))
    end,[h,v]) end,[wattle_gate,wooden_gate,metal_gate,wooden_door,wooden_doorway,stone_doorway,wattle_doorway]).

house_sections_examine_their_own_type_quality_and_completion_test()->
    Now=time_ms(),P=player([]),
    Wall=#{type=>wattle_wall,progress=>4,required=>4,quality=>8.5,damage=>3,last_decay_ms=>Now},
    Roof=#{type=>brush_roof,progress=>4,required=>4,quality=>6.5,damage=>1,last_decay_ms=>Now},
    H=(house())#{sections=>#{{h,10,10}=>Wall},roofs=>#{{10,10}=>Roof}},
    lists:foreach(fun({T,Name,Quality})->
        Text=examine(world([H]),P,T,Now),
        ?assertNotEqual(nomatch,binary:match(Text,Name)),
        ?assertNotEqual(nomatch,binary:match(Text,Quality)),
        ?assertEqual(nomatch,binary:match(Text,<<"contributions">>)),
        ?assertEqual(nomatch,binary:match(Text,<<"Temporary construction">>))
    end,[{{edge,h,10,10},<<"wattle wall">>,<<"QL 8.5">>},
         {{tile,10,10},<<"brush roof">>,<<"QL 6.5">>}]),
    Partial=H#{roofs=>#{{10,10}=>Roof#{progress=>2}}},
    ?assertNotEqual(nomatch,binary:match(examine(world([Partial]),P,{tile,10,10},Now),<<"Construction: 2 / 4">>)).

examine(W,P,T,Now)->
    <<(yonder_context:examine(W,P,T))/binary,(yonder_expansion:describe(W,P,T,Now))/binary>>.

all_stick_structures_accept_shafts_and_mixed_wood_test() ->
    H=house(),Closed=H#{sections=>maps:map(fun(_,S)->S#{type=>wattle_wall,progress=>4,required=>4} end,maps:get(sections,H))},
    lists:foreach(fun(Wood)->
        P=player([item(1,mallet,1.1),item(3,fibre,0.2)|Wood]),
        lists:foreach(fun(A)->
            Objects=case A of _ when A=<1461->[];1465->[Closed];_->[H] end,
            Target=case A of 1465->{tile,10,10};_->{edge,h,10,10} end,
            ?assert(lists:keymember(A,1,yonder_expansion:actions(world(Objects),P,Target))),
            {Built,After}=complete(world(Objects),P,A,Target),
            Section=case A of
                _ when A=<1461->maps:get(construction,Built);
                1465->maps:get({10,10},maps:get(roofs,Built));
                _->maps:get({h,10,10},maps:get(sections,Built)) end,
            ?assertEqual(4,maps:get(progress,Section)),
            ?assertEqual([1],[maps:get(id,I)||I<-maps:get(inventory,After)])
        end,lists:seq(1460,1465))
    end,[[item(2,shaft,2.4)],[item(2,stick,0.3),item(4,shaft,2.1)]]).

shaft_construction_shortage_quality_and_failure_test()->
    P0=player([item(1,mallet,1.1),(item(2,shaft,0.6))#{quality=>80.0},item(3,fibre,0.05)]),
    P=P0#{skills=>(maps:get(skills,P0))#{construction=>100.0}},T={edge,h,10,10},
    {ok,Plan}=yonder_expansion:plan(world([]),P,1460,T,time_ms(),fun alloc/0,validate),
    [{put,Built}]=maps:get(ground,Plan),?assertEqual(10.0,maps:get(quality,maps:get(construction,Built))),
    {ok,Failed}=yonder_expansion:plan(world([]),P,1460,T,time_ms(),fun alloc/0,fail),
    After=maps:get(player,Failed),{ok,Shaft}=yonder_player:item_by_id(After,2),
    ?assertEqual(0.6,yonder_item:weight(Shaft)),?assert(yonder_item:damage(Shaft)>0),
    ?assertEqual([],maps:get(ground,Failed)),
    Short=player([item(1,mallet,1.1),item(2,shaft,0.3),item(3,fibre,0.05)]),
    ?assertEqual({error,<<"Need 0.600 kg of stick or shaft (have 0.300 kg; missing 0.300 kg).">>},
        yonder_expansion:check(world([]),Short,1460,T)).

decay_is_bounded_in_settlements_and_across_restarts_test() ->
    Start=time_ms(),T=yonder_primitive:decay_ms(),Claims=[#{created=>Start}],
    lists:foreach(fun(Q)->
        I=(item(1,rough_table,4))#{quality=>Q,last_decay_ms=>Start},
        ThreeDays=yonder_decay:age(I,Start+72*3600000,T,Claims),
        ?assert(yonder_item:damage(ThreeDays)<100),
        Outdoors=yonder_decay:age(I,Start+72*3600000,T,[]),
        ?assertEqual(yonder_item:damage(Outdoors),yonder_item:damage(ThreeDays)),
        Once=yonder_decay:age(I,Start+121*3600000,T,Claims),
        ?assertEqual(100,yonder_item:damage(Once)),
        Many=lists:foldl(fun(N,Old)->
            Saved=binary_to_term(term_to_binary(Old)),
            yonder_decay:age(Saved,Start+N*3600000,T,Claims)
        end,I,lists:seq(1,121)),
        ?assertEqual(yonder_item:damage(Once),yonder_item:damage(Many))
    end,[1.0,10.0,100.0]),
    %% Placing a furnishing must not grant the fixed-item decay exemption.
    ?assertEqual(gone,yonder_item:settle((at(item(1,rough_table,4)))#{fixed=>true},Start+121*3600000)),
    ?assert(yonder_item:decay_ms(rough_table)<yonder_item:decay_ms(table)).

basket_storage_and_spill_preserve_contents_test() ->
    Basket=at(item(1,twig_basket,0.7)),Cargo=item(2,rock,0.3),
    {ok,Stored}=yonder_container:store(world([Basket]),player([Cargo]),1,2,time_ms()),
    [{put,Loaded}]=maps:get(ground,Stored),
    ?assertEqual([maps:remove(last_decay_ms,Cargo)],[maps:remove(last_decay_ms,I)||I<-yonder_item:contents(Loaded)]),
    ?assert(yonder_primitive:needs_decay_job(Loaded)),
    ?assertMatch({error,_},yonder_container:store(world([Loaded]),player([item(3,twig_basket,0.7)]),1,3,time_ms())),
    Expiry=time_ms()+121*3600000,
    ?assertEqual(gone,yonder_item:settle(Loaded,Expiry)),
    [Spill]=yonder_burial_pg:decay_spills(Loaded,gone,Expiry),
    [StoredCargo]=yonder_item:contents(Loaded),
    {ok,AgedCargo}=yonder_item:settle_at(StoredCargo,Expiry,Loaded),
    ?assertEqual(AgedCargo,yonder_item:strip_world(Spill)),
    ?assertEqual(10,maps:get(tile_x,Spill)).

fragile_objects_take_more_damage_test() ->
    P=player([item(1,mallet,1.1)]),
    Damage=fun(T)->O=at(item(2,T,4)),
        {ok,Plan}=yonder_expansion:plan(world([O]),P,400,{item,2},time_ms(),fun alloc/0,success),
        [{put,Next}]=maps:get(ground,Plan),yonder_item:damage(Next) end,
    ?assert(Damage(rough_table)>Damage(table)).

ten_quality_timber_survives_two_weeks_test() ->
    Key={yonder_decay,quality_epoch},Previous=persistent_term:get(Key,unset),
    persistent_term:put(Key,0),Start=time_ms(),Day=86400000,
    try
        lists:foreach(fun(T)->
            I=(item(1,T,20))#{quality=>10.0,last_decay_ms=>Start},
            Lifetime=yonder_item:decay_ms(T),
            TwoWeeks=yonder_decay:age(I,Start+14*Day,Lifetime,[]),
            ?assert(yonder_item:damage(TwoWeeks)<100),
            ?assertEqual(100,yonder_item:damage(yonder_decay:age(I,Start+15*Day,Lifetime,[]))),
            Protected=yonder_decay:age(I,Start+14*Day,Lifetime,[#{created=>Start}]),
            ?assert(yonder_item:damage(Protected)<yonder_item:damage(TwoWeeks))
        end,[wooden_fence,timber_wall,wooden_window,wooden_doorway,wooden_door,wooden_gate,wooden_roof])
    after case Previous of unset->persistent_term:erase(Key);_->persistent_term:put(Key,Previous) end end.

catalogue_ids_are_unique_and_append_only_test() ->
    ?assertEqual(403,yonder_catalogue:type_id(tapir_carcass)),
    ?assertEqual(404,yonder_catalogue:type_id(rough_table)),
    ?assertEqual(415,yonder_catalogue:type_id(brush_roof)),
    As=[maps:get(action,R)||R<-yonder_catalogue:recipes()],
    ?assertEqual(length(As),length(lists:usort(As))).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
