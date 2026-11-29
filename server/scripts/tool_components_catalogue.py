"""Physical tool parts, appended after diving content; never renumber IDs."""
def append(item,recipe):
    item('wooden_rake_head',.35,'pine','wooden_rake_head',(.52,.15,.18))
    item('heather_broom_head',1.05,'none','heather_broom_head',(.32,.43,.24))
    item('wooden_fishing_hook',.01,'pine','wooden_fishing_hook',(.04,.06,.01))
    recipe('wooden_rake','wooden_rake_head','shaft',.2,tool_kg=.35,
           extra=[('fibre',.05)],difficulty=5,ms=15000,action=2140,weighted_quality=True)
    recipe('heather_broom','heather_broom_head','shaft',.2,tool_kg=1.05,
           difficulty=5,ms=15000,action=2141,weighted_quality=True,inherit_material=True)
    recipe('wooden_fishing_hook','crude_knife','stick',.01,difficulty=1,ms=5000,
           action=2142,weighted_quality=True,min_chance=75.0,inherit_material=True)
