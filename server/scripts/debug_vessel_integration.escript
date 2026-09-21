#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{case X=<16 of true->0;false->-100 end,dirt,-110}}
        ||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    Path=filename:join(Directory,"debug-boat.ymap"),
    ok=yonder_map:save(Path,#{width=>64,height=>64,spawn=>{15.95,32.0,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),User= <<"debugsailor">>,
    %% Spawn offshore: no safe landing exists anywhere beside the dropped boat.
    Water=yonder_map:height_to_m(yonder_map:water_height()),
    Swimmer=(yonder_player:new(User,{25.0,32.0}))#{z=>Water,
        locomotion=>#{mode=>walking,z=>Water,vx=>0.0,vy=>0.0,vz=>0.0,peak=>Water}},
    ok=fixture_pg:seed_player(Swimmer),
    {ok,Sup}=yonder_sup:start_link(),
    try
        {ok,Player,_,_,_,_,_,_}=yonder_world:join(self(),User),
        {ok,Given}=yonder_debug:give(User,rowboat,73.0),Ship=maps:get(id,Given),
        false=maps:is_key(vessel,Given),
        {ok,_}=yonder_world:context_act(Player,2,{6,0,0,0,Ship}),
        {_,_,Ground}=fixture_pg:load_world(),Hull=maps:get(Ship,Ground),
        #{vessel:=#{remaining:=[],launched:=true},quality:=73.0,fixed:=true}=Hull,
        {ok,#{inventory:=[]}}=fixture_pg:load_player(User),
        {C,W}=get(fixture_pg),
        {ok,_,[{true}]}=epgsql:equery(C,"SELECT launched FROM yonder_vessels WHERE world_id=$1 AND entity_id=$2",[W,Ship]),
        {_,_,LaunchedWorld}=fixture_pg:load_world(),Launched=maps:get(Ship,LaunchedWorld),
        true=yonder_vessel:ready(Launched),
        none=yonder_vessel_actions:landing(#{width=>64,height=>64,corners=>Corners,walls=>#{}},Launched),
        [#{type:=ship_hold,hold_capacity:=20}]=yonder_item:contents(Launched),
        {ok,_}=yonder_world:context_act(Player,810,{4,0,0,0,Ship}),
        {ok,Recovered}=fixture_pg:load_player(User),Ship=maps:get(ship_id,Recovered),
        {ok,_,[{true,Player}]}=epgsql:equery(C,"SELECT launched,helm_id FROM yonder_vessels WHERE world_id=$1 AND entity_id=$2",[W,Ship]),
        receive {push,{vessel_state,#{id:=Ship,vessel:=#{helm:=Player}}}}->ok
        after 1000->error(board_snapshot_missing) end,
        {ok,_}=yonder_world:context_act(Player,811,{4,0,0,0,Ship}),
        receive {push,{vessel_state,#{id:=Ship,vessel:=#{helm:=0,passengers:=Passengers}}}} when map_size(Passengers)=:=0->ok
        after 350->error(disembark_snapshot_delayed) end,
        {ok,Disembarked}=fixture_pg:load_player(User),0=maps:get(ship_id,Disembarked,0),
        io:format("PASS debug boat live give, drop, automatic completion, board from water, helm, disembark and database recovery~n")
    after
        unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end,
        fixture_pg:close()
    end.
