-module(yonder_db_log_tests).
-include_lib("eunit/include/eunit.hrl").

termination_keeps_reason_and_stacks_without_driver_state_test()->
    A=atomics:new(1,[]),atomics:put(A,1,2),
    Stack=[{epgsql_sock,command_exec,4,[{line,386}]}],
    Reason={{badmatch,{error,closed}},Stack},Client={self(),{self(),[{epgsql,sync_on_error,2,[]}]}},
    Event=event(A,#{label=>{gen_server,terminate},reason=>Reason,client_info=>Client,
        state=>{state,binary:copy(<<"codec">>,10000)},last_message=>{command,sql,<<"payload">>},log=>[large]}),
    Compact=#{level:=error,msg:={report,Report},meta:=Meta}=yonder_db_log:filter(Event,none),
    ?assertEqual(Reason,maps:get(reason,Report)),?assertEqual(Client,maps:get(client_info,Report)),
    ?assertEqual(ecology,maps:get(activity,Report)),
    ?assertNot(maps:is_key(state,Report)),?assertNot(maps:is_key(last_message,Report)),
    ?assert(erlang:external_size(Compact)<2000),
    %% Formatting can happen after the worker has become idle; its failure
    %% context must remain the request active when the report was emitted.
    atomics:put(A,1,0),
    ?assertEqual(#{worker=>self(),activity=>ecology},maps:get(yonder_db_connection,Meta)),
    Text=iolist_to_binary(logger_formatter:format(Compact,#{template=>[msg],single_line=>false})),
    ?assertNotEqual(nomatch,binary:match(Text,<<"activity=ecology">>)),
    ?assertNotEqual(nomatch,binary:match(Text,<<"sync_on_error">>)),
    ?assertNotEqual(nomatch,binary:match(Text,<<"command_exec">>)),
    ?assertEqual(nomatch,binary:match(Text,<<"transaction timeout">>)).

crash_report_keeps_exception_and_omits_dictionary_and_neighbours_test()->
    A=atomics:new(1,[]),atomics:put(A,1,1),
    Reason={exit,sock_closed,[{gen_server,loop,7,[]}]},
    Own=[{initial_call,{epgsql_sock,init,[unused]}},{pid,self()},
        {error_info,Reason},{dictionary,[{codec,binary:copy(<<0>>,65536)}]},{messages,[large]}],
    Event=event(A,#{label=>{proc_lib,crash},report=>[Own,[{neighbour,huge}]]}),
    Compact=#{level:=error,msg:={report,Report}}=yonder_db_log:filter(Event,none),
    ?assertEqual(Reason,maps:get(reason,Report)),?assertEqual(foreground,maps:get(activity,Report)),
    ?assertNot(maps:is_key(report,Report)),?assert(erlang:external_size(Report)<1000),
    Text=iolist_to_binary(logger_formatter:format(Compact,#{template=>[msg],single_line=>false})),
    ?assertNotEqual(nomatch,binary:match(Text,<<"sock_closed">>)),
    ?assertEqual(nomatch,binary:match(Text,<<"dictionary">>)).

unrelated_events_are_untouched_test()->
    A=atomics:new(1,[]),Event=event(A,#{label=>{gen_server,terminate},reason=>sock_closed,state=>keep}),
    Meta=maps:get(meta,Event),
    ?assertEqual(ignore,yonder_db_log:filter(Event#{meta=>maps:remove(yonder_db_connection,Meta)},none)),
    ?assertEqual(ignore,yonder_db_log:filter(Event#{msg=>{report,#{label=>{supervisor,child_terminated},reason=>keep}}},none)),
    ?assertEqual(ignore,yonder_db_log:filter(Event#{msg=>{"ordinary error ~p",[keep]}},none)),
    ?assertEqual(ignore,yonder_db_log:filter(Event#{meta=>Meta#{yonder_db_connection=>unexpected}},none)).

idle_failure_preserves_severity_and_custom_metadata_test()->
    A=atomics:new(1,[]),Event=event(A,#{label=>{gen_server,terminate},reason=>sock_closed}),
    #{level:=critical,msg:={report,Report},meta:=Meta}=
        yonder_db_log:filter(Event#{level=>critical},none),
    ?assertEqual(idle,maps:get(activity,Report)),?assertEqual(sock_closed,maps:get(reason,Report)),
    ?assertEqual([otp],maps:get(domain,Meta)),?assertEqual(123,maps:get(time,Meta)).

tag_preserves_existing_process_metadata_test()->
    Old=logger:get_process_metadata(),A=atomics:new(1,[]),
    try
        ok=logger:set_process_metadata(#{existing=>keep}),
        ok=yonder_db_log:tag_connection(self(),A),
        ?assertMatch(#{existing:=keep,yonder_db_connection:=#{worker:=_,activity:=A}},logger:get_process_metadata())
    after case Old of undefined->logger:unset_process_metadata();_->logger:set_process_metadata(Old) end end.

installation_is_idempotent_test()->
    #{filters:=Before}=logger:get_primary_config(),
    try
        ok=yonder_db_log:install(),ok=yonder_db_log:install(),
        #{filters:=After}=logger:get_primary_config(),
        ?assertEqual(1,length([ok||{yonder_db_log,_}<-After])),
        ?assertEqual(lists:keydelete(yonder_db_log,1,Before),lists:keydelete(yonder_db_log,1,After))
    after case lists:keymember(yonder_db_log,1,Before) of
        true->ok;false->logger:remove_primary_filter(yonder_db_log) end end.

event(Activity,Report)->
    #{level=>error,msg=>{report,Report},meta=>#{pid=>self(),time=>123,domain=>[otp],
        report_cb=>fun gen_server:format_log/2,
        yonder_db_connection=>#{worker=>self(),activity=>Activity}}}.
