-module(yonder_wood).

-export([
    stump_stage/0,
    is_stump/1,
    ensure_stats/1,
    default_quality/1,
    quality/1,
    damage/1,
    mass/1,
    chop_damage/3,
    apply_chop_damage/2,
    fell_quality/3,
    log_quality/3,
    log_kg/1,
    wood_material/1,
    species_name/1
]).

-define(STUMP, 4).
-define(LOG_KG, 20.0).

stump_stage() -> ?STUMP.

is_stump(Tree) when is_map(Tree) ->
    maps:get(stage, Tree, 3) =:= ?STUMP;
is_stump(_) ->
    false.

ensure_stats(Tree) when is_map(Tree) ->
    Id = maps:get(id, Tree, 0),
    Q0 = maps:get(quality, Tree, undefined),
    Q = case is_number(Q0) andalso Q0 >= 1.0 of
        true -> float(Q0);
        false -> default_quality(Id)
    end,
    D0 = maps:get(damage, Tree, 0),
    D = case is_integer(D0) of
        true -> max(0, min(100, D0));
        false -> 0
    end,
    Tree#{quality => Q, damage => D};
ensure_stats(Tree) ->
    Tree.

default_quality(Id) when is_integer(Id), Id > 0 ->
    20.0 + float(Id rem 61);
default_quality(_) ->
    20.0.

quality(Tree) ->
    maps:get(quality, ensure_stats(Tree), 20.0).

damage(Tree) ->
    maps:get(damage, ensure_stats(Tree), 0).

%% Mass of the standing trunk (not a stump) at this stage and scale.
mass(Tree) when is_map(Tree) ->
    Stage = maps:get(stage, Tree, 3),
    Scale = maps:get(scale, Tree, 128) / 128.0,
    Kg = stage_mass(Stage) * max(0.15, Scale),
    max(yonder_item:min_weight(), round(Kg * 1000) / 1000);
mass(_) ->
    yonder_item:min_weight().

stage_mass(0) -> 5.0;
stage_mass(1) -> 20.0;
stage_mass(2) -> 40.0;
stage_mass(3) -> 80.0;
stage_mass(_) -> 0.0.

chop_damage(Skill, ToolQl, Kind) ->
    Base = 8.0 + num(Skill) / 10.0 + num(ToolQl) / 20.0,
    D = max(5.0, min(25.0, Base)),
    case Kind of
        stump -> min(100.0, D * 2.0);
        _ -> D
    end.

apply_chop_damage(Tree, Amount) ->
    T = ensure_stats(Tree),
    D1 = min(100, maps:get(damage, T) + round(num(Amount))),
    T#{damage := D1}.

fell_quality(Skill, TreeQl, ToolQl) ->
    yonder_craft:roll_quality(num(Skill), min(num(TreeQl), num(ToolQl))).

log_quality(Skill, FelledQl, ToolQl) ->
    yonder_craft:roll_quality(num(Skill), min(num(FelledQl), num(ToolQl))).

log_kg(Remaining) when is_number(Remaining) ->
    max(0.0, min(?LOG_KG, Remaining));
log_kg(_) ->
    0.0.

%% Item material copied onto felled trees and logs. Tree type 0 is pine.
wood_material(Tree) when is_map(Tree) ->
    wood_material(maps:get(type, Tree, 0));
wood_material(0) -> pine;
wood_material(1)->willow;wood_material(2)->date_palm;wood_material(3)->kapok;
wood_material(_) -> pine.

species_name(willow)-><<"dwarf willow">>;species_name(date_palm)-><<"date palm">>;species_name(kapok)-><<"kapok">>;
species_name(pine) -> <<"pine">>;
species_name(Tree) when is_map(Tree) ->
    species_name(wood_material(Tree));
species_name(_) -> <<"pine">>.

num(V) when is_number(V) -> float(V);
num(_) -> 1.0.
