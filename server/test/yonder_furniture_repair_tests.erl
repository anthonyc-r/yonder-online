-module(yonder_furniture_repair_tests).
-include_lib("eunit/include/eunit.hrl").

%% Fixed future timestamps keep ordinary fixtures independent of lazy aging.
epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>epoch()}.
p(Is)->(yonder_player:new(<<"repairer">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0,session=>self(),combat_life=>9}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(I)->#{width=>32,height=>32,items=>#{maps:get(id,I)=>I}}.
damaged(T)->at((i(2,T))#{damage=>20}).
plan(W,P,I,Now,Roll)->yonder_identity_actions:plan(W,P,1402,maps:get(id,I),<<>>,Now,Roll).
validate(W,P,I,Tool)->yonder_identity_actions:validate(W,P,1402,maps:get(id,I),<<>>,maps:get(id,Tool)).
out(Plan,Id)->[I]=[I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=Id],I.
families()->[
    {[rough_table,rough_bench,rough_stool,brush_bed],[crude_knife,crafting_knife],carpentry},
    {[reed_mat,sleeping_mat],[crude_knife,crafting_knife],weaving},
    {[hide_bedroll],[crude_knife,crafting_knife],leatherworking},
    {[table,chair,bench,stool,bed,trestle_table,town_bench,storage_crate,carved_chest,garden_bench,potting_bench],
        [mallet,metal_hammer],carpentry},
    {[stone_plinth],[metal_chisel],masonry}].

nineteen_furniture_types_use_the_authored_tools_and_skills_test()->
    Types=lists:append([Ts||{Ts,_,_}<-families()]),?assertEqual(19,length(lists:usort(Types))),
    lists:foreach(fun({Ts,Tools,Skill})->lists:foreach(fun(T)->
        I=damaged(T),Id=maps:get(id,I),
        ?assert(yonder_furniture:repairable(I)),
        ?assertEqual({Tools,Skill},yonder_furniture:repair_spec(T)),
        ?assertEqual({Tools,Skill},yonder_item_identity:repair_spec(I)),
        lists:foreach(fun(ToolType)->Tool=i(3,ToolType),P=p([Tool]),
            ?assertEqual([{1402,<<"Repair">>}],yonder_identity_actions:actions(w(I),P,{item,Id})),
            ?assertEqual(ok,validate(w(I),P,I,Tool)),
            {ok,Plan}=plan(w(I),P,I,epoch(),success),
            ?assertEqual(19,yonder_item:damage(out(Plan,Id)))
        end,Tools)
    end,Ts) end,families()),
    [?assertNot(yonder_furniture:repairable(T))||T<-[rock,wooden_cup,ornate_chair,standing_mirror,chest,building_plan,rowboat]],
    lists:foreach(fun(T)->I=damaged(T),
        ?assertMatch({error,_},plan(w(I),p([i(3,mallet)]),I,epoch(),success))
    end,[rock,wooden_cup,standing_mirror,chest,building_plan]).

repair_keeps_existing_one_point_quality_skill_and_tool_costs_test()->
    I=(damaged(table))#{identity=>#{name=><<"Family table">>,maker=>99},yaw=>1.5},
    Tool=i(3,mallet),P=p([Tool]),Id=maps:get(id,I),
    {ok,Success}=plan(w(I),P,I,epoch(),success),After=maps:get(player,Success),N=out(Success,Id),
    ?assertEqual(19,yonder_item:damage(N)),?assert(abs(maps:get(quality,N)-79.9)<0.000001),
    ?assertEqual(maps:get(identity,I),maps:get(identity,N)),?assertEqual(1.5,maps:get(yaw,N)),
    ?assertEqual(maps:get(condition,P),maps:get(condition,After)),
    ?assert(maps:get(repair,maps:get(skills,After))>maps:get(repair,maps:get(skills,P))),
    {ok,Worn}=yonder_player:item_by_id(After,maps:get(id,Tool)),?assert(exact_damage(Worn)>0),
    ?assertEqual(5000,yonder_identity_actions:duration(1402,P)),
    ?assertEqual(round(5000*yonder_condition:stamina_duration_scale(P)),yonder_context:duration_ms(1402,P)),
    {ok,NoFailure}=plan(w(I),P,I,epoch(),fail),?assertEqual(Success,NoFailure),
    Expert=P#{skills=>(maps:get(skills,P))#{repair=>100.0}},
    {ok,Fine}=plan(w(I),Expert,I,epoch(),success),
    ?assert(abs(maps:get(quality,out(Fine,Id))-79.98)<0.000001),
    Low=I#{quality=>1.0},{ok,Floor}=plan(w(Low),P,Low,epoch(),success),
    ?assertEqual(1.0,maps:get(quality,out(Floor,Id))).

ground_repair_does_not_grant_name_or_inscription_access_test()->
    I=damaged(carved_chest),P=p([i(3,mallet)]),Id=maps:get(id,I),
    [?assertMatch({error,_},yonder_identity_actions:validate(w(I),P,A,Id,<<"Mine">>,maps:get(id,i(3,mallet))))
        ||A<-[1400,1401]],
    ?assertEqual([{1402,<<"Repair">>}],yonder_identity_actions:actions(w(I),P,{item,Id})),
    ?assertEqual([],yonder_identity_actions:actions(w(I#{damage=>0}),P,{item,Id})).

ground_permissions_and_tool_identity_are_revalidated_test()->
    I=damaged(storage_crate),Tool=i(3,mallet),P=p([Tool]),
    ?assertEqual(ok,validate(w(I),P,I,Tool)),
    [?assertMatch({error,_},plan(w(Bad),P,Bad,epoch(),success))||Bad<-[
        I#{fixed=>true},I#{ship_id=>99},I#{tile_x=>30},I#{mine_cell=>7},maps:remove(tile_x,I)]],
    ?assertMatch({error,_},plan(w(I),P#{x=>30.0},I,epoch(),success)),
    ?assertMatch({error,_},plan(#{width=>32,height=>32,items=>#{}},P,I,epoch(),success)),
    ?assertMatch({error,_},validate(w(I),p([i(4,mallet)]),I,Tool)),
    ?assertMatch({error,_},validate(w(I),p([Tool#{damage=>100}]),I,Tool)),
    ?assertMatch({error,_},plan(w(I),p([i(3,sewing_needle)]),I,epoch(),success)),
    Lock=(i(6,lock))#{lock_id=>777},Key=(i(7,key))#{lock_id=>777},Locked=I#{fitted_lock=>Lock},
    ?assertEqual(ok,validate(w(Locked),p([Tool,Key]),Locked,Tool)),
    ?assertMatch({error,_},plan(w(Locked),P,Locked,epoch(),success)),
    Trap=(i(8,trap_thorn_lash))#{trap=>#{state=>armed,expires=>epoch()+10000}},
    ?assertMatch({error,_},plan(w(I#{fitted_trap=>Trap}),P,I,epoch(),success)),
    %% The existing identity job follows the same object if its actor picks it up.
    Carried=yonder_item:strip_world(I),
    ?assertMatch({ok,_},plan(#{items=>#{}},p([Tool,Carried]),Carried,epoch(),success)),
    ?assertMatch({error,_},validate(w(I),p([(i(9,carved_chest))#{contents=>[Tool]}]),I,Tool)).

repair_settles_and_preserves_storage_props_water_flowers_and_lamp_fuel_test()->
    Now=epoch()+1250,Water=(i(5,water))#{weight=>0.25},Cup=(i(4,wooden_cup))#{contents=>[Water]},
    Lamp=(i(6,clay_lamp))#{lit=>true,fuel_ms=>60000,heat_tick=>epoch(),temperature=>20.0},
    Floral=#{colour=>{0.9,0.4,0.2},species=>daisy,genes=>#{red=>{1,1}}},
    Frame=(i(7,pressed_flower_frame))#{floral=>Floral},Cargo=i(8,rock),
    I=(damaged(storage_crate))#{yaw=>math:pi()/2,contents=>[Cargo],surface_items=>#{1=>Cup,2=>Lamp,3=>Frame}},
    {ok,Plan}=plan(w(I),p([i(3,mallet)]),I,Now,success),N=out(Plan,maps:get(id,I)),
    Props=maps:get(surface_items,N),NC=maps:get(1,Props),NL=maps:get(2,Props),NF=maps:get(3,Props),
    ?assertEqual(math:pi()/2,maps:get(yaw,N)),?assertEqual(maps:get(id,Cup),maps:get(id,NC)),
    ?assertEqual(250000,yonder_fluids:volume(NC)),[NW]=yonder_item:contents(NC),
    ?assertEqual(maps:get(id,Water),maps:get(id,NW)),?assertEqual(Floral,maps:get(floral,NF)),
    ?assertEqual(58750,maps:get(fuel_ms,NL)),?assert(maps:get(lit,NL)),
    ?assertEqual([maps:get(id,Cargo)],[maps:get(id,C)||C<-yonder_item:contents(N)]),
    ?assertEqual(yonder_item:weight(I),yonder_item:weight(N)),
    ?assertEqual([maps:get(id,I)],[maps:get(id,C)||{put,C}<-maps:get(ground,Plan)]).

destroyed_parent_is_not_resurrected_and_expired_child_spills_once_test()->
    Tool=i(3,mallet),P=p([Tool]),Dead=(damaged(table))#{damage=>100},
    ?assertMatch({error,_},plan(w(Dead),P,Dead,epoch(),success)),
    Primitive=damaged(rough_table),Now=epoch()+2*yonder_primitive:decay_ms(),
    ?assertMatch({error,_},plan(w(Primitive),p([i(3,crude_knife)]),Primitive,Now,success)),
    Earlier=epoch()+yonder_primitive:decay_ms() div 100,
    {ok,Aged}=yonder_item:advance(Primitive,Earlier,[]),
    {ok,Maintained}=plan(w(Primitive),p([i(3,crude_knife)]),Primitive,Earlier,success),
    Repaired=out(Maintained,maps:get(id,Primitive)),
    ?assertEqual(yonder_item:damage(Aged)-1,yonder_item:damage(Repaired)),
    ?assertEqual(gone,yonder_item:advance(Repaired,Earlier+2*yonder_primitive:decay_ms(),[])),
    Water=(i(5,water))#{weight=>0.25},Cup=(i(4,wooden_cup))#{damage=>100,contents=>[Water]},
    I=(damaged(table))#{surface_items=>#{1=>Cup}},
    {ok,Plan}=plan(w(I),P,I,epoch(),success),N=out(Plan,maps:get(id,I)),
    ?assertNot(yonder_surface:occupied(N)),
    Spill=out(Plan,maps:get(id,Water)),?assertEqual(250000,yonder_fluids:volume(Spill)),
    ?assertEqual([maps:get(id,I),maps:get(id,Water)],lists:sort([maps:get(id,C)||{put,C}<-maps:get(ground,Plan)])),
    {ok,Again}=plan(w(N),maps:get(player,Plan),N,epoch(),success),
    ?assertEqual([maps:get(id,I)],[maps:get(id,C)||{put,C}<-maps:get(ground,Again)]).

repair_repeat_stops_when_finished_or_tool_breaks_test()->
    I=(damaged(table))#{damage=>2},Tool=i(3,mallet),P=p([Tool]),
    {ok,One}=plan(w(I),P,I,epoch(),success),N=out(One,maps:get(id,I)),
    ?assertEqual(ok,validate(w(N),maps:get(player,One),N,Tool)),
    {ok,Two}=plan(w(N),maps:get(player,One),N,epoch(),success),Fixed=out(Two,maps:get(id,I)),
    ?assertEqual(0,yonder_item:damage(Fixed)),
    ?assertMatch({error,<<"This item needs no repairs">>},validate(w(Fixed),maps:get(player,Two),Fixed,Tool)),
    {ok,Broken}=plan(w(I),p([Tool#{damage=>99,decay_state=>{99,99.49}}]),I,epoch(),success),
    ?assertMatch({error,_},validate(w(I),maps:get(player,Broken),I,Tool)).

other_seated_players_keep_their_claim_and_support_signature_test()->
    ets:new(yonder_rest_claims,[named_table,public,set]),
    try I=(damaged(town_bench))#{yaw=>1.5},Other=(p([]))#{id=>2},
        {ok,Claim}=yonder_rest:claim(maps:get(id,I),1,Other),
        {ok,Plan}=plan(w(I),p([i(3,mallet)]),I,epoch(),success),N=out(Plan,maps:get(id,I)),
        ?assertEqual(yonder_rest:signature(I),yonder_rest:signature(N)),
        ?assertEqual([Claim],yonder_rest:occupants(maps:get(id,I)))
    after ets:delete(yonder_rest_claims) end.

stored_parent_snapshot_and_nested_projection_reject_stale_payload_test()->
    Tool=i(3,mallet),P=p([Tool]),Actor=maps:get(entity_id,P),
    Water=(i(5,water))#{weight=>0.25},Cup=(i(4,wooden_cup))#{damage=>100,contents=>[Water]},
    Old=(damaged(table))#{surface_items=>#{1=>Cup}},Current=Old#{damage=>21},Id=maps:get(id,Old),
    {ok,Plan}=plan((w(Current))#{stored_items=>#{Id=>Old}},P,Current,epoch(),success),
    ?assertEqual([{Id,Old}],maps:get(expected_ground,Plan)),?assertEqual([{Id,Old}],maps:get(read_ground,Plan)),
    Rows=rows_tree(Old,null,rows_tree(Tool,Actor,#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))})),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    ?assert(lists:member({delete,maps:get(id,Cup)},Writes)),
    [SavedWater]=[R||{put,#{id:=Cid}=R}<-Writes,Cid=:=maps:get(id,Water)],
    ?assertEqual(null,maps:get(container_id,SavedWater)),
    Ids=[case X of {put,R}->maps:get(id,R);{delete,Cid}->Cid end||X<-Writes],
    ?assertEqual(length(Ids),length(lists:usort(Ids))),
    Changed=Rows#{Id=>(maps:get(Id,Rows))#{payload=>yonder_transfer_pg:item_payload(Old#{yaw=>2.0})}},
    ?assertMatch({error,_},request(Plan,Changed)).

launched_ship_repair_keeps_existing_access_and_disabled_hull_rules_test()->
    Tool=i(3,mallet),P=p([Tool]),Id=maps:get(id,i(2,rowboat)),
    Ship=yonder_vessel:new(Id,rowboat,{42.0,42.0},0.0,epoch()),V=maps:get(vessel,Ship),
    Ready=Ship#{quality=>80.0,damage=>100,vessel=>V#{launched=>true,remaining=>[]}},
    ?assertEqual(ok,validate(w(Ready),P,Ready,Tool)),
    {ok,Plan}=plan(w(Ready),P,Ready,epoch(),success),
    ?assertEqual(99,yonder_item:damage(out(Plan,Id))),?assert(maps:get(vessel_action,Plan)),
    [?assertMatch({error,_},validate(w(Bad),P,Bad,Tool))||Bad<-[Ship,
        Ready#{vessel=>V#{launched=>true,speed=>1.0}},Ready#{vessel=>V#{launched=>true,helm=>2}}]],
    ?assertMatch({error,_},validate(w(Ready),P#{x=>0.0,y=>0.0},Ready,Tool)).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"repair">>,crypto:hash(sha256,<<"repair">>),Plan,Rows,#{}).
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
