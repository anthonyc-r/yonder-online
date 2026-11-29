-module(yonder_tree_payload).
-export([decode/1]).

%% Keep the persisted tree vocabulary in the decoder itself. Loading this
%% module interns these atoms before safe decoding, even in a fresh VM where
%% neither the world owner nor the importer has ever been loaded.
decode(Payload) ->
    Tree = binary_to_term(Payload, [safe]),
    true = is_map(Tree),
    true = maps:keys(Tree) -- fields() =:= [],
    Tree.

fields() ->
    [id, source_id, type, stage, tile_x, tile_y, ox, oy, yaw, scale,
     planted_ms, quality, damage, natural].
