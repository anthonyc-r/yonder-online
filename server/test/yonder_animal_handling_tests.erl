-module(yonder_animal_handling_tests).
-include_lib("eunit/include/eunit.hrl").

now_ms()->1000000000000.
animal(N,S)->yonder_animal:new(yonder_identity:entity(animal,N),S,{10.5,10.5},now_ms(),N).
rope()->yonder_item:new(yonder_identity:entity(item,1),rope,50.0).
player(Is)->(yonder_player:new(<<"horsekeeper">>,{10.5,10.5}))#{id=>yonder_identity:entity(player,1),
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
owned(I,P)->I#{animal=>(maps:get(animal,I))#{owner=>maps:get(entity_id,P)}}.
world(Is)->#{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),
    items_by_chunk=>#{{0,0}=>maps:from_keys([maps:get(id,I)||I<-Is],true)},
    walls=>#{},expansion_walls=>#{},trees=>#{},tree_at=>#{},width=>40,height=>40,
    corners=>maps:from_list([{{X,Y},{10,grass,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
act(P,I,A)->yonder_animal_actions:plan(world([I]),P,A,maps:get(id,I),0,<<>>,now_ms(),fun(_)->error(unexpected_allocation) end).
result({ok,Plan})->[{put,I}]=maps:get(ground,Plan),{maps:get(player,Plan),I,Plan}.
menu(P,I,A)->lists:keymember(A,1,yonder_animal_actions:actions(world([I]),P,{item,maps:get(id,I)})).
replica(P)->maps:merge(maps:with([id,x,y,yaw,mine_cell,ship_id,pending_death,leaving],P),yonder_animal_handling:replica(P)).
assert_free(I)->A=maps:get(animal,I),?assertEqual(0,maps:get(leader,A,0)),?assertEqual(0,maps:get(rider,A,0)).

lead_deactivate_follow_and_stop_test()->
    P=player([rope()]),I=animal(1,horse),?assert(menu(P,I,744)),
    {Leading,Led,Plan}=result(act(P,I,744)),
    ?assertEqual(maps:get(inventory,P),maps:get(inventory,Leading)),
    ?assertEqual([{maps:get(id,I),I}],maps:get(expected_ground,Plan)),
    Deactivated=yonder_animal_handling:normalize(Leading#{selected=>none}),
    ?assertEqual(maps:get(animal_lead,Leading),maps:get(animal_lead,Deactivated)),
    ?assert(menu(Deactivated,Led,745)),?assertNot(menu(Deactivated,Led,744)),
    Walking=replica(Deactivated#{x=>12.5}),
    ?assertMatch({_,{follow,{12.5,10.5}}},yonder_animal_handling:sim(Led,[Walking],now_ms()+500)),
    {move,Led,Followed}=yonder_animal_sim:step(world([Led]),Led,[Walking],now_ms()+500),
    ?assert(element(1,yonder_animal:position(Followed))>10.5),
    {Stopped,Free,_}=result(act(Deactivated,Led,745)),
    ?assertEqual(#{},maps:get(animal_lead,Stopped)),assert_free(Free).

rope_loss_releases_following_for_drop_storage_and_destruction_test()->
    {P,I,_}=result(act(player([rope()]),animal(1,rabbit),744)),
    Basket=(yonder_item:new(2,reed_basket,50.0))#{contents=>[rope()]},
    lists:foreach(fun(Inventory)->
        Changed=yonder_animal_handling:normalize(P#{inventory=>Inventory}),
        ?assertEqual(#{},maps:get(animal_lead,Changed)),
        {Free,stay}=yonder_animal_handling:sim(I,[replica(Changed)],now_ms()+1),assert_free(Free)
    end,[[],[Basket],[(rope())#{damage=>100}]]).

leading_requires_peaceful_owned_or_unowned_animal_and_activated_rope_test()->
    P=player([rope()]),I=animal(1,horse),
    Other=P#{id=>yonder_identity:entity(player,2),entity_id=>yonder_identity:entity(player,2)},
    Aggressive=I#{animal=>(maps:get(animal,I))#{pursuit=>#{phase=>chasing}}},
    Invalid=[{P#{selected=>none},I},{player([]),I},{player([(rope())#{damage=>100}]),I},
        {P,owned(I,Other)},{P,animal(2,wolf)},{P,Aggressive}],
    [?assertMatch({error,_},act(Actor,Target,744))||{Actor,Target}<-Invalid],
    [{Leading,Led,_}]=[result(act(P,I,744))],
    ?assertMatch({error,_},act(Other,Led,745)),
    ?assertMatch({error,_},act(Other,Led,744)),
    ?assertMatch({error,_},act(Leading,animal(3,dog),744)).

lead_menu_and_action_use_two_metre_actual_position_test()->
    Cases=[{{10.5,10.5},{11.0,10.5},true},       % Exactly two metres.
           {{10.5,10.5},{11.0001,10.5},false}, % Just beyond two metres.
           {{10.01,10.01},{10.99,10.99},false},% Same tile, far apart.
           {{10.9,10.5},{11.1,10.5},true}],    % Adjacent tiles, close together.
    lists:foreach(fun({{X,Y},Position,Reachable})->
        P=(player([rope()]))#{x=>X,y=>Y},I=yonder_animal:locate(animal(1,horse),Position),
        ?assert(yonder_context:item_in_reach(world([I]),P,I)),
        ?assertEqual(Reachable,menu(P,I,744)),
        case Reachable of
            true->?assertMatch({ok,_},act(P,I,744));
            false->?assertMatch({error,_},act(P,I,744))
        end
    end,Cases).

lead_rechecks_distance_after_player_or_animal_moves_test()->
    P=player([rope()]),I=yonder_animal:locate(animal(1,horse),{10.75,10.5}),
    ?assert(menu(P,I,744)),
    lists:foreach(fun({MovedPlayer,MovedAnimal})->
        ?assert(yonder_context:item_in_reach(world([MovedAnimal]),MovedPlayer,MovedAnimal)),
        ?assertNot(menu(MovedPlayer,MovedAnimal,744)),
        ?assertMatch({error,_},act(MovedPlayer,MovedAnimal,744))
    end,[{P#{x=>10.249},I},{P,yonder_animal:locate(I,{11.0001,10.5})}]).

stop_leading_remains_available_outside_lead_range_test()->
    {Leading,Led,_}=result(act(player([rope()]),animal(1,horse),744)),
    P=Leading#{x=>25.5,y=>25.5,selected=>none},I=yonder_animal:locate(Led,{2.5,2.5}),
    ?assertNot(yonder_context:item_in_reach(world([I]),P,I)),
    ?assert(menu(P,I,745)),
    {Stopped,Free,_}=result(act(P,I,745)),
    ?assertEqual(#{},maps:get(animal_lead,Stopped)),assert_free(Free).

leading_horse_can_be_ridden_after_deactivation_test()->
    {Leading,Led,_}=result(act(player([rope()]),animal(1,horse),744)),
    P=Leading#{selected=>none},?assert(menu(P,Led,746)),
    {Mounted,Horse,Plan}=result(act(P,Led,746)),
    ?assertEqual(maps:get(id,Horse),yonder_animal_handling:mount_id(Mounted)),
    ?assertEqual(#{},maps:get(animal_lead,Mounted)),
    ?assertEqual(0,maps:get(leader,maps:get(animal,Horse),0)),
    ?assertEqual(maps:get(entity_id,P),maps:get(rider,maps:get(animal,Horse))),
    ?assertEqual(maps:get(inventory,P),maps:get(inventory,Mounted)),
    ?assertMatch({ok,_},yonder_economy:apply_player(P,Plan)),
    ?assert(maps:get(animal_handling,Plan)),
    ?assert(menu(Mounted,Horse,747)),?assertNot(menu(Mounted,Horse,744)),
    ?assertEqual(yonder_animal_handling:mount_id(Mounted),yonder_animal_handling:mount_id(yonder_animal_handling:normalize(Mounted#{inventory=>[]}))).

ride_tamed_horse_and_dismount_at_current_player_location_test()->
    P=player([]),I=owned(animal(1,horse),P),?assert(menu(P,I,746)),
    {Mounted,Horse,_}=result(act(P,I,746)),
    Moved=Mounted#{x=>14.5,y=>12.5},
    {move,Horse,Carried}=yonder_animal_sim:step(world([Horse]),Horse,[replica(Moved)],now_ms()+500),
    ?assertEqual({14.5,12.5},yonder_animal:position(Carried)),
    {Dismounted,Free,_}=result(act(Moved,Carried,747)),
    ?assertEqual(0,yonder_animal_handling:mount_id(Dismounted)),
    ?assertEqual({14.5,12.5},yonder_animal:position(Free)),assert_free(Free).

ride_requires_adult_horse_ownership_or_lead_test()->
    P=player([rope()]),Other=P#{entity_id=>yonder_identity:entity(player,2)},I=animal(1,horse),
    Young=owned(I#{animal=>(maps:get(animal,I))#{born_at=>now_ms()}},P),
    [?assertMatch({error,_},act(P,Target,746))||Target<-[I,owned(I,Other),Young,owned(animal(2,dog),P)]],
    {Leading,_,_}=result(act(P,animal(3,rabbit),744)),
    ?assertMatch({error,_},act(Leading,owned(I,P),746)).

lead_and_ride_cannot_teleport_animals_through_barriers_test()->
    P=(player([rope()]))#{x=>10.75},Horse=yonder_animal:locate(owned(animal(1,horse),P),{11.25,10.5}),
    W=(world([Horse]))#{walls=>#{{v,11,10}=>wooden_wall}},
    ?assert(yonder_context:item_in_reach(W,P,Horse)),
    ?assert(menu(P,Horse,744)),?assertMatch({ok,_},act(P,Horse,744)),
    ?assertNot(lists:keymember(744,1,yonder_animal_actions:actions(W,P,{item,maps:get(id,Horse)}))),
    ?assertEqual({error,<<"A barrier separates you from the animal">>},yonder_animal_handling:plan(W,P,744,Horse,now_ms())),
    ?assertMatch({error,_},yonder_animal_handling:plan(W,P,746,Horse,now_ms())),
    {Mounted,Ridden,_}=result(yonder_animal_handling:plan(world([Horse]),P,746,Horse,now_ms())),
    ?assertEqual({maps:get(x,Mounted),maps:get(y,Mounted)},yonder_animal:position(Ridden)).

mount_speed_depends_on_expressed_genetics_test()->
    P=player([]),Base=owned(animal(1,horse),P),A=maps:get(animal,Base),G=maps:get(genes,A),
    Speed=fun(Gene)->I=Base#{animal=>A#{genes=>G#{speed=>Gene}}},
        {Mounted,_,_}=result(act(P,I,746)),yonder_animal_handling:speed(Mounted) end,
    ?assert(Speed({1,1})>Speed({0,0})),?assert(Speed({0,0})>Speed({-1,-1})),
    ?assertEqual(Speed({0,0}),Speed({1,0})).

mounted_motion_blocks_water_cliffs_mines_and_walls_test()->
    P0=player([]),{P,_,_}=result(act(P0,owned(animal(1,horse),P0),746)),
    Flat=fun(_,_) -> #{z=>1.0,gx=>0.0,gy=>0.0,swimming=>false,surface=>0} end,
    Clear=fun(_,To)->To end,NoMine=fun(_,_) -> false end,
    Forward=yonder_animal_handling:step(P,0.0,1.0,0.0,0.1,Flat,Clear,NoMine),
    ?assert(maps:get(y,Forward)>maps:get(y,P)),
    ?assertEqual(walking,yonder_locomotion:mode(Forward)),
    lists:foreach(fun(Sample)->
        ?assertEqual(P,yonder_animal_handling:step(P,0.0,1.0,0.0,0.1,Sample,Clear,NoMine))
    end,[fun(X,Y)->(Flat(X,Y))#{swimming=>true,z=>0.05} end,
        fun(X,Y)->(Flat(X,Y))#{gx=>1.0} end,fun(X,Y)->(Flat(X,Y))#{z=>-1.0} end]),
    ?assertEqual(P,yonder_animal_handling:step(P,0.0,1.0,0.0,0.1,Flat,Clear,fun(_,_) -> true end)),
    Blocked=yonder_animal_handling:step(P,0.0,1.0,0.0,0.1,Flat,fun(From,_)->From end,NoMine),
    ?assertEqual({maps:get(x,P),maps:get(y,P)},{maps:get(x,Blocked),maps:get(y,Blocked)}).

departures_clear_relations_and_missing_replicas_get_handoff_grace_test()->
    {P,I,_}=result(act(player([rope()]),animal(1,horse),744)),
    lists:foreach(fun(Flags)->
        Cleared=yonder_animal_handling:normalize(maps:merge(P,Flags)),
        ?assertEqual(#{},maps:get(animal_lead,Cleared))
    end,[#{leaving=>true},#{pending_death=>true},#{mine_cell=>1},#{ship_id=>1}]),
    {Waiting,stay}=yonder_animal_handling:sim(I,[],now_ms()+1),
    ?assertEqual(maps:get(entity_id,P),maps:get(leader,maps:get(animal,Waiting))),
    {Free,stay}=yonder_animal_handling:sim(Waiting,[],now_ms()+11000),assert_free(Free),
    {Rejoined,{follow,_}}=yonder_animal_handling:sim(Waiting,[replica(P)],now_ms()+9000),
    ?assertEqual(maps:get(entity_id,P),maps:get(leader,maps:get(animal,Rejoined))).

death_and_changed_horse_clear_mounted_player_state_test()->
    Base=player([]),{P,I,_}=result(act(Base,owned(animal(1,horse),Base),746)),
    lists:foreach(fun(Flags)->
        Cleared=yonder_animal_handling:normalize(maps:merge(P,Flags)),
        ?assertEqual(0,yonder_animal_handling:mount_id(Cleared))
    end,[#{leaving=>true},#{pending_death=>true},#{mine_cell=>1},#{ship_id=>1}]),
    A=maps:get(animal,I),
    lists:foreach(fun(Invalid)->
        ?assertEqual(0,yonder_animal_handling:mount_id(yonder_animal_handling:refresh(world([Invalid]),P)))
    end,[I#{animal=>A#{health=>0.0}},I#{animal=>maps:remove(rider,A)}]),
    %% An absent cache entry can be a handoff page still loading, and is not
    %% itself proof that the canonical animal was deleted.
    ?assertEqual(maps:get(id,I),yonder_animal_handling:mount_id(yonder_animal_handling:refresh(world([]),P))).

checkpoint_and_economic_transaction_preserve_relations_test()->
    Start=player([rope()]),I=animal(1,horse),
    {Leading,Led,LeadPlan}=result(act(Start,I,744)),
    {Riding,Horse,RidePlan}=result(act(Leading,Led,746)),
    {Stopped,_,StopPlan}=result(act(Riding,Horse,747)),
    lists:foreach(fun({Before,After,Plan}) ->
        ?assertMatch({ok,_},yonder_economy:apply_player(Before,Plan)),
        %% Disconnect can clear runtime relations while an economic write is
        %% in flight; this must not reject a committed inventory update.
        Departing=yonder_animal_handling:normalize(Before#{leaving=>true}),
        ?assertMatch({ok,_},yonder_economy:apply_player(Departing,Plan)),
        ?assert(maps:get(animal_handling,Plan)),
        Body=yonder_transfer_pg:player_snapshot_payload(After),
        {ok,Restored}=yonder_checkpoints:restore(1,#{owner_epoch=>2,revision=>3,payload=>Body},none),
        ?assertEqual(maps:get(mount,After,#{}),maps:get(mount,Restored,#{})),
        ?assertEqual(maps:get(animal_lead,After,#{}),maps:get(animal_lead,Restored,#{})),
        assert_transaction(Before,Plan)
    end,[{Start,Leading,LeadPlan},{Leading,Riding,RidePlan},{Riding,Stopped,StopPlan}]).

assert_transaction(Before,Plan)->
    Actor=maps:get(entity_id,Before),
    Rows0=maps:from_list([{maps:get(id,I),row(maps:get(id,I),item,Actor,yonder_transfer_pg:item_payload(I))}||I<-maps:get(inventory,Before)]),
    Rows1=lists:foldl(fun({Id,I},Acc)->Acc#{Id=>row(Id,animal,null,yonder_transfer_pg:item_payload(I))} end,Rows0,maps:get(expected_ground,Plan)),
    Rows=Rows1#{Actor=>row(Actor,player,null,yonder_transfer_pg:player_snapshot_payload(Before))},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_expansion_pg:request(<<"world">>,1,<<"handling">>,crypto:hash(sha256,<<"handling">>),Plan,Rows,#{}),
    ?assert(lists:keymember(Actor,1,Locks)),
    ?assert(lists:all(fun({Id,_})->lists:keymember(Id,1,Locks) end,maps:get(expected_ground,Plan))),
    [PlayerRow]=[R||{put,#{id:=Id}=R}<-Writes,Id=:=Actor],
    {ok,Restored}=yonder_checkpoints:restore(1,PlayerRow,none),
    After=maps:get(player,Plan),
    ?assertEqual(maps:get(mount,After,#{}),maps:get(mount,Restored,#{})),
    ?assertEqual(maps:get(animal_lead,After,#{}),maps:get(animal_lead,Restored,#{})).
row(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,
    revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
    payload_version=>1,deleted=>false,buried=>false}.
