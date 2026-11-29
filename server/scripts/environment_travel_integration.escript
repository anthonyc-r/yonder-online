#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    Path=filename:join(Directory,"travel.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,192),Y<-lists:seq(0,128)]),
    ok=yonder_map:save(Path,#{width=>192,height=>128,spawn=>{48.5,48.5,0.0},corners=>Corners,trees=>#{}}),
    ok=fixture_pg:prepare(Path),{C,_}=get(fixture_pg),
    %% A repeatable storage fault exercises the same queue path as a timed-out
    %% cold page, without depending on machine speed or CPU contention.
    {ok,_,_}=epgsql:squery(C,"CREATE FUNCTION fixture_environment_fault() RETURNS trigger LANGUAGE plpgsql AS $$ "
        "BEGIN IF NEW.x=0 AND NEW.y=0 THEN RAISE EXCEPTION 'fixture unavailable weather page'; END IF; RETURN NEW; END $$"),
    {ok,_,_}=epgsql:squery(C,"CREATE TRIGGER fixture_environment_fault BEFORE UPDATE ON yonder_environment_pages FOR EACH ROW EXECUTE FUNCTION fixture_environment_fault()"),
    ok=fixture_pg:seed_player(yonder_player:new(<<"weatherwait">>,{48.5,48.5})),
    ok=fixture_pg:seed_player(yonder_player:new(<<"weatherwalk">>,{95.8,48.5})),
    {ok,_}=application:ensure_all_started(yonder),
    Drain=fun Loop()->receive _->Loop() end end,
    Sink=spawn(Drain),OtherSink=spawn(Drain),
    try
        A=join(Sink,<<"weatherwait">>),
        {error,_}=menu(A,1),
        B=join(OtherSink,<<"weatherwalk">>),
        {ok,[{context_menu,2,[_|_]}]}=menu(B,2),
        %% Healthy pages must still reach the shared movement readiness path,
        %% including a real chunk crossing while the earlier page keeps failing.
        [begin ok=yonder_world:move(B,1.5707963,1,0),timer:sleep(50) end||_<-lists:seq(1,20)],
        #{x:=Moved}=yonder_router:public(B),true=Moved>96.0,
        {ok,[{context_menu,3,[_|_]}]}=menu(B,3),
        {ok,_,_}=epgsql:squery(C,"DROP TRIGGER fixture_environment_fault ON yonder_environment_pages"),
        recover(A,4),
        [begin ok=yonder_world:move(A,0.0,1,0),timer:sleep(50) end||_<-lists:seq(1,8)],
        #{y:=Recovered}=yonder_router:public(A),true=Recovered>48.5,
        io:format("PASS environment travel: failed page cannot starve another player's menus or chunk crossing; repaired page restores menus and movement~n")
    after exit(Sink,kill),exit(OtherSink,kill),application:stop(yonder),fixture_pg:close() end.

join(Sink,User)->
    {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,Sink,User}),
    gen_server:cast(yonder_router:player(Id),{stream_ready,Id,Sink}),Id.
menu(Id,Token)->
    #{x:=X,y:=Y}=yonder_router:public(Id),
    yonder_world:context_query(Id,Token,{1,trunc(X),trunc(Y),0,0}).
recover(_,0)->error(weather_page_did_not_recover);
recover(Id,Remaining)->case menu(Id,10+Remaining) of
    {ok,[{context_menu,_,[_|_]}]}->ok;
    {error,_}->timer:sleep(100),recover(Id,Remaining-1)
end.
