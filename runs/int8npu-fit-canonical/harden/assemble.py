"""Assemble a full-die GDS from a DEF, stdcell GDS, SRAM macro GDS and route guides.

Environment:
  STD_GDS   IHP SG13G2 standard-cell GDS
  SRAM_GDS  IHP SG13G2 SRAM macro GDS
  DEF       placed/routed DEF
  GUIDE     optional OpenROAD global-route guide file
  OUT_GDS   output GDS path
  OUT_PNG   optional PNG render path
  TOP       optional top cell name (default: the plan's top module, "_hardened")
  DIE       optional "width height" in micrometres for the render bbox
"""
import os
import re
import klayout.db as db

std_gds = os.environ['STD_GDS']
sram_gds = os.environ['SRAM_GDS']
def_file = os.environ['DEF']
guide_file = os.environ.get('GUIDE')
out_gds = os.environ['OUT_GDS']
out_png = os.environ.get('OUT_PNG')
# The top cell is the PLAN's top module. There is no default design here:
# a fallback that named one particular device would assemble that device's
# die whenever the caller forgot to set TOP — which is how a run ends up
# holding a die that is not the design it claims to be.
top_name = os.environ.get('TOP')
if not top_name:
    raise SystemExit("assemble.py: TOP is required (the plan's top module)")
die = [float(x) for x in os.environ.get('DIE', '4000 4000').split()]

layout = db.Layout()
layout.read(std_gds)
layout.read(sram_gds)
top = layout.create_cell(top_name)

# The DEF's unit: how many of its units make a micron.
def_def_units = 1000


def trans_for(cell, x, y, orient):
    table = {
        'N': (0, False), 'E': (90, False), 'S': (180, False), 'W': (270, False),
        'FN': (0, True), 'FE': (90, True), 'FS': (180, True), 'FW': (270, True),
        # The macros are placed rotated, and a rotation is not a mirror: a
        # missing entry here placed them unrotated, which moved the whole
        # layout off the die.
        'R90': (90, False), 'R180': (180, False), 'R270': (270, False),
    }
    rot, mir = table.get(orient, (0, False))
    # DEF placement coordinates are the lower-left of the oriented bounding
    # box; KLayout's Trans rotates around the cell origin. Compensate.
    #
    # Three units meet here and they are not the same: the DEF counts in its
    # own units, a DBox's accessors are in user units, and a transformation's
    # displacement is in database units. The compensation is done in user
    # units and converted once, at the end.
    t0 = db.DCplxTrans(1.0, rot, mir, 0.0, 0.0)
    bbox = cell.dbbox().transformed(t0)
    dbu = layout.dbu
    dx = (x / def_units - bbox.left) / dbu
    dy = (y / def_units - bbox.bottom) / dbu
    return db.DCplxTrans(1.0, rot, mir, dx, dy)

comp_re = re.compile(r'^\s*-\s+(\S+)\s+(\S+)\s+\+\s+(?:PLACED|FIXED)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)\s+(\S+)\s*;')
count = 0
macro_boxes = []
missing = set()
with open(def_file) as f:
    for line in f:
        unit = re.match(r'^UNITS\s+DISTANCE\s+MICRONS\s+(\d+)', line)
        if unit:
            def_units = int(unit.group(1))
            continue
        m = comp_re.match(line)
        if not m:
            continue
        name, cellname, x, y, orient = m.groups()
        cell = layout.cell(cellname)
        if cell is None:
            missing.add(cellname)
            continue
        trans = trans_for(cell, int(x), int(y), orient)
        top.insert(db.CellInstArray(cell.cell_index(), trans))
        count += 1
        if cellname.startswith('RM_IHPSG13_'):
            macro_boxes.append(trans * cell.dbbox())

