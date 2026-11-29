#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{height(X),grass,min(20,height(X))}} || X<-lists:seq(0,512),Y<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>512,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Novice=yonder_player:new(<<"novice">>,{251.5,10.5}),C=maps:get(condition,Novice),
    ok=fixture_pg:seed_player(Novice#{condition=>C#{stamina=>0.05}}),
    Learner=yonder_player:new(<<"learner">>,{251.5,10.5}),
    ok=fixture_pg:seed_player(Learner#{climb_seconds=>10.1}),
    Air=airborne(yonder_player:new(<<"air">>,{10.5,10.5}),30.05,0.0),
    ok=fixture_pg:seed_player(Air),
    ok=fixture_pg:seed_player(airborne(yonder_player:new(<<"water">>,{20.5,10.5}),30.05,0.0)),
    Border=airborne(yonder_player:new(<<"border">>,{256.05,10.5}),72.45,-4.0),
    ok=fixture_pg:seed_player(Border),
    ok=fixture_pg:seed_player(yonder_player:new(<<"footprint">>,{10.5,10.5})),
    {ok,_}=application:ensure_all_started(yonder),
    try
        {N,Nid}=login(<<"novice">>),
        wait(fun()->yonder_locomotion:mode(player(Nid))=:=climbing end),
        HoldingStamina=maps:get(stamina,maps:get(condition,player(Nid))),
        timer:sleep(350),
        climbing=yonder_locomotion:mode(player(Nid)),
        true=abs(maps:get(stamina,maps:get(condition,player(Nid)))-HoldingStamina)<0.00001,
        climb_until_exhausted(N,Nid,1),
        #{x:=NX}=yonder_router:public(Nid),
        wait(fun()->maps:get(x,yonder_router:public(Nid))<NX-0.05 end),
        {error,<<"You need stable footing first">>}=yonder_world:forage(Nid),
        io:format("PASS stationary stamina, moving exhaustion, autonomous sliding and action blocking~n"),
        {L,Lid}=login(<<"learner">>),
        wait(fun()->maps:get(climbing,maps:get(skills,player(Lid)))>1 end),
        {ok,Saved}=fixture_pg:load_player(<<"learner">>),
        true=maps:get(climbing,maps:get(skills,Saved))>1,
        true=maps:get(climb_seconds,Saved)<1,
        %% A normal inventory transaction can follow skill gain without a stale
        %% durable-player match; current locomotion is retained by its merge.
        {ok,_}=yonder_world:select_item(Lid,255),
        gen_tcp:close(L),wait(fun()->yonder_router:public(Lid)=:=none end),
        {L2,Lid}=login(<<"learner">>),
        wait(fun()->yonder_locomotion:mode(player(Lid))=:=climbing end),
        true=maps:get(climbing,maps:get(skills,player(Lid)))<1.2,
        io:format("PASS durable skill gain, concurrent content writes and reconnect state~n"),
        {A,Aid}=login(<<"air">>),
        next_type(A,146),
        ok=gen_tcp:send(A,yonder_proto:encode_client(respawn)),
        next_type(A,127),
        wait(fun()->maps:get(x,yonder_router:public(Aid))=:=10.5 andalso not yonder_locomotion:active(player(Aid)) end),
        false=yonder_condition:is_dead(maps:get(condition,player(Aid))),
        io:format("PASS airborne checkpoint resumes without input, lethal impact and respawn~n"),
        {W,Wid}=login(<<"water">>),
        wait(fun()->yonder_locomotion:mode(player(Wid))=:=walking end),
        #{z:=WZ}=yonder_router:public(Wid),true=abs(WZ-0.05)<0.001,
        true=yonder_condition:total_damage(maps:get(condition,player(Wid)))<0.01,
        io:format("PASS swimming-depth landing prevents damage~n"),
        {B,Bid}=login(<<"border">>),
        wait(fun()->maps:get(x,yonder_router:public(Bid))<256 end),
        %% player/1 falls back to the primary region during the handoff gap;
        %% require an installed replica at the destination, not that fallback.
        wait(fun()->{ok,West,_}=yonder_router:owner({0,0}),
            case yonder_router:public(Bid) of #{owner:=West}->true;_->false end end),
        falling=yonder_locomotion:mode(player(Bid)),
        true=maps:get(peak,maps:get(locomotion,player(Bid)))>=72.45,
        io:format("PASS falling region handoff retains momentum and fall peak~n"),
        movement_footprint(),
        [gen_tcp:close(S) || S<-[N,L2,A,W,B]],
        io:format("PASS locomotion integration~n")
    after application:stop(yonder),fixture_pg:close() end.
%% Renew held input as the real client does; a single packet expires after
%% 250ms and should now leave the climber stationary with stamina remaining.
climb_until_exhausted(_,_,101)->error(climbing_exhaustion_timeout);
climb_until_exhausted(Socket,Id,Seq)->
    case yonder_locomotion:mode(player(Id)) of
        falling->ok;
        _->ok=gen_tcp:send(Socket,yonder_proto:encode_client({move_intent,Seq,math:pi()/2,127,0})),
            timer:sleep(50),climb_until_exhausted(Socket,Id,Seq+1)
    end.
movement_footprint()->
    {Socket,Id}=login(<<"footprint">>),Owner=yonder_router:player(Id),
    Block=fun(Key)->sys:replace_state(Owner,fun(State)->
        ok=yonder_store_pg:invalidate_replica({objects,element(1,Key),element(2,Key)}),
        C=get(yonder_store_pg),put(yonder_store_pg,C#{object_retry=>(maps:get(object_retry,C))#{Key=>erlang:monotonic_time(millisecond)+10000}}),State
    end) end,
    %% The distant page remains unavailable throughout this check. Movement
    %% must not wait for objects more than twenty tiles outside its footprint.
    Block({1,0}),
    ok=gen_tcp:send(Socket,yonder_proto:encode_client({move_intent,1,0.0,0,0})),
    <<130:16/little,1:32/little,_/binary>>=next_type(Socket,130,erlang:monotonic_time(millisecond)+1000),
    %% The same missing state in the actor's collision page must still stop
    %% simulation. Restoring admission resumes the retained input.
    Block({0,0}),
    ok=gen_tcp:send(Socket,yonder_proto:encode_client({move_intent,2,0.0,0,0})),
    no_ack(Socket,erlang:monotonic_time(millisecond)+250),
    sys:replace_state(Owner,fun(State)->C=get(yonder_store_pg),
        put(yonder_store_pg,C#{object_retry=>maps:without([{0,0},{1,0}],maps:get(object_retry,C))}),State end),
    <<130:16/little,2:32/little,_/binary>>=next_type(Socket,130),
    gen_tcp:close(Socket),io:format("PASS movement waits only for reachable collision residency~n").
no_ack(Socket,Deadline)->
    case Deadline-erlang:monotonic_time(millisecond) of
        Ms when Ms=<0->ok;
        Ms->case gen_tcp:recv(Socket,4,Ms) of
            {error,timeout}->ok;
            {ok,<<N:32/little>>}->{ok,Body}=gen_tcp:recv(Socket,N,1000),
                case Body of <<130:16/little,_/binary>>->error(ack_without_collision_page);_->no_ack(Socket,Deadline) end
        end
    end.

height(X) when X>=19,X=<22 -> -20;
height(X) when X>=248 -> 80+min(16,X-248)*80;
height(_)->80.
airborne(P,Z,Vx)->P#{locomotion=>#{mode=>falling,z=>Z,peak=>Z,vx=>Vx,vy=>0.0,vz=>0.0}}.
player(Id)->
    Owner=yonder_router:player(Id),
    State=sys:get_state(Owner),
    %% Locate the player map by identity, rather than coupling to record offsets.
    [Players]=[M || M<-tl(tuple_to_list(State)),is_map(M),is_map(maps:get(Id,M,none)),maps:is_key(condition,maps:get(Id,M))],
    maps:get(Id,Players).
login(User)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],5000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,T)->next_type(S,T,erlang:monotonic_time(millisecond)+7000).
next_type(S,T,Deadline)->
    Ms=max(1,Deadline-erlang:monotonic_time(millisecond)),
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,Ms),{ok,B}=gen_tcp:recv(S,N,Ms),
    case B of <<T:16/little,_/binary>>->B;_->next_type(S,T,Deadline) end.
wait(F)->wait(F,500).
wait(_,0)->error(wait_timeout);
wait(F,N)->case try F() catch _:_ -> false end of true->ok;_->timer:sleep(10),wait(F,N-1) end.
