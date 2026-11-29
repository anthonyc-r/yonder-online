-module(yonder_craft).

-export([
    roll_quality/1,
    roll_quality/2,
    tick_skill/1,
    tick_skill/2,
    gain_skill/2,
    craft_wall/1,
    knap_knife/2,
    wall_stick_count/0,
    forage_find/0,
    recipes/0,
    recipe_by_action/1,
    is_create/1,
    action_group/1,
    create_actions/2,
    can_craft/3,
    try_craft/3,
    try_craft/4,
    success_chance/3,
    effective_ql/1, material_error/3, material_error/4
]).

-define(SKILL_CAP, 100.0).
-define(QL_MIN, 1.0).
-define(QL_MAX, 100.0).
-define(WALL_STICKS, 5).

wall_stick_count() -> ?WALL_STICKS.

roll_quality(Skill) ->
    roll_quality(Skill, 100.0).

roll_quality(Skill, MaterialAvg) ->
    Base = min(MaterialAvg, Skill),
    Factor = 0.70 + rand:uniform() * 0.30,
    clamp(Base * Factor, ?QL_MIN, ?QL_MAX).

tick_skill(Skill) -> tick_skill(default, Skill).

tick_skill(_, Skill) when Skill >= ?SKILL_CAP ->
    ?SKILL_CAP;
tick_skill(Name, Skill) ->
    Gain = 0.15 * (1.0 - Skill / ?SKILL_CAP) + 0.01,
    %% Six brush fences (24 contributions) take a beginner from 1 to ~7.8.
    %% Ease back into the ordinary curve by 40, without changing other skills.
    Boost = case Name of construction -> 1.0 + 3.0 * max(0.0, 1.0 - Skill / 40.0); _ -> 1.0 end,
    gain_skill(Skill, Gain * Boost).

%% Shared pacing for trade skills and the separate Mind/Lawkeeper curves.
%% Keep full precision in storage; the wire only truncates for display.
gain_skill(Skill, Gain) ->
    Scale = application:get_env(yonder, skill_gain_multiplier, 0.5),
    case is_number(Scale) andalso Scale > 0 andalso Scale =< 100 of
        true -> min(?SKILL_CAP, Skill + Gain * Scale);
        false -> error({invalid_skill_gain_multiplier, Scale})
    end.

