-module(yonder_improvement_water_tests).
-include_lib("eunit/include/eunit.hrl").

epoch()->4102444800000.
i(N,T,Q,Kg)->(yonder_item:new(yonder_identity:entity(item,N),T,Q,Kg))#{last_decay_ms=>epoch()}.
water(N,Q,Kg)->i(N,water,Q,Kg).
bucket(N,Contents)->(i(N,wooden_bucket,50.0,2.0))#{contents=>Contents}.
p(Is,Cid,Wid)->(yonder_player:new(<<"water improver">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>none,
    selected_water=>{Cid,Wid},open_container=>Cid}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
id(I)->maps:get(id,I).
plan(W,P,T)->yonder_improvement:plan(W,P,T,epoch(),success).

water_in_carried_and_ground_containers_cannot_be_improved_test()->
    [begin
        Source=water(3,80.0,0.1),Target=water(4,20.0,0.4),Base=bucket(2,[Source,Target]),
        {W,P}=case Place of
            carried->{w([]),p([Base],id(Base),id(Source))};
            ground->G=at(Base),{w([G]),p([],id(Base),id(Source))}
        end,
        assert_water_rejected(W,P,{contained,id(Target)})
    end||Place<-[carried,ground]].

water_in_a_different_container_cannot_be_improved_test()->
    Source=water(3,80.0,1.0),Target=water(5,20.0,0.4),
    Container=at(bucket(2,[Source])),Destination=at(bucket(4,[Target])),
    P0=p([],id(Container),id(Source)),P=P0#{open_container=>id(Destination)},W=w([Container,Destination]),
    assert_water_rejected(W,P,{contained,id(Target)}),
    Carried=maps:without([tile_x,tile_y,ox,oy],Destination),
    Carry=P#{inventory=>[Carried]},
    assert_water_rejected(w([Container]),Carry,{contained,id(Target)}).

well_water_does_not_make_water_targets_improvable_test()->
    Source=water(3,80.0,0.1),Target=water(5,20.0,0.4),
    Well=at((i(2,well,50.0,20.0))#{contents=>[Source],well=>#{complete=>true,water_id=>id(Source),
        refill_at=>epoch(),refill_remainder=>0,revision=>0}}),Dest=bucket(4,[Target]),
    P=(p([Dest],id(Well),id(Source)))#{open_container=>id(Dest)},
    assert_water_rejected(w([Well]),P,{contained,id(Target)}).

water_on_a_ship_deck_cannot_be_improved_test()->
    Source=water(3,80.0,1.0),Target=water(4,20.0,0.4),Container=bucket(2,[Source,Target]),
    Sid=yonder_identity:entity(item,6),Hull=yonder_vessel:new(Sid,caravel,{42.0,42.0},0.0,epoch()),
    V=maps:get(vessel,Hull),{ok,Z}=yonder_vessel:deck_height(Hull,1.0,0.0),
    Local=#{x=>1.0,y=>0.0,z=>Z,slot=>0,rowing=>false},
    DeckContainer=Container#{ship_id=>Sid,ship_local=>Local},
    Ship=yonder_vessel_cargo:refresh(Hull#{contents=>[DeckContainer],vessel=>V#{launched=>true,
        remaining=>[],passengers=>#{1=>Local},loose=>#{id(Container)=>Local}}}),
    P=(p([],id(Container),id(Source)))#{ship_id=>Sid,ship_local=>Local,x=>10.75,y=>10.5},
    assert_water_rejected(w([Ship]),P,{contained,id(Target)}).

assert_water_rejected(W,P,T)->
    Error={error,<<"This item cannot be improved">>},
    ?assertEqual([],yonder_improvement:actions(W,P,T)),
    ?assertEqual(<<>>,yonder_improvement:describe(W,P,T)),
    ?assertEqual(Error,yonder_improvement:signature(W,P,T)),
    ?assertEqual(Error,yonder_improvement:validate_signature(W,P,T,previous_water_signature)),
    ?assertEqual(Error,yonder_improvement:plan(W,P,T,epoch(),validate)),
    ?assertEqual(Error,plan(W,P,T)).

incomplete_facilities_and_wells_cannot_be_improved_test()->
    Brick=i(1,brick,80.0,20.0),
    [begin
        P=(p([Brick,I],none,none))#{selected=>0,selected_water=>none},
        ?assertMatch({error,_},plan(w([]),P,{inv,id(I)}))
    end||I<-[(i(2,watchtower,10.0,20.0))#{civic=>#{project=>#{complete=>false}}},
        (i(3,well,10.0,20.0))#{well=>#{complete=>false}}]].

destroyed_equipped_target_clears_its_equipment_reference_test()->
    Cloth=i(1,garment_cloth,80.0,1.0),Target=(i(2,clothing_torso,20.0,1.0))#{damage=>98},
    P=(p([Cloth,Target],none,none))#{selected=>0,selected_water=>none,equipment=>#{torso=>id(Target)}},
    ?assertEqual(id(Target),maps:get(torso,yonder_equipment:normalize(P))),
    {ok,Plan}=yonder_improvement:plan(w([]),P,{inv,id(Target)},epoch(),{1.0,0.0,3}),
    After=maps:get(player,Plan),?assertEqual(none,yonder_player:item_by_id(After,id(Target))),
    ?assertEqual(0,maps:get(torso,maps:get(equipment,After))).
