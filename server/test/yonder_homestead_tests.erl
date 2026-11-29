-module(yonder_homestead_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->erlang:system_time(millisecond).
i(Id,T)->yonder_item:new(Id,T,80.0).
i(Id,T,Kg)->(i(Id,T))#{weight=>float(Kg)}.
p(Is)->(yonder_player:new(<<"homesteader">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>0}.
w(Is)->#{width=>40,height=>40,walls=>#{},items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
plan(P,A,Roll)->Now=now_ms(),yonder_craft_test_support:complete(w([]),
    yonder_expansion:plan(w([]),P,A,{inv,2},Now,fun()->999 end,Roll),Now,Roll).
made(Plan)->{ok,I}=yonder_player:item_by_id(maps:get(player,Plan),999),I.
mass(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P)]).
fixture(A)->
    R=yonder_catalogue:recipe(A),Tool=maps:get(tool,R),
    Primary=i(2,maps:get(material,R),maps:get(consume_kg,R)),
    Wood=case maps:get(inherit_material,R,false) of true->Primary#{material=>oak};false->Primary end,
    Extras=[i(N,T,Kg)||{{T,Kg},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(3,2+length(maps:get(extra,R,[]))))],
    Tools=[i(N,T)||{T,N}<-lists:zip(maps:get(tools,R,[]),lists:seq(30,29+length(maps:get(tools,R,[]))))],
    P=p((case Tool of hand->[];_->[i(1,Tool)] end)++[Wood]++Extras++Tools),
    P#{selected=>case Tool of hand->none;_->0 end,skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))}.

