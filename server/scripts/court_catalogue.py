"""Append-only physical tools and records for courts."""

def append(item, recipe):
    item('gavel', .3, 'pine', 'tool', (.20, .30, .08))
    item('court_docket', .005, 'none', 'ground', (.25, .015, .35))
    recipe('gavel', 'crude_knife', 'log', .3, difficulty=10,
           ms=20000, action=2170, weighted_quality=True, inherit_material=True)