# Outline the die, core and memory macros so the P&R view remains readable.
macro_layer = layout.layer(126, 1)
die_layer = layout.layer(63, 0)
core_layer = layout.layer(63, 1)
top.shapes(die_layer).insert(db.Box(0, 0, int(die[0] * 1000), int(die[1] * 1000)))
core_env = os.environ.get('CORE', f'200 200 {die[0] - 200} {die[1] - 200}')
core = [float(x) for x in core_env.split()]
top.shapes(core_layer).insert(db.Box(int(core[0] * 1000), int(core[1] * 1000), int(core[2] * 1000), int(core[3] * 1000)))
for b in macro_boxes:
    top.shapes(macro_layer).insert(b)

layers = {
    'Cont': (6, 0), 'Metal1': (8, 0), 'Via1': (19, 0), 'Metal2': (10, 0),
    'Via2': (29, 0), 'Metal3': (30, 0), 'Via3': (49, 0), 'Metal4': (50, 0),
    'Via4': (66, 0), 'Metal5': (67, 0), 'TopVia1': (125, 0), 'TopMetal1': (126, 0),
    'TopVia2': (133, 0), 'TopMetal2': (134, 0),
}

guide_count = 0
guide_skipped = 0
skip_guide_nets = {'one_', 'zero_', 'VDD', 'VSS'}
max_guide_area = float(os.environ.get('GUIDE_MAX_AREA_UM2', '10000'))
if guide_file and os.path.exists(guide_file):
    current_net = None
    with open(guide_file) as f:
        for line in f:
            text = line.strip()
            if not text:
                continue
            if text == '(':
                continue
            if text == ')':
                current_net = None
                continue
            parts = text.split()
            if len(parts) == 1:
                current_net = parts[0]
                continue
            if len(parts) == 5 and parts[4] in layers:
                if current_net in skip_guide_nets:
                    guide_skipped += 1
                    continue
                x1, y1, x2, y2 = map(int, parts[:4])
                area_um2 = abs(x2 - x1) * abs(y2 - y1) / 1e6
                if area_um2 > max_guide_area:
                    guide_skipped += 1
                    continue
                layer, dt = layers[parts[4]]
                top.shapes(layout.layer(layer, dt)).insert(db.Box(x1, y1, x2, y2))
                guide_count += 1

layout.write(out_gds)
print(f'cells={count} guides={guide_count} guides_skipped={guide_skipped} missing={sorted(missing)[:5]} wrote={out_gds}')

if out_png:
    import klayout.lay as lay
    lv = lay.LayoutView()
    lv.load_layout(out_gds, 0)
    lv.set_config('background-color', '#0a0c10')
    lv.set_config('grid-visible', 'false')
    lv.set_config('text-visible', 'false')
    styles = {
        (1, 0): (0x2f5d3a, True), (5, 0): (0x7a5230, True), (6, 0): (0x9aa4b2, True),
        (126, 1): (0x43c2c2, False), (63, 0): (0xf5f0e8, False), (63, 1): (0x9aa4b2, False),
        (8, 0): (0x4a7fd4, True), (19, 0): (0x9aa4b2, True), (10, 0): (0x4aa9d4, True),
        (29, 0): (0x9aa4b2, True), (30, 0): (0x43c2c2, True), (49, 0): (0x9aa4b2, True),
        (50, 0): (0x4ecf9c, True), (66, 0): (0x9aa4b2, True), (67, 0): (0x8fce53, True),
        (125, 0): (0xd4b24a, True), (126, 0): (0xd4b24a, True), (133, 0): (0xd4844a, True),
        (134, 0): (0xd4844a, True), (9, 0): (0xc94f4f, True), (63, 0): (0xf5f0e8, False),
    }
    it = lv.begin_layers()
    while not it.at_end():
        lp = it.current()
        key = (lp.source_layer, lp.source_datatype)
        if key in styles:
            color, fill = styles[key]
            lp.frame_color = color
            lp.fill_color = color
            lp.transparent = not fill
            lp.visible = key != (63, 0)
            lp.width = 1
            lp.dither_pattern = 4 if fill else 1
        else:
            lp.visible = False
        it.next()
    lv.max_hier()
    lv.save_image_with_options(out_png, 2400, 2400, 1, 2, 0, db.DBox(0, 0, die[0], die[1]))
    print('wrote', out_png)
