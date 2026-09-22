"""Append-only writing catalogue. All gameplay quantities live on the server."""
def append(item, recipe):
    for name, kg, mat, shape, size in [
        ('paper_pulp', .5, 'none', 'lump', (.2,.08,.2)),
        ('paper_mould', .2, 'pine', 'frame', (.3,.02,.4)),
        ('paper', .005, 'none', 'ground', (.21,.002,.3)),
        ('ink', .1, 'none', 'pot', (.06,.08,.06)),
        ('ink_bottle', .2, 'stone', 'pot', (.07,.1,.07)),
        ('pen_nib', .01, 'iron', 'head', (.01,.03,.01)),
        ('pen_body', .02, 'pine', 'tool', (.015,.13,.015)),
        ('fountain_pen', .035, 'pine', 'tool', (.015,.16,.015)),
        ('book', .15, 'none', 'brick', (.23,.04,.32)),
        ('trade_contract', .005, 'none', 'ground', (.21,.002,.3)),
        ('reference_copy', .005, 'none', 'ground', (.21,.002,.3)),
        ('bookcase', 20, 'pine', 'shelf', (1,1.8,.35)),
        ('printing_press', 80, 'pine', 'table', (1.3,1.5,.9)),
        ('copper_coin', .01, 'copper', 'coin', (.025,.003,.025)),
        ('gold_coin', .01, 'gold', 'coin', (.025,.003,.025)),
        ('book_binding', .12, 'none', 'brick', (.23,.015,.32)),
    ]:
        item(name,kg,mat,shape,size)
    recipe('paper_mould','crafting_knife','plank',.2,extra=[('fibre',.02)],action=1200)
    recipe('paper','paper_mould','paper_pulp',.01,skill='clothmaking',output_kg=.005,action=1201)
    recipe('ink_bottle','hand','clay',.2,skill='pottery',action=1202)
    recipe('pen_nib','metal','small_anvil',.01,skill='blacksmithing',forge=True,hot=True,action=1203)
    recipe('pen_body','crafting_knife','plank',.02,action=1204)
    recipe('fountain_pen','pen_nib','pen_body',.02,tool_kg=.01,extra=[('wax',.005)],skill='writing',action=1205)
    recipe('bookcase','mallet','plank',2,extra=[('plank',18),('large_nail',.25)],ms=60000,action=1206)
    recipe('printing_press','mallet','plank',2,extra=[('plank',68),('metal',10),('large_nail',.5)],ms=60000,action=1207)
    recipe('book_binding','thread','leather_sheet',.1,tool_kg=.02,skill='leatherworking',output_kg=.12,action=1208)
