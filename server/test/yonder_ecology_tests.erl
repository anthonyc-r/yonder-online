-module(yonder_ecology_tests).
-include_lib("eunit/include/eunit.hrl").

canopy_succession_and_clearing_test()->
 Now=100000,Work=#{mask=>yonder_ecology:candidates([33]),cursor=>0,next_due=>none},
 Empty=yonder_ecology_trees:new(),Borders= <<0:4096>>,
 Baseline=binary:copy(<<1,4,128,128,0,6,1,128>>,1024),
 State=yonder_ecology:new(6,Now),
 Advance=fun(S,T,At,Protected)->yonder_ecology:advance(Baseline,S,Work,Protected,
    binary:copy(<<6>>,128),At,64,{T,Borders}) end,
 Bare=Advance(State,Empty,Now,yonder_ecology:candidates()),
 ?assertEqual(Now+43200,maps:get(due,Bare)),
 Grass=Advance(maps:get(state,Bare),Empty,Now+43200,yonder_ecology:candidates()),
 ?assertEqual(0,maps:get(cover,yonder_ecology:cell(maps:get(state,Grass),33))),
 Trees=yonder_ecology_trees:put(Empty,34,1,Now),
 Shaded=Advance(maps:get(state,Bare),Trees,Now+43200,yonder_ecology:candidates()),
 ?assertEqual(6,maps:get(cover,yonder_ecology:cell(maps:get(state,Shaded),33))),
 ?assertEqual(0,maps:get(suitable_since,yonder_ecology:cell(maps:get(state,Shaded),33))),
 Protected=Advance(State,Empty,Now,yonder_ecology:candidates([33])),
 ?assertEqual([],maps:get(edits,Protected)).

meadow_canopy_crosses_chunk_border_test()->
 Now=100000,Work=#{mask=>yonder_ecology:candidates([0]),cursor=>0,next_due=>none},
 B=binary:copy(<<1,4,128,128,0,8,1,128>>,1024),S=yonder_ecology:new(8,Now),
 %% A mature tree just north of this chunk supplies shade, without loading it.
 Border= <<1:32/little,0:4064>>,Trees=yonder_ecology_trees:new(),
 R=yonder_ecology:advance(B,S,Work,yonder_ecology:candidates(),binary:copy(<<8>>,128),Now,64,{Trees,Border}),
 Done=yonder_ecology:advance(B,maps:get(state,R),Work,yonder_ecology:candidates(),binary:copy(<<8>>,128),Now+43200,64,{Trees,Border}),
 ?assertEqual(6,maps:get(cover,yonder_ecology:cell(maps:get(state,Done),0))),
 Young= <<(Now+172800):32/little,0:4064>>,
 StillOpen=yonder_ecology:advance(B,S,Work,yonder_ecology:candidates(),binary:copy(<<8>>,128),Now,64,{Trees,Young}),
 ?assertEqual([],maps:get(edits,StillOpen)).

terrain_registry_preserves_ids_test()->
    ?assertEqual([grass,dirt,sand,peat,rock,clay],lists:sublist(tuple_to_list(yonder_terrain_traits:names()),6)),
    ?assertEqual([forest_floor,reed_beds,wildflower_meadow,heather_moor,gravel,mudflat,
        limestone_outcrop,slate_outcrop,salt_crust,spring_ground,scree,fertile_silt,mossy_ground],
        [yonder:material_from_id(I)||I<-lists:seq(6,18)]),
    [?assertEqual(I,yonder:material_id(yonder:material_from_id(I)))||I<-lists:seq(0,18)],
    ?assertError(function_clause,yonder:material_from_id(22)),
    ?assertError(function_clause,yonder:material_from_id(-1)).