%% Consumes 5 sticks or shafts (lowest quality first). Returns
%% {ok, WallQl, RemainingInv, NewCarpentry} | {error, Reason}.
craft_wall(#{inventory := Inv, skills := Skills}) ->
    Sticks = [I || I <- Inv, lists:member(maps:get(type, I), [stick, shaft])],
    case length(Sticks) >= ?WALL_STICKS of
        false ->
            {error, <<"Need 5 sticks or shafts to craft a wooden wall">>};
        true ->
            Sorted = lists:sort(
                fun(A, B) -> maps:get(quality, A) =< maps:get(quality, B) end,
                Sticks
            ),
            {Used, _KeepSticks} = lists:split(?WALL_STICKS, Sorted),
            UsedIds = [maps:get(id, I) || I <- Used],
            Remaining = [I || I <- Inv, not lists:member(maps:get(id, I), UsedIds)],
            AvgQl = lists:sum([maps:get(quality, I) || I <- Used]) / ?WALL_STICKS,
            WallW = lists:sum([yonder_item:weight(I) || I <- Used]),
            Carp0 = maps:get(carpentry, Skills),
            WallQl = roll_quality(Carp0, AvgQl),
            Carp1 = tick_skill(Carp0),
            {ok, WallQl, Remaining, Carp1, WallW}
    end.

clamp(V, Lo, Hi) ->
    max(Lo, min(Hi, V)).

%% Basic finds used by the grass forage table: 50% stick, 30% rock,
%% 10% blackberry and 10% fibre; grass also has a direct fibre roll.
forage_find() ->
    case rand:uniform(100) of
        N when N =< 50 -> stick;
        N when N =< 70 -> rock;
        N when N =< 80 -> blackberry;
        N when N =< 90 -> fibre;
        _ -> rock
    end.

%% Use an activated rock on another inventory rock.
%% {ok, KnifeQl, NewForaging} | {error, Reason}.
knap_knife(Player, TargetId) ->
    case yonder_player:selected_item(Player) of
        {ok, #{id := ToolId, type := TT} = Tool} when ToolId =/= TargetId, (TT=:=rock orelse TT=:=flint) ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, #{type := MT} = Target} when MT=:=rock;MT=:=flint ->
                    Skills = maps:get(skills, Player),
                    Forage0 = maps:get(foraging, Skills, 1.0),
                    AvgQl = (maps:get(quality, Tool) + maps:get(quality, Target)) / 2.0,
                    Ql = roll_quality(Forage0, AvgQl),
                    {ok, Ql, tick_skill(Forage0)};
                _ ->
                    {error, <<"Need a rock to work">>}
            end;
        {ok, #{type := TT}} when TT=:=rock;TT=:=flint ->
            {error, <<"Need another rock">>};
        _ ->
            {error, <<"Activate a rock first">>}
    end.

-define(GROUP_NONE, 0).
-define(GROUP_CRAFT, 1).
-define(GROUP_CREATE, 2).

recipes() ->
    [
        (carve(20, shaft, stick, 0.2, 5.0, <<"Shaft">>, <<"Craft shaft">>))#{
            alternative_materials => [log], inherit_material => true, min_chance => 75.0},
        (carve(21, handle, stick, 0.1, 4.0, <<"Handle">>, <<"Craft handle">>))#{min_chance => 75.0},
        (carve(22, shovel_head, rock, 1.0, 12.0, <<"Shovel head">>, <<"Knap shovel head">>))#{tool=>rock},
        (carve(25, hatchet_head, rock, 1.0, 12.0, <<"Hatchet head">>, <<"Knap hatchet head">>))#{tool=>rock},
        (carve(28, pickaxe_head, rock, 2.0, 12.0, <<"Pickaxe head">>, <<"Knap pickaxe head">>))#{tool=>rock,inherit_material=>true},
        assemble(23, shovel, shovel_head, shaft, 8.0, <<"Shovel">>, <<"Create shovel">>),
        assemble(24, shovel, shaft, shovel_head, 8.0, <<"Shovel">>, <<"Create shovel">>),
        assemble(26, hatchet, hatchet_head, handle, 8.0, <<"Hatchet">>, <<"Create hatchet">>),
        assemble(27, hatchet, handle, hatchet_head, 8.0, <<"Hatchet">>, <<"Create hatchet">>),
        (assemble(29, pickaxe, pickaxe_head, shaft, 8.0, <<"Pickaxe">>, <<"Create pickaxe">>))#{material_source=>pickaxe_head},
        (assemble(30, pickaxe, shaft, pickaxe_head, 8.0, <<"Pickaxe">>, <<"Create pickaxe">>))#{material_source=>pickaxe_head}
    ].

carve(Act, Product, Material, Kg, Diff, Label, Verb) ->
    #{
        kind => craft,
        action => Act,
        product => Product,
        tool => crude_knife,
        material => Material,
        consume_kg => Kg,
        consume_all => false,
        consume_tool => false,
        skill => carpentry,
        difficulty => Diff,
        duration_ms => 2000,
        tool_wear => 5,
        fail_damage => 15,
        label => Label,
        verb => Verb
    }.

assemble(Act, Product, PartA, PartB, Diff, Label, Verb) ->
    #{
        kind => create,
        action => Act,
        product => Product,
        tool => PartA,
        material => PartB,
        consume_kg => 0.0,
        consume_all => true,
        consume_tool => true,
        skill => carpentry,
        difficulty => Diff,
        duration_ms => 2000,
        tool_wear => 8,
        fail_damage => 12,
        label => Label,
        verb => Verb
    }.

