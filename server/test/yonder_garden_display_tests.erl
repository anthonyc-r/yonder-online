-module(yonder_garden_display_tests).
-include_lib("eunit/include/eunit.hrl").

%% Keep fixtures newer than the wall clock used by context-menu validation.
epoch()->4102444800000.
i(N,T)->(yonder_item:new(yonder_identity:entity(item,N),T,80.0))#{last_decay_ms=>epoch()}.
p(Is)->P=(yonder_player:new(<<"flower-displayer">>,{10.5,10.5}))#{id=>1,
    entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0,
    strength_trained_at=>epoch(),strength_decay_at=>epoch()},
    P#{skills=>(maps:get(skills,P))#{gardening=>100.0}}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(I)->#{width=>40,height=>40,items=>#{maps:get(id,I)=>I}}.
genes()->(yonder_garden_genetics:new(garden_display))#{red=>{1,1},green=>{0,0},blue=>{-1,-1}}.
floral(N,T)->floral(N,T,genes()).
floral(N,T,G)->(i(N,T))#{floral=>#{colour=>yonder_garden_genetics:colour(G),species=>daisy,genes=>G}}.
plan(I,P,A,T,Now)->yonder_expansion:plan(w(I),P,A,T,Now,fun()->error(unexpected_allocation) end,success).
place(I,C,Now)->{ok,Plan}=plan(I,p([C]),1940,{item,maps:get(id,I)},Now),
    [{put,N}]=maps:get(ground,Plan),{N,Plan}.
target(I,C)->[{Slot,_}]=[{S,J}||{S,J}<-maps:to_list(maps:get(surface_items,I)),maps:get(id,J)=:=maps:get(id,C)],
    {surface_item,maps:get(id,I),Slot,maps:get(id,C)}.
close(A,B)->?assert(abs(A-B)<0.000001).

