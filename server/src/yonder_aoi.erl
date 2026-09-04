-module(yonder_aoi).

%% Occupancy grid for local player AOI. Cell size is yonder_map:aoi_cell_size/0
%% (25 tiles). A move visits the 3×3 neighbourhood around the mover, not the
%% full online set.

-export([new/0, insert/4, delete/4, move/6, occupants_near/5, occupants_near/6]).

new() ->
    #{}.

insert(Grid, Id, X, Y) ->
    add(Grid, yonder_map:aoi_cell(X, Y), Id).

delete(Grid, Id, X, Y) ->
    del(Grid, yonder_map:aoi_cell(X, Y), Id).

move(Grid, Id, X0, Y0, X1, Y1) ->
    C0 = yonder_map:aoi_cell(X0, Y0),
    C1 = yonder_map:aoi_cell(X1, Y1),
    case C0 =:= C1 of
        true ->
            Grid;
        false ->
            add(del(Grid, C0, Id), C1, Id)
    end.

%% Player ids in the 3×3 cells around (X, Y), excluding ExceptId.
occupants_near(Grid, X, Y, ExceptId, W, H) ->
    lists:foldl(
        fun(Cell, Acc) ->
            maps:fold(
                fun(Id, _, A) when Id =:= ExceptId -> A;
                   (Id, _, A) -> [Id | A]
                end,
                Acc,
                maps:get(Cell, Grid, #{})
            )
        end,
        [],
        yonder_map:aoi_cells_near(X, Y, W, H)
    ).

occupants_near(Grid, X, Y, W, H) ->
    occupants_near(Grid, X, Y, undefined, W, H).

add(Grid, Cell, Id) ->
    Members = maps:get(Cell, Grid, #{}),
    Grid#{Cell => Members#{Id => true}}.

del(Grid, Cell, Id) ->
    case maps:get(Cell, Grid, undefined) of
        undefined ->
            Grid;
        Members ->
            M1 = maps:remove(Id, Members),
            case maps:size(M1) of
                0 -> maps:remove(Cell, Grid);
                _ -> Grid#{Cell => M1}
            end
    end.
