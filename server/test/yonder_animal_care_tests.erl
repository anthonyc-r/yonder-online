-module(yonder_animal_care_tests).
-include_lib("eunit/include/eunit.hrl").

timestamp()->erlang:system_time(millisecond).
item(N,T)->yonder_item:new(yonder_identity:entity(item,N),T,65.0).
animal(T,Now)->yonder_animal:new(yonder_identity:entity(animal,1),T,{10.5,10.5},Now,42).
owner()->yonder_identity:entity(player,1).
player(Is)->(yonder_player:new(<<"keeper">>,{10.5,10.5}))#{id=>owner(),entity_id=>owner(),inventory=>Is,selected=>0}.
world(I)->#{items=>#{maps:get(id,I)=>I},walls=>#{},expansion_walls=>#{},width=>40,height=>40,
    corners=>maps:from_list([{{X,Y},{10,grass,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])}.
owned(I)->I#{animal=>(maps:get(animal,I))#{owner=>owner()}}.
updated(Plan)->[{put,I}]=maps:get(ground,Plan),I.

grooming_any_species_requires_active_brush_test()->
    Now=timestamp(),Brush=item(1,grooming_brush),Pick=item(2,hoof_pick),
    lists:foreach(fun(Species)->
        I=animal(Species,Now),W=world(I),
        ?assert(lists:keymember(770,1,yonder_animal_care:actions(W,player([Brush]),I))),
        ?assertNot(lists:keymember(770,1,yonder_animal_care:actions(W,player([Pick,Brush]),I))),
        ?assertMatch({ok,_},yonder_animal_care:plan(W,player([Brush]),770,I,Now)),
        ?assertMatch({error,_},yonder_animal_care:plan(W,player([Pick,Brush]),770,I,Now))
    end,yonder_animal:species()),
    Guard=animal(guard,Now),?assertEqual([],yonder_animal_care:actions(world(Guard),player([Brush]),Guard)),
    ?assertMatch({error,_},yonder_animal_care:plan(world(Guard),player([Brush]),770,Guard,Now)).

care_recovers_health_trains_wears_and_cools_down_test()->
    Now=timestamp(),I0=owned(animal(horse,Now)),A0=maps:get(animal,I0),Max=maps:get(health,A0),
    I=I0#{animal=>A0#{health=>Max/2}},P=player([item(1,grooming_brush)]),
    {ok,Plan}=yonder_animal_care:plan(world(I),P,770,I,Now),N=updated(Plan),After=maps:get(player,Plan),
    ?assert(maps:get(health,maps:get(animal,N))>Max/2),
    ?assert(maps:get(animal_husbandry,maps:get(skills,After))>maps:get(animal_husbandry,maps:get(skills,P))),
    [Used]=maps:get(inventory,After),?assert(maps:is_key(decay_state,Used)),
    ?assertEqual([{maps:get(id,I),I}],maps:get(expected_ground,Plan)),
    ?assertMatch({error,_},yonder_animal_care:plan(world(N),After,770,N,Now+1)),
    ?assertMatch({ok,_},yonder_animal_care:plan(world(N),After,770,N,Now+300000)),
    Hungry=I#{animal=>A0#{health=>Max/2,fed_until=>Now-1,last_at=>Now}},
    {ok,HungryPlan}=yonder_animal_care:plan(world(Hungry),P,770,Hungry,Now),
    ?assertEqual(Max/2,maps:get(health,maps:get(animal,updated(HungryPlan)))).

hooves_ownership_and_reach_test()->
    Now=timestamp(),P=player([item(1,hoof_pick)]),
    lists:foreach(fun(Species)->
        I=animal(Species,Now),?assertMatch({ok,_},yonder_animal_care:plan(world(I),P,771,I,Now))
    end,[horse,deer,reindeer,camel,tapir]),
    Dog=animal(dog,Now),?assertMatch({error,_},yonder_animal_care:plan(world(Dog),P,771,Dog,Now)),
    I=animal(horse,Now),A=maps:get(animal,I),
    lists:foreach(fun(Field)->
        Other=I#{animal=>A#{Field=>yonder_identity:entity(player,2)}},
        ?assertEqual([],yonder_animal_care:actions(world(Other),P,Other)),
        ?assertMatch({error,_},yonder_animal_care:plan(world(Other),P,771,Other,Now))
    end,[owner,leader,rider]),
    ?assertMatch({error,_},yonder_animal_care:plan(world(I),P#{x=>30.5},771,I,Now)),
    Dead=I#{animal=>A#{health=>0.0}},?assertMatch({error,_},yonder_animal_care:plan(world(Dead),P,771,Dead,Now)).

tack_roundtrip_preserves_id_quality_damage_and_metadata_test()->
    Now=timestamp(),I=owned(animal(horse,Now)),
    lists:foreach(fun({Type,Fit,Remove})->
        Tool=(item(Fit,Type))#{damage=>17,label=><<"Keepsake">>,custom_mark=>42},P=player([Tool]),
        {ok,Put}=yonder_animal_care:plan(world(I),P,Fit,I,Now),N=updated(Put),After=maps:get(player,Put),
        ?assertEqual([],maps:get(inventory,After)),
        Fitted=maps:get(Type,maps:get(horse_tack,N)),
        ?assert(lists:keymember(Type,1,yonder_expansion:render(N,Now))),
        ?assertEqual(maps:without([last_decay_ms],Tool),maps:without([last_decay_ms],Fitted)),
        ?assert(yonder_item:weight(N)>yonder_item:weight(I)),
        ?assertNot(yonder_item:is_container(N)),
        ?assertMatch({error,_},yonder_animal_care:plan(world(N),P,Fit,N,Now)),
        {ok,Removed}=yonder_animal_care:plan(world(N),After,Remove,N,Now+1),
        [Recovered]=maps:get(inventory,maps:get(player,Removed)),
        ?assertEqual(maps:without([last_decay_ms],Tool),maps:without([last_decay_ms],Recovered)),
        ?assertNot(maps:is_key(horse_tack,updated(Removed)))
    end,[{saddle,772,773},{bridle,774,775},{saddle_blanket,776,777}]).

tack_requires_own_tame_lead_or_mount_test()->
    Now=timestamp(),I=animal(horse,Now),A=maps:get(animal,I),Saddle=item(1,saddle),Rope=item(2,rope),P=player([Saddle,Rope]),
    ?assertMatch({error,_},yonder_animal_care:plan(world(I),P,772,I,Now)),
    Led=I#{animal=>A#{leader=>owner(),lead_rope=>maps:get(id,Rope)}},
    Leading=P#{animal_lead=>#{animal=>maps:get(id,I),rope=>maps:get(id,Rope)}},
    ?assertMatch({ok,_},yonder_animal_care:plan(world(Led),Leading,772,Led,Now)),
    ?assertMatch({error,_},yonder_animal_care:plan(world(Led),Leading#{inventory=>[Saddle]},772,Led,Now)),
    Mounted=I#{animal=>A#{rider=>owner()}},Riding=P#{mount=>#{id=>maps:get(id,I)}},
    ?assertMatch({ok,_},yonder_animal_care:plan(world(Mounted),Riding,772,Mounted,Now)),
    ?assertMatch({error,_},yonder_animal_care:plan(world(Mounted),P,772,Mounted,Now)),
    Other=owned(I#{animal=>A#{leader=>yonder_identity:entity(player,2)}}),
    ?assertMatch({error,_},yonder_animal_care:plan(world(Other),P,772,Other,Now)).

canonical_tack_transfer_and_death_projection_test()->
    Now=timestamp(),I=owned(animal(horse,Now)),Tool=item(1,saddle),P=player([Tool]),Aid=maps:get(id,I),Tid=maps:get(id,Tool),
    Rows=#{owner()=>row(owner(),player,null,yonder_transfer_pg:player_payload(P)),
        Aid=>row(Aid,animal,null,yonder_transfer_pg:item_payload(I)),
        Tid=>row(Tid,item,owner(),yonder_transfer_pg:item_payload(Tool))},
    {ok,Plan}=yonder_animal_care:plan(world(I),P,772,I,Now),
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=request(Plan,Rows),
    [TR]=[R||{put,#{id:=Id}=R}<-Writes,Id=:=Tid],?assertEqual(Aid,maps:get(container_id,TR)),
    N=updated(Plan),Fitted=maps:get(saddle,maps:get(horse_tack,N)),
    #{item:=Stored,contents_order:=[Tid]}=binary_to_term(yonder_transfer_pg:item_payload(N),[safe]),
    ?assertEqual(#{saddle=>Tid},maps:get(horse_tack_ids,Stored)),
    ?assertEqual(N,yonder_lock:restore(Stored#{id=>Aid},[Fitted])),
    NRows=lists:foldl(fun({put,R},Acc)->Acc#{maps:get(id,R)=>R} end,Rows,Writes),
    After=maps:get(player,Plan),{ok,Remove}=yonder_animal_care:plan(world(N),After,773,N,Now+1),
    ?assertMatch({ok,_},request(Remove,NRows)),
    Carcass=yonder_animal:carcass(N,yonder_identity:entity(item,10),Now+1),Cid=maps:get(id,Carcass),
    Base=(yonder_economy:plan(After,After,[]))#{expansion=>true,expected_ground=>[{Aid,N},{Cid,absent}],
        ground=>[{delete,Aid},{put,Carcass}],events=>[{remove,N},{spawn,Carcass}]},
    Death=yonder_animal_care:release_plan(Base,N,Now+1),
    {ok,{mutate,_,_,_,_,_,_,DeathWrites,_}}=request(Death,NRows#{Cid=>absent}),
    [Dropped]=[R||{put,#{id:=Id}=R}<-DeathWrites,Id=:=Tid],?assertEqual(null,maps:get(container_id,Dropped)),
    ?assertEqual(3,length(yonder_animal_care:release_pairs([{N,gone},{absent,Carcass}],Now+1))).

craftable_care_catalogue_test()->
    lists:foreach(fun({Type,Id,Action})->
        ?assertEqual(Id,yonder_catalogue:type_id(Type)),
        Recipe=yonder_catalogue:recipe(Action),?assertEqual(Type,maps:get(product,Recipe)),
        ?assertEqual(1,yonder_expansion:group(Action)),
        ?assert(maps:get(duration_ms,Recipe)>0)
    end,[{saddle,541,2180},{bridle,542,2181},{saddle_blanket,543,2182},{grooming_brush,544,2183},{hoof_pick,545,2184}]),
    Now=timestamp(),Knife=item(1,crude_knife),Stick=item(2,stick),Fibre=item(3,fibre),P=player([Knife,Stick,Fibre]),
    {ok,Plan}=yonder_expansion:plan(#{items=>#{}},P,2183,{inv,maps:get(id,Stick)},Now,
        fun()->yonder_identity:entity(item,10) end,success),
    ?assert(lists:any(fun(#{type:=T})->T=:=grooming_brush end,maps:get(inventory,maps:get(player,Plan)))).

row(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,revision=>1,owner_epoch=>1,deleted=>false,
    container_id=>Parent,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,payload=>Payload}.
request(Plan,Rows)->yonder_economy_pg:request(<<"world">>,1,<<1:128>>,<<2:256>>,Plan,Rows,#{}).
