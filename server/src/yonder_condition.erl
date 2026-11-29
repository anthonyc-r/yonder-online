-module(yonder_condition).

-export([
    new/0, with_config/1, with_config/2, config_snapshot/0,
    from_store/1,
    to_store/1,
    advance/2,
    advance/3,
    advance/4,
    consume_stamina/2,
    set_blocked/2,
    set_blocked/3,
    needs_followup/1,
    move_speed/1,
    apply_damage/4,
    wound_type_id/1,
    wound_type_from_id/1,
    wound_at/3,
    part_display_name/1,
    eat/2,
    consume_plan/2,
    consume_plan/3,
    consume_plan/4,
    sip/3,
    consume_done/2,
    food/1,
    is_food/1,
    eat_label/1,
    stamina_cost/1,
    stamina_drain_rate/1,
    stamina_duration_scale/1,
    is_strenuous/1,
    part_disabled/2,
    disabled_parts/1,
    total_damage/1,
    is_dead/1,
    respawn/1,
    body_parts/0,
    part_from_atom/1,
    hunger_modifier/1,
    thirst_modifier/1,
    malnutrition_modifier/1,
    stamina_regen_rate/1, effective_max_health/1, temperature_stress/1,
    display_key/1, display_changed/2,
    stamina_zero/1,
    followup_ms/0,
    idle_followup_ms/0,
    apply_ambient/2,
    cfg/1
]).

-define(MAX, 100.0).
-define(MAX_WOUNDS_PER_PART, 16).
-define(PARTS, [
    head, torso,
    left_arm, right_arm,
    left_hand, right_hand,
    left_leg, right_leg,
    left_foot, right_foot
]).

new() ->
    Now = erlang:monotonic_time(microsecond),
    #{
        stamina => cfg(max_stamina),
        hunger => 0.0,
        thirst => 0.0,
        malnutrition => 0.0,
        nutrition_reserve => 0.0,
        temperature => cfg(temperature_comfort),
        wetness => 0.0,
        body_parts => maps:from_list([{P, []} || P <- ?PARTS]),
        last_condition_us => Now,
        stamina_blocked => false,
        action_stamina_rate => 0.0
    }.

from_store(Data) when is_map(Data) ->
    Base = new(),
    Parts0 = maps:get(body_parts, Data, #{}),
    Parts = maps:from_list([
        {P, normalize_wounds(maps:get(P, Parts0, []))}
     || P <- ?PARTS
    ]),
    Base#{
        stamina := clamp(maps:get(stamina, Data, cfg(max_stamina))),
        hunger := clamp(maps:get(hunger, Data, 0.0)),
        thirst := clamp(maps:get(thirst, Data, 0.0)),
        malnutrition := clamp(maps:get(malnutrition, Data, 0.0)),
        nutrition_reserve := clamp_reserve(maps:get(nutrition_reserve, Data, 0.0)),
        temperature := clamp(maps:get(temperature, Data, cfg(temperature_comfort))),
        wetness := clamp(maps:get(wetness, Data, 0.0)),
        trap_slow_until => maps:get(trap_slow_until,Data,0),
        body_parts := Parts,
        stamina_blocked := false,
        action_stamina_rate => 0.0
    };
from_store(_) ->
    new().

