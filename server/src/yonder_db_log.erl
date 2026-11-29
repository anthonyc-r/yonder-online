-module(yonder_db_log).
-export([install/0,tag_connection/2,filter/2,format/1]).

%% epgsql's termination state includes the full PostgreSQL type codec. Keep
%% the actual error and stacks, without dumping that dictionary on each lost
%% connection. Only drivers explicitly tagged by this pool are reformatted.
install()->
    case logger:add_primary_filter(?MODULE,{fun ?MODULE:filter/2,none}) of
        ok->ok;
        {error,{already_exist,?MODULE}}->ok
    end.

%% Runs inside the driver via the pool's existing sys:replace_state callback.
%% One shared word avoids synchronous metadata calls on the query hot path:
%% 0 = idle, 1 = foreground request, 2 = bounded ecology request.
tag_connection(Worker,Activity)->
    logger:update_process_metadata(#{yonder_db_connection=>#{worker=>Worker,activity=>Activity}}).

filter(#{msg:={report,#{label:={gen_server,terminate},reason:=Reason}=Report},
         meta:=#{yonder_db_connection:=Tag}}=Event,_)->
    compact(Event,Tag,#{source=>gen_server,reason=>Reason,
        client_info=>maps:get(client_info,Report,undefined)});
filter(#{msg:={report,#{label:={proc_lib,crash},report:=[Own,_]}},
         meta:=#{yonder_db_connection:=Tag}}=Event,_) when is_list(Own)->
    case lists:keyfind(error_info,1,Own) of
        {error_info,Reason}->compact(Event,Tag,#{source=>proc_lib,reason=>Reason});
        false->ignore
    end;
filter(_,_) -> ignore.

compact(#{meta:=Meta}=Event,#{worker:=Worker,activity:=Activity},Details) when is_pid(Worker)->
    %% Primary filters run at emission. Snapshot now, before an asynchronous
    %% handler formats the event or the worker moves on to another request.
    Context=#{worker=>Worker,activity=>activity(Activity)},
    Report=Details#{label=>{yonder_db,connection_failure},connection=>maps:get(pid,Meta,undefined),
        worker=>Worker,activity=>maps:get(activity,Context)},
    Event#{msg=>{report,Report},meta=>Meta#{yonder_db_connection=>Context,
        report_cb=>fun ?MODULE:format/1,error_logger=>#{tag=>error,report_cb=>fun ?MODULE:format/1}}};
compact(_,_,_)->ignore.

activity(Ref)->
    try case atomics:get(Ref,1) of 0->idle;1->foreground;2->ecology;_->unknown end
    catch error:badarg->unknown end.

format(#{connection:=Connection,worker:=Worker,activity:=Activity,source:=Source,reason:=Reason}=Report)->
    Header="PostgreSQL connection failed (activity=~p, connection=~p, worker=~p, source=~p): ~tp",
    Args=[Activity,Connection,Worker,Source,Reason],
    case maps:get(client_info,Report,undefined) of
        undefined->{Header,Args};
        Client->{Header++"\nClient: ~tp",Args++[Client]}
    end.
