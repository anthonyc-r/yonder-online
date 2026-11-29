-module(yonder_craft_project_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(Id,T,K)->yonder_item:new(Id,T,80.0,K).
p(Inv)->(yonder_player:new(<<"project-test">>,{10.5,10.5}))#{id=>1,entity_id=>1,inventory=>Inv,selected=>0,
    skills=>maps:from_list([{S,100.0}||S<-yonder_catalogue:skills()])}.
w()->#{width=>32,height=>32,items=>#{}}.
select(P,Id)->{ok,N}=yonder_player:item_index(P,Id),yonder_player:select(P,N).
recipe(A)->yonder_catalogue:recipe(A).
project(P)->hd([I||#{type:=unfinished_craft}=I<-maps:get(inventory,P)]).
start(P,R,Target,Roll)->yonder_craft_project:start(w(),P,R,{inv,Target},now_ms(),fun()->99999 end,Roll,
    (yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>now_ms()}).
close(A,B)->?assert(abs(A-B)<0.00001).
sum_bill(R)->lists:foldl(fun({T,K},Acc)->Acc#{T=>maps:get(T,Acc,0.0)+K} end,#{},
    lists:append(maps:get(bundles,maps:get(staged,R)))).
prepared(R)->
    Bill=sum_bill(R),Types=lists:usort([maps:get(tool,R)|maps:get(tools,R,[])]++maps:keys(Bill)),
    Inv=[i(N,T,maps:get(T,Bill,yonder_item:default_weight(T)))||{N,T}<-lists:zip(lists:seq(1,length(Types)),Types)],
    [Tool]=[I||I<-Inv,maps:get(type,I)=:=maps:get(tool,R)],
    [Target]=[I||I<-Inv,maps:get(type,I)=:=maps:get(material,R)],
    {select(p(Inv),maps:get(id,Tool)),maps:get(id,Target)}.
finish(P,Id,Roll)->
    {ok,I}=yonder_player:item_by_id(P,Id),
    case maps:get(type,I) of
        unfinished_craft->
            [[{T,_}|_]|_]=maps:get(bundles,maps:get(craft_project,I)),
            [Material|_]=[M||M<-maps:get(inventory,P),maps:get(type,M)=:=T],
            Active=select(P,maps:get(id,Material)),
            {ok,Plan}=yonder_craft_project:plan(w(),Active,{inv,Id},now_ms(),fun()->error(unexpected_alloc) end,Roll),
            finish(maps:get(player,Plan),Id,Roll);
        _->{P,I}
    end.

all_90_recipes_start_and_finish_test_()->{timeout,60,fun()->
    Rs=[R||R<-yonder_catalogue:recipes(),maps:is_key(staged,R)],
    ?assertEqual(90,length(Rs)),
    lists:foreach(fun(R)->
        {P,Target}=prepared(R),Plan=start(P,R,Target,validate),After=maps:get(player,Plan),I=project(After),
        ?assertEqual(unfinished_craft,maps:get(type,I)),
        ?assertEqual(maps:get(product,R),maps:get(product,maps:get(craft_project,I))),
        ?assertEqual(false,yonder_item:is_container(I)),
        ?assertEqual(1,maps:get(revision,maps:get(craft_project,I))),
        {Done,Out}=finish(After,maps:get(id,I),validate),
        ?assertEqual(maps:get(product,R),maps:get(type,Out)),
        ?assertEqual(maps:get(id,I),maps:get(id,Out)),
        ?assertNot(maps:is_key(craft_project,Out)),
        Mass=lists:sum(maps:values(sum_bill(R))),close(Mass,yonder_item:body_weight(Out)),
        ?assert(lists:all(fun(T)->not lists:any(fun(J)->maps:get(type,J)=:=T end,maps:get(inventory,Done)) end,maps:keys(sum_bill(R)))),
        case maps:find(identity,I) of {ok,D}->?assertNot(maps:is_key(created,D)),?assert(maps:is_key(created,maps:get(identity,Out)));error->ok end,
        case lists:member(maps:get(type,Out),yonder_trap:types()) of true->close(Mass,maps:get(trap_unit_kg,Out));false->ok end
    end,Rs)
end}.

starter_needs_only_current_bundle_and_describes_remainder_test()->
    P=p([i(1,mallet,1.1),i(2,plank,2.0),i(3,large_nail,0.05)]),
    I=project(maps:get(player,start(P,recipe(301),2,validate))),
    close(2.05,yonder_item:weight(I)),
    ?assertEqual(<<" Needs 4 planks and 4 large nails to complete.">>,yonder_craft_project:describe(I)),
    ?assertEqual([],maps:get(bundles,maps:get(craft_project,I))--lists:duplicate(4,[{plank,2.0},{large_nail,0.05}])).

separate_stacks_selected_first_and_surplus_survives_test()->
    Low=(i(2,plank,1.0))#{quality=>10.0},High=(i(8,plank,1.5))#{quality=>90.0},Other=i(3,plank,8.0),
    P=p([i(1,mallet,1.1),Low,Other,High,i(4,large_nail,0.25)]),
    N=maps:get(player,start(P,recipe(301),8,validate)),
    I=project(N),close((1.5*90+0.5*10+0.05*80)/2.05,maps:get(quality,I)),
    ?assertEqual(none,yonder_player:item_by_id(N,8)),
    {ok,Left}=yonder_player:item_by_id(N,2),close(0.5,yonder_item:weight(Left)),
    {ok,Untouched}=yonder_player:item_by_id(N,3),?assertEqual(Other,Untouched).

activated_binder_is_used_first_on_continue_test()->
    {P,T}=prepared(recipe(301)),N0=maps:get(player,start(P,recipe(301),T,validate)),
    High=(i(77,large_nail,0.05))#{quality=>95.0},N=yonder_player:add_item(N0,High),I=project(N),
    {ok,Plan}=yonder_craft_project:plan(w(),select(N,77),{inv,maps:get(id,I)},now_ms(),fun()->0 end,validate),
    ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Plan),77)).