to_store(C) when is_map(C) ->
    #{
        stamina => clamp(maps:get(stamina, C, cfg(max_stamina))),
        hunger => clamp(maps:get(hunger, C, 0.0)),
        thirst => clamp(maps:get(thirst, C, 0.0)),
        malnutrition => clamp(maps:get(malnutrition, C, 0.0)),
        nutrition_reserve => clamp_reserve(maps:get(nutrition_reserve, C, 0.0)),
        temperature => clamp(maps:get(temperature, C, cfg(temperature_comfort))),
        wetness => clamp(maps:get(wetness, C, 0.0)),
        trap_slow_until => maps:get(trap_slow_until,C,0),
        body_parts => maps:from_list([
            {P, normalize_wounds(maps:get(P, maps:get(body_parts, C, #{}), []))}
         || P <- ?PARTS
        ])
    };
to_store(_) ->
    to_store(new()).

advance(C, Dt) ->
    advance(C, Dt, cfg(temperature_comfort), #{}).

advance(C, Dt, Ambient) ->
    advance(C, Dt, Ambient, #{}).

advance(C, Dt, Ambient, Ctx) when is_number(Dt), Dt > 0, is_map(Ctx) ->
    Swimming = maps:get(swimming, Ctx, false) =:= true,
    Fresh=case maps:is_key(lethal_cause,C) andalso not is_dead(C) of
        true->maps:remove(lethal_cause,C);false->C end,
    C1 = tick_hunger_thirst(Fresh, Dt),
    Wet=tick_wetness(C1,Dt,Swimming),
    C2=Wet#{wetness:=clamp(maps:get(wetness,Wet)+maps:get(rain,Ctx,0.0)*Dt*2)},
    C3 = tick_temperature(C2, Dt, Ambient, Ctx),
    C4 = tick_nutrition(C3, Dt),
    Diving=Swimming andalso maps:get(diving,Ctx,false),
    Moving=maps:get(moving,Ctx,false)=:=true,
    C5 = case maps:get(locomotion_active,Ctx,false) of
        true -> C4; % climbing drain belongs exclusively to the motion clock
        false -> tick_stamina(C4, Dt, Swimming, Moving, Diving, maps:get(swimming_skill,Ctx,1.0)) end,
    C6 = tick_damage(C5, Dt),
    tick_drown(C6, Dt, Swimming andalso (Diving orelse Moving));
advance(C, _, _, _) ->
    C.

consume_stamina(C, Amount) when is_number(Amount), Amount > 0 ->
    Stam = clamp(maps:get(stamina, C, cfg(max_stamina)) - Amount),
    C#{stamina := Stam};
consume_stamina(C, _) ->
    C.

set_blocked(C, Blocked) when is_boolean(Blocked) ->
    set_blocked(C, Blocked, 0.0);
set_blocked(C, _) ->
    C.

set_blocked(C, true, Rate) when is_number(Rate) ->
    C#{stamina_blocked := true, action_stamina_rate => float_if(Rate)};
set_blocked(C, false, _) ->
    C#{stamina_blocked := false, action_stamina_rate => 0.0};
set_blocked(C, _, _) ->
    C.

needs_followup(C) ->
    maps:get(stamina, C, cfg(max_stamina)) < cfg(max_stamina) orelse
        maps:get(stamina_blocked, C, false) orelse
        maps:get(wetness, C, 0.0) > 1.0e-3 orelse
        total_damage(C) > 0.0.

move_speed(C) ->
    yonder_trap:speed(C,erlang:system_time(millisecond)) * case maps:get(stamina, C, cfg(max_stamina)) > 0.0 of
        true -> cfg(max_move_speed)*maps:get(storm_speed,C,1.0);
        false -> cfg(exhausted_move_speed)*maps:get(storm_speed,C,1.0)
    end.

apply_damage(C, Part, Amount, Context) when is_map(Context) ->
    case lists:member(Part, ?PARTS) of
        false ->
            {ok, C};
        true ->
            Add = case is_number(Amount) andalso Amount > 0 of
                true -> Amount;
                false -> 0.0
            end,
            case Add > 0.0 of
                false ->
                    {ok, C};
                true ->
                    Type = wound_type(maps:get(type, Context, default_wound_type(Add))),
                    Wound = #{type => Type, damage => clamp(Add)},
                    Parts = maps:get(body_parts, C),
                    Wounds0 = normalize_wounds(maps:get(Part, Parts, [])),
                    Wounds1 = append_wound(Wounds0, Wound),
                    C1 = C#{body_parts := Parts#{Part => Wounds1}},
                    case is_dead(C1) of
                        true -> {dead, C1};
                        false -> {ok, C1}
                    end
            end
    end;
apply_damage(C, Part, Amount, _) ->
    apply_damage(C, Part, Amount, #{}).

eat(C, Type) ->
    case food(Type) of
        none ->
            {error, <<"That is not edible">>};
        #{hunger_reduction := Hr, hydration := Hy, nutrition := Nv} ->
            Hunger = clamp(maps:get(hunger, C, 0.0) - Hr),
            Thirst = clamp(maps:get(thirst, C, 0.0) - Hy),
            Reserve = clamp_reserve(maps:get(nutrition_reserve, C, 0.0) + Nv),
            {ok, C#{hunger := Hunger, thirst := Thirst, nutrition_reserve := Reserve}}
    end.

%% Timed eat/drink: apply as much as this source can, up to current hunger/thirst.
%% `tile_water` is an unlimited wet-tile drink (duration satiates thirst).
%% Item food values scale with mass; leftover mass stays on the item.
consume_plan(C, tile_water) ->
    plan_tile(C);
consume_plan(C, Type) ->
    consume_plan(C, Type, yonder_item:default_weight(Type)).

consume_plan(C, Type, Weight) ->
    consume_plan(C, Type, Weight, 40.0).

consume_plan(C, Type, Weight, Quality) ->
    case food(Type) of
        none -> {error, <<"That is not edible">>};
        Def -> plan_item(C, Type, Def, Weight, Quality)
    end.

sip(C, #{kind := item} = Cons, Dt) when is_number(Dt), Dt > 0 ->
    sip_item(C, Cons, Dt);
sip(C, Cons, Dt) when is_number(Dt), Dt > 0 ->
    HungerSip = min3(
        maps:get(hunger_left, Cons, 0.0),
        maps:get(hunger, C, 0.0),
        cfg(eat_hunger_per_s) * Dt
    ),
    ThirstSip = min3(
        maps:get(hydration_left, Cons, 0.0),
        maps:get(thirst, C, 0.0),
        cfg(drink_hydration_per_s) * Dt
    ),
    NutrSip = min(
        maps:get(nutrition_left, Cons, 0.0),
        maps:get(nutrition_rate, Cons, 0.0) * Dt
    ),
    C1 = C#{
        hunger := clamp(maps:get(hunger, C, 0.0) - HungerSip),
        thirst := clamp(maps:get(thirst, C, 0.0) - ThirstSip),
        nutrition_reserve := clamp_reserve(maps:get(nutrition_reserve, C, 0.0) + NutrSip)
    },
    Cons1 = Cons#{
        hunger_left := max(0.0, maps:get(hunger_left, Cons, 0.0) - HungerSip),
        hydration_left := max(0.0, maps:get(hydration_left, Cons, 0.0) - ThirstSip),
        nutrition_left := max(0.0, maps:get(nutrition_left, Cons, 0.0) - NutrSip)
    },
    {C1, Cons1};
sip(C, Cons, _) ->
    {C, Cons}.

consume_done(C, #{kind := item} = Cons) ->
    maps:get(mass_left, Cons, 0.0) =< 1.0e-6 orelse
        (not can_sip_item(C, Cons, hunger) andalso not can_sip_item(C, Cons, thirst));
consume_done(C, Cons) ->
    not can_sip_hunger(C, Cons) andalso not can_sip_thirst(C, Cons).

food(T) when T=:=carrot;T=:=onion;T=:=potato ->
    #{hunger_reduction=>12.0,hydration=>4.0,nutrition=>5.0};
food(T) when T=:=cloudberries;T=:=dates;T=:=tropical_fruit ->
    #{hunger_reduction=>15.0,hydration=>8.0,nutrition=>5.0};
food(blackberry) ->
    #{hunger_reduction => 8.0, hydration => 3.0, nutrition => 2.0};
food(bread) ->
    #{hunger_reduction => 25.0, hydration => 0.0, nutrition => 6.0};
food(pine_nuts) -> #{hunger_reduction=>15.0,hydration=>0.0,nutrition=>5.0};
food(mushroom) -> #{hunger_reduction=>8.0,hydration=>3.0,nutrition=>2.0};
food(cooked_mushroom) -> #{hunger_reduction=>12.0,hydration=>3.0,nutrition=>4.0};
food(cooked_shellfish) -> #{hunger_reduction=>20.0,hydration=>0.0,nutrition=>7.0};
food(cooked_fish) -> food(cooked_meat);
food(cooked_meat) ->
    #{hunger_reduction => 30.0, hydration => 0.0, nutrition => 10.0};
food(stew) ->
    #{hunger_reduction => 40.0, hydration => 10.0, nutrition => 18.0};
food(water) ->
    #{hunger_reduction => 0.0, hydration => 40.0, nutrition => 0.0};
food(T) ->
    case yonder_trail_crafts:food(T) of none->yonder_table_crafts:food(T);Food->Food end.

is_food(Type) ->
    food(Type) =/= none.

eat_label(water) ->
    <<"Drink">>;
eat_label(Type) ->
    case food(Type) of
        #{hunger_reduction := +0.0, hydration := H} when H > 0.0 -> <<"Drink">>;
        #{ } -> <<"Eat">>;
        none -> <<"Eat">>
    end.

stamina_cost(2161) -> cfg(stamina_craft);
stamina_cost(A) when A=:=2154;A=:=2155 -> cfg(stamina_craft);
stamina_cost(743) -> cfg(stamina_dig);
stamina_cost(A) when A>=700,A=<703 -> cfg(stamina_dig);
stamina_cost(717)->cfg(stamina_dig);
stamina_cost(A) when A=:=805;A=:=807 -> cfg(stamina_craft);
stamina_cost(A) when A=:=414;A>=600,A<615;A>=620,A<628 -> cfg(stamina_craft);
stamina_cost(4) -> cfg(stamina_forage);
stamina_cost(5) -> cfg(stamina_craft);
stamina_cost(8) -> cfg(stamina_craft);
stamina_cost(9) -> cfg(stamina_dig);
stamina_cost(12) -> cfg(stamina_dig);
stamina_cost(13) -> cfg(stamina_dig);
stamina_cost(Act) ->
    case yonder_craft:recipe_by_action(Act) of
        none -> 0.0;
        _ -> cfg(stamina_craft)
    end.

%% Per-second drain while a strenuous timed action is running.
%% Nominal seconds: forage/dig/bury/chop 5 s, craft/construction 2 s.
%% Mining exhausts a full bar in 80 seconds, independently of survival pacing.
%% Other sustained effort uses the depletion scale; explicit charges do not.
stamina_drain_rate(A) when A>=700,A=<703 -> 1.25;
stamina_drain_rate(Act)->cfg(vitals_depletion_scale)*base_stamina_drain_rate(Act).
base_stamina_drain_rate(1617)->0.2;
base_stamina_drain_rate(A) when A>=1600,A=<1621->0.5;
base_stamina_drain_rate(743) -> 3.0;
base_stamina_drain_rate(Act) ->
    Cost = stamina_cost(Act),
    Sec = case Act of
        2161 -> 20.0;
        A when A=:=2154;A=:=2155 -> 2.0;
        717->15.0;
        A when A=:=805;A=:=807 -> 2.0;
        A when A=:=414;A>=600,A<615;A>=620,A<628 -> 2.0;
        4 -> 5.0;
        9 -> 5.0;
        12 -> 5.0;
        13 -> 5.0;
        _ ->
            case yonder_craft:recipe_by_action(Act) of
                none -> 0.0;
                _ -> 2.0
            end
    end,
    case Sec > 0.0 andalso Cost > 0.0 of
        true -> Cost / Sec;
        false -> 0.0
    end.

%% 1.0 at full stamina, 2.0 at empty.
stamina_duration_scale(Player) when is_map(Player) ->
    C = maps:get(condition, Player, #{}),
    Max = cfg(max_stamina),
    Stam = clamp(maps:get(stamina, C, Max)),
    Factor = 0.5 + 0.5 * (Stam / Max),
    1.0 / max(0.5, Factor);
stamina_duration_scale(_) ->
    1.0.

is_strenuous(Act) ->
    stamina_cost(Act) > 0.0.

part_disabled(C, Part) ->
    part_damage(C, Part) > cfg(body_part_disable_threshold).

disabled_parts(C) ->
    [P || P <- ?PARTS, part_disabled(C, P)].

total_damage(#{body_parts:=#{head:=[],torso:=[],left_arm:=[],right_arm:=[],
    left_hand:=[],right_hand:=[],left_leg:=[],right_leg:=[],left_foot:=[],right_foot:=[]}}) -> 0.0;
total_damage(C) ->
    lists:sum([part_damage(C, P) || P <- ?PARTS]).

is_dead(C) ->
    total_damage(C) >= effective_max_health(C).

respawn(C) ->
    Parts = maps:from_list([{P, []} || P <- ?PARTS]),
    (maps:remove(lethal_cause,C))#{
        stamina := cfg(max_stamina),
        body_parts := Parts,
        stamina_blocked := false,
        action_stamina_rate => 0.0,
        wetness := 0.0,
        trap_slow_until => 0
    }.

body_parts() ->
    ?PARTS.

part_from_atom(P) when is_atom(P) ->
    case lists:member(P, ?PARTS) of
        true -> {ok, P};
        false -> none
    end;
part_from_atom(P) when is_list(P) ->
    try part_from_atom(list_to_existing_atom(P)) catch _:_ -> none end;
part_from_atom(P) when is_binary(P) ->
    try part_from_atom(binary_to_existing_atom(P, utf8)) catch _:_ -> none end;
part_from_atom(_) ->
    none.

wound_type_id(scratch) -> 0;
wound_type_id(bite) -> 1;
wound_type_id(wound) -> 2;
wound_type_id(water) -> 3;
wound_type_id(_) -> 2.

wound_type_from_id(0) -> scratch;
wound_type_from_id(1) -> bite;
wound_type_from_id(3) -> water;
wound_type_from_id(_) -> wound.

wound_at(C, PartIdx, WoundIdx)
        when is_integer(PartIdx), is_integer(WoundIdx),
             PartIdx >= 0, WoundIdx >= 0 ->
    case PartIdx < length(?PARTS) of
        false ->
            none;
        true ->
            Part = lists:nth(PartIdx + 1, ?PARTS),
            Wounds = normalize_wounds(maps:get(Part, maps:get(body_parts, C, #{}), [])),
            case WoundIdx < length(Wounds) of
                true -> {ok, Part, lists:nth(WoundIdx + 1, Wounds)};
                false -> none
            end
    end;
wound_at(_, _, _) ->
    none.

part_display_name(head) -> <<"head">>;
part_display_name(torso) -> <<"torso">>;
part_display_name(left_arm) -> <<"left arm">>;
part_display_name(right_arm) -> <<"right arm">>;
part_display_name(left_hand) -> <<"left hand">>;
part_display_name(right_hand) -> <<"right hand">>;
part_display_name(left_leg) -> <<"left leg">>;
part_display_name(right_leg) -> <<"right leg">>;
part_display_name(left_foot) -> <<"left foot">>;
part_display_name(right_foot) -> <<"right foot">>;
part_display_name(_) -> <<"body">>.

hunger_modifier(C) ->
    quad_mod(maps:get(hunger, C, 0.0), cfg(hunger_max_stamina_regen_penalty)).

thirst_modifier(C) ->
    quad_mod(maps:get(thirst, C, 0.0), cfg(thirst_max_stamina_regen_penalty)).

malnutrition_modifier(C) ->
    quad_mod(maps:get(malnutrition, C, 0.0), cfg(malnutrition_max_stamina_regen_penalty)).

stamina_regen_rate(C) ->
    cfg(base_stamina_regen) * hunger_modifier(C) * thirst_modifier(C) *
        malnutrition_modifier(C) * (1.0-(1.0-cfg(thermal_min_regen))*temperature_stress(C)).

%% Reversible capacity reduction; wound amounts retain their original meaning.
temperature_stress(C)->
    T=maps:get(temperature,C,cfg(temperature_comfort)),
    Lo=cfg(temperature_comfort_min),Hi=cfg(temperature_comfort_max),
    X=max(0.0,min(1.0,max((Lo-T)/max(1.0,Lo),(T-Hi)/max(1.0,100.0-Hi)))),X*X*(3-2*X).
effective_max_health(C)->cfg(death_damage_threshold)*(1.0-(1.0-cfg(thermal_min_health))*temperature_stress(C)).

display_key(C) ->
    {
        round(maps:get(stamina, C, 0.0)),
        round(maps:get(hunger, C, 0.0)),
        round(maps:get(thirst, C, 0.0)),
        round(maps:get(malnutrition, C, 0.0)),
        round(maps:get(temperature, C, cfg(temperature_comfort))),
        [round(part_damage(C, P)) || P <- ?PARTS]
    }.

display_changed(A,B)->
    lists:any(fun(K)->round(maps:get(K,A,0.0))=/=round(maps:get(K,B,0.0)) end,
        [stamina,hunger,thirst,malnutrition,temperature]) orelse
    (maps:get(body_parts,A,#{})=/=maps:get(body_parts,B,#{}) andalso display_key(A)=/=display_key(B)).

stamina_zero(C) ->
    maps:get(stamina, C, 0.0) =< 0.0.

followup_ms() ->
    round(cfg(followup_ms)).

idle_followup_ms() ->
    round(cfg(idle_followup_ms)).

cfg(max_stamina) -> env(condition_max_stamina, 100.0);
cfg(vitals_depletion_scale) -> max(0.0,env(condition_vitals_depletion_scale, 0.2));
cfg(max_move_speed) -> env(condition_max_move_speed, 1.0);
cfg(base_stamina_regen) -> env(condition_base_stamina_regen, 10.0);
cfg(exhausted_move_speed) -> env(condition_exhausted_move_speed, 0.5);
cfg(hunger_idle_s) -> env(condition_hunger_idle_s, 7200.0);
cfg(hunger_stamina_s) -> env(condition_hunger_stamina_s, 1800.0);
cfg(thirst_idle_s) -> env(condition_thirst_idle_s, 7200.0);
cfg(thirst_stamina_s) -> env(condition_thirst_stamina_s, 1800.0);
cfg(temperature_comfort_min)->env(condition_temperature_comfort_min,35.0);
cfg(temperature_comfort_max)->env(condition_temperature_comfort_max,65.0);
cfg(thermal_min_regen)->env(condition_thermal_min_regen,0.2);
cfg(thermal_min_health)->env(condition_thermal_min_health,0.5);
cfg(temperature_comfort) -> env(condition_temperature_comfort, 50.0);
cfg(temperature_activity_lift) -> env(condition_temperature_activity_lift, 25.0);
cfg(temperature_water_tend_s) -> env(condition_temperature_water_tend_s,30.0);
cfg(temperature_tend_s) -> env(condition_temperature_tend_s, 120.0);
cfg(nutrition_requirement) -> env(condition_nutrition_requirement, 100.0 / 1440.0);
cfg(max_nutrition_reserve) -> env(condition_max_nutrition_reserve, 100.0);
cfg(malnutrition_gain_rate) -> env(condition_malnutrition_gain_rate, 100.0 / 4320.0);
cfg(malnutrition_recovery_rate) -> env(condition_malnutrition_recovery_rate, 100.0 / 4320.0);
cfg(base_damage_recovery_rate) -> env(condition_base_damage_recovery_rate, 20.0 / 900.0);
cfg(hunger_max_stamina_regen_penalty) ->
    env(condition_hunger_max_stamina_regen_penalty, 0.30);
cfg(thirst_max_stamina_regen_penalty) ->
    env(condition_thirst_max_stamina_regen_penalty, 0.40);
cfg(malnutrition_max_stamina_regen_penalty) ->
    env(condition_malnutrition_max_stamina_regen_penalty, 0.40);
cfg(death_damage_threshold) -> env(condition_death_damage_threshold, 100.0);
cfg(body_part_disable_threshold) -> env(condition_body_part_disable_threshold, 50.0);
cfg(followup_ms) -> env(condition_followup_ms, 400);
cfg(idle_followup_ms) -> env(condition_idle_followup_ms, 1000);
cfg(stamina_forage) -> env(condition_stamina_forage, 8.0);
cfg(stamina_dig) -> env(condition_stamina_dig, 12.0);
cfg(stamina_craft) -> env(condition_stamina_craft, 6.0);
cfg(stamina_swim) -> env(condition_stamina_swim, 4.0);
cfg(drown_damage) -> env(condition_drown_damage, 8.0);
cfg(water_temperature) -> env(condition_water_temperature, 22.0);
cfg(wet_cool) -> env(condition_wet_cool, 18.0);
cfg(wet_dry_s) -> env(condition_wet_dry_s, 90.0);
cfg(consume_full_bar_s) -> env(condition_consume_full_bar_s, 30.0);
cfg(eat_hunger_per_s) -> 100.0 / cfg(consume_full_bar_s);
cfg(drink_hydration_per_s) -> 100.0 / cfg(consume_full_bar_s);
cfg(consume_min_ms) -> env(condition_consume_min_ms, 250.0);
cfg(consume_max_ms) -> cfg(consume_full_bar_s) * 1000.0;
%% Fraction of the gap to the food's diet target closed by one stew-sized serving.
cfg(food_malnutrition_tend) -> env(condition_food_malnutrition_tend, 1.0).

%% A simulation batch sees one configuration snapshot; the next batch picks
%% up runtime configuration changes. Other callers keep live lookup semantics.
with_config(Fun) ->
    with_config(config_snapshot(),Fun).
config_snapshot()->maps:from_list([{K,float_if(V)} || {K,V}<-application:get_all_env(yonder),is_number(V)]).
with_config(Config,Fun) ->
    Previous=get({?MODULE,config}),
    put({?MODULE,config},Config),
    try Fun() after case Previous of undefined->erase({?MODULE,config}); _->put({?MODULE,config},Previous) end end.
env(Key, Default) ->
    case get({?MODULE,config}) of
        undefined->case application:get_env(yonder,Key,Default) of
            V when is_number(V)->float_if(V);_->Default end;
        Config->maps:get(Key,Config,Default)
    end.

float_if(V) when is_integer(V) -> float(V);
float_if(V) when is_float(V) -> V.

clamp(V) when is_number(V) ->
    max(0.0, min(?MAX, float_if(V)));
clamp(_) ->
    0.0.

clamp_reserve(V) when is_number(V) ->
    max(0.0, min(cfg(max_nutrition_reserve), float_if(V)));
clamp_reserve(_) ->
    0.0.

quad_mod(Condition, MaxPenalty) ->
    T = clamp(Condition) / ?MAX,
    1.0 - MaxPenalty * T * T.

part_damage(C, Part) ->
    wounds_damage(maps:get(Part, maps:get(body_parts, C, #{}), [])).

wounds_damage(N) when is_number(N) ->
    clamp(N);
wounds_damage(L) when is_list(L) ->
    lists:foldl(fun(W, Acc) -> Acc + maps:get(damage, W, 0.0) end, 0.0, L);
wounds_damage(_) ->
    0.0.

append_wound(Wounds, Wound) when length(Wounds) >= ?MAX_WOUNDS_PER_PART ->
    tl(Wounds) ++ [Wound];
append_wound(Wounds, Wound) ->
    Wounds ++ [Wound].

default_wound_type(Amount) when is_number(Amount), Amount =< 2.0 ->
    scratch;
default_wound_type(_) ->
    wound.

wound_type(scratch) -> scratch;
wound_type(bite) -> bite;
wound_type(wound) -> wound;
wound_type(water) -> water;
wound_type(0) -> scratch;
wound_type(1) -> bite;
wound_type(2) -> wound;
wound_type(3) -> water;
wound_type(<<"scratch">>) -> scratch;
wound_type(<<"bite">>) -> bite;
wound_type(<<"wound">>) -> wound;
wound_type(<<"water">>) -> water;
wound_type("scratch") -> scratch;
wound_type("bite") -> bite;
wound_type("wound") -> wound;
wound_type("water") -> water;
wound_type(_) -> wound.

normalize_wounds(N) when is_number(N), N > 0 ->
    [#{type => wound, damage => clamp(N)}];
normalize_wounds(L) when is_list(L) ->
    [W || W <- [normalize_wound(X) || X <- L], W =/= none];
normalize_wounds(_) ->
    [].

normalize_wound(#{damage := D} = W) when is_number(D), D > 0 ->
    #{type => wound_type(maps:get(type, W, wound)), damage => clamp(D)};
normalize_wound(_) ->
    none.

plan_tile(C) ->
    ThirstNeed = maps:get(thirst, C, 0.0),
    case ThirstNeed =< 1.0e-6 of
        true ->
            {error, <<"You're not thirsty">>};
        false ->
            Sec = div_rate(ThirstNeed, cfg(drink_hydration_per_s)),
            Ms = duration_ms(Sec),
            {ok, #{
                kind => tile,
                hunger_left => 0.0,
                hydration_left => ThirstNeed,
                nutrition_left => 0.0,
                nutrition_rate => 0.0
            }, Ms}
    end.

plan_item(C, Type, #{hunger_reduction := Hr0, hydration := Hy0, nutrition := Nv0}, Weight0, Quality0) ->
    W = max(1.0e-6, float_if(Weight0)),
    Q = clamp(Quality0),
    DefW = yonder_item:default_weight(Type),
    Scale = W / DefW,
    Hr = Hr0 * Scale,
    Hy = Hy0 * Scale,
    Nv = Nv0 * Scale,
    HungerNeed = min(maps:get(hunger, C, 0.0), Hr),
    ThirstNeed = min(maps:get(thirst, C, 0.0), Hy),
    case HungerNeed =< 1.0e-6 andalso ThirstNeed =< 1.0e-6 of
        true ->
            {error, not_needed_msg(Hr, Hy)};
        false ->
            Hpk = Hr / W,
            Hyk = Hy / W,
            Npk = Nv / W,
            Rate = cfg(eat_hunger_per_s),
            MassRate = case Hpk > 0.0 of
                true -> Rate / Hpk;
                false -> cfg(drink_hydration_per_s) / max(Hyk, 1.0e-6)
            end,
            NeedMass = min(W, need_mass(HungerNeed, Hpk, ThirstNeed, Hyk)),
            Sec = div_rate(NeedMass, MassRate),
            Ms = duration_ms(Sec),
            {ok, #{
                kind => item,
                mass_left => W,
                start_weight => W,
                hunger_per_kg => Hpk,
                hydration_per_kg => Hyk,
                nutrition_per_kg => Npk,
                malnutrition_target => food_malnutrition_target(Q),
                malnutrition_tend_per_kg => malnutrition_tend_per_kg(DefW, Hr0, Hy0),
                mass_rate => MassRate
            }, Ms}
    end.

%% Eating QL Q food pulls malnutrition toward 100−Q (nutrition toward Q).
food_malnutrition_target(Q) ->
    clamp(100.0 - Q).

malnutrition_tend_per_kg(DefW, Hr0, Hy0) ->
    Dose = max(Hr0, Hy0) / 40.0,
    (cfg(food_malnutrition_tend) * Dose) / DefW.

need_mass(HungerNeed, Hpk, ThirstNeed, Hyk) ->
    HMass = case Hpk > 0.0 of true -> HungerNeed / Hpk; false -> 0.0 end,
    TMass = case Hyk > 0.0 of true -> ThirstNeed / Hyk; false -> 0.0 end,
    max(HMass, TMass).

duration_ms(Sec) ->
    Ms = round(Sec * 1000.0),
    Max = round(cfg(consume_max_ms)),
    Min = round(cfg(consume_min_ms)),
    max(Min, min(Max, Ms)).

sip_item(C, Cons, Dt) ->
    Hpk = maps:get(hunger_per_kg, Cons, 0.0),
    Hyk = maps:get(hydration_per_kg, Cons, 0.0),
    Npk = maps:get(nutrition_per_kg, Cons, 0.0),
    MassLeft = maps:get(mass_left, Cons, 0.0),
    Hunger = maps:get(hunger, C, 0.0),
    Thirst = maps:get(thirst, C, 0.0),
    NeedMass = need_mass(
        case Hpk > 0.0 of true -> Hunger; false -> 0.0 end, Hpk,
        case Hyk > 0.0 of true -> Thirst; false -> 0.0 end, Hyk
    ),
    MassSip0 = min3(MassLeft, maps:get(mass_rate, Cons, 0.0) * Dt, NeedMass),
    Left = MassLeft - MassSip0,
    MassSip = case Left > 1.0e-9 andalso Left < yonder_item:min_weight() of
        true -> MassLeft;
        false -> MassSip0
    end,
    HungerSip = min(Hunger, MassSip * Hpk),
    ThirstSip = min(Thirst, MassSip * Hyk),
    NutrSip = MassSip * Npk,
    Mal0 = maps:get(malnutrition, C, 0.0),
    Target = maps:get(malnutrition_target, Cons, Mal0),
    Step = min(1.0, MassSip * maps:get(malnutrition_tend_per_kg, Cons, 0.0)),
    C1 = C#{
        hunger := clamp(Hunger - HungerSip),
        thirst := clamp(Thirst - ThirstSip),
        nutrition_reserve := clamp_reserve(maps:get(nutrition_reserve, C, 0.0) + NutrSip),
        malnutrition := clamp(Mal0 + (Target - Mal0) * Step)
    },
    {C1, Cons#{mass_left := max(0.0, MassLeft - MassSip)}}.

can_sip_item(C, Cons, hunger) ->
    maps:get(hunger_per_kg, Cons, 0.0) > 1.0e-9 andalso
        maps:get(mass_left, Cons, 0.0) > 1.0e-6 andalso
        maps:get(hunger, C, 0.0) > 1.0e-6;
can_sip_item(C, Cons, thirst) ->
    maps:get(hydration_per_kg, Cons, 0.0) > 1.0e-9 andalso
        maps:get(mass_left, Cons, 0.0) > 1.0e-6 andalso
        maps:get(thirst, C, 0.0) > 1.0e-6.

not_needed_msg(Hr, Hy) when Hy > Hr -> <<"You're not thirsty">>;
not_needed_msg(_, _) -> <<"You're not hungry">>.

div_rate(_Need, Rate) when Rate =< 0.0 -> 0.0;
div_rate(Need, Rate) -> Need / Rate.

min3(A, B, C) ->
    min(A, min(B, C)).

can_sip_hunger(C, Cons) ->
    maps:get(hunger_left, Cons, 0.0) > 1.0e-6 andalso maps:get(hunger, C, 0.0) > 1.0e-6.

can_sip_thirst(C, Cons) ->
    maps:get(hydration_left, Cons, 0.0) > 1.0e-6 andalso maps:get(thirst, C, 0.0) > 1.0e-6.

tick_hunger_thirst(C, Dt) ->
    Hunger = clamp(maps:get(hunger, C, 0.0) + hunger_rate(C) * Dt),
    Thirst = clamp(maps:get(thirst, C, 0.0) + thirst_rate(C) * Dt),
    C#{hunger := Hunger, thirst := Thirst}.

%% At malnutrition 50 and the default 0.2 scale: idle 10 h to full hunger,
%% stamina use/regen 2.5 h.
%% Malnutrition 0 halves the rate (double the time); 100 doubles it.
hunger_rate(C) ->
    drain_rate(maps:get(malnutrition, C, 0.0), cfg(hunger_idle_s), cfg(hunger_stamina_s), C).

%% Same split as hunger, scaled by temperature instead of malnutrition.
thirst_rate(C) ->
    drain_rate(maps:get(temperature, C, cfg(temperature_comfort)),
        cfg(thirst_idle_s), cfg(thirst_stamina_s), C).

drain_rate(Offset, IdleS, StamS, C) ->
    Mult = math:pow(2.0, clamp(Offset) / 50.0 - 1.0),
    Bg = 100.0 / IdleS,
    Extra = (100.0 / StamS - Bg) * stamina_exertion_scale(C),
    cfg(vitals_depletion_scale) * Mult * (Bg + Extra).

stamina_exertion_scale(C) ->
    Max = cfg(max_stamina),
    case maps:get(stamina_blocked, C, false) orelse
            maps:get(stamina, C, Max) < Max - 1.0e-6 of
        true -> 1.0;
        false -> 0.0
    end.

tick_temperature(C, Dt, Ambient0, Ctx) ->
    Swimming=maps:get(swimming,Ctx,false),Wet=maps:get(wetness,C,0.0)/100.0,
    Insulation=maps:get(insulation,Ctx,0.0)*(1.0-0.7*Wet),
    Target=case Swimming of
        true->clamp(maps:get(water_temperature,Ctx,cfg(water_temperature))+Insulation*0.15);
        false->clamp(Ambient0+Insulation+maps:get(warmth,Ctx,0.0)+
            cfg(temperature_activity_lift)*stamina_exertion_scale(C)-cfg(wet_cool)*Wet)
    end,
    T0=maps:get(temperature,C,cfg(temperature_comfort)),
    Tau=max(1.0,cfg(case Swimming of true->temperature_water_tend_s;false->temperature_tend_s end)),
    Step=1.0-math:exp(-float_if(Dt)/Tau),
    C#{temperature:=clamp(T0+(Target-T0)*Step)}.

%% Close about half the gap to air temperature (used when weather/time jumps).
apply_ambient(C, Ambient) ->
    tick_temperature(C, 0.7 * cfg(temperature_tend_s), Ambient, #{}).

tick_nutrition(C, Dt) ->
    Used = cfg(vitals_depletion_scale) * cfg(nutrition_requirement) * Dt,
    Reserve0 = maps:get(nutrition_reserve, C, 0.0),
    Reserve1 = clamp_reserve(Reserve0 - Used),
    Mal0 = maps:get(malnutrition, C, 0.0),
    Mal1 = case Reserve1 > 0.0 of
        true -> clamp(Mal0 - cfg(malnutrition_recovery_rate) * Dt);
        false -> clamp(Mal0 + cfg(vitals_depletion_scale) * cfg(malnutrition_gain_rate) * Dt)
    end,
    C#{nutrition_reserve := Reserve1, malnutrition := Mal1}.

tick_wetness(C, _Dt, true) ->
    C#{wetness := 100.0};
tick_wetness(C, Dt, false) ->
    W0 = maps:get(wetness, C, 0.0),
    DryS = max(1.0, cfg(wet_dry_s)),
    C#{wetness := clamp(W0 - 100.0 * float_if(Dt) / DryS)}.

tick_stamina(C, Dt, true, Moving, Diving, Skill) when Moving;Diving ->
    Swim=cfg(vitals_depletion_scale)*cfg(stamina_swim)/yonder_locomotion:swimming_efficiency(Skill),
    Action=case maps:get(stamina_blocked,C,false) of true->maps:get(action_stamina_rate,C,0.0);false->0.0 end,
    consume_stamina(C,(Swim+Action)*float_if(Dt));
tick_stamina(#{stamina_blocked := true} = C, Dt, _, _, _, _) ->
    Rate = maps:get(action_stamina_rate, C, 0.0),
    consume_stamina(C, Rate * float_if(Dt));
tick_stamina(C, Dt, true, false, false, _) ->
    C#{stamina:=clamp(maps:get(stamina,C)+stamina_regen_rate(C)*Dt*0.35)};
tick_stamina(C, _Dt, false, true, _, _) ->
    C;
tick_stamina(C, Dt, _, _, _, _) ->
    Max = cfg(max_stamina),
    Stam0 = maps:get(stamina, C, Max),
    Stam1 = min(Max, Stam0 + stamina_regen_rate(C) * Dt),
    C#{stamina := clamp(Stam1)}.

tick_drown(C, Dt, true) ->
    case maps:get(stamina, C, 0.0) =< 0.0 of
        true ->
            {_, C1} = add_typed_damage(C, torso, cfg(drown_damage) * float_if(Dt), water),
            case not is_dead(C) andalso is_dead(C1) of true->C1#{lethal_cause=>drowning};false->C1 end;
        false ->
            C
    end;
tick_drown(C, _, _) ->
    C.

add_typed_damage(C, Part, Amount, Type) ->
    Add = case is_number(Amount) andalso Amount > 0 of
        true -> Amount;
        false -> 0.0
    end,
    case lists:member(Part, ?PARTS) andalso Add > 0.0 of
        false ->
            {ok, C};
        true ->
            Type1 = wound_type(Type),
            Parts = maps:get(body_parts, C),
            Wounds0 = normalize_wounds(maps:get(Part, Parts, [])),
            Wounds1 = accumulate_typed(Wounds0, Type1, Add),
            C1 = C#{body_parts := Parts#{Part => Wounds1}},
            case is_dead(C1) of
                true -> {dead, C1};
                false -> {ok, C1}
            end
    end.

accumulate_typed(Wounds, Type, Add) ->
    accumulate_typed(Wounds, Type, Add, []).

accumulate_typed([#{type := Type, damage := D} = W | Rest], Type, Add, Acc) ->
    lists:reverse(Acc, [W#{damage := clamp(D + Add)} | Rest]);
accumulate_typed([W | Rest], Type, Add, Acc) ->
    accumulate_typed(Rest, Type, Add, [W | Acc]);
accumulate_typed([], Type, Add, Acc) ->
    append_wound(lists:reverse(Acc), #{type => Type, damage => clamp(Add)}).

tick_damage(#{body_parts:=#{head:=[],torso:=[],left_arm:=[],right_arm:=[],
    left_hand:=[],right_hand:=[],left_leg:=[],right_leg:=[],left_foot:=[],right_foot:=[]}=Parts}=C, _Dt) when map_size(Parts)=:=10 -> C;
tick_damage(C, Dt) ->
    Rate = cfg(base_damage_recovery_rate) * hunger_modifier(C) * thirst_modifier(C) *
        malnutrition_modifier(C) * Dt,
    case Rate > 0.0 of
        false ->
            C;
        true ->
            Parts = maps:map(
                fun(_, Wounds) ->
                    tick_wounds(normalize_wounds(Wounds), Rate)
                end,
                maps:get(body_parts, C)
            ),
            C#{body_parts := Parts}
    end.

tick_wounds(Wounds, Rate) ->
    [W || W <- [tick_wound(X, Rate) || X <- Wounds], W =/= none].

tick_wound(#{damage := D} = W, Rate) ->
    D1 = D - Rate,
    case D1 > 0.0 of
        true -> W#{damage := clamp(D1)};
        false -> none
    end;
tick_wound(_, _) ->
    none.
