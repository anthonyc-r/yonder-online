-module(yonder_craft).

-export([
    roll_quality/1,
    roll_quality/2,
    tick_skill/1,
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
    success_chance/3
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

tick_skill(Skill) when Skill >= ?SKILL_CAP ->
    ?SKILL_CAP;
tick_skill(Skill) ->
    Gain = 0.15 * (1.0 - Skill / ?SKILL_CAP) + 0.01,
    min(?SKILL_CAP, Skill + Gain).

%% Consumes 5 sticks (lowest quality first). Returns
%% {ok, WallQl, RemainingInv, NewCarpentry} | {error, Reason}.
craft_wall(#{inventory := Inv, skills := Skills}) ->
    Sticks = [I || I <- Inv, maps:get(type, I) =:= stick],
    case length(Sticks) >= ?WALL_STICKS of
        false ->
            {error, <<"Need 5 sticks to craft a wooden wall">>};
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

%% 50% stick, 20% rock, 30% nothing.
forage_find() ->
    case rand:uniform(100) of
        N when N =< 50 -> stick;
        N when N =< 70 -> rock;
        _ -> empty
    end.

%% Use an activated rock on another inventory rock.
%% {ok, KnifeQl, NewForaging} | {error, Reason}.
knap_knife(Player, TargetId) ->
    case yonder_player:selected_item(Player) of
        {ok, #{id := ToolId, type := rock} = Tool} when ToolId =/= TargetId ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, #{type := rock} = Target} ->
                    Skills = maps:get(skills, Player),
                    Forage0 = maps:get(foraging, Skills, 1.0),
                    AvgQl = (maps:get(quality, Tool) + maps:get(quality, Target)) / 2.0,
                    Ql = roll_quality(Forage0, AvgQl),
                    {ok, Ql, tick_skill(Forage0)};
                _ ->
                    {error, <<"Need a rock to work">>}
            end;
        {ok, #{type := rock}} ->
            {error, <<"Need another rock">>};
        _ ->
            {error, <<"Activate a rock first">>}
    end.

-define(GROUP_NONE, 0).
-define(GROUP_CREATE, 1).

recipes() ->
    [
        #{
            action => 20,
            product => shaft,
            tool => crude_knife,
            material => stick,
            consume_kg => 0.2,
            skill => carpentry,
            difficulty => 5.0,
            duration_ms => 2000,
            tool_wear => 5,
            fail_damage => 15,
            fail_weight => 0.03,
            label => <<"Shaft">>,
            verb => <<"Craft shaft">>
        }
    ].

is_create(Act) ->
    recipe_by_action(Act) =/= none.

%% 0 = root menu, 1 = Craft submenu. Not an id range; any unused action id can be a recipe.
action_group(Act) ->
    case is_create(Act) of
        true -> ?GROUP_CREATE;
        false -> ?GROUP_NONE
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

recipe_fits(#{tool := TT, material := MT}, Tool, Target) ->
    maps:get(type, Tool) =:= TT andalso maps:get(type, Target) =:= MT.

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
    MatQl = case yonder_player:item_by_id(Player, TargetId) of
        {ok, Target} -> effective_ql(Target);
        none -> 1.0
    end,
    success_chance(Skill0, maps:get(difficulty, Recipe), MatQl).

plan_craft(Player, Act, TargetId) ->
    case recipe_by_action(Act) of
        none ->
            {error, <<"Unknown recipe">>};
        Recipe ->
            case yonder_player:selected_item(Player) of
                {ok, #{id := ToolId, type := TT} = Tool} ->
                    case TT =:= maps:get(tool, Recipe) andalso ToolId =/= TargetId of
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
    Need = maps:get(consume_kg, Recipe),
    case maps:get(type, Target) =:= maps:get(material, Recipe) of
        false ->
            {error, material_err(Recipe)};
        true ->
            case yonder_item:weight(Target) + 1.0e-9 >= Need of
                false ->
                    {error, weight_err(Recipe)};
                true ->
                    SkillAtom = maps:get(skill, Recipe),
                    Skill0 = maps:get(SkillAtom, maps:get(skills, Player), 1.0),
                    MatQl = effective_ql(Target),
                    Chance = success_chance(Skill0, maps:get(difficulty, Recipe), MatQl),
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

apply_craft(Player, #{recipe := Recipe, target := Target, skill0 := Skill0,
                      chance := Chance, mat_ql := MatQl}, Outcome) ->
    SkillAtom = maps:get(skill, Recipe),
    Skill1 = tick_skill(Skill0),
    Skills0 = maps:get(skills, Player),
    P1 = Player#{skills := Skills0#{SkillAtom => Skill1}},
    case Outcome of
        success ->
            P2 = consume_material(P1, Target, maps:get(consume_kg, Recipe)),
            Ql = roll_quality(Skill0, MatQl),
            Product = #{
                type => maps:get(product, Recipe),
                quality => Ql,
                weight => maps:get(consume_kg, Recipe)
            },
            {ok, success, P2, Product, #{chance => Chance, recipe => Recipe}};
        fail ->
            {P2, Ruined} = fail_material(P1, Target, Recipe),
            {ok, fail, P2, #{chance => Chance, recipe => Recipe, ruined => Ruined}}
    end.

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
    Lost = maps:get(fail_weight, Recipe),
    Dmg = maps:get(fail_damage, Recipe),
    Id = maps:get(id, Target),
    Left = yonder_item:weight(Target) - Lost,
    case Left + 1.0e-9 < yonder_item:min_weight() of
        true ->
            {ok, _, P1} = yonder_player:take_id(Player, Id),
            {P1, true};
        false ->
            Damaged = Target#{weight => Left},
            case yonder_item:apply_damage(Damaged, Dmg) of
                {ok, Item1} ->
                    {ok, P1} = yonder_player:replace_id(Player, Id, Item1),
                    {P1, false};
                {scrap, Scrap} ->
                    {ok, P1} = yonder_player:replace_id(Player, Id, Scrap),
                    {P1, false};
                gone ->
                    {ok, _, P1} = yonder_player:take_id(Player, Id),
                    {P1, true}
            end
    end.

effective_ql(Item) ->
    Q = maps:get(quality, Item),
    D = yonder_item:damage(Item),
    Q * (1.0 - D / 200.0).

tool_err(#{tool := T}) ->
    iolist_to_binary(["Activate a ", yonder:item_name(T), " first"]).

material_err(#{material := T}) ->
    iolist_to_binary(["Need a ", yonder:item_name(T), " to work"]).

weight_err(#{material := T, consume_kg := Need}) ->
    iolist_to_binary(
        io_lib:format("Need at least ~.2f kg of ~s", [Need, yonder:item_name(T)])
    ).

chance_label(Label, Chance) ->
    iolist_to_binary(io_lib:format("~s  ~B%", [Label, round(Chance)])).