failed_attempt_damages_only_bundle_and_keeps_project_test()->
    {P,T}=prepared(recipe(301)),Failed=start(P,recipe(301),T,fail),
    ?assertEqual([], [I||#{type:=unfinished_craft}=I<-maps:get(inventory,maps:get(player,Failed))]),
    {ok,Mat}=yonder_player:item_by_id(maps:get(player,Failed),T),close(10.0,yonder_item:weight(Mat)),?assertEqual(1,yonder_item:damage(Mat)),
    N=maps:get(player,start(P,recipe(301),T,validate)),I=project(N),
    [Plank|_]=[J||#{type:=plank}=J<-maps:get(inventory,N)],Active=select(N,maps:get(id,Plank)),
    {ok,Fail}=yonder_craft_project:plan(w(),Active,{inv,maps:get(id,I)},now_ms(),fun()->0 end,fail),
    {ok,Same}=yonder_player:item_by_id(maps:get(player,Fail),maps:get(id,I)),?assertEqual(I,Same).

continuation_requires_tools_and_names_missing_material_test()->
    P=p([i(1,mallet,1.1),i(2,plank,4.0),i(3,large_nail,0.05)]),
    N=maps:get(player,start(P,recipe(301),2,validate)),I=project(N),Active=select(N,2),
    ?assertMatch([{2160,_}],yonder_craft_project:actions(w(),Active,{inv,maps:get(id,I)})),
    {error,Error}=yonder_craft_project:plan(w(),Active,{inv,maps:get(id,I)},now_ms(),fun()->0 end,validate),
    ?assertNotEqual(nomatch,binary:match(Error,<<"large nail">>)),
    {ok,_,NoTool}=yonder_player:take_id(Active,1),
    ?assertMatch({error,<<"Carry an intact mallet">>},yonder_craft_project:plan(w(),NoTool,{inv,maps:get(id,I)},now_ms(),fun()->0 end,validate)).

tool_alias_and_mixed_wood_preserve_starter_species_test()->
    R=recipe(1717),{P0,T}=prepared(R),
    Inv=[case maps:get(type,J) of mallet->J#{type=>metal_hammer};plank->J#{weight=>2.0,material=>oak};_->J end||J<-maps:get(inventory,P0)],
    P=P0#{inventory=>Inv++[(i(78,plank,10.0))#{material=>pine}]},
    N=maps:get(player,start(P,R,T,validate)),
    {_,Out}=finish(N,maps:get(id,project(N)),validate),?assertEqual(oak,yonder_item:material(Out)).

reversed_consumed_starter_and_trap_finalization_test()->
    R=recipe(1482),{P,T}=prepared(R),
    Peg=maps:get(id,element(2,yonder_player:selected_item(P))),
    Reversed=select(P,T),N=maps:get(player,start(Reversed,R,Peg,validate)),
    {_,Out}=finish(N,maps:get(id,project(N)),validate),
    ?assertEqual(trap_tripline,maps:get(type,Out)),close(0.9,maps:get(trap_unit_kg,Out)).

metal_density_and_quality_use_actual_consumption_test()->
    R=recipe(1050),{P0,T}=prepared(R),
    Need=1.62*2.45*2.45,
    P=P0#{inventory=>[case maps:get(type,J) of mail_rings->J#{material=>gold,weight=>Need};_->J end||J<-maps:get(inventory,P0)]},
    N=maps:get(player,start(P,R,T,validate)),I=project(N),
    ?assertEqual(gold,yonder_item:material(I)),
    ?assertNotEqual(nomatch,binary:match(yonder_craft_project:describe(I),<<"3.72155 kg of gold mail rings">>)),
    {_,Out}=finish(N,maps:get(id,I),validate),close(Need+0.036+0.144,yonder_item:weight(Out)),
    ?assert(maps:get(quality,Out)<80.0).

gold_nails_consume_density_adjusted_actual_mass_test()->
    P=p([i(1,mallet,1.1),i(2,plank,2.0),(i(3,large_nail,0.1225))#{material=>gold}]),
    I=project(maps:get(player,start(P,recipe(301),2,validate))),close(2.1225,yonder_item:weight(I)).

alternative_finishing_material_and_any_order_test()->
    R=recipe(2041),{P0,T}=prepared(R),
    Inv=[J||J<-maps:get(inventory,P0),maps:get(type,J)=/=reeds],
    P=P0#{inventory=>[case maps:get(type,J) of fibre->J#{weight=>6.5};_->J end||J<-Inv]},
    N=maps:get(player,start(P,R,T,validate)),I=project(N),
    Fibre=hd([J||#{type:=fibre}=J<-maps:get(inventory,N)]),
    {ok,Plan}=yonder_craft_project:plan(w(),select(N,maps:get(id,Fibre)),{inv,maps:get(id,I)},now_ms(),fun()->0 end,validate),
    ?assertEqual(2,maps:get(revision,maps:get(craft_project,project(maps:get(player,Plan))))).

signature_rejects_changed_selection_or_project_test()->
    {P,T}=prepared(recipe(301)),N=maps:get(player,start(P,recipe(301),T,validate)),I=project(N),
    Plank=hd([J||#{type:=plank}=J<-maps:get(inventory,N)]),Active=select(N,maps:get(id,Plank)),Target={inv,maps:get(id,I)},
    {ok,Sig}=yonder_craft_project:signature(w(),Active,Target),
    ?assertEqual(ok,yonder_craft_project:validate_signature(w(),Active,Target,Sig)),
    Nail=hd([J||#{type:=large_nail}=J<-maps:get(inventory,N)]),
    ?assertMatch({error,_},yonder_craft_project:validate_signature(w(),select(N,maps:get(id,Nail)),Target,Sig)),
    {ok,Plan}=yonder_craft_project:plan(w(),Active,Target,now_ms(),fun()->0 end,validate),
    ?assertMatch({error,_},yonder_craft_project:validate_signature(w(),maps:get(player,Plan),Target,Sig)).

ground_continuation_preserves_location_and_expected_state_test()->
    {P,T}=prepared(recipe(301)),N=maps:get(player,start(P,recipe(301),T,validate)),I=project(N),Id=maps:get(id,I),
    {ok,_,Without}=yonder_player:take_id(N,Id),Ground=I#{tile_x=>10,tile_y=>10,ox=>0.4,oy=>0.6},
    Plank=hd([J||#{type:=plank}=J<-maps:get(inventory,Without)]),Active=select(Without,maps:get(id,Plank)),
    W=(w())#{items=>#{Id=>Ground}},
    {ok,Plan}=yonder_craft_project:plan(W,Active,{item,Id},now_ms(),fun()->0 end,validate),
    ?assertEqual([{Id,Ground}],maps:get(expected_ground,Plan)),
    [{put,Out}]=maps:get(ground,Plan),?assertEqual(maps:with([id,tile_x,tile_y,ox,oy],Ground),maps:with([id,tile_x,tile_y,ox,oy],Out)),
    ?assertMatch({error,_},yonder_craft_project:plan(W,Active#{x=>30.0},{item,Id},now_ms(),fun()->0 end,validate)),
    ?assertMatch({error,_},yonder_craft_project:plan(W,Active,{contained,Id},now_ms(),fun()->0 end,validate)).

saved_project_does_not_depend_on_catalogue_test()->
    {P,T}=prepared(recipe(301)),N=maps:get(player,start(P,recipe(301),T,validate)),I=project(N),
    #{item:=Body}=binary_to_term(yonder_transfer_pg:item_payload(I),[safe]),
    Saved=Body#{id=>maps:get(id,I)},?assertEqual(I,Saved),
    Project=maps:get(craft_project,Saved),R=maps:get(recipe,Project),
    Changed=Saved#{craft_project=>Project#{recipe=>R#{action=>65534}}},
    {ok,Loaded}=yonder_player:replace_id(N,maps:get(id,I),Changed),
    {_,Out}=finish(Loaded,maps:get(id,I),validate),?assertEqual(table,maps:get(type,Out)).

quality_tracks_actual_material_damage_and_different_workers_test()->
    P=(p([i(1,mallet,1.1),(i(2,plank,10.0))#{damage=>60},i(3,large_nail,0.25)])),
    N=maps:get(player,start(P,recipe(301),2,validate)),I=project(N),
    FirstQ=(2*56+0.05*80)/2.05,close(FirstQ,maps:get(quality,I)),
    Low=select(N#{skills=>(maps:get(skills,N))#{carpentry=>20.0},username=><<"second worker">>},2),
    {ok,Next}=yonder_craft_project:plan(w(),Low,{inv,maps:get(id,I)},now_ms(),fun()->0 end,validate),
    J=project(maps:get(player,Next)),close((FirstQ+20)/2,maps:get(quality,J)),
    ?assertEqual(<<"project-test">>,maps:get(maker_name,maps:get(identity,J))).

project_damage_dye_caps_and_identity_survive_completion_test()->
    R=recipe(1030),{P0,T}=prepared(R),
    P=P0#{inventory=>[case maps:get(type,J) of garment_cloth->J#{dye=>2};_->J end||J<-maps:get(inventory,P0)]},
    N=maps:get(player,start(P,R,T,validate)),I=project(N),
    {ok,Hurt}=yonder_player:replace_id(N,maps:get(id,I),I#{damage=>30}),
    {_,Out}=finish(Hurt,maps:get(id,I),validate),?assertEqual(30,yonder_item:damage(Out)),?assertEqual(2,maps:get(dye,Out)),
    {P2,T2}=prepared(recipe(1453)),N2=maps:get(player,start(P2,recipe(1453),T2,validate)),
    {_,Primitive}=finish(N2,maps:get(id,project(N2)),validate),?assert(maps:get(quality,Primitive)=<10.0).

alternative_material_can_finish_entire_project_test()->
    R=recipe(2041),{P0,T}=prepared(R),
    P=P0#{inventory=>[case maps:get(type,J) of fibre->J#{weight=>6.5};_->J end||J<-maps:get(inventory,P0),maps:get(type,J)=/=reeds]},
    N=maps:get(player,start(P,R,T,validate)),I=project(N),
    Out=finish_alternatives(N,maps:get(id,I)),?assertEqual(lean_to,maps:get(type,Out)),close(10.5,yonder_item:weight(Out)).

alternative_finishing_bundle_can_precede_unavailable_primary_test()->
    R=recipe(2041),{P,T}=prepared(R),N0=maps:get(player,start(P,R,T,validate)),I=project(N0),
    N=N0#{inventory=>[J||J<-maps:get(inventory,N0),not lists:member(maps:get(type,J),[stick,reeds])]},
    Added=yonder_player:add_item(N,i(70,fibre,1.0)),Active=select(Added,70),Target={inv,maps:get(id,I)},
    {ok,Sig}=yonder_craft_project:signature(w(),Active,Target),?assert(maps:get(index,Sig)>1),
    {ok,Plan}=yonder_craft_project:plan(w(),Active,Target,now_ms(),fun()->0 end,validate),
    CP=maps:get(craft_project,project(maps:get(player,Plan))),
    ?assertEqual(hd(maps:get(bundles,maps:get(craft_project,I))),hd(maps:get(bundles,CP))).
finish_alternatives(P,Id)->
    {ok,I}=yonder_player:item_by_id(P,Id),case maps:get(type,I) of
        unfinished_craft->CP=maps:get(craft_project,I),[[{T,_}|_]|_]=maps:get(bundles,CP),
            Types=maps:get(types,maps:get(T,maps:get(requirements,CP))),
            [Material|_]=[J||J<-maps:get(inventory,P),lists:member(maps:get(type,J),Types)],
            {ok,Plan}=yonder_craft_project:plan(w(),select(P,maps:get(id,Material)),{inv,Id},now_ms(),fun()->0 end,validate),
            finish_alternatives(maps:get(player,Plan),Id);
        _->I end.

base_timing_remains_snapshot_and_stamina_can_double_it_test()->
    lists:foreach(fun(A)->R=recipe(A),{P,T}=prepared(R),N=maps:get(player,start(P,R,T,validate)),I=project(N),
        Base=maps:get(duration_ms,R),?assertEqual(Base,yonder_craft_project:duration(w(),N,{inv,maps:get(id,I)})),
        ?assertEqual(Base,yonder_context:duration_ms(A,P)),
        Empty=P#{condition=>(maps:get(condition,P))#{stamina=>0.0}},
        ?assertEqual(2*Base,yonder_context:duration_ms(A,Empty)),
        close(2*Base,yonder_craft_project:duration(w(),Empty#{inventory=>maps:get(inventory,N)},{inv,maps:get(id,I)})*yonder_condition:stamina_duration_scale(Empty))
    end,[301,1453]).

cart_completion_does_not_start_pulling_or_limit_location_test()->
    R=recipe(2030),{P,T}=prepared(R),N=maps:get(player,start(P,R,T,validate)),Id=maps:get(id,project(N)),
    Ready=to_last(N,Id),I=project(Ready),[[{Type,_}|_]]=maps:get(bundles,maps:get(craft_project,I)),
    Material=hd([J||J<-maps:get(inventory,Ready),maps:get(type,J)=:=Type]),
    Active=select(Ready,maps:get(id,Material)),WithCart=yonder_player:add_item(Active,i(777,handcart,25.0)),
    ?assertMatch({ok,_},yonder_craft_project:plan(w(),WithCart,{inv,Id},now_ms(),fun()->0 end,validate)),
    ?assertMatch({ok,_},yonder_craft_project:plan(w(),Active#{mine_cell=>1},{inv,Id},now_ms(),fun()->0 end,validate)),
    {ok,Done}=yonder_craft_project:plan(w(),Active,{inv,Id},now_ms(),fun()->0 end,validate),
    ?assertEqual(0,yonder_cart:id(maps:get(player,Done))),
    ?assertMatch({ok,#{type:=handcart}},yonder_player:item_by_id(maps:get(player,Done),Id)).

ground_cart_completion_keeps_existing_pulled_cart_test()->
    R=recipe(2030),{P,T}=prepared(R),N=maps:get(player,start(P,R,T,validate)),Id=maps:get(id,project(N)),
    Ready=to_last(N,Id),I=project(Ready),[[{Type,_}|_]]=maps:get(bundles,maps:get(craft_project,I)),
    {ok,_,Without}=yonder_player:take_id(Ready,Id),
    Ground=I#{tile_x=>10,tile_y=>10,ox=>0.3,oy=>0.7},Cart=i(777,handcart,25.0),
    Material=hd([J||J<-maps:get(inventory,Without),maps:get(type,J)=:=Type]),
    Active=(select(yonder_player:add_item(Without,Cart),maps:get(id,Material)))#{cart_id=>777},W=(w())#{items=>#{Id=>Ground}},
    {ok,Done}=yonder_craft_project:plan(W,Active,{item,Id},now_ms(),fun()->0 end,validate),
    [{put,Finished}]=maps:get(ground,Done),After=maps:get(player,Done),
    ?assertEqual(handcart,maps:get(type,Finished)),?assertNot(maps:is_key(craft_project,Finished)),
    ?assertEqual(maps:with([id,tile_x,tile_y,ox,oy],Ground),maps:with([id,tile_x,tile_y,ox,oy],Finished)),
    ?assertEqual(777,yonder_cart:id(After)),?assertEqual({ok,Cart},yonder_player:item_by_id(After,777)),
    ?assertEqual(none,yonder_player:item_by_id(After,Id)).

to_last(P,Id)->
    {ok,I}=yonder_player:item_by_id(P,Id),case maps:get(bundles,maps:get(craft_project,I)) of
        [_]->P;
        [[{Type,_}|_]|_]->Material=hd([J||J<-maps:get(inventory,P),maps:get(type,J)=:=Type]),
            {ok,Plan}=yonder_craft_project:plan(w(),select(P,maps:get(id,Material)),{inv,Id},now_ms(),fun()->0 end,validate),
            to_last(maps:get(player,Plan),Id)
    end.

failed_ground_contribution_locks_project_against_concurrent_completion_test()->
    {P,T}=prepared(recipe(301)),N=maps:get(player,start(P,recipe(301),T,validate)),I=project(N),Id=maps:get(id,I),
    {ok,_,Without}=yonder_player:take_id(N,Id),
    Ground=(entity_item(I))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},Gid=maps:get(id,Ground),
    Actor=yonder_identity:entity(player,7),
    ActorP=Without#{entity_id=>Actor,inventory=>[entity_item(J)||J<-maps:get(inventory,Without)]},
    Plank=hd([J||#{type:=plank}=J<-maps:get(inventory,ActorP)]),Active=select(ActorP,maps:get(id,Plank)),
    W=(w())#{items=>#{Gid=>Ground}},
    {ok,Failed}=yonder_craft_project:plan(W,Active,{item,Gid},now_ms(),fun()->0 end,fail),
    ?assertEqual([{Gid,Ground}],maps:get(read_ground,Failed)),?assertEqual([],maps:get(ground,Failed)),
    Rows=maps:from_list([{Actor,row(Actor,player,null,yonder_transfer_pg:player_payload(Active))},
        {Gid,row(Gid,item,null,yonder_transfer_pg:item_payload(Ground))}]++
        [{maps:get(id,J),row(maps:get(id,J),item,Actor,yonder_transfer_pg:item_payload(J))}||J<-maps:get(inventory,Active)]),
    ?assertMatch({ok,_},request(Failed,Rows)),
    CP=maps:get(craft_project,Ground),Concurrent=Ground#{craft_project=>CP#{revision=>2}},
    Stale=Rows#{Gid=>(maps:get(Gid,Rows))#{revision=>2,payload=>yonder_transfer_pg:item_payload(Concurrent)}},
    ?assertMatch({error,_},request(Failed,Stale)).
entity_item(I)->I#{id=>yonder_identity:entity(item,maps:get(id,I))}.
row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"project">>,crypto:hash(sha256,<<"project">>),Plan,Rows,#{}).
