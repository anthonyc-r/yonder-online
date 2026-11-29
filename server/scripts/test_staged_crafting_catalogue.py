import copy
from collections import Counter
import unittest

from staged_crafting_catalogue import (
    STAGED_ACTIONS, apply, microkg, normalized_bill, staged_recipe,
)


WEIGHTS = {
    'plank': 2, 'small_nail': .02, 'large_nail': .05, 'rope': .5,
    'mirror_plate': 2, 'metal': 1, 'fibre': .1, 'thread': .1,
    'garment_cloth': 1, 'trap_peg': .2, 'brick': 20, 'mortar': 1,
}


def recipe(product, material, amount, extra=(), **kw):
    return dict(product=product, material=material, consume_kg=amount,
                tool='mallet', duration_ms=30_000, extra=list(extra), **kw)


class StagedCatalogueTests(unittest.TestCase):
    def schedule(self, source):
        result = staged_recipe(source, WEIGHTS)
        actual = Counter()
        for bundle in result['bundles']:
            for material, amount in bundle:
                self.assertGreater(amount, 0)
                actual[material] += microkg(amount)
        self.assertEqual(normalized_bill(source)[1], actual)
        self.assertGreaterEqual(len(result['bundles']), 2)
        return result['bundles']

    def test_table_merges_primary_and_extra_planks(self):
        source = recipe('table', 'plank', 2, [('plank', 8), ('large_nail', .25)])
        self.assertEqual([[('plank', 2.0), ('large_nail', .05)]] * 5,
                         self.schedule(source))

    def test_uneven_nails_remain_whole(self):
        garden = recipe('birdhouse', 'plank', 2, [('plank', 6), ('small_nail', .1)])
        bundles = self.schedule(garden)
        self.assertEqual([.02, .02, .02, .04],
                         [dict(bundle).get('small_nail', 0) for bundle in bundles])
        vat = recipe('tanning_vat', 'plank', 10, [('large_nail', .2)])
        self.assertEqual([.05, 0, .05, .05, .05],
                         [dict(bundle).get('large_nail', 0) for bundle in self.schedule(vat)])

    def test_large_project_needs_only_first_nail_to_start(self):
        source = recipe('printing_press', 'plank', 2,
                        [('plank', 68), ('metal', 10), ('large_nail', .5)])
        bundles = self.schedule(source)
        self.assertEqual(45, len(bundles))
        self.assertEqual([('plank', 2.0), ('large_nail', .05)], bundles[0])
        self.assertEqual([[('metal', 1.0)]] * 10, bundles[-10:])

    def test_discrete_mirror_is_not_split(self):
        source = recipe('standing_mirror', 'plank', 4, [('mirror_plate', 2)])
        self.assertEqual([[('plank', 2.0), ('mirror_plate', 2.0)], [('plank', 2.0)]],
                         self.schedule(source))

    def test_consumed_tool_is_part_of_bill_not_a_required_tool(self):
        source = dict(product='trap_tripline', tool='trap_peg', material='rope',
                      consume_kg=.5, tool_kg=.2, extra=[('trap_peg', .2)])
        self.assertEqual([[('rope', .5), ('trap_peg', .2)], [('trap_peg', .2)]],
                         self.schedule(source))

    def test_single_primary_leaves_bulk_binding_for_later(self):
        source = recipe('padded_head', 'garment_cloth', .3,
                        [('fibre', .288), ('thread', .012)])
        self.assertEqual([[('garment_cloth', .3), ('fibre', .1)],
                          [('fibre', .1)], [('fibre', .088)], [('thread', .012)]],
                         self.schedule(source))

    def test_furnace_and_rock_use_construction_portions(self):
        source = recipe('furnace', 'brick', 20, [('brick', 180), ('mortar', 10)])
        self.assertEqual([[('brick', 20.0), ('mortar', 1.0)]] * 10,
                         self.schedule(source))
        source = recipe('stone_hearth', 'rock', 20, [('rock', 20), ('mortar', 2)])
        self.assertEqual([[('rock', 20.0), ('mortar', 1.0)]] * 2,
                         self.schedule(source))

    def test_single_material_does_not_gain_an_invented_binder(self):
        source = recipe('basket_planter', 'fibre', 2)
        self.assertEqual([[('fibre', .1)]] * 20, self.schedule(source))

    def test_bulk_shares_preserve_fractional_final_piece(self):
        source = recipe('test', 'garment_cloth', 2.3, [('thread', .013)])
        bundles = self.schedule(source)
        self.assertEqual([1.0, 1.0, .3], [dict(bundle)['garment_cloth'] for bundle in bundles])
        self.assertEqual([.005652, .005652, .001696],
                         [dict(bundle)['thread'] for bundle in bundles])

    def test_policy_changes_only_allowlist_and_long_base_durations(self):
        durations = [15_000, 20_000, 25_000, 30_000, 90_000]
        sources = [dict(recipe(product, 'plank', 4), action=action,
                        duration_ms=durations[index % len(durations)],
                        extra_alternatives={'reeds': ['reeds', 'fibre']})
                   for index, (action, product) in enumerate(STAGED_ACTIONS.items())]
        ordinary = dict(recipe('serving_tray', 'plank', .6), action=1712, duration_ms=60_000)
        sources.append(ordinary)
        before = copy.deepcopy(sources)
        apply(sources, [dict(name=name, kg=kg) for name, kg in WEIGHTS.items()])
        self.assertEqual(ordinary, before[-1])
        self.assertEqual(90, sum('staged' in source for source in sources))
        for old, new in zip(before[:-1], sources[:-1]):
            expected_duration = 20_000 if old['duration_ms'] >= 30_000 else old['duration_ms']
            self.assertEqual(expected_duration, new['duration_ms'])
            self.assertEqual(old, {**{key: value for key, value in new.items() if key != 'staged'},
                                   'duration_ms': old['duration_ms']})

    def test_manifest_rejects_missing_or_renumbered_recipes(self):
        with self.assertRaises(AssertionError):
            apply([], [])
        with self.assertRaises(AssertionError):
            apply([dict(recipe('table', 'plank', 4), action=9999)], [])


if __name__ == '__main__':
    unittest.main()
