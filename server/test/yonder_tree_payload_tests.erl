-module(yonder_tree_payload_tests).
-include_lib("eunit/include/eunit.hrl").

cold_decode_test_() ->
    {timeout, 15, fun cold_decode/0}.

cold_decode() ->
    Tree = #{id=>288230376151711745,source_id=>1,type=>0,stage=>3,
        tile_x=>230,tile_y=>18,ox=>0.828,oy=>0.756,yaw=>221,scale=>145,
        planted_ms=>0,quality=>21.0,damage=>0},
    %% Encode only in the parent: evaluating a tree literal in the child would
    %% intern its keys and mask the exact startup regression this checks.
    Payloads = [term_to_binary(T, [deterministic]) || T <-
        [Tree, Tree#{stage:=4,damage:=37}, maps:remove(source_id,Tree)]],
    Encoded = [binary_to_list(base64:encode(P)) || P <- Payloads],
    Expr = lists:flatten(io_lib:format(
        "try "
        "false = code:is_loaded(yonder_world), "
        "false = code:is_loaded(yonder_wood), "
        "false = code:is_loaded(yonder_tree_payload), "
        "{'EXIT',{badarg,_}} = (catch binary_to_existing_atom(<<\"damage\">>,utf8)), "
        "lists:foreach(fun(S) -> "
            "B = base64:decode(S), "
            "T = yonder_tree_payload:decode(B), "
            "B = term_to_binary(T,[deterministic]) "
        "end, ~p), "
        %% An unknown persisted atom must still be rejected without interning
        %% it, even after the legitimate vocabulary has been loaded.
        "Unknown = <<\"yonder_unknown_tree_atom_9f68c1\">>, "
        "Bad = <<131,116,0,0,0,1,119,(byte_size(Unknown)),Unknown/binary,97,0>>, "
        "{'EXIT',{badarg,_}} = (catch yonder_tree_payload:decode(Bad)), "
        "{'EXIT',{badarg,_}} = (catch binary_to_existing_atom(Unknown,utf8)), "
        "false = code:is_loaded(yonder_world), "
        "false = code:is_loaded(yonder_wood), "
        "halt(0) "
        "catch C:R:S -> io:format(\"~~p~~n\",[{C,R,S}]), halt(1) end.",
        [Encoded])),
    Erl = os:find_executable("erl"),
    Ebin = filename:dirname(code:which(yonder_tree_payload)),
    Port = open_port({spawn_executable,Erl}, [binary,exit_status,stderr_to_stdout,
        {args,["+S","2:2","-noshell","-pa",Ebin,"-eval",Expr]}]),
    try
        ?assertEqual({0,<<>>}, result(Port, <<>>))
    after
        try port_close(Port) catch error:badarg -> ok end
    end.

result(Port, Output) ->
    receive
        {Port,{data,Data}} -> result(Port, <<Output/binary,Data/binary>>);
        {Port,{exit_status,Status}} -> {Status,Output}
    after 10000 -> error({cold_vm_timeout,Output})
    end.

reject_non_tree_test() ->
    ?assertError({badmatch,false}, yonder_tree_payload:decode(term_to_binary([]))),
    ?assertError({badmatch,false}, yonder_tree_payload:decode(term_to_binary(#{unexpected=>1}))).
