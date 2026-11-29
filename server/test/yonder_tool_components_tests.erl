-module(yonder_tool_components_tests).
-include_lib("eunit/include/eunit.hrl").

w()->#{width=>32,height=>32,items=>#{},walls=>#{},corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)])}.
i(Id,T,Kg)->yonder_item:new(Id,T,80.0,Kg).
p(Is)->(yonder_player:new(<<"toolmaker">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
craft(P,A,T,Id,Outcome)->Now=erlang:system_time(millisecond),
    yonder_craft_test_support:complete(w(),yonder_expansion:plan(w(),P,A,{inv,T},Now,fun()->Id end,Outcome),Now,Outcome).
select(P,Id)->{ok,Index}=yonder_player:item_index(P,Id),P#{selected=>Index}.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).

wooden_rake_requires_carved_head_then_shaft_test()->
    lists:foreach(fun(Knife)->
        P=p([i(1,Knife,0.25),i(2,log,0.35),i(3,shaft,0.2),i(4,fibre,0.05)]),
        ?assert(lists:keymember(2040,1,yonder_expansion:actions(w(),P,{inv,2}))),
        ?assertNot(lists:keymember(2140,1,yonder_expansion:actions(w(),P,{inv,3}))),
        {ok,Carved}=craft(P,2040,2,10,success),Q=maps:get(player,Carved),
        {ok,Head}=yonder_player:item_by_id(Q,10),?assertEqual(wooden_rake_head,maps:get(type,Head)),
        ?assertEqual(0.35,yonder_item:weight(Head)),?assertEqual(none,yonder_player:item_by_id(Q,2)),
        {ok,Tool}=yonder_player:item_by_id(Q,1),?assert(exact_damage(Tool)>0),
        Ready=select(Q,10),?assertEqual(2,yonder_expansion:group(2140)),
        {ok,Built}=craft(Ready,2140,3,11,success),After=maps:get(player,Built),
        {ok,Rake}=yonder_player:item_by_id(After,11),?assertEqual(wooden_rake,maps:get(type,Rake)),
        ?assert(abs(yonder_item:weight(Rake)-0.6)<0.000001),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        [?assertEqual(none,yonder_player:item_by_id(After,N))||N<-[3,4,10]],
        %% Components work in either activated/clicked order through Create.
        {ok,_}=craft(select(Q,3),2140,10,11,success),
        {ok,Failed}=craft(Ready,2140,3,11,fail),Retained=maps:get(player,Failed),
        ?assertEqual(none,yonder_player:item_by_id(Retained,11)),
        ?assert(abs(mass(Q)-mass(Retained))<0.000001),
        [?assert(yonder_item:damage(element(2,yonder_player:item_by_id(Retained,N)))>0)||N<-[3,4,10]],
        {error,Missing}=craft(select(Ready#{inventory=>[I||I<-maps:get(inventory,Ready),maps:get(id,I)=/=4]},10),2140,3,11,success),
        ?assertNotEqual(nomatch,binary:match(Missing,<<"0.050 kg of fibre">>))
    end,[crude_knife,crafting_knife]).

broom_head_is_bound_before_fitting_shaft_test()->
    P=p([i(1,crafting_knife,0.25),i(2,heather,1.0),i(3,rope,0.05),(i(4,shaft,0.2))#{material=>pine}]),
    {ok,HeadPlan}=craft(P,1445,2,10,success),Q=maps:get(player,HeadPlan),
    {ok,Head}=yonder_player:item_by_id(Q,10),?assertEqual(heather_broom_head,maps:get(type,Head)),
    {ok,Built}=craft(select(Q,10),2141,4,11,success),
    {ok,Broom}=yonder_player:item_by_id(maps:get(player,Built),11),
    ?assertEqual(heather_broom,maps:get(type,Broom)),?assertEqual(pine,yonder_item:material(Broom)),
    ?assert(abs(1.25-yonder_item:weight(Broom))<0.000001).

full_catalogue_input_and_component_audit_test()->
    Recipes=yonder_catalogue:recipes(),
    ?assertEqual(length(Recipes),length(lists:usort([maps:get(action,R)||R<-Recipes]))),
    lists:foreach(fun(R)->
        ?assert(maps:get(duration_ms,R)>0),?assert(maps:get(consume_kg,R)>0),
        ?assert(lists:member(maps:get(skill,R),yonder_catalogue:skills())),
        Types=[maps:get(product,R),maps:get(tool,R),maps:get(material,R)]++
            [T||{T,_}<-maps:get(extra,R,[])]++maps:get(tools,R,[]),
        [begin ?assert(is_atom(T)),case T of hand->ok;_->?assert(is_integer(yonder:item_type_id(T))) end end||T<-Types]
    end,Recipes),
    Assemblies=[{261,mallet_head,handle},{267,crafting_knife_blade,handle},{269,metal_hammer_head,handle},
        {271,metal_hatchet_head,handle},{273,metal_chisel_head,handle},{275,metal_sickle_blade,handle},
        {277,metal_shears_blade,metal_shears_blade},{279,metal_shovel_head,shaft},{281,metal_pickaxe_head,shaft},
        {283,metal_rake_head,shaft},{285,metal_axe_head,shaft},{287,metal_saw_blade,handle},
        {289,metal_longsword_blade,handle},{1813,metal_spearhead,shaft},{2020,wooden_fishing_hook,shaft},
        {2140,wooden_rake_head,shaft},{2141,heather_broom_head,shaft}],
    lists:foreach(fun({A,Part,Handle})->R=yonder_catalogue:recipe(A),
        ?assertEqual(Part,maps:get(tool,R)),?assertEqual(Handle,maps:get(material,R)),
        ?assert(maps:get(tool_kg,R)>0)
    end,Assemblies),
    ?assertEqual(crafting_knife_blade,maps:get(product,yonder_catalogue:recipe(1524))),
    ?assertEqual([533,534,535],[yonder:item_type_id(T)||T<-[wooden_rake_head,heather_broom_head,wooden_fishing_hook]]).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
