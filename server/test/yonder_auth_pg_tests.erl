-module(yonder_auth_pg_tests).
-include_lib("eunit/include/eunit.hrl").
registration_race_and_unknown_result_test() ->
    {request,{get_account,<<"new_user">>},Lookup} = yonder_auth_pg:start(<<"new_user">>,<<"secret">>),
    {request,{create_account,_,Salt,Hash},Create} = yonder_auth_pg:complete(not_found,Lookup),
    {request,{get_account,_},Verify} = yonder_auth_pg:complete({error,account_exists},Create),
    ?assertEqual(ok,yonder_auth_pg:complete({ok,#{salt=>Salt,hash=>Hash}},Verify)),
    ?assertEqual({error,<<"Bad password">>},yonder_auth_pg:complete({ok,#{salt=>Salt,hash=>crypto:hash(sha256,<<"different">>)}},Verify)),
    ?assertMatch({request,{get_account,_},_},yonder_auth_pg:complete({error,outcome_unknown},Create)),
    ?assertMatch({error,_},yonder_auth_pg:complete(not_found,Verify)),
    ?assertMatch({error,_},yonder_auth_pg:start(<<"invalid name">>,<<"secret">>)),
    ?assertNot(yonder_pg:valid_request({create_account,<<"user">>,<<>>,Hash})).
