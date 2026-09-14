-module(yonder_regions).
-export([new_owner/0, from_chunk/1, from_tile/1, owned_request/1]).

%% A token names ONE owner incarnation. Never reuse it after a handoff/restart.
%% Region geometry agrees with the existing durable entity location fields.
new_owner() -> crypto:strong_rand_bytes(32).
from_chunk({X,Y}) when is_integer(X), X>=0, is_integer(Y), Y>=0 ->
    {X div 8,Y div 8}.
from_tile({X,Y}) when is_number(X), X>=0, is_number(Y), Y>=0 ->
    {trunc(X) div 256,trunc(Y) div 256}.

%% Reads retain their shared cache key. Only live logical writes acquire
%% authority; terrain consolidation does not change logical state/revisions.
owned_request(Q) when is_tuple(Q), tuple_size(Q)>0 ->
    lists:member(element(1,Q),[mutate,live_mutate,combat_owner,command_mutate,interrupt_mutate,
        checkpoint,expire_cooldown_keys,claim_command,finish_command,
        load_player,create_player_identity,recover_player]);
owned_request(_) -> false.
