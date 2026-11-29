-module(yonder_auth).

-export([login/2, valid_username/1, valid_password/1]).

login(Username, Password) when is_binary(Username), is_binary(Password) ->
    case {valid_username(Username), valid_password(Password)} of
        {true, true} ->
            do_login(Username, Password);
        {false, _} ->
            {error, <<"Invalid username">>};
        {_, false} ->
            {error, <<"Invalid password">>}
    end.

do_login(Username, Password) ->
    Account = case yonder_store:get_account(Username) of
        none ->
            Salt = crypto:strong_rand_bytes(16),
            Hash = crypto:hash(sha256, <<Salt/binary, Password/binary>>),
            yonder_store:register_account(Username,Salt,Hash);
        Existing -> Existing
    end,
    case Account of
        {ok,StoredSalt,StoredHash} ->
            Check = crypto:hash(sha256, <<StoredSalt/binary, Password/binary>>),
            case crypto:hash_equals(StoredHash, Check) of
                true -> ok;
                false -> {error, <<"Bad password">>}
            end;
        {error,_} -> {error, <<"Storage unavailable">>}
    end.

valid_username(U) ->
    Size = byte_size(U),
    Size >= 1 andalso Size =< 16 andalso match_name(U).

valid_password(P) ->
    S = byte_size(P),
    S >= 1 andalso S =< 64.

match_name(<<>>) ->
    true;
match_name(<<C, Rest/binary>>) when C >= $a, C =< $z ->
    match_name(Rest);
match_name(<<C, Rest/binary>>) when C >= $A, C =< $Z ->
    match_name(Rest);
match_name(<<C, Rest/binary>>) when C >= $0, C =< $9 ->
    match_name(Rest);
match_name(<<$_, Rest/binary>>) ->
    match_name(Rest);
match_name(_) ->
    false.
