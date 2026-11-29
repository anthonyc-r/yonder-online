#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    Now=1780000000000,C=yonder_climate:new(65535,65535,42),
    E=#{x=>10,y=>10,heights=>binary:copy(<<-20:32/little-signed>>,1024),salt=><<0:8192>>},
    [begin {Us,_}=timer:tc(fun()->yonder_environment:advance(yonder_environment:empty(),Now,Now+Days*86400000,C,E) end),
        io:format("page catch-up ~B days: ~.2f ms~n",[Days,Us/1000]) end||Days<-[1,48,4800]],
    P=yonder_player:new(<<"benchmark">>,{10.5,10.5}),
    {Us,_}=timer:tc(fun()->[yonder_thermal:context(P,C,[],#{},0)||_<-lists:seq(1,10000)] end),
    io:format("10,000 thermal contexts: ~.2f ms (~.2f us each)~n",[Us/1000,Us/10000]).