existing_crafts_keep_genes_when_displayed_test()->
    lists:foreach(fun({Action,Type,Material})->
        G=genes(),Flower=(i(3,cut_flower))#{weight=>0.3,
            plant_material=>#{species=>daisy,genes=>G,quality=>80.0,parents=>[]}},
        Bench=at(i(10,potting_bench)),P=p([Flower,(i(4,Material))#{weight=>1.0}]),
        {ok,Craft}=yonder_expansion:plan(w(Bench),P,Action,{item,maps:get(id,Bench)},
            epoch(),fun()->maps:get(id,i(900,Type)) end,success),
        [C]=[C||C<-maps:get(inventory,maps:get(player,Craft)),maps:get(type,C)=:=Type],
        ?assertEqual(G,maps:get(genes,maps:get(floral,C))),
        ?assertEqual(yonder_garden_genetics:colour(G),maps:get(colour,maps:get(floral,C))),
        {Placed,_}=place(at(i(20,table)),C,epoch()),[Displayed]=yonder_surface:items(Placed),
        ?assertEqual(maps:get(floral,C),maps:get(floral,Displayed)),
        ?assertEqual(maps:get(id,C),maps:get(id,Displayed)),
        ?assertEqual(maps:get(quality,C),maps:get(quality,Displayed))
    end,[{917,wreath,fibre},{918,pressed_flower_frame,plank}]).

both_garden_crafts_fit_existing_supports_without_effects_test()->
    lists:foreach(fun({Support,Height})->lists:foreach(fun({Type,TypeId})->
        I=at(i(2,Support)),C=floral(3,Type),P=p([C]),
        ?assert(lists:keymember(1940,1,yonder_expansion:actions(w(I),P,{item,maps:get(id,I)}))),
        {Placed,Plan}=place(I,C,epoch()),[Child]=yonder_surface:items(Placed),
        ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
        ?assertEqual(maps:get(floral,C),maps:get(floral,Child)),
        [{Part,_,_,0}]=yonder_surface:render_entries(Placed,epoch()),
        ?assertEqual(Type,element(1,Part)),?assertEqual(TypeId,yonder:item_type_id(Type)),
        close(Height,element(3,Part)),
        ?assertEqual({1.0,1.0,1.0},{element(5,Part),element(6,Part),element(7,Part)}),
        ?assertEqual(maps:get(colour,maps:get(floral,C)),{element(9,Part),element(10,Part),element(11,Part)}),
        ?assertEqual(2,length(yonder_expansion:render(Placed,epoch()))),
        ?assertEqual(0,yonder_surface:light_interval(Placed,epoch())),
        ?assertEqual(0,yonder_surface:light_deadline(Placed))
    end,[{wreath,230},{pressed_flower_frame,231}]) end,
        [{table,0.728028},{rough_table,0.715},{trestle_table,0.7952},
         {storage_crate,0.6435},{stone_plinth,1.10}]).

authored_footprints_leave_space_for_table_cups_test()->
    Wreath=floral(3,wreath),Frame=floral(4,pressed_flower_frame),
    {T0,_}=place(at(i(2,table)),Wreath,epoch()),
    ?assertEqual({surface_item,maps:get(id,T0),0,maps:get(id,Wreath)},target(T0,Wreath)),
    {T1,_}=place(T0,Frame,epoch()),
    ?assertEqual({surface_item,maps:get(id,T1),7,maps:get(id,Frame)},target(T1,Frame)),
    {T2,_}=place(T1,i(5,wooden_cup),epoch()),
    ?assertEqual(3,length(yonder_surface:items(T2))),
    %% A 50 cm wreath or 36 cm frame occupies a 60 cm plinth's centre.
    lists:foreach(fun(C)->{Plinth,_}=place(at(i(6,stone_plinth)),C,epoch()),
        ?assertEqual({surface_item,maps:get(id,Plinth),0,maps:get(id,C)},target(Plinth,C)),
        ?assertMatch({error,<<"There is no clear space on that surface">>},
            plan(Plinth,p([floral(7,wreath)]),1940,{item,maps:get(id,Plinth)},epoch()))
    end,[Wreath,Frame]),
    ?assertMatch({error,_},plan(at(i(2,table)),p([floral(8,bouquet)]),1940,{item,maps:get(id,T0)},epoch())).

rotated_descriptors_keep_colour_and_exact_child_pick_identity_test()->
    Wreath=floral(3,wreath),
    Frame=floral(4,pressed_flower_frame,(genes())#{red=>{-1,-1},blue=>{1,1}}),
    {T0,_}=place(at(i(2,table)),Wreath,epoch()),{Table,_}=place(T0,Frame,epoch()),
    lists:foreach(fun({Turn,FrameX,FrameZ})->
        Yaw=Turn*math:pi()/2,I=Table#{yaw=>Yaw},
        [{WP,0,Wid,0},{FP,7,Fid,0}]=yonder_surface:render_entries(I,epoch()),
        ?assertEqual(maps:get(id,Wreath),Wid),?assertEqual(maps:get(id,Frame),Fid),
        close(0.0,element(2,WP)),close(0.0,element(4,WP)),
        close(FrameX,element(2,FP)),close(FrameZ,element(4,FP)),
        [begin close(Yaw,element(8,Part)),close(0.728028,element(3,Part)),
            [close(A,B)||{A,B}<-lists:zip(Colour,[element(9,Part),element(10,Part),element(11,Part)])]
        end||{Part,Colour}<-[{WP,[1.0,0.65,0.3]},{FP,[0.3,0.65,1.0]}]],
        <<_:32/little,108:16/little,_Ground:31/binary,_Location:17/binary,
            3:16/little,_Parent:48/binary,Parts/binary>>=yonder_proto:encode({item_spawned,I}),
        {230,WireWP,0,Wid,0,Rest}=wire_part(Parts),
        {231,WireFP,7,Fid,0,<<>>}=wire_part(Rest),
        [close(A,B)||{A,B}<-lists:zip(tl(tuple_to_list(WP)),WireWP)],
        [close(A,B)||{A,B}<-lists:zip(tl(tuple_to_list(FP)),WireFP)],
        lists:foreach(fun(C)->T=target(I,C),{surface_item,Id,Slot,Cid}=T,
            ?assertEqual(T,yonder_context:decode_target({12,Slot,0,0,Id,Cid})),
            ?assert(yonder_surface:can_examine(w(I),p([]),T)),
            ?assert(lists:keymember(1941,1,yonder_surface:actions(w(I),p([]),T))),
            ?assertNot(yonder_surface:can_examine(w(I),p([]),{surface_item,Id,Slot,Cid+1}))
        end,[Wreath,Frame])
    end,[{0,0.462,0.0},{1,0.0,-0.462},{2,-0.462,0.0},{3,0.0,0.462}]).

wire_part(<<Type:16/little,X:32/little-float,Y:32/little-float,Z:32/little-float,
        SX:32/little-float,SY:32/little-float,SZ:32/little-float,Yaw:32/little-float,
        R:32/little-float,G:32/little-float,B:32/little-float,
        12,Slot:16/little,0:16,0,Child:64/little,Light:32/little,Rest/binary>>)->
    {Type,[X,Y,Z,SX,SY,SZ,Yaw,R,G,B],Slot,Child,Light,Rest}.

place_save_restore_take_preserves_owned_flower_payload_test()->
    lists:foreach(fun({Type,Support})->
        C=(floral(3,Type))#{label=><<"Spring flowers">>},P=p([C]),I=(at(i(2,Support)))#{yaw=>math:pi()/2},
        Actor=maps:get(entity_id,P),Id=maps:get(id,I),Cid=maps:get(id,C),
        Rows=rows_tree(I,null,rows_tree(C,Actor,
            #{Actor=>row(Actor,player,null,yonder_transfer_pg:player_payload(P))})),
        {Placed,Plan}=place(I,C,epoch()),
        {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=request(Plan,Rows),
        ?assertEqual(3,length(Locks)),?assertEqual(3,length(Writes)),
        Next=apply_writes(Writes,Rows),?assertEqual(Id,maps:get(container_id,maps:get(Cid,Next))),
        Recovered=restore(Id,Next),?assertEqual(Placed,Recovered),
        ?assert(yonder_transfer_pg:item_matches(maps:get(payload,maps:get(Id,Next)),Recovered)),
        {ok,Take}=plan(Recovered,maps:get(player,Plan),1941,target(Recovered,C),epoch()),
        {ok,{mutate,_,_,_,_,_,_,TakeWrites,_}}=request(Take,Next),
        TakenRows=apply_writes(TakeWrites,Next),
        ?assertEqual(Actor,maps:get(container_id,maps:get(Cid,TakenRows))),
        {ok,Taken}=yonder_player:item_by_id(maps:get(player,Take),Cid),
        ?assertEqual(C,Taken),?assertNot(yonder_surface:occupied(restore(Id,TakenRows))),
        ?assertMatch({error,_},request(Take,Rows)),
        ?assertNot(yonder_surface:can_examine(w(restore(Id,TakenRows)),p([]),target(Recovered,C)))
    end,[{wreath,table},{pressed_flower_frame,stone_plinth}]).

display_decay_keeps_genes_without_resetting_age_test()->
    lists:foreach(fun(Type)->
        C=(floral(3,Type))#{damage=>20,decay_state=>{20,20.4}},
        {Placed,_}=place(at(i(2,table)),C,epoch()+10000),[Aged]=yonder_surface:items(Placed),
        ?assertEqual(maps:get(floral,C),maps:get(floral,Aged)),
        ?assert(yonder_item:damage(Aged)>=20),{_,Damage}=maps:get(decay_state,Aged),?assertEqual(20.4,Damage),
        {ok,Take}=plan(Placed,p([]),1941,target(Placed,C),epoch()+10000),
        {ok,Taken}=yonder_player:item_by_id(maps:get(player,Take),maps:get(id,C)),?assertEqual(Aged,Taken),
        Dead=(at(i(2,table)))#{surface_items=>#{0=>C#{damage=>100}}},
        {ok,Empty}=yonder_item:advance(Dead,epoch(),[]),?assertNot(yonder_surface:occupied(Empty)),
        ?assertEqual([],yonder_lock:released(Dead,Empty,epoch(),[])),
        Host=(at(i(2,table)))#{damage=>100,surface_items=>#{0=>floral(3,Type)}},
        ?assertEqual(gone,yonder_item:advance(Host,epoch(),[])),
        [Released]=yonder_lock:released(Host,gone,epoch(),[]),
        ?assertEqual(maps:get(id,C),maps:get(id,Released)),
        ?assertEqual(maps:get(floral,C),maps:get(floral,Released))
    end,[wreath,pressed_flower_frame]).

row(Id,K,Parent,Payload)->#{id=>Id,kind=>K,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
    region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,buried=>false}.
rows_tree(I,Parent,Rows)->Id=maps:get(id,I),lists:foldl(fun(C,A)->rows_tree(C,Id,A) end,
    Rows#{Id=>row(Id,item,Parent,yonder_transfer_pg:item_payload(I))},yonder_lock:children(I)).
request(Plan,Rows)->yonder_expansion_pg:request(<<"world">>,1,<<"garden-display">>,
    crypto:hash(sha256,<<"garden-display">>),Plan,Rows,#{}).
apply_writes(Writes,Rows)->lists:foldl(fun({put,R},A)->A#{maps:get(id,R)=>R#{revision=>maps:get(revision,R,0)+1}};
    ({delete,Id},A)->maps:remove(Id,A) end,Rows,Writes).
restore(Id,Rows)->R=maps:get(Id,Rows),#{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),
    Cs=[restore(Cid,Rows)||{Cid,CR}<-maps:to_list(Rows),maps:get(container_id,CR)=:=Id],
    yonder_lock:restore(Body#{id=>Id},yonder_transfer_pg:ordered_contents(maps:get(payload,R),Cs)).
