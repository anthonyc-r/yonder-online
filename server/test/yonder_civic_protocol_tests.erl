-module(yonder_civic_protocol_tests).
-include_lib("eunit/include/eunit.hrl").

physical_target_roundtrip_test()->
    Id=yonder_identity:entity(item,120),
    lists:foreach(fun(Target)->
        Command={civic_context,2219,Target,2,123,<<"New leader">>},Uuid=crypto:strong_rand_bytes(16),
        ?assertMatch({ok,[{command,_,0,Command}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Command))),
        Wrapped={command,Uuid,7,Command},
        ?assertEqual({ok,[Wrapped],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Wrapped)))
    end,[{1,32,48,0,0},{4,0,0,0,Id},{5,0,0,0,12},{6,0,0,0,Id}]).

reads_bypass_command_journal_test()->
    lists:foreach(fun(A)->
        Command={civic_context,A,{4,0,0,0,123},0,0,<<>>},
        ?assertNot(yonder_proto:durable_command(Command)),
        ?assertEqual({ok,[Command],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Command))),
        <<_:32/little,Body/binary>>=yonder_proto:encode_client(Command),
        Envelope = <<14:16/little,0:128,0:64,Body/binary>>,
        ?assertEqual({error,bad_msg},yonder_proto:decode_frames(<<(byte_size(Envelope)):32/little,Envelope/binary>>))
    end,[2200,2235,2236,2237]).

bounded_wire_and_response_origin_test()->
    Target={4,0,0,0,123},Max=binary:copy(<<"x">>,512),
    Command={civic_context,2212,Target,0,0,Max},
    ?assertMatch({ok,[_],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Command))),
    ?assertEqual({error,bad_msg},yonder_proto:decode_frames(yonder_proto:encode_client(setelement(6,Command,<<Max/binary,"x">>)))),
    %% Small physical forms receive only the response for their action and anchor.
    Packet=yonder_proto:encode({civic_context_state,2236,Target,<<"Stall">>,[]}),
    ?assertMatch(<<_:32/little,145:16/little,2236:16/little,4,0:16,0:16,0,123:64/little,_/binary>>,Packet),
    ?assertMatch(<<_:32/little,145:16/little,0:16,0,0:16,0:16,0,0:64,_/binary>>,
        yonder_proto:encode({civic_state,<<"Background">>,[]})).

installed_banner_render_uses_real_item_test()->
    Banner=(yonder_item:new(12,banner,50.0))#{dye=>3},
    Token=(yonder_item:new(11,settlement_marker,50.0))#{civic=>#{installed_banner=>12},contents=>[Banner]},
    ?assert(lists:any(fun({T,_,_,_,_,_,_,_,R,G,B})->T=:=banner andalso {R,G,B}=:=yonder_dye:rgb(3) end,
        yonder_expansion:render(Token,1000))),
    ?assertNot(lists:keymember(banner,1,yonder_expansion:render(Token#{contents=>[]},1000))).