append_only_roster_test()->
    Types=yonder_homestead:types(),?assertEqual(24,length(Types)),
    ?assertEqual(lists:seq(441,464),[yonder_catalogue:type_id(T)||T<-Types]),
    ?assertEqual(Types,[maps:get(product,yonder_catalogue:recipe(A))||A<-lists:seq(1700,1723)]),
    ?assertEqual(352,yonder_catalogue:type_id(reed_basket)),
    ?assertEqual(353,yonder_catalogue:type_id(reed_mat)),
    ?assertEqual(440,yonder_catalogue:type_id(unfired_clay_rattle)),
    As=[A||#{action:=A}<-yonder_catalogue:recipes()],?assertEqual(length(As),length(lists:usort(As))).

all_recipes_use_normal_timed_crafting_and_conserve_mass_test()->
    lists:foreach(fun(A)->
        P=fixture(A),R=yonder_catalogue:recipe(A),
        ?assert(lists:keymember(A,1,yonder_expansion:actions(w([]),P,{inv,2}))),
        ?assertEqual(1,yonder_expansion:group(A)),
        ?assert(yonder_context:duration_ms(A,P)>=15000),
        {ok,Plan}=plan(P,A,success),Out=made(Plan),
        ?assertEqual(maps:get(product,R),maps:get(type,Out)),
        ?assert(abs(mass(P)-mass(maps:get(player,Plan)))<0.000001),
        ?assert(abs(yonder_item:weight(Out)-yonder_item:default_weight(maps:get(type,Out)))<0.000001),
        ?assertEqual(case maps:get(inherit_material,R,false) of true->oak;false->yonder_item:default_material(maps:get(product,R)) end,yonder_item:material(Out)),
        case maps:get(tool,R) of hand->ok;_->
            {ok,Worn}=yonder_player:item_by_id(maps:get(player,Plan),1),?assert(exact_damage(Worn)>0) end,
        {ok,Failed}=plan(P,A,fail),After=maps:get(player,Failed),
        ?assertEqual(none,yonder_player:item_by_id(After,999)),
        ?assert(abs(mass(P)-mass(After))<0.000001),
        ?assertMatch({ok,_},plan(After,A,success))
    end,lists:seq(1700,1723)).

foraged_fragments_and_missing_materials_test()->
    P=p([i(1,crude_knife),i(2,reeds,0.2),i(3,reeds,0.2),i(4,reeds,0.2),i(5,reeds,0.2),i(6,reeds,0.2),i(7,fibre,0.1)]),
    {ok,Plan}=plan(P,1700,success),?assertEqual(sleeping_mat,maps:get(type,made(Plan))),
    {error,Why}=plan(P#{inventory=>lists:droplast(maps:get(inventory,P))},1700,success),
    ?assertNotEqual(nomatch,binary:match(Why,<<"fibre">>)),
    ?assertNotEqual(nomatch,binary:match(Why,<<"0.1">>)),
    Wrong=P#{inventory=>[i(1,rock)|tl(maps:get(inventory,P))]},
    ?assertMatch({error,_},plan(Wrong,1700,success)),
    Advanced=fixture(1716),
    ?assertMatch({error,<<"Carry an intact metal chisel">>},plan(Advanced#{inventory=>[I||I<-maps:get(inventory,Advanced),maps:get(type,I)=/=metal_chisel]},1716,success)).

expensive_recipes_weight_all_consumed_material_quality_test()->
    P0=fixture(1722),
    P=P0#{inventory=>[I#{quality=>case maps:get(id,I) of 2->100.0;_->10.0 end}||I<-maps:get(inventory,P0)]},
    {ok,Plan}=plan(P,1722,validate),
    ?assert(abs(maps:get(quality,made(Plan))-(2*100+21*10)/23)<0.000001).

dry_storage_filters_limits_and_normal_transfers_test()->
    lists:foreach(fun({T,Kind,Cap})->
        C=at(i(10,T)),Cargo=i(11,Kind,Cap),W=w([C]),
        ?assert(yonder_item:is_container(C)),
        {ok,Plan}=yonder_container:store(W,p([Cargo]),10,11,now_ms()),
        [{put,Full}]=maps:get(ground,Plan),?assertEqual([maps:without([last_decay_ms],Cargo)],[maps:without([last_decay_ms,decay_resume_ms],Stored)||Stored<-yonder_item:contents(Full)]),
        ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
        ?assertMatch({error,_},yonder_container:store(w([Full]),p([i(12,Kind,0.01)]),10,12,now_ms())),
        [?assertMatch({error,_},yonder_container:store(W,p([i(12,Invalid)]),10,12,now_ms()))||Invalid<-[water,ink,wooden_cup]],
        ?assertNot(yonder_water:can_fill(C)),
        ?assertNotEqual(<<>>,iolist_to_binary(yonder_homestead:describe(C)))
    end,[{foraging_tray,reeds,8.0},{storage_crate,rock,80.0},{grain_sack,wheat,30.0},
         {log_rack,log,160.0},{carved_chest,rock,120.0}]),
    ?assertNot(yonder_water:can_store(i(10,grain_sack),i(12,rock))),
    ?assertNot(yonder_water:can_store(i(10,log_rack),i(12,garment_cloth))),
    ?assert(yonder_water:can_store(i(10,grain_sack),i(12,garden_seed))),
    FullSlots=(at(i(10,storage_crate)))#{contents=>[i(N,rock,0.1)||N<-lists:seq(100,159)]},
    ?assertMatch({error,<<"Containers hold at most 60 items">>},yonder_container:store(w([FullSlots]),p([i(12,rock)]),10,12,now_ms())).

fluid_fill_transfer_and_no_mixing_test()->
    Wet=(w([]))#{corners=>maps:map(fun(_,{_,T,R})->{-10,T,R} end,maps:get(corners,w([])))},
    lists:foreach(fun({T,Cap})->
        C=i(10,T),?assert(yonder_item:is_container(C)),
        ?assertEqual(round(Cap*1000000),yonder_fluids:capacity(C)),
        ?assertEqual(Cap,yonder_water:capacity(C)),
        P=p([C]),?assert(lists:keymember(901,1,yonder_expansion:actions(Wet,P,{tile,10,10}))),
        {ok,Fill}=yonder_expansion:plan(Wet,P,901,{tile,10,10},now_ms(),fun()->11 end,success),
        {ok,Full}=yonder_player:item_by_id(maps:get(player,Fill),10),
        ?assertEqual(Cap,yonder_water:volume(Full)),
        ?assertNot(yonder_water:can_fill(Full)),
        ?assertNot(yonder_water:can_store(Full,i(12,water,0.01))),
        ?assertNot(yonder_water:can_store(C,i(12,rock))),
        Cup=i(20,wooden_cup),
        {Left,FilledCup,250000}=yonder_fluids:pour(Full,Cup,water,fun()->21 end,now_ms()),
        ?assertEqual(round(Cap*1000000),yonder_fluids:volume(Left)+yonder_fluids:volume(FilledCup)),
        ?assertThrow(<<"Different fluids cannot be mixed">>,yonder_fluids:pour(Full,Cup#{ink_ul=>1,ink_ql=>80.0},water,fun()->21 end,now_ms()))
    end,[{wooden_bowl,0.75},{wooden_cup,0.25},{clay_jar,8.0},{clay_pitcher,2.0},{stone_basin,20.0}]).

carved_chest_uses_existing_locks_test()->
    C=at(i(10,carved_chest)),Lock=i(1,lock),
    {ok,Fit}=yonder_expansion:plan(w([C]),p([Lock]),1250,{item,10},now_ms(),fun()->999 end,success),
    [{put,Locked}]=maps:get(ground,Fit),
    ?assertEqual(maps:remove(last_decay_ms,Lock),maps:remove(last_decay_ms,yonder_lock:lock(Locked))),
    ?assertMatch({error,_},yonder_container:store(w([Locked]),p([i(12,rock)]),10,12,now_ms())),
    Key=(i(2,key))#{lock_id=>maps:get(lock_id,Lock)},
    ?assertMatch({ok,_},yonder_container:store(w([Locked]),p([Key,i(12,rock)]),10,12,now_ms())).

named_markers_and_standard_are_repairable_test()->
    lists:foreach(fun({A,Tool})->
        {ok,Crafted}=plan(fixture(A),A,success),I=made(Crafted),
        ?assert(maps:is_key(identity,I)),
        P=p([i(1,Tool),I#{damage=>10}]),
        {ok,Named}=yonder_identity_actions:plan(w([]),P,1400,999,<<"North village">>,now_ms(),success),
        ?assertEqual(<<"North village">>,yonder_item_identity:name(made(Named))),
        {ok,Repaired}=yonder_identity_actions:plan(w([]),maps:get(player,Named),1402,999,<<>>,now_ms(),success),
        ?assertEqual(9,yonder_item:damage(made(Repaired)))
    end,[{1707,mallet},{1717,mallet},{1721,mallet},{1723,sewing_needle}]).

chest_and_crate_accept_existing_storage_traps_test()->
    lists:foreach(fun(T)->
        Trap=i(1,trap_thorn_lash),C=i(2,T),P=p([Trap,C]),
        ?assert(lists:keymember(1600,1,yonder_expansion:actions(w([]),P,{inv,2}))),
        {ok,Plan}=yonder_expansion:plan(w([]),P,1600,{inv,2},now_ms(),fun()->999 end,success),
        After=maps:get(player,Plan),{ok,Trapped}=yonder_player:item_by_id(After,2),
        ?assert(yonder_trap:armed(yonder_trap:storage(Trapped),now_ms())),
        ?assertEqual(none,yonder_player:item_by_id(After,1)),
        ?assertEqual([],yonder_item:contents(Trapped))
    end,[storage_crate,carved_chest]).

static_furnishings_use_one_render_part_and_no_special_jobs_test()->
    lists:foreach(fun(T)->
        I=at(i(10,T)),P=p([]),
        ?assertEqual(1,length(yonder_expansion:render(I,now_ms()))),
        ?assertNot(yonder_primitive:needs_decay_job(I)),
        ?assertNot(yonder_trap:needs_job(I)),
        ?assert(lists:keymember(400,1,yonder_expansion:actions(w([I]),P,{item,10}))),
        {ok,Drop}=yonder_transfer:drop(p([i(10,T)]),10,{10,10,0.5,0.5}),
        [{put,Placed}]=maps:get(ground,Drop),?assertEqual(T,maps:get(type,Placed))
    end,yonder_homestead:types()).

exact_damage(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
