-module(yonder_craft_project_presentation_tests).
-include_lib("eunit/include/eunit.hrl").

project(Product)->
    Requirements=#{plank=>#{types=>[plank],material=>any,density=>ordinary},
                   large_nail=>#{types=>[large_nail],material=>any,density=>ordinary}},
    (yonder_item:new(10,unfinished_craft,40.0,2.05,yonder_item:default_material(Product)))#{
        last_decay_ms=>1000,
        craft_project=>#{version=>1,product=>Product,recipe=>#{},
            bundles=>[[{plank,2.0},{large_nail,0.05}]],requirements=>Requirements,
            mass=>2.05,quality_mass=>82.0,revision=>1}}.
player(Items)->(yonder_player:new(<<"Builder">>,{10.5,10.5}))#{id=>1,inventory=>Items,selected=>none}.
ground(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.

unfinished_names_reach_every_item_wire_view_test()->
    I=project(table),Name = <<"unfinished pine table">>,
    ?assertEqual(Name,yonder_item:display_name(I)),
    Side=#{offer=>[{10,I,0}],final=>false,accepted=>false},
    Packets=[yonder_proto:encode({inventory,player([I])}),
        yonder_proto:encode({container,20,<<"Chest">>,[I]}),
        yonder_proto:encode({item_spawned,ground(I)}),
        yonder_proto:encode({trade_state,1,1,open,<<"Partner">>,Side,Side})],
    [?assertNotEqual(nomatch,binary:match(Packet,Name))||Packet<-Packets],
    {ok,[{container,20,_,[Decoded]}],<<>>}=yonder_proto:decode_frames(lists:nth(2,Packets)),
    ?assertEqual(Name,maps:get(display_name,Decoded)),
    ?assertNot(maps:is_key(craft_project,Decoded)).

unfinished_examine_works_in_inventory_ground_and_storage_test()->
    I=project(table),G=ground(I),Chest=(yonder_item:new(20,chest,40.0))#{contents=>[I]},
    P=player([I,Chest]),W=#{items=>#{10=>G}},
    Texts=[yonder_context:examine(W,P,{inv,10}),
        yonder_context:examine(W,P,{item,10}),
        yonder_context:examine(W,P#{open_container=>20},{contained,10})],
    lists:foreach(fun(Text)->
        ?assertNotEqual(nomatch,binary:match(Text,<<"unfinished pine table">>)),
        ?assertNotEqual(nomatch,binary:match(Text,<<"Needs ">>)),
        ?assertNotEqual(nomatch,binary:match(Text,<<"to complete.">>)),
        ?assertEqual(1,length(binary:matches(Text,<<"Needs ">>)))
    end,Texts).

unfinished_items_are_inert_test()->
    lists:foreach(fun(Product)->
        I=project(Product),P=player([I]),
        ?assertNot(yonder_item:is_container(I)),
        ?assertNot(yonder_item:can_combine(I,I#{id=>11})),
        ?assertNot(yonder_pile:eligible(ground(I))),
        ?assertNot(yonder_item_identity:eligible(I)),
        ?assertEqual(none,yonder_item_identity:tool_repair_skill(I)),
        ?assertNot(lists:keymember(6,1,yonder_context:actions(#{items=>#{}},P,{inv,10})))
    end,[chest,loom,sail,twig_basket]).

intended_product_controls_decay_and_primitive_protection_test()->
    lists:foreach(fun(Product)->
        I=project(Product),T=yonder_item:decay_ms(Product),
        Finished=maps:remove(craft_project,I#{type=>Product}),
        ?assertEqual(Product,yonder_item:intended_type(I)),
        ?assertEqual(T,yonder_item:decay_ms(I)),
        ?assertEqual(yonder_item:is_perishable(Finished),yonder_item:is_perishable(I)),
        Claims=[#{created=>1000}],Now=1000+T div 2,
        Aged=yonder_decay:age(I,Now,T,Claims),
        AgedFinished=yonder_decay:age(Finished,Now,T,Claims),
        ?assertEqual(yonder_item:damage(AgedFinished),yonder_item:damage(Aged)),
        ?assertEqual(maps:get(craft_project,I),maps:get(craft_project,Aged)),
        ?assertEqual(yonder_primitive:is_type(Product),yonder_primitive:needs_decay_job(I))
    end,[table,brush_bed,twig_basket,lean_to]),
    Capped=yonder_primitive:prepare(project(brush_bed),1000),
    ?assertEqual(10.0,maps:get(quality,Capped)),
    ?assertEqual(maps:get(craft_project,project(brush_bed)),maps:get(craft_project,Capped)).

intended_product_controls_burning_without_erasing_progress_test()->
    lists:foreach(fun(Product)->
        I=project(Product),Finished=maps:remove(craft_project,I#{type=>Product}),
        ?assertEqual(yonder_heat:ignition(Finished),yonder_heat:ignition(I)),
        Hot=yonder_heat:expose(I,[{1000,31000,1600.0,1600.0}],31000,1600.0),
        ?assertEqual(maps:get(craft_project,I),maps:get(craft_project,Hot)),
        Expected=case yonder_heat:ignition(I) of infinity->0;_->50 end,
        ?assertEqual(Expected,yonder_item:damage(Hot)),
        Burned=yonder_heat:expose(Hot,[{31000,61000,1600.0,1600.0}],61000,1600.0),
        case Expected of
            50->?assertEqual(gone,yonder_item:advance(Burned,61000,carried));
            0->?assertMatch({ok,#{type:=unfinished_craft}},yonder_item:advance(Burned,61000,carried))
        end
    end,[table,sail,plant_clothing_torso,leather_torso,stone_hearth]).

project_payload_survives_normalization_transfer_and_corpse_test()->
    I=project(table),G=ground(I),Project=maps:get(craft_project,I),
    ?assertEqual(Project,maps:get(craft_project,yonder_item:normalize(I))),
    ?assertEqual(Project,maps:get(craft_project,yonder_item:strip_world(G))),
    #{item:=Stored}=binary_to_term(yonder_transfer_pg:item_payload(G),[safe]),
    ?assertEqual(Project,maps:get(craft_project,Stored)),
    [Carried]=yonder_item:contents(yonder_item:make_corpse(20,<<"Builder">>,[G],1000)),
    ?assertEqual(Project,maps:get(craft_project,Carried)),
    ?assertNot(maps:is_key(tile_x,Carried)).

scrapping_clears_project_metadata_test()->
    %% Exercise the normal non-perishable scrap branch as well as destruction.
    I=project(settlement_writ),
    {scrap,Scrap}=yonder_item:apply_damage(I,100),
    ?assertEqual(scrap,maps:get(type,Scrap)),
    ?assertNot(maps:is_key(craft_project,Scrap)).