%% True for any recipe action (Craft or Create), not only the Create group.
is_create(Act) ->
    recipe_by_action(Act) =/= none.

%% 0 = root, 1 = Craft (tool on material), 2 = Create (two parts).
%% Grouping is this byte, not an action-id range.
action_group(Act) ->
    case recipe_by_action(Act) of
        #{kind := create} -> ?GROUP_CREATE;
        #{kind := craft} -> ?GROUP_CRAFT;
        none -> ?GROUP_NONE
    end.

recipe_by_action(Act) ->
    case [R || R <- recipes(), maps:get(action, R) =:= Act] of
        [R | _] -> R;
        [] -> none
    end.

create_actions(Player, TargetId) ->
    [action_row(Player, R, TargetId) || R <- matching(Player, TargetId)].

action_row(Player, Recipe, TargetId) ->
    Label = maps:get(label, Recipe),
    {maps:get(action, Recipe), chance_label(Label, preview_chance(Player, Recipe, TargetId))}.

matching(Player, TargetId) ->
    case {yonder_player:selected_item(Player), yonder_player:item_by_id(Player, TargetId)} of
        {{ok, #{id := ToolId} = Tool}, {ok, Target}} when ToolId =/= TargetId ->
            [R || R <- recipes(), recipe_fits(R, Tool, Target)];
        _ ->
            []
    end.

tool_fits(T,T)->true;
tool_fits(crude_knife,crafting_knife)->true;
tool_fits(rock,flint)->true;
tool_fits(_,_) ->false.

recipe_fits(#{tool := TT, material := MT}=Recipe, Tool, Target) ->
    ToolType = maps:get(type, Tool),
    TargetType = maps:get(type, Target),
    ToolFits = tool_fits(TT,ToolType),
    MaterialFits = TargetType =:= MT orelse (MT =:= rock andalso TargetType =:= flint)
        orelse (MT =:= stick andalso TargetType =:= shaft andalso TT =:= crude_knife
            andalso maps:get(product, Recipe) =/= shaft)
        orelse lists:member(TargetType, maps:get(alternative_materials, Recipe, [])),
    ToolFits andalso MaterialFits.

can_craft(Player, Act, TargetId) ->
    case plan_craft(Player, Act, TargetId) of
        {error, Reason} -> {error, Reason};
        {ok, _} -> ok
    end.

%% Force is `roll` (default), `success`, or `fail`.
try_craft(Player, Act, TargetId) ->
    try_craft(Player, Act, TargetId, roll).

try_craft(Player, Act, TargetId, Force) ->
    case plan_craft(Player, Act, TargetId) of
        {error, Reason} ->
            {error, Reason};
        {ok, Plan} ->
            Outcome = case Force of
                success -> success;
                fail -> fail;
                roll ->
                    Chance = maps:get(chance, Plan),
                    case rand:uniform() * 100.0 =< Chance of
                        true -> success;
                        false -> fail
                    end
            end,
            apply_craft(Player, Plan, Outcome)
    end.

%% 5–95%. Skill vs recipe difficulty, scaled by material quality (and damage).
success_chance(Skill, Difficulty, MaterialQl) ->
    SkillChance = 90.0 * Skill / (Skill + Difficulty + 1.0e-6),
    QlScale = 0.50 + 0.50 * (clamp(MaterialQl, 1.0, 100.0) / 100.0),
    clamp(5.0 + SkillChance * QlScale, 5.0, 95.0).

preview_chance(Player, Recipe, TargetId) ->
    SkillAtom = maps:get(skill, Recipe),
    Skill0 = maps:get(SkillAtom, maps:get(skills, Player), 1.0),
    MatQl = material_ql(Player, Recipe, TargetId),
    recipe_chance(Recipe, Skill0, MatQl).

%% Simple wooden fittings use the same explicit reliability floor as the
%% beginner catalogue recipes. Preview and completion must share this rule.
recipe_chance(Recipe, Skill, MaterialQl) ->
    max(maps:get(min_chance, Recipe, 0.0),
        success_chance(Skill, maps:get(difficulty, Recipe), MaterialQl)).

material_ql(Player, Recipe, TargetId) ->
    TQl = case yonder_player:item_by_id(Player, TargetId) of
        {ok, Target} -> effective_ql(Target);
        none -> 1.0
    end,
    case maps:get(kind, Recipe, craft) of
        create ->
            case yonder_player:selected_item(Player) of
                {ok, Tool} -> (effective_ql(Tool) + TQl) / 2.0;
                _ -> TQl
            end;
        _ ->
            TQl
    end.

plan_craft(Player, Act, TargetId) ->
    case recipe_by_action(Act) of
        none ->
            {error, <<"Unknown recipe">>};
        Recipe ->
            case yonder_player:selected_item(Player) of
                {ok, #{id := ToolId, type := TT} = Tool} ->
                    case tool_fits(maps:get(tool, Recipe),TT) andalso ToolId =/= TargetId of
                        false ->
                            {error, tool_err(Recipe)};
                        true ->
                            case yonder_player:item_by_id(Player, TargetId) of
                                {ok, Target} ->
                                    plan_with_target(Player, Recipe, Tool, Target);
                                none ->
                                    {error, <<"No such item">>}
                            end
                    end;
                _ ->
                    {error, tool_err(Recipe)}
            end
    end.

plan_with_target(Player, Recipe, Tool, Target) ->
    case recipe_fits(Recipe,Tool,Target) of
        false ->
            {error, material_err(Recipe)};
        true ->
            case enough_material(Recipe, Target) of
                false ->
                    {error, weight_err(Recipe, Target)};
                true ->
                    SkillAtom = maps:get(skill, Recipe),
                    Skill0 = maps:get(SkillAtom, maps:get(skills, Player), 1.0),
                    MatQl = case maps:get(kind, Recipe, craft) of
                        create -> (effective_ql(Tool) + effective_ql(Target)) / 2.0;
                        _ -> effective_ql(Target)
                    end,
                    Chance = recipe_chance(Recipe, Skill0, MatQl),
                    {ok, #{
                        recipe => Recipe,
                        tool => Tool,
                        target => Target,
                        skill0 => Skill0,
                        chance => Chance,
                        mat_ql => MatQl
                    }}
            end
    end.

enough_material(Recipe, Target) ->
    case maps:get(consume_all, Recipe, false) of
        true -> yonder_item:weight(Target) > 0.0;
        false -> yonder_item:weight(Target) + 1.0e-9 >= maps:get(consume_kg, Recipe)
    end.

take_kg(Recipe, Target) ->
    case maps:get(consume_all, Recipe, false) of
        true -> yonder_item:weight(Target);
        false -> maps:get(consume_kg, Recipe)
    end.

apply_craft(Player, #{recipe := Recipe, tool := Tool, target := Target,
                      skill0 := Skill0, chance := Chance, mat_ql := MatQl}, Outcome) ->
    SkillAtom = maps:get(skill, Recipe),
    Skill1 = tick_skill(SkillAtom, Skill0),
    Skills0 = maps:get(skills, Player),
    P1 = yonder_mind:gain(Player#{skills := Skills0#{SkillAtom => Skill1}}),
    case Outcome of
        success ->
            Need = take_kg(Recipe, Target),
            P2 = consume_material(P1, Target, Need),
            {P3, ExtraW} = consume_selected(P2, Tool, Recipe),
            Ql = roll_quality(Skill0, MatQl),
            Type = maps:get(product, Recipe),
            Product = #{
                type => Type,
                quality => Ql,
                weight => Need + ExtraW,
                material => product_material(Recipe, Tool, Target, Type)
            },
            {ok, success, P3, Product, #{chance => Chance, recipe => Recipe}};
        fail ->
            {P2, Ruined} = fail_material(P1, Target, Recipe),
            {ok, fail, P2, #{chance => Chance, recipe => Recipe, ruined => Ruined}}
    end.

consume_selected(Player, Tool, Recipe) ->
    case maps:get(consume_tool, Recipe, false) of
        true ->
            W = yonder_item:weight(Tool),
            {ok, _, P1} = yonder_player:take_id(Player, maps:get(id, Tool)),
            {P1, W};
        false ->
            {Player, 0.0}
    end.

product_material(#{material_source:=Source},Tool,Target,_) ->
    yonder_item:material(case maps:get(type,Tool) of Source->Tool;_->Target end);
product_material(#{kind := create}, Tool, Target, Type) ->
    case {yonder_item:material(Tool), yonder_item:material(Target)} of
        {none, none} -> yonder_item:default_material(Type);
        {none, M} -> M;
        {M, _} -> M
    end;
product_material(#{inherit_material := true}, _, Target, _) ->
    yonder_item:material(Target);
product_material(_, _, _, Type) ->
    yonder_item:default_material(Type).

consume_material(Player, Target, Need) ->
    Left = yonder_item:weight(Target) - Need,
    Id = maps:get(id, Target),
    case Left + 1.0e-9 < yonder_item:min_weight() of
        true ->
            {ok, _, P1} = yonder_player:take_id(Player, Id),
            P1;
        false ->
            {ok, P1} = yonder_player:replace_id(Player, Id, Target#{weight => Left}),
            P1
    end.

fail_material(Player, Target, Recipe) ->
    Dmg = maps:get(fail_damage, Recipe),
    Id = maps:get(id, Target),
    case yonder_item:apply_damage(Target, Dmg) of
        {ok, Item1} ->
            {ok, P1} = yonder_player:replace_id(Player, Id, Item1),
            {P1, false};
        {scrap, Scrap} ->
            {ok, P1} = yonder_player:replace_id(Player, Id, Scrap),
            {P1, false};
        gone ->
            {ok, _, P1} = yonder_player:take_id(Player, Id),
            {P1, true}
    end.

effective_ql(Item) ->
    Q = maps:get(quality, Item),
    D = yonder_item:damage(Item),
    Q * (1.0 - D / 200.0) * yonder_metal:effectiveness(Item).

tool_err(#{tool := T}) ->
    iolist_to_binary(["Activate a ", yonder:item_name(T), " first"]).

material_err(#{kind := create, material := T}) ->
    iolist_to_binary(["Need a ", yonder:item_name(T)]);
material_err(#{material := T}) ->
    iolist_to_binary(["Need a ", yonder:item_name(T), " to work"]).

weight_err(#{consume_kg := Need}, #{type := T}) ->
    iolist_to_binary(
        io_lib:format("Need at least ~.2f kg of ~s", [Need, yonder:item_name(T)])
    ).

chance_label(Label, Chance) ->
    iolist_to_binary(io_lib:format("~s  ~B%", [Label, round(Chance)])).

%% Shared server-side shortage text. Keep amounts in recipe units and identify
%% the actual ingredient, including its material for metal/wood components.
material_error(Item,Need,Have) when is_map(Item)->
    material_error(yonder_item:display_name(Item),Need,Have,<<"kg">>);
material_error(Type,Need,Have)->
    material_error(yonder:item_name(Type),Need,Have,case Type of water-><<"L">>;_-><<"kg">> end).
material_error(Name,Need,Have,Unit)->
    iolist_to_binary(io_lib:format("Need ~.3f ~s of ~s (have ~.3f ~s; missing ~.3f ~s).",
        [float(Need),Unit,Name,float(Have),Unit,float(max(0,Need-Have)),Unit])).
