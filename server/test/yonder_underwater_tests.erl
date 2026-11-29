-module(yonder_underwater_tests).
-include_lib("eunit/include/eunit.hrl").

world(Depth)->#{width=>64,height=>64,items=>#{},walls=>#{},forage_until=>#{},
    corners=>maps:from_list([{{X,Y},{round(-Depth*10),sand,round(-Depth*10)-10}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)])}.
location(Depth)->hd([{X,Y}||X<-lists:seq(3,60),Y<-lists:seq(3,60),yonder_underwater:node(X,Y,Depth)=/=0]).
player(X,Y,Z)->(yonder_player:new(<<"diver">>,{X+0.5,Y+0.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>[],
    locomotion=>#{mode=>diving,z=>Z}}.
plan(W,P,X,Y,Now)->yonder_expansion:plan(W,P,2100,{tile,X,Y},Now,fun()->yonder_identity:entity(item,20) end,success).

resource_distribution_depth_and_cross_language_hash_test()->
    ?assertEqual(2567547265,yonder_underwater:hash(0,0)),
    ?assertEqual(0,yonder_underwater:node(-1,0,20)),
    ?assertEqual(0,yonder_underwater:node(3,3,1.49)),
    Deep=lists:usort([yonder_underwater:node(X,Y,25)||X<-lists:seq(0,100),Y<-lists:seq(0,100)]),
    ?assertEqual([0|lists:seq(513,530)],Deep),
    Shallow=[yonder_underwater:node(X,Y,2)||X<-lists:seq(0,100),Y<-lists:seq(0,100)],
    ?assertEqual([], [N||N<-Shallow,N>=527]),
    ?assert(length([N||N<-Shallow,N>0])<4000).

gather_requires_submersion_reach_and_seabed_test()->
    {X,Y}=location(20),W=world(20),P=player(X,Y,-19.5),
    ?assertMatch({ok,_},plan(W,P,X,Y,1000)),
    ?assertMatch({error,_},plan(W,P#{locomotion=>#{mode=>walking,z=>0.05}},X,Y,1000)),
    ?assertMatch({error,_},plan(W,P#{locomotion=>#{mode=>diving,z=>-1.0}},X,Y,1000)),
    ?assertMatch({error,_},plan(W,P#{x=>X+3.0},X,Y,1000)),
    ?assertMatch({error,_},plan(W,P#{mine_cell=>2},X,Y,1000)),
    ?assertMatch({error,_},plan(W,P#{ship_id=>2},X,Y,1000)),
    ?assertMatch({error,_},plan(W,P,-1,Y,1000)).

mine_entrances_cannot_hide_harvestable_resources_test()->
    {X,Y}=location(20),W=world(20),P=player(X,Y,-19.5),
    Section=#{id=>500,type=>mine_section,tile_x=>X,tile_y=>Y,
        mining=>#{entrance=>true,status=>open,collapse_at=>0}},
    lists:foreach(fun(Status)->
        I=Section#{mining=>#{entrance=>true,status=>Status,collapse_at=>0}},
        Items=#{500=>I},WithEntrance=W#{items=>Items},
        %% Both fixtures without the index and indexed live worlds reject an
        %% entrance at validation and completion, with no reward allocation.
        lists:foreach(fun(View)->
            ?assertEqual([],yonder_underwater:actions(View,P,{tile,X,Y})),
            lists:foreach(fun(Roll)->
                ?assertEqual({error,<<"There are no seabed resources inside a mine entrance">>},
                    yonder_underwater:plan(View,P,2100,{tile,X,Y},1000,
                        fun()->error(allocated_in_mine_entrance) end,Roll))
            end,[validate,success])
        end,[WithEntrance,WithEntrance#{mine_tiles=>yonder_mining:index(Items)}])
    end,[open,rubble]),
    %% An unfinished entrance, a buried tunnel and a nearby entrance leave this
    %% surface tile intact, exactly as the client ecology does.
    lists:foreach(fun(I)->
        Items=#{500=>I},
        ?assertMatch({ok,_},plan(W#{items=>Items,mine_tiles=>yonder_mining:index(Items)},P,X,Y,1000))
    end,[Section#{mining=>#{entrance=>true,status=>solid}},
        Section#{mining=>#{entrance=>false,status=>open,collapse_at=>0}},
        Section#{tile_x=>X+1}]).

cooldown_and_reward_share_atomic_projection_test()->
    {X,Y}=location(20),W=world(20),P=player(X,Y,-19.5),
    {ok,Plan}=plan(W,P,X,Y,1000),After=maps:get(player,Plan),
    [I]=maps:get(inventory,After),Id=maps:get(id,I),Actor=maps:get(entity_id,P),
    ?assertEqual(yonder_underwater:resource(yonder_underwater:node(X,Y,20)),maps:get(type,I)),
    ?assert(maps:get(swimming,maps:get(skills,After))>1.0),
    [{{X,Y},none,Until}]=maps:get(cooldowns,Plan),
    Row=#{id=>Actor,kind=>player,world=><<"world">>,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
        revision=>1,owner_epoch=>1,payload_version=>1,container_id=>null,spatial_key=>null,deleted=>false,
        payload=>yonder_transfer_pg:player_payload(P)},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_economy_pg:request(<<"world">>,1,<<"dive">>,
        crypto:hash(sha256,<<"dive">>),Plan,#{Actor=>Row,Id=>absent},#{cooldowns=>#{{X,Y}=>absent}}),
    ?assert(lists:member({Id,0,0},Locks)),
    ?assert(lists:member({cooldown,forage,X,Y,0,Until},Writes)),
    ?assertMatch({error,_},plan(W#{forage_until=>#{{X,Y}=>Until}},P,X,Y,1001)),
    ?assertMatch({ok,_},plan(W#{forage_until=>#{{X,Y}=>Until}},P,X,Y,Until+1)),
    %% An optimistic cooldown mismatch must reject the entire reward transaction.
    ?assertEqual({error,cooldown_cache_conflict},yonder_economy_pg:request(<<"world">>,1,<<"dive">>,
        crypto:hash(sha256,<<"dive">>),Plan,#{Actor=>Row,Id=>absent},#{cooldowns=>#{{X,Y}=>#{revision=>1,until_ms=>Until}}})).

validation_does_not_allocate_or_train_test()->
    {X,Y}=location(8),P=player(X,Y,-7.5),
    {ok,Plan}=yonder_underwater:plan(world(8),P,2100,{tile,X,Y},1000,fun()->error(allocated_in_validation) end,validate),
    ?assertEqual(maps:get(skills,P),maps:get(skills,maps:get(player,Plan))),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertNot(maps:is_key(cooldowns,Plan)).

all_underwater_recipes_use_physical_inputs_test()->
    W=world(0),Now=erlang:system_time(millisecond),
    lists:foreach(fun(A)->
        R=yonder_catalogue:recipe(A),
        Tool=yonder_item:new(1,maps:get(tool,R),80.0),
        Material=yonder_item:new(2,maps:get(material,R),80.0,maps:get(consume_kg,R)),
        Extras=[yonder_item:new(N,T,80.0,Kg)||{{T,Kg},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(3,2+length(maps:get(extra,R,[]))))],
        P0=(player(5,5,0))#{inventory=>[Tool,Material|Extras],selected=>0,locomotion=>#{mode=>walking,z=>0.05}},
        P=P0#{skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P0))},
        ?assert(lists:keymember(A,1,yonder_expansion:actions(W,P,{inv,2}))),
        {ok,Plan}=yonder_expansion:plan(W,P,A,{inv,2},Now,fun()->900 end,success),
        {ok,Made}=yonder_player:item_by_id(maps:get(player,Plan),900),
        ?assertEqual(maps:get(product,R),maps:get(type,Made)),
        Mass=fun(Player)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,Player)]) end,
        ?assert(abs(Mass(P)-Mass(maps:get(player,Plan)))<0.000001)
    end,lists:seq(2110,2123)++lists:seq(2130,2133)).
