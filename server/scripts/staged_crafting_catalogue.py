"""Explicit incremental-crafting policy; quantities come from existing recipes.

Schedules use integer microkilograms while being built and checked. Emitted
amounts remain nominal kg, matching recipe costs and the server's metal-density
conversion. The first bundle starts a project; remaining bundles are unordered.
"""
from collections import Counter
from decimal import Decimal, ROUND_HALF_UP


STAGED_ACTIONS = {
    301: 'table', 302: 'chair', 303: 'bench', 304: 'stool', 305: 'bed',
    306: 'shelf', 307: 'cupboard', 308: 'chest', 309: 'barrel',
    316: 'animal_feeder', 327: 'loom', 330: 'wooden_planter',
    332: 'raised_planter', 335: 'birdhouse', 336: 'insect_hotel',
    338: 'garden_trellis', 339: 'garden_arch', 340: 'garden_bench',
    341: 'potting_bench', 342: 'compost_bin',
    1007: 'tanning_vat', 1008: 'drying_rack', 1009: 'standing_mirror',
    1206: 'bookcase', 1207: 'printing_press', 1708: 'storage_crate',
    1713: 'trestle_table', 1716: 'town_bench', 1717: 'carved_chest',
    1722: 'market_canopy', 2030: 'handcart',
    310: 'furnace', 311: 'brick_oven', 318: 'wooden_shield', 329: 'sail',
    1453: 'brush_bed', 1455: 'twig_basket', 1482: 'trap_tripline',
    1487: 'trap_swinging_log', 1705: 'camp_rack', 1706: 'woven_screen',
    1715: 'log_rack', 1723: 'guild_standard', 1910: 'stone_hearth',
    1912: 'framed_tapestry', 2041: 'lean_to',
    1041: 'leather_torso', 1046: 'leather_left_leg', 1047: 'leather_right_leg',
    1050: 'chainmail_head', 1051: 'chainmail_torso', 1052: 'chainmail_left_arm',
    1053: 'chainmail_right_arm', 1056: 'chainmail_left_leg',
    1057: 'chainmail_right_leg', 1060: 'plate_head', 1061: 'plate_torso',
    1062: 'plate_left_arm', 1063: 'plate_right_arm', 1066: 'plate_left_leg',
    1067: 'plate_right_leg', 1068: 'plate_left_foot', 1069: 'plate_right_foot',
    1511: 'fur_clothing_torso',
    333: 'basket_planter', 1030: 'padded_head', 1031: 'padded_torso',
    1032: 'padded_left_arm', 1033: 'padded_right_arm', 1036: 'padded_left_leg',
    1037: 'padded_right_leg', 1038: 'padded_left_foot', 1039: 'padded_right_foot',
    1411: 'reed_basket', 1412: 'reed_mat', 1445: 'heather_broom_head',
    1500: 'plant_clothing_head', 1501: 'plant_clothing_torso',
    1502: 'plant_clothing_left_arm', 1503: 'plant_clothing_right_arm',
    1506: 'plant_clothing_left_leg', 1507: 'plant_clothing_right_leg',
    1508: 'plant_clothing_left_foot', 1509: 'plant_clothing_right_foot',
    1702: 'hide_bedroll', 1714: 'woven_rug', 1806: 'woven_satchel',
    1902: 'seed_pouch', 1903: 'reed_creel', 1911: 'embroidered_cushion',
}
STAGED_PRODUCTS = frozenset(STAGED_ACTIONS.values())
BINDER_PRIORITY = ('small_nail', 'large_nail', 'mortar', 'rope', 'fibre', 'thread')
DISCRETE_BINDERS = frozenset(('small_nail', 'large_nail', 'mirror_plate', 'trap_peg'))
# Legacy items are outside the expansion catalogue. Rock is a construction
# portion here, not the 0.2 kg default for a small foraged stone.
PORTION_OVERRIDES = {'stick': 0.3, 'shaft': 0.2, 'log': 20, 'rock': 20}
MICROKG = 1_000_000