packed_recovery_test()->
    S=yonder_ecology:new(0,100),
    H=yonder_ecology:edit(S,50,#{harvest_due=>100+1440}),
    ?assert(yonder_ecology:valid(H)),
    ?assertNot(yonder_ecology:ready(H,50,1539)),
    ?assert(yonder_ecology:ready(H,50,1540)),
    %% Six months offline are summarised by one comparison, with no replay.
    ?assert(yonder_ecology:ready(H,50,100+180*1440)),
    ?assertEqual(yonder_ecology:cell(S,49),yonder_ecology:cell(H,49)),
    ?assertEqual(24576,byte_size(H)),?assert(yonder_ecology:input_bytes()=<65536).

sustained_conditions_test()->
    S=yonder_ecology:edit(yonder_ecology:new(0,100),0,#{cover=>8}),
    A=advance(S,[1],100),
    ?assertEqual(0,cover(A,1)),?assertEqual(43300,maps:get(due,A)),
    B=continue(A,43299),?assertEqual(0,cover(B,1)),
    C=continue(B,43300),?assertEqual(8,cover(C,1)),
    ?assertEqual(1,maps:get(event,yonder_ecology:cell(maps:get(state,C),1))),
    %% Late spatial processing establishes now, never replays missed days.
    Late=continue(A,100+180*1440),
    ?assertEqual(100+180*1440,maps:get(established,yonder_ecology:cell(maps:get(state,Late),1))).

stable_interior_test()->
    A=advance(yonder_ecology:new(8,100),[400],100),
    ?assertEqual([],maps:get(edits,A)),
    ?assertEqual(yonder_ecology:candidates(),maps:get(mask,A)),
    ?assertEqual(none,maps:get(due,A)).

bounded_sweep_test()->
    S=yonder_ecology:new(8,100),
    A=advance(S,lists:seq(0,1023),100),
    %% One bounded page read removes a stable interior from the queue.
    ?assertEqual(1024,maps:get(evaluated,A)),?assertEqual(0,maps:get(cursor,A)),
    ?assertEqual([],maps:get(edits,A)),
    ?assertEqual(yonder_ecology:candidates(),maps:get(mask,A)).

changed_cell_budget_test()->
    %% A protected page with old establishment clocks needs actual edits even
    %% though its visible cover stays the same. The cursor must stop before the
    %% 65th edit and preserve every pending candidate, including clock-only work.
    S=lists:foldl(fun(I,B)->yonder_ecology:edit(B,I,#{suitable_since=>50}) end,
        yonder_ecology:new(0,100),lists:seq(0,1023)),
    Mask=yonder_ecology:candidates(lists:seq(0,1023)),
    Step=fun(B,W,Limit)->yonder_ecology:advance(baseline(8),B,W,Mask,
        binary:copy(<<255>>,128),100,Limit) end,
    A=Step(S,work(lists:seq(0,1023)),64),
    ?assertEqual(64,length(maps:get(edits,A))),?assertEqual(64,maps:get(cursor,A)),
    ?assertEqual(50,maps:get(suitable_since,yonder_ecology:cell(maps:get(state,A),64))),
    ?assert(yonder_ecology:member(64,maps:get(mask,A))),
    B=Step(maps:get(state,A),A,60),
    ?assertEqual(60,length(maps:get(edits,B))),?assertEqual(124,maps:get(cursor,B)),
    Done=lists:foldl(fun(_,R)->Step(maps:get(state,R),R,64) end,B,lists:seq(1,15)),
    ?assertEqual(0,maps:get(cursor,Done)),
    ?assertEqual(yonder_ecology:candidates(),maps:get(mask,Done)).

future_deadlines_do_not_consume_change_budget_test()->
    Waiting=lists:seq(1,1023,2),
    S=lists:foldl(fun(I,B)->yonder_ecology:edit(B,I,#{cover=>0,suitable_since=>100}) end,
        yonder_ecology:new(8,100),Waiting),
    A=advance(S,lists:seq(0,1023),101),
    ?assertEqual(1024,maps:get(evaluated,A)),?assertEqual([],maps:get(edits,A)),
    ?assertEqual(0,maps:get(cursor,A)),?assertEqual(43300,maps:get(due,A)),
    ?assertEqual(yonder_ecology:candidates(Waiting),maps:get(mask,A)).

protection_and_geology_test()->
    S=yonder_ecology:edit(yonder_ecology:new(0,100),0,#{cover=>8}),
    Waiting=advance(S,[1],100),
    Blocked=yonder_ecology:advance(baseline(8),maps:get(state,Waiting),work([1]),
        yonder_ecology:candidates([1]),<<255:8/unit:128>>,43300),
    ?assertEqual(0,cover(Blocked,1)),
    ?assertEqual(0,maps:get(suitable_since,yonder_ecology:cell(maps:get(state,Blocked),1))),
    %% Natural cover cannot create limestone, salt, springs or other substrate.
    Stone=yonder_ecology:advance(baseline(12),yonder_ecology:new(12,100),work([1]),
        yonder_ecology:candidates(),binary:copy(<<12>>,128),999999),
    ?assertEqual([],maps:get(edits,Stone)).

compact_replication_test()->
    S=yonder_ecology:new(0,100),
    {ok,Replica}=yonder_ecology:apply_packet(none,yonder_ecology:snapshot(7,S)),
    Next=yonder_ecology:edit(S,32,#{cover=>7}),
    Packet=yonder_ecology:delta(7,8,[{32,yonder_ecology:cell(Next,32)}]),
    ?assertEqual(22,byte_size(Packet)),
    {ok,{8,Surface}}=yonder_ecology:apply_packet(Replica,Packet),
    ?assertEqual(7,binary:at(Surface,32)),
    ?assertEqual({error,snapshot_required},yonder_ecology:apply_packet({6,Surface},Packet)),
    ?assertEqual({error,stale_snapshot},yonder_ecology:apply_packet({8,Surface},yonder_ecology:snapshot(7,S))),
    ?assertEqual({error,invalid_packet},yonder_ecology:apply_packet(Replica,<<1,1,7:64/little,8:64/little,1,1024:16/little,7>>)).

lane_validation_test()->
    Q={runtime,1,{ecology_work,<<"world">>,1,100}},
    ?assert(yonder_pg:ecology_request(Q)),
    ?assertEqual({error,invalid_request},yonder_db_pool:submit(Q)),
    ?assertEqual({error,invalid_request},yonder_db_pool:submit_ecology({probe,1000})),
    {ok,Observation}=yonder_ecology_weather:advance_grid(none,100,<<0:512>>),
    Weather={runtime,1,{ecology_weather,<<"world">>,1,100,Observation}},
    ?assert(yonder_pg:ecology_request(Weather)),
    ?assertEqual({error,invalid_request},yonder_db_pool:submit(Weather)),
    ?assertNot(yonder_pg:ecology_request({ecology_weather_region,<<"world">>,1,0,0})),
    ?assertNot(yonder_pg:valid_request({ecology_weather,<<"world">>,1,100,<<0:520>>})),
    ?assertNot(yonder_pg:valid_request({ecology_work,<<"world">>,1,-1})),
    ?assertNot(yonder_pg:valid_request({ecology_mutate,<<"world">>,1,0,0,1,[{1,#{cover=>8}},{1,#{cover=>7}}],100,100})).

tree_establishment_test()->
    Now=500000,Parents=[330,400,500],
    T=lists:foldl(fun(I,A)->yonder_ecology_trees:put(A,I,1,Now-43200) end,
        yonder_ecology_trees:new(),Parents),
    P=#{trees=>T,tree_capacity=>8,natural_trees=>3,state=>yonder_ecology:new(8,1),
        baseline=>binary:copy(<<0,0,128,128,0,8,1,0>>,1024),protected=>yonder_ecology:candidates()},
    Mask=yonder_ecology:candidates(Parents),
    R=yonder_ecology_trees:advance(P,Mask,0,1024,Now,42),
    ?assertEqual(2,length(maps:get(births,R))),
    ?assertEqual(2,length(maps:get(attempts,R))),
    ?assert(lists:member(500,maps:get(wake,R))),
    ?assertEqual(R,yonder_ecology_trees:advance(P,Mask,0,1024,Now,42)),
    [{I,_,Now}|_]=maps:get(births,R),
    ?assertEqual({Now+172800,0},yonder_ecology_trees:cell(maps:get(trees,R),I)),
    Blocked=yonder_ecology_trees:advance(P#{protected=>binary:copy(<<255>>,128)},Mask,0,1024,Now,42),
    ?assertEqual([],maps:get(births,Blocked)),
    Full=yonder_ecology_trees:advance(P#{tree_capacity=>3},Mask,0,1024,Now,42),
    ?assertEqual([],maps:get(births,Full)),
    ?assertEqual([],maps:get(wake,Full)),?assertEqual(none,maps:get(due,Full)),
    Young=yonder_ecology_trees:advance(P#{trees=>yonder_ecology_trees:put(T,330,Now+1,0)},
        yonder_ecology:candidates([330]),0,1024,Now,42),
    ?assertEqual([],maps:get(births,Young)),?assertEqual(Now+1,maps:get(due,Young)).

cleared_tree_tile_observes_maintenance_for_local_spread_test()->
    Now=500000,Month=43200,Parent=330,
    Trees=yonder_ecology_trees:put(yonder_ecology_trees:new(),Parent,1,Now-Month),
    P=#{trees=>Trees,tree_capacity=>8,natural_trees=>1,state=>yonder_ecology:new(6,1),
        baseline=>binary:copy(<<0,0,128,128,0,6,1,0>>,1024),protected=>yonder_ecology:candidates()},
    Mask=yonder_ecology:candidates([Parent]),
    [{Target,Parent,Now}]=maps:get(births,yonder_ecology_trees:advance(P,Mask,0,1024,Now,42)),
    Cleared=P#{trees=>yonder_ecology_trees:put(Trees,Target,0,Now-Month+1)},
    ?assertEqual([],maps:get(births,yonder_ecology_trees:advance(Cleared,Mask,0,1024,Now,42))),
    ?assertEqual([{Target,Parent,Now}],maps:get(births,
        yonder_ecology_trees:advance(Cleared,Mask,0,1024,Now+1,42))).

full_capacity_keeps_maturation_but_budget_exhaustion_keeps_spread_test()->
    Now=500000,
    P=#{trees=>yonder_ecology_trees:put(yonder_ecology_trees:new(),330,Now+1,0),
        tree_capacity=>1,natural_trees=>1,state=>yonder_ecology:new(6,1),
        baseline=>binary:copy(<<0,0,128,128,0,6,1,0>>,1024),protected=>yonder_ecology:candidates()},
    Mask=yonder_ecology:candidates([330]),
    Waiting=yonder_ecology_trees:advance(P,Mask,0,1024,Now,42),
    ?assertEqual(Now+1,maps:get(due,Waiting)),
    Mature=yonder_ecology_trees:advance(P,Mask,0,1024,Now+1,42),
    ?assertEqual([330],maps:get(maturations,Mature)),
    Border=P#{trees=>yonder_ecology_trees:new(),tree_capacity=>8,natural_trees=>0,
        tree_borders=><<(binary:copy(<<1:32/little>>,32))/binary,0:3072>>},
    R=yonder_ecology_trees:advance(Border,yonder_ecology:candidates([0,1,2]),0,3,Now,42),
    ?assertEqual(2,length(maps:get(births,R))),
    ?assert(lists:member(2,maps:get(wake,R))),
    %% A later bounded slice can resume the deferred border candidate.
    Next=yonder_ecology_trees:advance(Border#{trees=>maps:get(trees,R),natural_trees=>2},
        yonder_ecology:candidates([2]),2,3,Now,42),
    ?assertEqual(1,length(maps:get(births,Next))).

border_tree_establishment_test()->
    Now=500000,B= <<0:3072,1:32/little,0:992>>,
    P=#{trees=>yonder_ecology_trees:new(),tree_capacity=>1,natural_trees=>0,
        tree_borders=>B,state=>yonder_ecology:new(8,1),
        baseline=>binary:copy(<<0,0,128,128,0,8,1,0>>,1024),protected=>yonder_ecology:candidates()},
    R=yonder_ecology_trees:advance(P,yonder_ecology:candidates([0]),0,1,Now,42),
    ?assertEqual([{0,0,43201}],maps:get(births,R)),
    %% A protected target or recently tended meadow cannot receive this seed.
    Tended=yonder_ecology_trees:advance(P#{state=>yonder_ecology:new(8,Now)},
        yonder_ecology:candidates([0]),0,1,Now,42),
    ?assertEqual([],maps:get(births,Tended)).

late_tree_work_does_not_replay_months_or_age_new_seedlings_test()->
    Month=43200,Now=500000,Parent=330,Last=Now-6*Month,
    P=#{trees=>yonder_ecology_trees:put(yonder_ecology_trees:new(),Parent,1,Last),
        tree_capacity=>8,natural_trees=>1,state=>yonder_ecology:new(6,1),
        baseline=>binary:copy(<<0,0,128,128,0,6,1,0>>,1024),protected=>yonder_ecology:candidates()},
    Mask=yonder_ecology:candidates([Parent]),
    R=yonder_ecology_trees:advance(P,Mask,0,1024,Now,42),
    [{Child,Parent,Event}]=maps:get(births,R),
    ?assertEqual(Last+Month,Event),
    ?assertEqual([Parent],maps:get(attempts,R)),
    ?assertEqual({Now+4*Month,0},yonder_ecology_trees:cell(maps:get(trees,R),Child)),
    %% A transaction retry selects the same event; a committed retry at the
    %% same time cannot replay the five other missed months or mature the child.
    ?assertEqual(R,yonder_ecology_trees:advance(P,Mask,0,1024,Now,42)),
    Committed=P#{trees=>maps:get(trees,R),natural_trees=>2},
    Again=yonder_ecology_trees:advance(Committed,yonder_ecology:candidates([Parent,Child]),0,1024,Now,42),
    ?assertEqual([],maps:get(births,Again)),
    ?assertEqual([],maps:get(maturations,Again)),
    ?assertEqual([],maps:get(attempts,Again)),
    ?assertEqual(Now+Month,maps:get(due,Again)),
    Young=yonder_ecology_trees:advance(Committed,yonder_ecology:candidates([Child]),0,1024,Now+4*Month-1,42),
    %% Late work may grow the child to stage two, but cannot seed from it.
    ?assertEqual([Child],maps:get(maturations,Young)),
    ?assertEqual([],maps:get(births,Young)),
    ?assertEqual(Now+4*Month,maps:get(due,Young)),
    Mature=yonder_ecology_trees:advance(Committed,yonder_ecology:candidates([Child]),0,1024,Now+4*Month,42),
    ?assertEqual([Child],maps:get(maturations,Mature)),
    ?assertEqual([],maps:get(births,Mature)).

surface_density_and_footing_test()->
    State=yonder_ecology:edit(yonder_ecology:new(0,1),0,#{cover=>7,density=>2}),
    {ok,{1,S}}=yonder_ecology:apply_packet(none,yonder_ecology:snapshot(1,State)),
    ?assertEqual(71,binary:at(S,0)),
    ?assertEqual(0.85,yonder_terrain_traits:movement(binary:at(S,0),0)),
    ?assertEqual(1.0,yonder_terrain_traits:movement(7 bor 32,0)),
    ?assertEqual(0.65,yonder_terrain_traits:movement(11,0)),
    ?assertEqual(0.75,yonder_terrain_traits:movement(16,0.1)),
    ?assertEqual(1.0,yonder_terrain_traits:movement(16,-0.1)).

shared_cache_budget_and_recovery_test()->
    Table=case ets:whereis(yonder_chunk_subscribers) of
        undefined->ets:new(yonder_chunk_subscribers,[named_table,public,bag]);_->none end,
    {ok,S0}=yonder_ecology_cache:init([]),From={self(),make_ref()},Key={10000,10000},
    try
        {reply,ok,S1}=yonder_ecology_cache:handle_call({watch,Key},From,S0),
        {reply,ok,S1}=yonder_ecology_cache:handle_call({watch,Key},From,S1),
        State=yonder_ecology:new(11,1),Packet=yonder_ecology:snapshot(1,State),
        {reply,ok,S2}=yonder_ecology_cache:handle_call({publish,Key,1,Packet},From,S1),
        ?assertEqual(11,yonder_ecology_cache:footing(320000,320000)),
        Bad=yonder_ecology:delta(2,3,[{0,#{cover=>7,density=>2}}]),
        {reply,{error,snapshot_required},S3}=yonder_ecology_cache:handle_call({publish,Key,3,Bad},From,S2),
        ?assertEqual(11,yonder_ecology_cache:footing(320000,320000)),
        {reply,ok,S4}=yonder_ecology_cache:handle_call({publish,Key,3,yonder_ecology:snapshot(3,State)},From,S3),
        ?assertEqual(maps:get(waiting,S1),maps:get(waiting,S4)), %% Baseline still needs its bounded initial read.
        {reply,ok,S5}=yonder_ecology_cache:handle_call({unwatch,self(),Key},From,S4),
        ?assertEqual(131072+yonder_ecology_history:charge(),maps:get(charged,S5)),
        {Bound,Rejected}=lists:foldl(fun(I,{S,N})->
            case yonder_ecology_cache:handle_call({watch,{I,0}},From,S) of
                {reply,ok,Next}->{Next,N};{reply,{error,ecology_budget},Next}->{Next,N+1} end
        end,{S5,0},lists:seq(1,4000)),
        ?assert(Rejected>0),?assert(maps:get(charged,Bound)=<16777216)
    after ets:delete(yonder_ecology_cache),case Table of none->ok;_->ets:delete(Table) end end.

condition_display_equivalence_test()->
    A=yonder_condition:new(),
    {_,Wounded}=yonder_condition:apply_damage(A,head,15.0,#{type=>wound}),
    [ ?assertEqual(yonder_condition:display_key(A)=/=yonder_condition:display_key(B),
        yonder_condition:display_changed(A,B)) || B<-[A,A#{stamina=>0.0},A#{hunger=>30.0},Wounded] ].

baseline(Desired)->binary:copy(<<0,0,128,128,0,Desired,0,0>>,1024).
work(Is)->#{mask=>yonder_ecology:candidates(Is),cursor=>0,next_due=>none}.
advance(S,Is,Now)->yonder_ecology:advance(baseline(8),S,work(Is),yonder_ecology:candidates(),binary:copy(<<255>>,128),Now).
continue(R,Now)->yonder_ecology:advance(baseline(8),maps:get(state,R),R,yonder_ecology:candidates(),binary:copy(<<255>>,128),Now).
cover(R,I)->maps:get(cover,yonder_ecology:cell(maps:get(state,R),I)).

stumps_do_not_seed_or_regrow_test()->
    Now=500000,Cell=330,
    P=#{trees=>yonder_ecology_trees:put(yonder_ecology_trees:new(),Cell,16#ffffffff,0),
        tree_capacity=>8,natural_trees=>1,state=>yonder_ecology:new(6,1),
        baseline=>binary:copy(<<0,0,128,128,0,6,1,0>>,1024),protected=>yonder_ecology:candidates()},
    R=yonder_ecology_trees:advance(P,yonder_ecology:candidates([Cell]),0,1024,Now,42),
    ?assertEqual([],maps:get(births,R)),?assertEqual([],maps:get(wake,R)),
    Stump=#{natural=>true,planted_ms=>1,stage=>4},
    ?assertEqual(Stump,yonder_ecology_trees:mature(Stump,Now*60000)),
    Sapling=Stump#{stage=>0},
    ?assertEqual(2,maps:get(stage,yonder_ecology_trees:mature(Sapling,120*86400000))),
    ?assertEqual(3,maps:get(stage,yonder_ecology_trees:mature(Sapling,120*86400000+1))).

pine_growth_stages_remain_timestamp_driven_test()->
    Born=500000,Cell=330,M=Born+172800,
    Tree=#{natural=>true,planted_ms=>Born*60000,stage=>0},
    P=#{trees=>yonder_ecology_trees:put(yonder_ecology_trees:new(),Cell,M,0),
        tree_capacity=>1,natural_trees=>1,state=>yonder_ecology:new(6,Born),
        baseline=>binary:copy(<<0,0,128,128,0,6,1,0>>,1024),protected=>yonder_ecology:candidates()},
    Mask=yonder_ecology:candidates([Cell]),
    Wait=yonder_ecology_trees:advance(P,Mask,0,1024,Born+57599,42),
    ?assertEqual([],maps:get(maturations,Wait)),?assertEqual(Born+57600,maps:get(due,Wait)),
    First=yonder_ecology_trees:advance(P,Mask,0,1024,Born+57600,42),
    ?assertEqual([Cell],maps:get(maturations,First)),?assertEqual([],maps:get(births,First)),
    ?assertEqual(Born+115200,maps:get(due,First)),
    One=yonder_ecology_trees:mature(Tree,(Born+57600)*60000),?assertEqual(1,maps:get(stage,One)),
    Next=P#{trees=>maps:get(trees,First)},
    ?assertEqual([],maps:get(maturations,yonder_ecology_trees:advance(Next,Mask,0,1024,Born+57600,42))),
    Second=yonder_ecology_trees:advance(Next,Mask,0,1024,Born+115200,42),
    ?assertEqual([Cell],maps:get(maturations,Second)),?assertEqual(M,maps:get(due,Second)),
    ?assertEqual(2,maps:get(stage,yonder_ecology_trees:mature(One,(Born+115200)*60000))),
    Adult=yonder_ecology_trees:advance(P,Mask,0,1024,M+1000,42),
    ?assertEqual([Cell],maps:get(maturations,Adult)),?assertEqual(M+1000+43200,maps:get(due,Adult)),
    ?assertEqual(3,maps:get(stage,yonder_ecology_trees:mature(Tree,(M+1000)*60000))).

establishment_identity_survives_delayed_retry_test()->
    Due=500000,I=330,
    P=#{trees=>yonder_ecology_trees:put(yonder_ecology_trees:new(),I,1,Due-43200),
        tree_capacity=>8,natural_trees=>1,state=>yonder_ecology:new(6,1),
        baseline=>binary:copy(<<0,0,128,128,0,6,1,0>>,1024),protected=>yonder_ecology:candidates()},
    Mask=yonder_ecology:candidates([I]),
    A=yonder_ecology_trees:advance(P,Mask,0,1024,Due,42),
    B=yonder_ecology_trees:advance(P,Mask,0,1024,Due+60,42),
    ?assertEqual(maps:get(births,A),maps:get(births,B)),
    [Event]=maps:get(births,A),
    Tree=yonder_tree_payload:decode(maps:get(payload,yonder_ecology_trees:row(1,{0,0},Event,42,Due+60))),
    ?assertEqual((Due+60)*60000,maps:get(planted_ms,Tree)).

%% Retained client subscriptions are independent of resident server pages.
cache_reload_and_unloaded_publication_test()->
    Tables=[yonder_chunk_subscribers,yonder_player_replicas,yonder_region_routes],
    [ets:new(T,[named_table,public,case T of yonder_chunk_subscribers->bag;_->set end])||T<-Tables],
    Token=make_ref(),Key={9,9},Owner=self(),
    ets:insert(yonder_region_routes,{{0,0},Owner,Token}),
    ets:insert(yonder_player_replicas,{1,#{region=>{0,0},owner=>Owner,token=>Token,session=>self()}}),
    ets:insert(yonder_chunk_subscribers,{Key,1,Owner}),
    {ok,S0}=yonder_ecology_cache:init([]),From={self(),make_ref()},
    Packet=yonder_ecology:snapshot(1,yonder_ecology:new(8,1)),
    try
        {reply,ok,S1}=yonder_ecology_cache:handle_call({publish,Key,1,Packet},From,S0),
        receive {push,{ecology,9,9,Packet}}->ok after 1000->error(unloaded_notice_lost) end,
        ?assertEqual(pending,yonder_ecology_cache:peek(Key)),
        ?assertEqual(maps:get(charged,S0),maps:get(charged,S1)),
        {reply,ok,S2}=yonder_ecology_cache:handle_call({watch,Key},From,S1),
        Ref=make_ref(),Pending=S2#{pending=>#{Ref=>Key},charged=>maps:get(charged,S2)+16384},
        {noreply,S3}=yonder_ecology_cache:handle_info({yonder_db,Ref,{ok,Packet}},Pending),
        receive {ecology_ready,Key}->ok after 1000->error(missing_readiness) end,
        receive {push,{ecology,9,9,_}}->error(unchanged_reload_broadcast) after 0->ok end,
        %% A read can overtake a committed notice. Existing client subscribers
        %% did not receive that read and must still receive the durable notice.
        State2=yonder_ecology:edit(yonder_ecology:new(8,1),0,#{cover=>7,density=>2}),
        Snapshot2=yonder_ecology:snapshot(2,State2),Overtake=make_ref(),
        {noreply,S3a}=yonder_ecology_cache:handle_info({yonder_db,Overtake,{ok,Snapshot2}},
            S3#{pending=>#{Overtake=>Key},charged=>maps:get(charged,S3)+16384}),
        receive {ecology_ready,Key}->ok after 1000->error(overtaking_read_not_ready) end,
        receive {push,{ecology,9,9,_}}->error(overtaking_read_broadcast) after 0->ok end,
        Delta2=yonder_ecology:delta(1,2,[{0,#{cover=>7,density=>2}}]),
        {reply,ok,S3a}=yonder_ecology_cache:handle_call({publish,Key,2,Delta2},From,S3a),
        receive {push,{ecology,9,9,Delta2}}->ok after 1000->error(overtaken_notice_lost) end,
        {ok,Client1}=yonder_ecology:apply_packet(none,Packet),
        ?assertEqual({ok,yonder_ecology_cache:peek(Key)},yonder_ecology:apply_packet(Client1,Delta2)),
        %% A genuinely missed base still recovers through one snapshot.
        Bad=yonder_ecology:delta(3,4,[{0,#{cover=>7,density=>2}}]),
        {reply,{error,snapshot_required},S4}=yonder_ecology_cache:handle_call({publish,Key,4,Bad},From,S3a),
        NewPacket=yonder_ecology:snapshot(4,yonder_ecology:new(7,1)),Ref2=make_ref(),
        Pending2=S4#{pending=>#{Ref2=>Key},charged=>maps:get(charged,S4)+16384},
        {noreply,S5}=yonder_ecology_cache:handle_info({yonder_db,Ref2,{ok,NewPacket}},Pending2),
        receive {push,{ecology,9,9,NewPacket}}->ok after 1000->error(missing_recovery_broadcast) end,
        ?assertEqual(false,maps:get(refresh,maps:get(Key,maps:get(pages,S5)))),
        {reply,ok,_}=yonder_ecology_cache:handle_call({unwatch,self(),Key},From,S5)
    after
        ets:delete(yonder_ecology_cache),[ets:delete(T)||T<-Tables]
    end.

immutable_environment_cache_test()->
 {ok,S0}=yonder_ecology_cache:init([]),Key={123,456},From={self(),make_ref()},
 try
  {reply,ok,S1}=yonder_ecology_cache:handle_call({watch,Key},From,S0),
  Packet=yonder_ecology:snapshot(1,yonder_ecology:new(0,1)),
  Environment=yonder_habitat:environment(binary:copy(<<1,12,180,100,0,15,2,220>>,1024)),
  Ref=make_ref(),Pending=S1#{pending=>#{Ref=>Key},charged=>maps:get(charged,S1)+16384},
  {noreply,S2}=yonder_ecology_cache:handle_info({yonder_db,Ref,{ok,#{packet=>Packet,environment=>Environment}}},Pending),
  ?assertEqual(#{},maps:get(waiting,S2)),
  ?assertEqual(limestone_outcrop,yonder_habitat:geology(123*32,456*32)),
  ?assert(yonder_habitat:spring(#{},123*32,456*32)),
  ?assertEqual(0,yonder_ecology_cache:footing(123*32,456*32)),
  {reply,ok,_}=yonder_ecology_cache:handle_call({unwatch,self(),Key},From,S2),
  ?assertEqual(none,yonder_ecology_cache:environment(123*32,456*32))
 after ets:delete(yonder_ecology_cache) end.

%% Returning after a long dormant interval consumes one current bounded slice,
%% not one job per missed hour/month. Due timestamps remain elapsed-time based.
dormant_ground_catches_up_with_existing_cell_budget_test()->
    Started=100000,Now=Started+10*365*1440,
    Initial=lists:foldl(fun(I,S)->yonder_ecology:edit(S,I,
        #{cover=>7,density=>0,harvest_due=>Started+1440,maintained=>Started}) end,
        yonder_ecology:new(7,Started),lists:seq(0,99)),
    Baseline=binary:copy(<<0,0,128,128,0,7,0,0>>,1024),
    Work=work(lists:seq(0,99)),
    First=yonder_ecology:advance(Baseline,Initial,Work,yonder_ecology:candidates(),
        binary:copy(<<255>>,128),Now,60),
    ?assertEqual(60,length(maps:get(edits,First))),
    ?assertEqual(60,maps:get(cursor,First)),
    #{density:=2,harvest_due:=0}=yonder_ecology:cell(maps:get(state,First),0),
    Second=yonder_ecology:advance(Baseline,maps:get(state,First),First,yonder_ecology:candidates(),
        binary:copy(<<255>>,128),Now,60),
    ?assertEqual(40,length(maps:get(edits,Second))),
    ?assertEqual(0,maps:get(cursor,Second)),
    ?assertEqual(none,maps:get(due,Second)),
    ?assertEqual(yonder_ecology:candidates(),maps:get(mask,Second)).
