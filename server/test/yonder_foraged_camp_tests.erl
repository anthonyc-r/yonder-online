-module(yonder_foraged_camp_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->4102444800000.
i(Id,T,Kg)->(yonder_item:new(Id,T,80.0,float(Kg)))#{last_decay_ms=>now_ms()}.
p(Is)->(yonder_player:new(<<"foraged camp">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,grass,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
alloc()->999.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
craft(P,A,Roll)->yonder_craft_test_support:complete(w([]),
    yonder_expansion:plan(w([]),P,A,{inv,2},now_ms(),fun alloc/0,Roll),now_ms(),Roll).

foraged_recipes_use_normal_crafting_and_conserve_materials_test()->
    lists:foreach(fun({A,Type,Sticks,Fibre,Extras})->
        lists:foreach(fun(Knife)->
            P=p([i(1,Knife,0.15),i(2,stick,Sticks),i(3,fibre,Fibre)]++Extras),
            ?assert(lists:keymember(A,1,yonder_expansion:actions(w([]),P,{inv,2}))),
            ?assertEqual(1,yonder_expansion:group(A)),
            ?assert(yonder_context:duration_ms(A,P)>=20000),
            {ok,Plan}=craft(P,A,success),After=maps:get(player,Plan),
            {ok,Made}=yonder_player:item_by_id(After,999),
            ?assertEqual(Type,maps:get(type,Made)),?assertEqual(pine,yonder_item:material(Made)),
            ?assert(abs(mass(P)-mass(After))<0.000001),
            ?assertEqual(yonder_item:default_weight(Type),yonder_item:weight(Made)),
            {ok,Worn}=yonder_player:item_by_id(After,1),?assert(exact_damage(Worn)>0),
            ?assert(maps:is_key(identity,Made)),
            {ok,Failed}=craft(P,A,fail),Retry=maps:get(player,Failed),
            ?assertEqual(none,yonder_player:item_by_id(Retry,999)),
            ?assert(abs(mass(P)-mass(Retry))<0.000001),
            ?assertMatch({ok,_},craft(Retry,A,success)),
            ?assertMatch({error,_},craft(P#{selected=>none},A,success)),
            {error,Missing}=craft(P#{inventory=>[I||I<-maps:get(inventory,P),maps:get(id,I)=/=3]},A,success),
            ?assertNotEqual(nomatch,binary:match(Missing,<<"fibre">>))
        end,[crude_knife,crafting_knife])
    end,[{2041,lean_to,4.0,0.5,[i(4,reeds,6)]}]),
    ?assertEqual(511,yonder:item_type_id(wooden_rake)),?assertEqual(lean_to,yonder:item_type_from_id(512)).

lean_to_accepts_fibre_and_mixed_roof_materials_test()->
    lists:foreach(fun(Materials)->
        P=p([i(1,crafting_knife,0.15),i(2,stick,4.0)]++Materials),
        ?assertEqual(ok,yonder_expansion:check(w([]),P,2041,{inv,2})),
        {ok,Plan}=craft(P,2041,success),After=maps:get(player,Plan),
        {ok,Shelter}=yonder_player:item_by_id(After,999),
        ?assertEqual(lean_to,maps:get(type,Shelter)),
        ?assertEqual(10.5,yonder_item:weight(Shelter)),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertEqual([1,999],lists:sort([maps:get(id,I)||I<-maps:get(inventory,After)])),
        {ok,Failed}=craft(P,2041,fail),Retry=maps:get(player,Failed),
        ?assert(abs(mass(P)-mass(Retry))<0.000001),
        lists:foreach(fun(I)->{ok,Damaged}=yonder_player:item_by_id(Retry,maps:get(id,I)),
            case maps:get(type,I) of fibre->?assert(exact_damage(Damaged)>0);
                reeds->?assertEqual(0.0,exact_damage(Damaged)) end end,Materials),
        ?assertMatch({ok,_},craft(Retry,2041,success))
    end,[[i(3,fibre,6.5)],[i(3,fibre,3.5),i(4,reeds,3.0)]]).

lean_to_can_start_short_and_reports_missing_final_roof_portion_test()->
    P=p([i(1,crafting_knife,0.15),i(2,stick,4.0),i(3,fibre,6.4)]),
    {ok,Started}=yonder_expansion:plan(w([]),P,2041,{inv,2},now_ms(),fun alloc/0,success),
    ?assertMatch({ok,#{type:=unfinished_craft}},yonder_player:item_by_id(maps:get(player,Started),999)),
    {error,Short}=yonder_craft_test_support:complete(w([]),{ok,Started},now_ms(),success),
    ?assertNotEqual(nomatch,binary:match(Short,<<"reeds or fibre">>)),
    ?assertNotEqual(nomatch,binary:match(Short,<<"1.000 kg">>)),
    Enough=p([i(1,crafting_knife,0.15),i(2,stick,4.0),i(3,fibre,6.5),i(4,reeds,6.0)]),
    {ok,Plan}=craft(Enough,2041,success),After=maps:get(player,Plan),
    {ok,SpareFibre}=yonder_player:item_by_id(After,3),
    ?assertEqual(6.0,yonder_item:weight(SpareFibre)),
    ?assertEqual(none,yonder_player:item_by_id(After,4)).

wooden_rake_tills_tends_weeds_and_clears_roads_test()->
    P=p([i(1,wooden_rake,0.6)]),T={tile,10,10},Now=now_ms(),
    ?assert(lists:keymember(420,1,yonder_expansion:actions(w([]),P,T))),
    {ok,Till}=yonder_expansion:plan(w([]),P,420,T,Now,fun alloc/0,success),
    [{put,Field}]=maps:get(ground,Till),?assertEqual(tilled_field,maps:get(type,Field)),
    Crop=(at(i(10,wheat_crop,0.2)))#{crop=>wheat,planted_at=>Now,crop_at=>Now,crop_damage=>40.0,seed_quality=>80.0},
    ?assert(lists:keymember(421,1,yonder_expansion:actions(w([Crop]),P,{item,10}))),
    {ok,Tend}=yonder_expansion:plan(w([Crop]),P,421,{item,10},Now,fun alloc/0,success),
    [{put,Tended}]=maps:get(ground,Tend),?assertEqual(15.0,maps:get(crop_damage,Tended)),
    Genes=maps:from_list([{K,{0,0}}||K<-[red,green,blue,size,resilience,bloom_quality]]),
    Garden=(at(i(11,flower_pot,2)))#{garden=>yonder_gardening:new(daisy,Genes,50.0,Now-86400000)},
    ?assert(lists:keymember(904,1,yonder_garden_actions:actions(w([Garden]),P,{item,11}))),
    {ok,Weed}=yonder_expansion:plan(w([Garden]),P,904,{item,11},Now,fun alloc/0,success),
    [{put,Weeded}]=maps:get(ground,Weed),?assertEqual(Now,maps:get(tended_at,maps:get(garden,Weeded))),
    Road=(at(i(12,packed_dirt,20)))#{slot=>{surface,{10,10}}},
    ?assert(lists:keymember(1442,1,yonder_road:actions(w([Road]),P,T))),
    {ok,Clear}=yonder_road:clear(w([Road]),P,1442,T,Now,fun alloc/0,success),
    lists:foreach(fun(Plan)->{ok,Worn}=yonder_player:item_by_id(maps:get(player,Plan),1),
        ?assert(exact_damage(Worn)>0) end,[Till,Tend,Weed,Clear]),
    Damaged=p([(i(1,wooden_rake,0.6))#{damage=>5}]),
    ?assertEqual(ok,yonder_identity_actions:validate(w([]),Damaged,1402,1,<<>>,none)),
    {ok,Repair}=yonder_identity_actions:plan(w([]),Damaged,1402,1,<<>>,Now,fail),
    {ok,Fixed}=yonder_player:item_by_id(maps:get(player,Repair),1),?assertEqual(4,yonder_item:damage(Fixed)),
    ?assertMatch({error,_},yonder_expansion:plan(w([]),p([i(1,stick,0.6)]),420,T,Now,fun alloc/0,success)).

lean_to_shelters_only_its_rotated_footprint_test()->
    %% Fix the temperature so this rain-shelter check cannot become a snow
    %% partition check when the real-world season changes.
    I=at(i(10,lean_to,10.5)),P=p([]),
    C=(yonder_climate:set_weather(yonder_climate:new(40,40),rain,255))#{temperature_override=>60.0},
    Context=fun(Is,Player)->yonder_thermal:context(Player,C,Is,#{},0,now_ms()) end,
    ?assertEqual(0.0,maps:get(rain,Context([I],P))),
    ?assertEqual(1.0,maps:get(rain,Context([],P))),
    ?assert(yonder_shelter:covers(I,10.84,10.5)),
    ?assertNot(yonder_shelter:covers(I,10.5,10.84)),
    ?assertNot(yonder_shelter:covers(I,10.9,10.5)),
    {ok,Rotation}=yonder_furniture:plan(w([I]),p([]),1943,{item,10},now_ms()),
    [{put,Diagonal}]=maps:get(ground,Rotation),
    ?assertEqual(math:pi()/4,maps:get(yaw,Diagonal)),
    {ok,Second}=yonder_furniture:plan(w([Diagonal]),p([]),1943,{item,10},now_ms()),
    [{put,Turned}]=maps:get(ground,Second),
    ?assertNot(yonder_shelter:covers(Turned,10.84,10.5)),
    ?assert(yonder_shelter:covers(Turned,10.5,10.84)),
    [{lean_to,_,_,_,_,_,_,Yaw,_,_,_}]=yonder_expansion:render(Turned,now_ms()),
    ?assert(abs(Yaw-math:pi()/2)<0.00001),
    ?assertEqual(1.0,maps:get(rain,Context([I#{damage=>100}],P))),
    ?assertNot(yonder_shelter:covers(I#{mine_cell=>42},10.5,10.5)),
    ?assertNot(yonder_shelter:covers(I#{ship_id=>42},10.5,10.5)),
    ?assertEqual({[crude_knife,crafting_knife],carpentry},yonder_furniture:repair_spec(lean_to)),
    Damaged=I#{damage=>5},Repairer=p([i(1,crude_knife,0.15)]),
    ?assertEqual(ok,yonder_identity_actions:validate(w([Damaged]),Repairer,1402,10,<<>>,1)),
    {ok,Repair}=yonder_identity_actions:plan(w([Damaged]),Repairer,1402,10,<<>>,now_ms(),success),
    [{put,Fixed}]=maps:get(ground,Repair),?assertEqual(4,yonder_item:damage(Fixed)).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