def microkg(kg):
    return int((Decimal(str(kg)) * MICROKG).to_integral_value(rounding=ROUND_HALF_UP))


def normalized_bill(recipe):
    """Preserve order and combine primary, consumed tool and duplicate extras."""
    primary = recipe['tool'] if recipe.get('forge') or recipe.get('station') else recipe['material']
    bill = Counter()
    bill[primary] += microkg(recipe['consume_kg'])
    if recipe.get('tool_kg', 0):
        bill[recipe['tool']] += microkg(recipe['tool_kg'])
    for material, amount in recipe.get('extra', []):
        bill[material] += microkg(amount)
    return primary, bill


def portions(amount, cap):
    assert amount > 0 and cap > 0
    whole, remainder = divmod(amount, cap)
    return [cap] * whole + ([remainder] if remainder else [])


def spread(amount, weights):
    """Cumulative floors retain every microkg/unit and defer rounding to the end."""
    total, position, assigned = sum(weights), 0, 0
    result = []
    for weight in weights:
        position += weight
        cumulative = amount * position // total
        result.append(cumulative - assigned)
        assigned = cumulative
    return result


def staged_recipe(recipe, weights):
    assert not recipe.get('forge') and not recipe.get('station') and not recipe.get('combined')
    primary, bill = normalized_bill(recipe)
    assert all(amount > 0 for amount in bill.values())
    cap = lambda material: microkg(PORTION_OVERRIDES.get(material, weights.get(material, 0)))
    primary_parts = portions(bill[primary], cap(primary))
    bundles = [[(primary, amount)] for amount in primary_parts]
    other = [material for material in bill if material != primary]
    binder = next((material for material in BINDER_PRIORITY if material in other),
                  other[0] if other else 'none')
    finishing = []
    if binder != 'none':
        binder_cap, amount = cap(binder), bill[binder]
        assert binder_cap > 0
        if binder in DISCRETE_BINDERS:
            units, remainder = divmod(amount, binder_cap)
            assert remainder == 0 and units > 0, (recipe['product'], binder)
            assigned = [binder_cap]
            if len(bundles) > 1:
                assigned += [units * binder_cap for units in spread(units - 1, [1] * (len(bundles) - 1))]
            else:
                finishing += [[(binder, unit)] for unit in portions(amount - binder_cap, binder_cap)] if amount > binder_cap else []
        else:
            assigned = [min(binder_cap, share) for share in spread(amount, primary_parts)]
            remaining = amount - sum(assigned)
            if remaining:
                finishing += [[(binder, part)] for part in portions(remaining, binder_cap)]
        for bundle, amount in zip(bundles, assigned):
            if amount:
                bundle.append((binder, amount))
    for material in other:
        if material != binder:
            finishing += [[(material, part)] for part in portions(bill[material], cap(material))]
    bundles += finishing
    totals = Counter()
    for bundle in bundles:
        for material, amount in bundle:
            assert amount > 0
            totals[material] += amount
    assert totals == bill, (recipe['product'], totals, bill)
    assert len(bundles) >= 2, recipe['product']
    return {
        'version': 1,
        'primary': primary,
        'binder': binder,
        'bundles': [[(material, amount / MICROKG) for material, amount in bundle]
                    for bundle in bundles],
    }


def apply(recipes, items):
    assert len(STAGED_ACTIONS) == len(STAGED_PRODUCTS) == 90
    weights = {item['name']: item['kg'] for item in items}
    found = {}
    for index, recipe in enumerate(recipes, 256):
        action = recipe.get('action', index)
        if recipe['product'] not in STAGED_PRODUCTS:
            assert action not in STAGED_ACTIONS
            continue
        assert STAGED_ACTIONS.get(action) == recipe['product'], (action, recipe['product'])
        assert action not in found
        found[action] = recipe['product']
        recipe['staged'] = staged_recipe(recipe, weights)
        if recipe['duration_ms'] >= 30_000:
            recipe['duration_ms'] = 20_000
    assert found == STAGED_ACTIONS, (STAGED_ACTIONS.keys() - found.keys())
