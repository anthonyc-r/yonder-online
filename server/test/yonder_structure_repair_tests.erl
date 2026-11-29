-module(yonder_structure_repair_tests).
-include_lib("eunit/include/eunit.hrl").

epoch()->4102444800000.
i(Id,Type,Q,Kg)->(yonder_item:new(yonder_identity:entity(item,Id),Type,Q,Kg))#{last_decay_ms=>epoch()}.
p(Is)->(yonder_player:new(<<"repairer">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>case Is of []->none;_->0 end}.
w(Is)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),width=>40,height=>40,walls=>#{},
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
section(Type)->#{type=>Type,progress=>10,required=>10,quality=>8.0,damage=>35,last_decay_ms=>epoch()}.
fence(Type)->(i(10,Type,8.0,20.0))#{fixed=>true,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,
    edge=>{h,10,10},slot=>{edge,{h,10,10}},construction=>section(Type)}.
house(Wall,Roof)->(i(10,building_plan,8.0,20.0))#{fixed=>true,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,
    finished=>true,tiles=>[{10,10}],sections=>#{{h,10,10}=>section(Wall)},roofs=>#{{10,10}=>section(Roof)}}.
plan(O,P,T)->yonder_expansion:plan(w([O]),P,1425,T,epoch(),fun()->error(unexpected_allocation) end,success).
out(Plan)->[{put,O}]=maps:get(ground,Plan),O.

repair_requires_activated_material_for_menu_and_execution_test()->
    O=fence(stone_fence),Material=i(1,brick,40.0,20.0),Tool=i(2,mallet,40.0,1.0),
    P=p([Material,Tool]),
    lists:foreach(fun(T)->
        ?assertEqual({1425,<<"Repair">>},lists:keyfind(1425,1,yonder_expansion:actions(w([O]),P,T))),
        lists:foreach(fun(Invalid)->
            ?assertNot(lists:keymember(1425,1,yonder_expansion:actions(w([O]),Invalid,T))),
            ?assertMatch({error,<<"Activate brick to repair this structure">>},plan(O,Invalid,T))
        end,[p([]),P#{selected=>none},P#{selected=>1},p([Material#{damage=>100},Material#{id=>3}])]),
        {ok,_}=plan(O,P,T)
    end,[{item,maps:get(id,O)},{edge,h,10,10},{wall,h,10,10}]),
    H=house(timber_wall,wooden_roof),
    ?assertNot(lists:keymember(1425,1,yonder_expansion:actions(w([H]),P,{tile,10,10}))),
    ?assert(lists:keymember(1425,1,yonder_expansion:actions(w([H]),p([i(1,plank,40.0,2.0)]),{tile,10,10}))).

activated_insufficient_material_names_required_quantity_test()->
    O=fence(stone_fence),P=p([i(1,brick,40.0,10.0)]),T={edge,h,10,10},
    ?assert(lists:keymember(1425,1,yonder_expansion:actions(w([O]),P,T))),
    {error,Error}=plan(O,P,T),
    ?assertNotEqual(nomatch,binary:match(Error,<<"brick">>)),
    ?assertNotEqual(nomatch,binary:match(Error,<<"20.000 kg">>)).

matching_materials_cover_every_constructed_structure_test()->
    lists:foreach(fun({Type,{Material,Contribution,_,_,_}})->
        Boundary=lists:member(Type,[wooden_fence,rock_fence,stone_fence,tall_stone_wall,wooden_gate,metal_gate,brush_fence,wattle_gate]),
        Roof=lists:member(Type,[wooden_roof,stone_roof,reed_thatch_roof,heather_thatch_roof,slate_roof,brush_roof]),
        {O,T,Field,Key}=case {Boundary,Roof} of
            {true,_}->{fence(Type),{edge,h,10,10},construction,none};
            {_,true}->{house(timber_wall,Type),{tile,10,10},roofs,{10,10}};
            _->{house(Type,wooden_roof),{edge,h,10,10},sections,{h,10,10}} end,
        MaterialItem=i(1,Material,20.0,max(Contribution,yonder_item:default_weight(Material))),
        P=p([MaterialItem]),{ok,Plan}=plan(O,P,T),New=out(Plan),
        S=case Field of construction->maps:get(construction,New);_->maps:get(Key,maps:get(Field,New)) end,
        ?assertEqual(25,maps:get(damage,S)),?assert(maps:get(quality,S)>8.0),
        After=maps:get(player,Plan),
        ?assert(lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,After)])<yonder_item:weight(MaterialItem)),
        [?assert(maps:get(Skill,maps:get(skills,After))>maps:get(Skill,maps:get(skills,P)))||Skill<-[repair,construction]]
    end,yonder_expansion:structure_specs()).

