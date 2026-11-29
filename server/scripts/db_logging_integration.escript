#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    application:load(yonder),{ok,_}=application:ensure_all_started(epgsql),
    Connection=yonder_db_config:connection(),"yonder_test"=maps:get(username,Connection),
    {ok,Admin}=epgsql:connect(Connection),
    try
        ok=yonder_pg:migrate(Admin),
        {ok,Pool}=yonder_db_pool:start_link(#{connection=>Connection,size=>2,queue_limit=>4}),
        try
            ready(200),
            [Worker|_]=maps:keys(maps:get(workers,sys:get_state(Pool))),
            {links,Links}=process_info(Worker,links),
            [Driver]=Links--[Pool],Monitor=monitor(process,Driver),
            %% Expire during a command, producing epgsql's tcp_closed report
            %% seen in rebar3 shell. This uses only the disposable database.
            {ok,[],[]}=epgsql:squery(Driver,"SET transaction_timeout = '20ms'"),
            _=catch epgsql:squery(Driver,"BEGIN; SELECT pg_sleep(0.1)"),
            receive {'DOWN',Monitor,process,Driver,sock_closed}->ok;
                {'DOWN',Monitor,process,Driver,Reason}->error({unexpected_driver_exit,Reason})
            after 2000->error(missing_transaction_deadline) end,
            %% The worker replacement is asynchronous; synchronize its EXIT
            %% handling before checking full capacity again.
            await_replacement(Pool,Worker,200),ready(200),
            ok=yonder_db_pool:request(health),
            io:format("PASS compact database failure reporting and connection recovery~n")
        after gen_server:stop(Pool) end
    after epgsql:close(Admin) end.

ready(0)->error(pool_not_ready);
ready(N)->case yonder_db_pool:status() of
    #{connected:=2}->ok;_->timer:sleep(10),ready(N-1) end.
await_replacement(_,_,0)->error(worker_not_replaced);
await_replacement(Pool,Worker,N)->
    case maps:is_key(Worker,maps:get(workers,sys:get_state(Pool))) of
        false->ok;true->timer:sleep(10),await_replacement(Pool,Worker,N-1) end.
