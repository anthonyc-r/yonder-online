-module(yonder_debug).

-export([give/2, give/3, give/4]).

%% From `rebar3 shell` while the client is logged in:
%%   yonder_debug:give(alice, rock).
%%   yonder_debug:give(alice, rock, 40.0, 1.0).
%%   yonder_debug:give(alice, crude_knife).
%%   yonder_debug:give(alice, handle).
%%
%% Quality defaults to 40. Weight defaults to the type's usual mass.
%% If the player is online the client inventory updates immediately.

give(User, Type) ->
    give(User, Type, 40.0, default).

give(User, Type, Quality) ->
    give(User, Type, Quality, default).

give(User, Type, Quality, Weight) ->
    T = type_of(Type),
    _ = yonder:item_type_id(T),
    W = case Weight of
        default -> yonder_item:default_weight(T);
        _ -> to_float(Weight)
    end,
    yonder_world:give(user_bin(User), T, to_float(Quality), W).

user_bin(U) when is_atom(U) -> atom_to_binary(U, utf8);
user_bin(U) when is_binary(U) -> U;
user_bin(U) -> iolist_to_binary(U).

type_of(T) when is_atom(T) -> T;
type_of(T) when is_list(T) -> list_to_existing_atom(T);
type_of(T) when is_binary(T) -> binary_to_existing_atom(T, utf8).

to_float(V) when is_integer(V) -> float(V);
to_float(V) when is_float(V) -> V.