wattle_accepts_a_single_shaft_and_mixed_stick_stacks_test()->
    O=house(wattle_wall,brush_roof),T={edge,h,10,10},
    lists:foreach(fun(Materials)->
        {ok,Plan}=plan(O,p(Materials),T),
        ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
        ?assertEqual(25,maps:get(damage,maps:get({h,10,10},maps:get(sections,out(Plan)))))
    end,[[i(1,shaft,9.0,0.2)],[i(1,stick,9.0,0.1),i(2,shaft,9.0,0.1)]]).

shaft_repairs_every_wattle_section_gate_fence_and_brush_roof_test()->
    lists:foreach(fun(Type)->
        {O,T,Field,Key}=case Type of
            brush_fence->{fence(Type),{edge,h,10,10},construction,none};
            wattle_gate->{fence(Type),{edge,h,10,10},construction,none};
            brush_roof->{house(wattle_wall,Type),{tile,10,10},roofs,{10,10}};
            _->{house(Type,brush_roof),{edge,h,10,10},sections,{h,10,10}} end,
        P=p([i(1,shaft,50.0,0.2)]),
        ?assert(lists:keymember(1425,1,yonder_expansion:actions(w([O]),P,T))),
        {ok,Plan}=plan(O,P,T),New=out(Plan),
        Repaired=case Field of construction->maps:get(construction,New);_->maps:get(Key,maps:get(Field,New)) end,
        ?assertEqual(25,maps:get(damage,Repaired)),
        ?assertEqual([],maps:get(inventory,maps:get(player,Plan)))
    end,[brush_fence,wattle_gate,wattle_wall,wattle_window,wattle_doorway,brush_roof]).

