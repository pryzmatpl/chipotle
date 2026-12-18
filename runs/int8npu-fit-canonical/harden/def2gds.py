"""Stream a routed DEF into GDS with real cell and wire geometry.

The placement render in `assemble.py` is deliberately readable: it draws the
standard cells and macros plus the global-route guide boxes. Signoff DRC needs
the actual routed DEF, including signal wires and vias, so this script asks
KLayout's LEF/DEF reader to build the full layout and merges the PDK cell GDS.

Environment:
  PDK_ROOT   IHP SG13G2 Ciel root
  DEF        routed DEF (top_detail.def or top_final.def)
  OUT_GDS    output GDS path
  OUT_PNG    optional PNG render path
  TOPCELL    optional top cell to stream (default: the DEF design name)
  TOPNAME    optional new name for that cell (default: unchanged)
  DIE        optional "width height" in micrometres for the render bbox
"""
import os
import re

import klayout.db as db

pdk = os.environ["PDK_ROOT"]
def_file = os.environ["DEF"]
out_gds = os.environ["OUT_GDS"]
out_png = os.environ.get("OUT_PNG")
topcell = os.environ.get("TOPCELL")
topname = os.environ.get("TOPNAME")
die = [float(x) for x in os.environ.get("DIE", "4070 4000").split()]

std = f"{pdk}/ihp-sg13g2/libs.ref/sg13g2_stdcell"
sram = f"{pdk}/ihp-sg13g2/libs.ref/sg13g2_sram"
io = f"{pdk}/ihp-sg13g2/libs.ref/sg13g2_io"

config = db.LEFDEFReaderConfiguration()
config.lef_files = [
    f"{std}/lef/sg13g2_tech.lef",
    f"{std}/lef/sg13g2_stdcell.lef",
    f"{sram}/lef/RM_IHPSG13_1P_8192x32_c4.lef",
    f"{io}/lef/sg13g2_io.lef",
]
config.macro_layout_files = [
    f"{std}/gds/sg13g2_stdcell.gds",
    f"{sram}/gds/RM_IHPSG13_1P_8192x32_c4.gds",
    f"{io}/gds/sg13g2_io.gds",
]
config.read_lef_with_def = True
config.produce_routing = True
config.produce_special_routing = True
config.produce_via_geometry = True
config.produce_pins = True
config.produce_labels = True
config.produce_obstructions = False

# KLayout's LEF/DEF reader has its own layer table and will otherwise map via
# cut layers onto unrelated GDS numbers (Via1 -> 11/0, which is pemwind in the
# IHP deck). Pin every LEF layer to the PDK GDS layer it actually represents.
layer_map = db.LayerMap()
layers = {
    "GatPoly": (5, 0),
    "Activ": (1, 0),
    "Cont": (6, 0),
    "Metal1": (8, 0),
    "Via1": (19, 0),
    "Metal2": (10, 0),
    "Via2": (29, 0),
    "Metal3": (30, 0),
    "Via3": (49, 0),
    "Metal4": (50, 0),
    "Via4": (66, 0),
    "Metal5": (67, 0),
    "TopVia1": (125, 0),
    "TopMetal1": (126, 0),
    "TopVia2": (133, 0),
    "TopMetal2": (134, 0),
}
for index, (name, (layer, datatype)) in enumerate(layers.items(), start=100):
    layer_map.map(db.LayerInfo(name), index, db.LayerInfo(layer, datatype))
config.layer_map = layer_map
config.create_other_layers = True

def repair_empty_specialnets(path):
    """Give every shape-less SPECIALNET a shape, and return the path to read.

    OpenROAD writes a supply net that carries no routed geometry as

        - IOVSS + USE GROUND
          + ROUTED ;

    and KLayout's DEF reader cannot parse it. Its parser is at the point
    where it expects the layer and the width of the shape -- a number --
    and the next token it reads is the '-' that starts the following net.
    The error it reports is therefore about a number and not about the
    net: "Not a floating-point value: - (line=793777)".

    The failure is total: the read aborts and no GDS is written at all,
    which is how every chip lost its routed artefact at the last stage.

    The fix is to give the net a shape that says exactly what the DEF
    already says -- the net exists, it has no geometry -- rather than to
    invent one. A one-unit rectangle at the die origin, on the layer the
    net's own USE clause names, is the smallest DEF-legal statement of
    "this net exists and is routed". The net keeps its identity, the
    geometry is a placeholder that says nothing, and the reader's
    grammar is satisfied.

    The file is rewritten beside the original and read from there; the
    original is left untouched.
    """
    empty = re.compile(r"^(\s*)\+ ROUTED\s*;\s*$")
    net_head = re.compile(r"^\s*-\s+(\S+)\s+\+ USE\s+(POWER|GROUND)\s*$")
    out_lines = []
    changed = False
    current_net = None
    current_use = None
    for line in open(path, errors="replace").read().split("\n"):
        head = net_head.match(line)
        if head:
            current_net = head.group(1)
            current_use = head.group(2)
        if empty.match(line):
            layer = "Metal5" if current_use == "POWER" else "Metal4"
            out_lines.append(
                f"{line[:line.index('+')]}+ ROUTED {layer} 1 "
                f"+ SHAPE STRIPE ( 0 0 ) ( 1 1 ) ;"
            )
            changed = True
            continue
        out_lines.append(line)
    if not changed:
        return path
    # The name keeps the .def extension: KLayout picks the reader from the
    # file's extension and refuses a name it does not recognise.
    fixed = os.path.join(os.path.dirname(path), ".fixed-" + os.path.basename(path))
    with open(fixed, "w") as fh:
        fh.write("\n".join(out_lines))
    return fixed


