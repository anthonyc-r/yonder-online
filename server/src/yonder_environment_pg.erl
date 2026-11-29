-module(yonder_environment_pg).
-export([settle/7]).
%% The pool owns the transaction and runtime fence. Row locks serialize breaks
%% against thaw and competing regional requests; publication follows commit.
settle(C,W,X,Y,Now,Climate,Breaks)->
    Seed0=maps:get(seed,Climate,W),Seed=case is_binary(Seed0) of true->Seed0;false->term_to_binary(Seed0) end,
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_climate_worlds(world_id,started_ms,climate_seed) VALUES($1,$2,$3) ON CONFLICT DO NOTHING",[W,Now,Seed]),
    {ok,_,[{Start}]}=epgsql:equery(C,"SELECT started_ms FROM yonder_climate_worlds WHERE world_id=$1",[W]),
    {ok,T}=yonder_pg_terrain:get(C,W,X,Y),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_environment_pages(world_id,x,y,settled_ms,cells,break_times,moisture) VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT DO NOTHING",[W,X,Y,Start,yonder_environment:empty(),<<0:65536>>,binary:copy(<<32768:16/little>>,1024)]),
    {ok,_,[{Revision,At,Cells,BreakTimes,Wet,PartialAt,PartialCells,PartialWet}]}=epgsql:equery(C,
        "SELECT revision,settled_ms,cells,break_times,moisture,catchup_ms,catchup_cells,catchup_moisture "
        "FROM yonder_environment_pages WHERE world_id=$1 AND x=$2 AND y=$3 FOR UPDATE",[W,X,Y]),
    {From,Working,WorkingWet}=case PartialAt of null->{At,Cells,Wet};_->{PartialAt,PartialCells,PartialWet} end,
    Width=maps:get(width,T),Height=maps:get(height,T),Snapshot=maps:get(snapshot,T),
    Over=maps:from_list([{I,B}||{I,_,B}<-maps:get(overlays,T)]),
    Heights= << <<(begin Idx=min(Height-1,I div 32)*Width+min(Width-1,I rem 32),
        <<Z:32/little-signed,_/binary>>=maps:get(Idx,Over,binary:part(Snapshot,Idx*9,9)),Z end):32/little-signed>> || I<-lists:seq(0,1023) >>,
    %% Habitat packs four two-bit tiles per byte.
    Habitat=maps:get(habitat,T),
    Salt= << <<(case Habitat of B when is_binary(B),byte_size(B)=:=256->(binary:at(B,I div 4) bsr ((I rem 4)*2)) band 3;_->0 end)>> || I<-lists:seq(0,1023)>>,
    Started=erlang:monotonic_time(microsecond),
    {Settled,Moisture,Through}=yonder_db_pool:ecology_evaluate(fun()->
        yonder_environment:advance_step(Working,WorkingWet,From,Now,Climate,#{x=>X,y=>Y,heights=>Heights,salt=>Salt}) end),
    yonder_metrics:observe(environment_settle,erlang:monotonic_time(microsecond)-Started),
    Complete=Through>=Now,
    %% An ice break belongs to its original event time, after historical
    %% weather has caught up. The cache retains these intents between steps.
    {Next,Times}=lists:foldl(fun apply_break/2,{Settled,BreakTimes},case Complete of true->Breaks;false->[] end),
    R=case Complete of
        false->
            %% Ecology also reads moisture directly from PostgreSQL. Keep its
            %% published reservoir unchanged while saving resumable progress.
            {ok,1}=epgsql:equery(C,"UPDATE yonder_environment_pages SET catchup_ms=$4,catchup_cells=$5,catchup_moisture=$6 "
                "WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Through,Next,Moisture]),Revision;
        true->
            Published=Revision+case Next=:=Cells andalso Moisture=:=Wet of true->0;false->1 end,
            {ok,1}=epgsql:equery(C,"UPDATE yonder_environment_pages SET revision=$4,settled_ms=$5,cells=$6,break_times=$7,moisture=$8,"
                "catchup_ms=NULL,catchup_cells=NULL,catchup_moisture=NULL WHERE world_id=$1 AND x=$2 AND y=$3",
                [W,X,Y,Published,Through,Next,Times,Moisture]),Published
    end,
    {ok,#{revision=>R,cells=>Next,moisture=>Moisture,at=>Through,complete=>Complete}}.

apply_break({I,Stamp},State)->apply_break(I,Stamp,always,State);
apply_break({I,Stamp,thin},State)->apply_break(I,Stamp,thin,State).
apply_break(I,Stamp,Mode,{B,Ts})->
    <<Head:(I*8)/binary,Recorded:64/little,Tail/binary>>=Ts,
    Conditional=1 bsl 63,Previous=Recorded band (Conditional-1),
    %% A conditional no-op must be recorded too: retrying that event after
    %% thaw/refreeze must not break new ice. The high bit permits an unconditional
    %% break from the same millisecond to upgrade a conditional no-op.
    case Stamp>Previous orelse
            (Stamp=:=Previous andalso Mode=:=always andalso Recorded band Conditional=/=0) of
        false->{B,Ts};
        true->Ice=maps:get(ice,yonder_environment:cell(B,I)),
            Break=Mode=:=always orelse (Ice>0 andalso Ice<120),
            Next=case Break of true->yonder_environment:break(B,I);false->B end,
            Time=case Break of true->Stamp;false->Stamp bor Conditional end,
            {Next,<<Head/binary,Time:64/little,Tail/binary>>}
    end.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
thin_break_respects_thickness_and_snow_test()->
    Cells= <<23:16/little,1:16/little,23:16/little,1199:16/little,
        23:16/little,1200:16/little,23:16/little,1500:16/little,
        23:16/little,0:16/little,0:(1019*32)>>,
    {Next,_}=lists:foldl(fun apply_break/2,{Cells,<<0:65536>>},
        [{I,1234,thin}||I<-lists:seq(0,4)]),
    ?assertEqual([0.0,0.0,120.0,150.0,0.0],
        [maps:get(ice,yonder_environment:cell(Next,I))||I<-lists:seq(0,4)]),
    ?assertEqual([2.3,2.3,2.3,2.3,2.3],
        [maps:get(snow,yonder_environment:cell(Next,I))||I<-lists:seq(0,4)]).

thin_break_retry_and_unconditional_upgrade_test()->
    Thin=binary:copy(<<0:16,500:16/little>>,1024),
    Thick=binary:copy(<<0:16,1200:16/little>>,1024),
    {Hole,Times}=apply_break({0,1234,thin},{Thin,<<0:65536>>}),
    ?assertEqual(0.0,maps:get(ice,yonder_environment:cell(Hole,0))),
    %% A delayed retry keeps its original timestamp, even after ice regrows.
    ?assertEqual({Thin,Times},apply_break({0,1234,thin},{Thin,Times})),
    ?assertEqual({Thin,Times},apply_break({0,1233},{Thin,Times})),
    {Thick,Skipped}=apply_break({0,1235,thin},{Thick,Times}),
    ?assertEqual({Thin,Skipped},apply_break({0,1235,thin},{Thin,Skipped})),
    {Opened,Upgraded}=apply_break({0,1235},{Thick,Skipped}),
    ?assertEqual(0.0,maps:get(ice,yonder_environment:cell(Opened,0))),
    <<1235:64/little,_/binary>>=Upgraded,
    ?assertEqual({Thin,Upgraded},apply_break({0,1235,thin},{Thin,Upgraded})).

environment_request_break_validation_test()->
    Q=fun(Breaks)->{environment,<<"world">>,1,0,0,2000,#{},Breaks} end,
    ?assert(yonder_pg:valid_request(Q([{0,1000},{1023,2000,thin}]))),
    [?assertNot(yonder_pg:valid_request(Q([B])))||B<-[{0,1000,thick},{1024,1000,thin},
        {0,2001,thin},{0,0,thin},{0,1000.0,thin},{0,1000,thin,extra}]],
    ?assertNot(yonder_pg:valid_request({environment,<<"world">>,1,0,0,1 bsl 63,#{},[{0,1 bsl 63,thin}]})).
-endif.