quality_tracks_consumed_material_and_selected_stack_is_preferred_test()->
    O=(fence(stone_fence))#{construction=>(section(stone_fence))#{quality=>40.0}},T={edge,h,10,10},
    Poor=i(1,brick,20.0,20.0),Good=i(2,brick,80.0,20.0),
    {ok,Better}=plan(O,(p([Poor,Good]))#{selected=>1},T),
    ?assertEqual(42.0,maps:get(quality,maps:get(construction,out(Better)))),
    ?assertEqual([maps:get(id,Poor)],[maps:get(id,I)||I<-maps:get(inventory,maps:get(player,Better))]),
    {ok,Worse}=plan(O,p([Poor]),T),
    ?assertEqual(39.0,maps:get(quality,maps:get(construction,out(Worse)))),
    %% Both halves contribute to quality when no single stack is sufficient.
    {ok,Mixed}=plan(O,p([Poor#{weight=>10.0},Good#{weight=>10.0}]),T),
    ?assertEqual(40.5,maps:get(quality,maps:get(construction,out(Mixed)))),
    ?assert(maps:get(masonry,maps:get(skills,maps:get(player,Mixed)))>1.0).

primitive_quality_moves_slightly_without_reapplying_crafting_cap_test()->
    H=(house(wattle_wall,brush_roof))#{sections=>#{{h,10,10}=>(section(wattle_wall))#{quality=>40.0}}},
    {ok,Plan}=plan(H,p([i(1,shaft,80.0,0.2)]),{edge,h,10,10}),
    ?assertEqual(42.0,maps:get(quality,maps:get({h,10,10},maps:get(sections,out(Plan))))).

repair_timing_and_validation_do_not_train_skills_test()->
    O=fence(stone_fence),P=p([i(1,brick,40.0,20.0)]),T={edge,h,10,10},
    ?assertEqual(8000,yonder_context:duration_ms(1425,P)),
    Expert=P#{skills=>(maps:get(skills,P))#{repair=>100.0}},
    ?assert(yonder_context:duration_ms(1425,Expert)<yonder_context:duration_ms(1425,P)),
    Tired=Expert#{condition=>(maps:get(condition,Expert))#{stamina=>0.0}},
    ?assertEqual(2*yonder_context:duration_ms(1425,Expert),yonder_context:duration_ms(1425,Tired)),
    {ok,Validation}=yonder_expansion:plan(w([O]),P,1425,T,epoch(),fun()->0 end,validate),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Validation))),
    {ok,Done}=plan(O,P,T),
    {ok,Same}=yonder_expansion:plan(w([O]),P,1425,T,epoch(),fun()->0 end,fail),
    ?assertEqual(Done,Same).

repairs_stop_at_zero_and_revalidate_material_state_access_and_distance_test()->
    O=(fence(stone_fence))#{construction=>(section(stone_fence))#{damage=>5}},T={edge,h,10,10},
    Material=i(1,brick,40.0,20.0),P=p([Material]),
    {ok,Done}=plan(O,P,T),Fixed=out(Done),
    ?assertEqual(0,maps:get(damage,maps:get(construction,Fixed))),
    ?assertNot(lists:keymember(1425,1,yonder_expansion:actions(w([Fixed]),P,T))),
    ?assertMatch({error,_},plan(Fixed,P,T)),
    [?assertMatch({error,_},plan(O,Other,T))||Other<-[p([]),p([Material#{damage=>100}]),p([i(1,rock,40.0,20.0)]),P#{x=>30.0},P#{mine_cell=>7}]],
    [?assertMatch({error,_},plan(O#{construction=>S},P,T))||S<-[(section(stone_fence))#{progress=>9},(section(stone_fence))#{damage=>100}]],
    Locked=O#{construction=>(maps:get(construction,O))#{fitted_lock=>(i(2,lock,40.0,0.5))#{lock_id=>555}}},
    ?assertMatch({error,<<"You need a matching key">>},plan(Locked,P,T)),
    ?assertMatch({ok,_},plan(Locked,p([Material,(i(3,key,40.0,0.05))#{lock_id=>555}]),T)).

metal_gates_require_the_matching_metal_test()->
    O=(fence(metal_gate))#{construction=>(section(metal_gate))#{material=>copper}},T={edge,h,10,10},
    Iron=(i(1,metal,40.0,2.0))#{material=>iron},Copper=Iron#{material=>copper},
    {error,Error}=plan(O,p([Iron]),T),?assertNotEqual(nomatch,binary:match(Error,<<"copper">>)),
    Wrong=p([Iron,Copper#{id=>3}]),
    ?assertNot(lists:keymember(1425,1,yonder_expansion:actions(w([O]),Wrong,T))),
    ?assertMatch({error,_},plan(O,Wrong,T)),
    {ok,Plan}=plan(O,p([Copper]),T),
    ?assert(maps:get(blacksmithing,maps:get(skills,maps:get(player,Plan)))>1.0).

repair_settles_target_decay_and_preserves_other_sections_and_stored_preconditions_test()->
    Old=house(timber_wall,wooden_roof),Epoch=epoch(),Now=Epoch+86400000,
    Current=Old#{yaw=>1.0},Id=maps:get(id,Old),P=p([i(1,plank,40.0,2.0)]),
    W=(w([Current]))#{stored_items=>#{Id=>Old}},
    {ok,Plan}=yonder_expansion:plan(W,P,1425,{edge,h,10,10},Now,fun()->0 end,success),
    Settled=yonder_decay:structures(Current,Now),New=out(Plan),
    ?assertEqual(maps:get(roofs,Current),maps:get(roofs,New)),
    ?assertEqual(maps:get(damage,maps:get({h,10,10},maps:get(sections,Settled)))-10,
        maps:get(damage,maps:get({h,10,10},maps:get(sections,New)))),
    ?assertEqual([{Id,Old}],maps:get(expected_ground,Plan)),
    ?assertEqual([{Id,Old}],maps:get(read_ground,Plan)),
    ?assertEqual(1.0,maps:get(yaw,New)),
    ?assertNot(maps:is_key(decay_state,maps:get({h,10,10},maps:get(sections,New)))).

repair_material_and_section_share_one_stale_checked_transaction_test()->
    O=fence(stone_fence),Material=i(1,brick,40.0,40.0),P=p([Material]),
    {ok,Plan}=plan(O,P,{edge,h,10,10}),
    Actor=maps:get(entity_id,P),Id=maps:get(id,O),Mid=maps:get(id,Material),
    Rows=#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        Id=>row(Id,item,null,yonder_transfer_pg:item_payload(O)),
        Mid=>row(Mid,item,Actor,yonder_transfer_pg:item_payload(Material))},
    Request=fun(R)->yonder_expansion_pg:request(<<"world">>,1,<<"repair">>,
        crypto:hash(sha256,<<"repair">>),Plan,R,#{}) end,
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=Request(Rows),
    ?assertEqual(lists:sort([Actor,Id,Mid]),lists:sort([LockId||{LockId,_,_}<-Locks])),
    ?assertEqual(lists:sort([Actor,Id,Mid]),lists:sort([maps:get(id,R)||{put,R}<-Writes])),
    Changed=Rows#{Id=>(maps:get(Id,Rows))#{payload=>yonder_transfer_pg:item_payload(O#{yaw=>2.0})}},
    ?assertMatch({error,_},Request(Changed)),
    Used=Rows#{Mid=>(maps:get(Mid,Rows))#{payload=>yonder_transfer_pg:item_payload(Material#{weight=>20.0})}},
    ?assertMatch({error,_},Request(Used)).

row(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,
    revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
    payload_version=>1,deleted=>false,buried=>false}.
