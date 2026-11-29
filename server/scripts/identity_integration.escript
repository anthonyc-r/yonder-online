#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 Cs=maps:from_list([{{X,Y},{0,dirt,-10}}||X<-lists:seq(0,64),Y<-lists:seq(0,32)]),
 File=filename:join(Directory,"identity.ymap"),ok=yonder_map:save(File,#{width=>64,height=>32,spawn=>{10.5,10.5,0.0},corners=>Cs}),
 ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),
 A=player(<<"builder">>),B=player(<<"repairer">>),
 Id=fixture_pg:next_item_id(),Base=yonder_vessel:new(Id,rowboat,{42.0,42.0},0.0,Now),V=maps:get(vessel,Base),
 Made=yonder_item_identity:crafted(Base,A,Now),
 {ok,Named}=yonder_item_identity:mark(Made,A,name,<<"Last Light">>,Now),
 {ok,Marked}=yonder_item_identity:mark(Named,A,inscribe,<<"Recovered from the winter wreck">>,Now),
 Ship=Marked#{quality=>80.0,damage=>40,vessel=>V#{launched=>true,remaining=>[]}},
 ok=fixture_pg:save_ground_item(Ship),W=#{width=>64,height=>32,items=>#{Id=>Ship}},
 {ok,Plan}=yonder_identity_actions:plan(W,A,1402,Id,<<>>,Now,success),
 {ok,Rival}=yonder_identity_actions:plan(W,B,1402,Id,<<>>,Now,success),
 Q=project(Plan),RQ=project(Rival),{C,World}=get(fixture_pg),
 {ok,Receipt,committed}=yonder_pg:execute(C,Q),{ok,Receipt,replayed}=yonder_pg:execute(C,Q),
 {error,_}=yonder_pg:execute(C,RQ),
 {_,_,Ground}=fixture_pg:load_world(),After=maps:get(Id,Ground),
 39=yonder_item:damage(After),true=abs(maps:get(quality,After)-79.98)<0.000001,
 true=maps:get(identity,After)=:=maps:get(identity,Ship),
 {ok,StoredA}=fixture_pg:load_player(<<"builder">>),[ATool]=maps:get(inventory,StoredA),1=yonder_item:damage(ATool),
 {ok,StoredB}=fixture_pg:load_player(<<"repairer">>),[BTool]=maps:get(inventory,StoredB),0=yonder_item:damage(BTool),
 %% A fresh step can safely follow the winning revision; its retry cannot repeat it.
 Fresh=B#{inventory=>maps:get(inventory,StoredB)},
 {ok,Next}=yonder_identity_actions:plan(W#{items=>#{Id=>After}},Fresh,1402,Id,<<>>,Now,success),commit(Next),
 {ok,#{payload:=Payload}}=yonder_pg:execute(C,{get_entity,World,Id}),
 #{item:=Final}=binary_to_term(Payload,[safe]),38=yonder_item:damage(Final),
 true=maps:get(identity,Ship)=:=maps:get(identity,Final),
 io:format("PASS item identity: concurrent hull repairs, replay, quality loss and persisted original history~n").
player(Name)->
 P=yonder_player:new(Name,{10.5,10.5}),Tool=yonder_item:new(fixture_pg:next_item_id(),mallet,100.0),
 ok=fixture_pg:seed_player(P#{inventory=>[Tool],selected=>0,skills=>(maps:get(skills,P))#{construction=>100.0}}),
 {ok,Saved}=fixture_pg:load_player(Name),Saved#{id=>maps:get(entity_id,Saved)}.
commit(Plan)->{C,_}=get(fixture_pg),Q=project(Plan),
 {ok,R,committed}=yonder_pg:execute(C,Q),{ok,R,replayed}=yonder_pg:execute(C,Q),ok.
project(Plan) ->
 {C,W}=get(fixture_pg),P=maps:get(before,Plan),A=maps:get(entity_id,P),{ok,PR}=yonder_pg:execute(C,{get_entity,W,A}),
 Is=maps:get(inventory,P)++maps:get(inventory,maps:get(player,Plan))++[I||{_,I}<-maps:get(expected_ground,Plan),is_map(I)]++[I||{put,I}<-maps:get(ground,Plan)]++[I||{_,I}<-maps:get(read_ground,Plan,[])],
 Rows=(rows(Is))#{A=>PR},
 {ok,Q}=yonder_expansion_pg:request(W,1,uuid(),crypto:hash(sha256,term_to_binary(Plan)),Plan,Rows,#{}),Q.
rows(Is) ->
 {C,W}=get(fixture_pg),Ids=lists:usort(lists:append([ids(I)||I<-Is])),
 maps:from_list([{Id,case yonder_pg:execute(C,{get_entity,W,Id}) of {ok,R}->R;not_found->absent end}||Id<-Ids]).
ids(I)->[maps:get(id,I)|lists:append([ids(C)||C<-yonder_lock:children(I)])].
uuid()-><<A:32,B:16,C:16,D:16,E:48>>=crypto:strong_rand_bytes(16),iolist_to_binary(io_lib:format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b",[A,B,C,D,E])).
