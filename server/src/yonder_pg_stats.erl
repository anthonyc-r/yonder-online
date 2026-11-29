-module(yonder_pg_stats).
-export([socket/1,read/1,record/2]).

%% Discover the connection's owned TCP port through public runtime APIs, never
%% by depending on epgsql's private state tuple. Unsupported transports report
%% unavailable telemetry rather than fabricated zero-byte database traffic.
socket(Connection)->
    case process_info(Connection,links) of
        {links,Links}->case [P || P<-Links,is_port(P),
            erlang:port_info(P,connected)=:={connected,Connection},
            erlang:port_info(P,name)=:={name,"tcp_inet"}] of
                [Socket]->Socket;_->none end;
        _->none
    end.
read(none)->unavailable;
read(Socket)->
    try inet:getstat(Socket,[send_oct,recv_oct]) of
        {ok,[{send_oct,Sent},{recv_oct,Received}]}->{Sent,Received};
        _->unavailable
    catch error:_->unavailable end.
record({S0,R0},{S1,R1}) when S1>=S0,R1>=R0->
    yonder_metrics:add(ecology_database_sent_bytes,S1-S0),
    yonder_metrics:add(ecology_database_received_bytes,R1-R0),
    yonder_metrics:maximum(ecology_database_job_bytes_max,S1-S0+R1-R0);
record(_,_)->yonder_metrics:add(ecology_database_bytes_unavailable_jobs).
