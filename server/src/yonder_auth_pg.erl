-module(yonder_auth_pg).
-export([start/2,complete/2]).

%% Pure login continuation. Sessions submit the returned named request through
%% the bounded pool and call complete on its correlated completion. Secrets are
%% retained only until authentication completes, never in a storage operation ID
%% or result receipt. The existing password representation is preserved here.
start(User,Password) when is_binary(User),is_binary(Password) ->
    case {yonder_auth:valid_username(User),yonder_auth:valid_password(Password)} of
        {true,true} -> {request,{get_account,User},#{user=>User,password=>Password,phase=>lookup}};
        {false,_} -> {error,<<"Invalid username">>};
        _ -> {error,<<"Invalid password">>}
    end;
start(_,_) -> {error,<<"Invalid credentials">>}.
complete(not_found,#{user:=U,password:=Password,phase:=lookup}=State) ->
    Salt = crypto:strong_rand_bytes(16), Hash = crypto:hash(sha256,<<Salt/binary,Password/binary>>),
    {request,{create_account,U,Salt,Hash},State#{phase=>create}};
complete({ok,#{salt:=Salt,hash:=Hash}},#{password:=Password,phase:=Phase}) when Phase=:=lookup; Phase=:=verify ->
    case crypto:hash_equals(Hash,crypto:hash(sha256,<<Salt/binary,Password/binary>>)) of
        true -> ok; false -> {error,<<"Bad password">>}
    end;
complete({ok,created},#{phase:=create}) -> ok;
complete({error,Reason},#{user:=U,phase:=create}=State) when Reason=:=account_exists; Reason=:=outcome_unknown; Reason=:=database_error ->
    %% Both a registration race and a lost commit response require verification
    %% against the winner. There is at most one reload; absence fails closed.
    {request,{get_account,U},State#{phase=>verify}};
complete(_,_) -> {error,<<"Login storage unavailable; please try again">>}.
