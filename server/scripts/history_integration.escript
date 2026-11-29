#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main(Args)->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(epgsql),
    {ok,_}=application:ensure_all_started(crypto),
    {ok,C}=epgsql:connect(yonder_db_config:connection()),
    Path=case Args of [P]->P;[]->fixture(Root) end,
    try
        ok=yonder_pg:migrate(C),
        {ok,W,#{history:=#{sites:=Sites,relics:=Relics,entities:=Count}}}=yonder_world_admin:prepare(C,iolist_to_binary(["history-integration-",integer_to_list(erlang:system_time(microsecond))]),Path),
        true=Sites>0,true=Relics>0,true=Count>Relics,
        {ok,_,[{Sha,Bin}]}=epgsql:equery(C,"SELECT sha256,canonical FROM yonder_world_history WHERE world_id=$1",[W]),
        Sha=crypto:hash(sha256,Bin),
        {ok,_,Before}=epgsql:equery(C,"SELECT id,payload FROM yonder_entities WHERE world_id=$1 AND kind=2 ORDER BY id",[W]),
        Count=length(Before),
        BookRows=[{Id,I#{id=>Id}}||{Id,Payload}<-Before,#{item:=I}<-[binary_to_term(Payload,[safe])],maps:is_key(document,I)],
        true=length(BookRows)>0,[{BookId,Book}|_]=BookRows,
        {ok,Page}=yonder_documents_pg:read(C,W,BookId,1),true=byte_size(maps:get(text,Page))>0,
        Player=(yonder_player:new(<<"reader">>))#{id=>1,inventory=>[maps:without([tile_x,tile_y,ox,oy],Book)],selected=>none},
        {document_view,BookId,1,1,_,_,0,Text,<<>>}=yonder_document_actions:view(#{items=>#{}},Player,BookId,1,Page,0),
        true=byte_size(Text)>0,
        [House|_]=[I#{id=>Id}||{Id,Payload}<-Before,#{item:=#{type:=building_plan}=I}<-[binary_to_term(Payload,[safe])]],
        Footprints=yonder_expansion_storage:chunks(House),
        {ok,_,StoredFootprints}=epgsql:equery(C,"SELECT x,y FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=$2 ORDER BY x,y",[W,maps:get(id,House)]),
        Footprints=StoredFootprints,
        ok=yonder_world_admin:publish(C,W),
        Items=[I#{id=>Id}||{Id,B}<-Before,#{item:=I}<-[binary_to_term(B,[safe])]],
        Chunks=lists:usort(lists:append([yonder_expansion_storage:chunks(I)||I<-Items])),
        lists:foreach(fun({X,Y})->{ok,_}=yonder_pg:execute(C,{get_chunk,W,X,Y}) end,Chunks),
        Mines=[I||#{type:=mine_section}=I<-Items],
        lists:foreach(fun(I)->
            Id=maps:get(id,I),Now=erlang:system_time(millisecond),rubble=yonder_mining:status(I,Now),
            Miner=(yonder_player:new(<<"miner">>))#{id=>1,x=>maps:get(tile_x,I)+0.5,y=>maps:get(tile_y,I)+0.5},
            {ok,#{ground:=[{put,Cleared}]}}=yonder_mining:plan(#{items=>#{Id=>I}},Miner,708,{mine,Id,0},Now,fun()->0 end),
            open=yonder_mining:status(Cleared,Now),_=yonder_mining:visual(Cleared,Now),
            {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_ecology_mine_cells WHERE world_id=$1 AND entity_id=$2",[W,Id])
        end,Mines),
        Taken=take_cache(C,W,Root,Items),
        lists:foreach(fun({X,Y})->
            {ok,_}=yonder_pg:execute(C,{get_chunk,W,X,Y}),
            {ok,#{surface:=Objects}}=yonder_pg:execute(C,{object_bundle,W,1,X,Y}),
            true=lists:any(fun({item,I})->maps:get(id,I)=:=maps:get(id,House);(_)->false end,Objects)
        end,Footprints),
        %% A changed item remains changed after connection/runtime reconstruction;
        %% reopening the world cannot regenerate history or resurrect its relics.
        {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET deleted=true,revision=revision+1 WHERE world_id=$1 AND id=$2",[W,BookId]),
        {ok,Restart}=epgsql:connect(yonder_db_config:connection()),
        try
            check_taken(Restart,W,Taken),
            {ok,_,[{Sha,Bin}]}=epgsql:equery(Restart,"SELECT sha256,canonical FROM yonder_world_history WHERE world_id=$1",[W]),
            {ok,_,[{true}]}=epgsql:equery(Restart,"SELECT deleted FROM yonder_entities WHERE world_id=$1 AND id=$2",[W,BookId]),
            {ok,Page}=yonder_documents_pg:read(Restart,W,BookId,1),
            {ok,_,[{Count}]}=epgsql:equery(Restart,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=2",[W])
        after epgsql:close(Restart) end,
        {error,_}=epgsql:equery(C,"UPDATE yonder_world_history SET seed=seed+1 WHERE world_id=$1",[W]),
        invalid_import(C,Root),
        io:format("PASS history: ~B sites, ~B relics, ~B existing gameplay objects, real document views, footprint recovery and immutable restart persistence~n",[Sites,Relics,Count])
    after epgsql:close(C),case Args of []->file:delete(Path);_->ok end end.
fixture(Root)->
    {ok,yonder_history_tests,Code}=compile:file(filename:join(Root,"test/yonder_history_tests.erl"),[binary]),
    {module,yonder_history_tests}=code:load_binary(yonder_history_tests,"yonder_history_tests.erl",Code),
    H=yonder_history_tests:fixture(),Terrain=binary:copy(<<80:32/little,0,20:32/little>>,65*65),
    Path=filename:join("/tmp","yonder-history-integration-"++integer_to_list(erlang:unique_integer([positive]))++".ymap"),
    ok=file:write_file(Path,[<<"YMAP",3:16/little,64:16/little,64:16/little,1.0:32/little-float,1.0:32/little-float,0.0:32/little-float,2:32/little>>,
        <<1:32/little,(byte_size(Terrain)):32/little>>,Terrain,<<8:32/little,(byte_size(H)):32/little>>,H]),Path.

invalid_import(C,Root)->
    P=fixture(Root),{ok,B}=file:read_file(P),At=34+(29*65+29)*9,
    try
        lists:foreach(fun({Corner,Reason})->
            Bad= <<(binary:part(B,0,At))/binary,Corner/binary,(binary:part(B,At+9,byte_size(B)-At-9))/binary>>,
            ok=file:write_file(P,Bad),Name=iolist_to_binary(["bad-history-",integer_to_list(erlang:system_time(microsecond))]),
            {error,Reason}=yonder_world_admin:prepare(C,Name,P),
            {ok,_,[{W,false,0}]}=epgsql:equery(C,"SELECT w.id::text,i.complete,(SELECT count(*) FROM yonder_world_history h WHERE h.world_id=w.id) FROM yonder_worlds w JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.name=$1",[Name]),
            {error,replacement_not_ready}=yonder_world_admin:publish(C,W)
        end,[{<<(-1):32/little-signed,0,(-20):32/little-signed>>,history_wet_site},{<<81:32/little,0,20:32/little>>,history_elevation_mismatch}])
    after file:delete(P) end.

take_cache(C,W,Root,Items)->
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),put(fixture_pg,{C,W}),
    [Cache0|_]=[I||#{history:=#{cache:=true}}=I<-Items],Cid=maps:get(id,Cache0),
    X=maps:get(tile_x,Cache0),Y=maps:get(tile_y,Cache0),
    {ok,#{surface:=Objects}}=yonder_pg:execute(C,{object_bundle,W,1,X div 32,Y div 32}),
    [Cache]=[I||{item,#{id:=Id}=I}<-Objects,Id=:=Cid],
    [Loot|_]=yonder_item:contents(Cache),Lid=maps:get(id,Loot),
    User= <<"hist",(binary:encode_hex(crypto:strong_rand_bytes(4)))/binary>>,
    ok=fixture_pg:seed_player(yonder_player:new(User,{X+0.5,Y+0.5})),
    {ok,Loaded}=fixture_pg:load_player(User),P=maps:merge(yonder_player:new(User),Loaded),Actor=maps:get(entity_id,P),
    {ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
    {ok,Plan}=yonder_transfer:take_stored(#{width=>Width,height=>Height,items=>#{Cid=>Cache}},P,Cache,Lid),
    Rows=maps:from_list([begin {ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),{Id,R} end||Id<-[Actor,Cid,Lid]]),
    {ok,Request}=yonder_transfer_pg:request(W,1,<<"00000000-0000-0000-0000-000000000123">>,crypto:hash(sha256,<<"take historic stores">>),Plan,Rows),
    {ok,_,committed}=yonder_pg:execute(C,Request),
    Result={Cid,Lid,Actor,X div 32,Y div 32},check_taken(C,W,Result),Result.
check_taken(C,W,{Cid,Lid,Actor,X,Y})->
    {ok,#{surface:=Objects}}=yonder_pg:execute(C,{object_bundle,W,1,X,Y}),
    [Cache]=[I||{item,#{id:=Id}=I}<-Objects,Id=:=Cid],
    false=lists:any(fun(I)->maps:get(id,I)=:=Lid end,yonder_item:contents(Cache)),
    {ok,_,[{Actor,false}]}=epgsql:equery(C,"SELECT container_id,deleted FROM yonder_entities WHERE world_id=$1 AND id=$2",[W,Lid]),ok.