options = db.LoadLayoutOptions()
options.lefdef_config = config
layout = db.Layout()
layout.read(repair_empty_specialnets(def_file), options)

if topcell:
    top = layout.cell(topcell)
    if top is None:
        raise SystemExit(f"def2gds: top cell {topcell!r} not found in {def_file}")
else:
    top = layout.top_cell()

if topname:
    layout.rename_cell(top.cell_index(), topname)
    top = layout.cell(topname)

# Snap to the manufacturing grid before streaming.
#
# The IHP tech LEF declares `MANUFACTURINGGRID 0.005`, but OpenROAD's
# detailed_route works on the 0.001 µm database grid and does not snap to the
# coarser manufacturing grid. Streaming that DEF verbatim puts wire edges at
# positions like 684.972 µm — legal in the database, illegal to the foundry —
# and the deck reports them as *_drw_Offgrid. On ghd3450 that was 56% of the
# offgrid coordinates.
#
# Snapping is opt-in (PHOTONIP_SNAP_GRID, in micrometres) because it moves real
# geometry: it can close sub-grid spacing, so the DRC result has to be re-read
# rather than assumed better.
snap_um = float(os.environ.get("PHOTONIP_SNAP_GRID") or 0)
if snap_um > 0:
    snap_dbu = max(1, round(snap_um / layout.dbu))
    moved = 0
    for cell in layout.each_cell():
        for layer_index in layout.layer_indexes():
            shapes = cell.shapes(layer_index)
            if shapes.is_empty():
                continue
            for shape in list(shapes.each()):
                bbox = shape.bbox()
                sx0 = round(bbox.left / snap_dbu) * snap_dbu
                sy0 = round(bbox.bottom / snap_dbu) * snap_dbu
                sx1 = round(bbox.right / snap_dbu) * snap_dbu
                sy1 = round(bbox.top / snap_dbu) * snap_dbu
                snapped = db.Box(sx0, sy0, sx1, sy1)
                if snapped != bbox:
                    moved += 1
                    shapes.replace(shape, snapped)
    print(f"snapped {moved} shape(s) to {snap_um} um grid ({snap_dbu} dbu)")

# A die outline on the placement-render layer keeps the streamed view readable.
die_layer = layout.layer(63, 0)
top.shapes(die_layer).insert(db.Box(0, 0, int(die[0] * 1000), int(die[1] * 1000)))
# The routed die must have WIRES in it.
#
# A placement-derived DEF carries cells and pins but no routing, and the
# GDS that comes out of it is a valid GDS of a die with nothing
# connected. That artefact has been published before, as a "routed die",
# and the only thing that tells the two apart is the shape count: a
# routed die has hundreds of thousands of shapes, a placed one has a few
# thousand.
#
# So the count is taken and the file is NAMED for what it is. A die with
# no routing is written, because it is still evidence -- but it is
# written as `unrouted`, and the caller can see that in the name, in the
# log line and in the exit code.
routed_shapes = 0
for li in layout.layer_indexes():
    info = layout.get_info(li)
    if info.layer in (63,):  # the die-outline layer added above
        continue
    routed_shapes += top.shapes(li).size()

if routed_shapes < 10000:
    unrouted = out_gds.replace(".gds", ".unrouted.gds")
    layout.write(unrouted)
    print(
        f"UNROUTED_DIE: {def_file} carries {routed_shapes} shape(s) -- that is a "
        f"placement, not a route. Written to {unrouted} and NOT to {out_gds}.",
    )
    raise SystemExit(4)

layout.write(out_gds)
print(
    f"streamed {def_file} -> {out_gds} top={top.name} "
    f"cells={layout.cells()} dbu={layout.dbu} shapes={routed_shapes}"
)

if out_png:
    import klayout.lay as lay

    lv = lay.LayoutView()
    lv.load_layout(out_gds, 0)
    lv.set_config("background-color", "#0a0c10")
    lv.set_config("grid-visible", "false")
    lv.set_config("text-visible", "false")
    styles = {
        (6, 0): (0x9aa4b2, True),
        (8, 0): (0x4a7fd4, True),
        (19, 0): (0x9aa4b2, True),
        (10, 0): (0x4aa9d4, True),
        (29, 0): (0x9aa4b2, True),
        (30, 0): (0x43c2c2, True),
        (49, 0): (0x9aa4b2, True),
        (50, 0): (0x4ecf9c, True),
        (66, 0): (0x9aa4b2, True),
        (67, 0): (0x8fce53, True),
        (125, 0): (0xd4b24a, True),
        (126, 0): (0xd4b24a, True),
        (133, 0): (0xd4844a, True),
        (134, 0): (0xd4844a, True),
        (63, 0): (0xf5f0e8, False),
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
    lv.save_image_with_options(
        out_png, 2400, 2400, 1, 2, 0, db.DBox(0, 0, die[0], die[1])
    )
    print("wrote", out_png)
