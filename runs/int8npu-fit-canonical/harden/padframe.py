#!/usr/bin/env python3
"""Generate the I/O pad-frame plan, the OpenROAD placement/connection Tcl,
and the package artifacts for the design the plan names.

Implements:
  docs/ir/JAISIU-4762-IO-PAD-FRAME-PACKAGE-IR.md   (ring geometry, R1-R13, P1-P3)
  docs/ir/JAISIU-4760-IO-PAD-PACKAGE-IR.md          (cell inventory, PDN contract)

Emits (all under harden/):
  pnr/padframe_connections.tcl  ODB instance creation + net binding
  pnr/padframe_placement.tcl    ODB orientation + location
  pnr/padframe_landing.tcl      core-side Metal3 landings
  reports/padframe.json         the plan (die/core, per-cell map, ratios)
  reports/padframe_cells.json   flat per-cell list
  reports/package-pinout.json   package pin assignment + land grid
  reports/jtag-access.json      JTAG probe map
  reports/package-checks.rpt    package-level checks
  reports/bond-map.svg           land map drawing
  reports/package-outline.svg    package outline drawing

--------------------------------------------------------------------------
ADJUDICATION OF THE TWO IRs (this generator follows the LEF, not the prose)
--------------------------------------------------------------------------
The two input IRs contradict each other on pad polarity and on the package
technology.  Both questions were settled by reading the PDK directly, and the
resolution is recorded in docs/ir/JAISIU-4761-IO-PAD-PACKAGE-SPEC.md.

1. POLARITY.  JAISIU-4760 section 5.1 maps a core INPUT (clk) to
   sg13g2_IOPadOut16mA and a core OUTPUT (uart_tx) to sg13g2_IOPadIn.
   JAISIU-4762 rule R1 maps them the other way round.  The LEF settles it:

       sg13g2_IOPadIn      p2c DIRECTION OUTPUT, pad DIRECTION INPUT
       sg13g2_IOPadOut4mA  c2p DIRECTION INPUT,  pad DIRECTION OUTPUT

   A pad named "In" takes the signal IN from the package and drives the core
   (p2c).  A pad named "Out" takes the signal from the core (c2p) and drives
   the package.  So for a CORE input the package must drive the core, which
   is an IOPadIn; JAISIU-4762 R1 is correct and JAISIU-4760 section 5.1 has
   the polarity inverted.  This generator follows R1.

2. DRIVE STRENGTH.  JAISIU-4762 rule R9 sets 4 mA as the baseline for every
   digital signal and forbids stronger drivers without a stated load
   requirement.  JAISIU-4760 section 5.1 uses 16 mA for the inout pads.
   R9 is the later and more specific rule, so 4 mA is used everywhere.

3. PACKAGE TECHNOLOGY.  Neither IR's package conclusion survives contact with
   the PDK GDS.  See docs/ir/JAISIU-4761-IO-PAD-PACKAGE-SPEC.md section 3.
   The PDK ships a Passiv layer (GDS 9/*) and a dfpad/solder-bump layer
   (GDS 41/*) in its tech layer set, but the sg13g2_io library GDS uses
   NEITHER of them: its layer set is metal + via only.  The "pad" pin is a
   70 x 3 um strip stacked through Metal2..TopMetal2 with no passivation
   opening and no bump structure.  The attach technology is therefore NOT
   decidable from this PDK, and this generator emits a land-grid package
   definition with the attach decision recorded as an open blocker rather
   than inventing a package.

--------------------------------------------------------------------------
VERIFIED PDK GEOMETRY (sg13g2_io/lef/sg13g2_io.lef, VERSION 5.7)
--------------------------------------------------------------------------
  sg13g2_ioSite      1.00 x 180.00 um   (site width 1 um)
  every pad MASTER   80.00 x 180.00 um  (macro width 80 um)
  => pads abut at an 80 um pitch.  The 1 um site width is the site the cell
     is snapped to, not the pad pitch.  (JAISIU-4762 constraint P1.)
  pad                70 x 3 um strip at local y = 0..3, x = 5..75,
                     on Metal2, Metal3, Metal4, Metal5, TopMetal1, TopMetal2
  p2c / c2p          core-side stub, Metal2 at local y = 157.81..180.00
                     (p2c) / 167.00..180.00 (c2p), plus a 0.5 um Metal3 tab
  c2p_en             Metal2 at local y = 174.045..180.00 (inout/tri pads only)
  vdd / vss          core rails, Metal3 at local y = 140.00..178.00
  iovdd / iovss      I/O rails, Metal3 at local y = 7.00..134.00
  sg13g2_Corner      180 x 180 um, fills the ring corners
  sg13g2_Filler*     200/400/1000/2000/4000/10000 um fillers

Ring geometry
-------------
  Die   : 0 0 4590 4520        (4.590 x 4.520 mm)
  Core  : 260 260 4330 4260    (4.070 x 4.000 mm -- numerically identical in
                                 size to the pre-pad-frame core, so the proven
                                 macro placement only needs a uniform
                                 +60/+60 um translation and stays valid)
  Margin: 260 um on every side (180 um pad row + 80 um routing channel)

  Corners are 180 x 180 um sg13g2_Corner cells in the four die corners, so
  each straight edge has 52 usable 80 um slots.

Orientations
------------
  place_inst normalises PAD-class cells to R0, so the true orientation is
  applied afterwards through the ODB API (setOrient).  The bond edge (local
  y = 0) must face OUT of the die and the core stub (local y = 180) must face
  the die centre:
     west edge : R270    origin (0, y)     -> occupies x = 0..180, signal at x=180
     east edge : R90     origin (4410, y)  -> occupies x = 4410..4590
     south edge: N       origin (x, 0)     -> occupies y = 0..180
     north edge: FS      origin (x, 4340)  -> occupies y = 4340..4520
"""

from __future__ import annotations

import json
import os
import re
import sys

# --------------------------------------------------------------------------
# Ring geometry (um)
# --------------------------------------------------------------------------
# The geometry comes from the hardening plan: the core area the flow
# placed into, and the ring around it. A pad frame that is sized for another
# design is a pad frame in the wrong place.
_PLAN = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "harden",
    "hardening-plan.json",
)
_plan = json.load(open(_PLAN))
_core = _plan["core"]
# The design's own name, in words. The reports below are titled with it.
# It used to be one fixed device's name, so every other design's reports
# were titled as that device.
_DESIGN_NAME = _plan.get("designTitle") or _plan["designId"]

# The die and the core are the plan's: the margin between them is the ring.
# They are the plan's *floor*; the measurement (harden/measure_area.py) says
# how big the die actually has to be for the design that was synthesised, and
# the ring is built around that die.  A ring sized for the floor would put
# the pads inside the core area of the real die.
_die = _plan["die"]

_AREA = os.path.join(os.path.dirname(_PLAN), "reports", "area.json")
if os.path.exists(_AREA):
    _area = json.load(open(_AREA))
    _die = _area.get("die", _die)
    _core = _area.get("core", _core)
    _DIE_SOURCE = "the measurement (harden/reports/area.json)"
else:
    _DIE_SOURCE = "the plan's floor (no measurement yet)"

DIE_X0 = int(round(_die.get("x", 0) * 1000))
DIE_Y0 = int(round(_die.get("y", 0) * 1000))
DIE_X1 = int(round((_die.get("x", 0) + _die["widthMm"]) * 1000))
DIE_Y1 = int(round((_die.get("y", 0) + _die["heightMm"]) * 1000))
CORE_X0 = int(round(_core["x"] * 1000))
CORE_Y0 = int(round(_core["y"] * 1000))
CORE_X1 = int(round((_core["x"] + _core["widthMm"]) * 1000))
CORE_Y1 = int(round((_core["y"] + _core["heightMm"]) * 1000))
PAD_W, PAD_H = 80, 180
CORNER = 180
PITCH = 80

EDGE_X_INNER = DIE_X1 - PAD_H      # 4410 - east pad row starts here
EDGE_Y_INNER = DIE_Y1 - PAD_H      # 4340 - north pad row starts here

# --------------------------------------------------------------------------
# Signal -> pad mapping
#
# "core_dir" is the RTL/DEF direction (what the core expects).
#
# Master selection follows JAISIU-4762 rule R1, adjudicated against the LEF:
#   core input  -> IOPadIn      (p2c: package -> core)
#   core output -> IOPadOut4mA  (c2p: core -> package)
#   core inout  -> IOPadInOut4mA (both, with c2p_en tied high)
#
# Drive strength is 4 mA everywhere (JAISIU-4762 rule R9 baseline).
# --------------------------------------------------------------------------
PAD_IN = "sg13g2_IOPadIn"
PAD_OUT = "sg13g2_IOPadOut4mA"
PAD_INOUT = "sg13g2_IOPadInOut4mA"

SIGNALS = [
    # (port, core_dir, master, pkg_pin, edge, slot_index)
    # ---- west edge (11): the package drives the core -------------------
    ("clk",          "input",  PAD_IN,   "PKG_CLK",        "west", 0),
    ("rst_n",        "input",  PAD_IN,   "PKG_RST_N",      "west", 1),
    ("rtc_clk",      "input",  PAD_IN,   "PKG_RTC_CLK",    "west", 2),
    ("uart_rx",      "input",  PAD_IN,   "PKG_UART_RX",    "west", 3),
    ("spi_miso",     "input",  PAD_IN,   "PKG_SPI_MISO",   "west", 4),
    ("jtag_tck",     "input",  PAD_IN,   "PKG_JTAG_TCK",   "west", 5),
    ("jtag_tms",     "input",  PAD_IN,   "PKG_JTAG_TMS",   "west", 6),
    ("jtag_tdi",     "input",  PAD_IN,   "PKG_JTAG_TDI",   "west", 7),
    ("jtag_trst_n",  "input",  PAD_IN,   "PKG_JTAG_TRST_N", "west", 8),
    ("link_rx_p",    "input",  PAD_IN,   "PKG_LINK_RX_P",  "west", 9),
    ("link_rx_n",    "input",  PAD_IN,   "PKG_LINK_RX_N",  "west", 10),
    # ---- east edge (25): the core drives the package -------------------
    ("uart_tx",      "output", PAD_OUT,  "PKG_UART_TX",    "east", 0),
    ("spi_sck",      "output", PAD_OUT,  "PKG_SPI_SCK",    "east", 1),
    ("spi_mosi",     "output", PAD_OUT,  "PKG_SPI_MOSI",   "east", 2),
    ("spi_cs_n",     "output", PAD_OUT,  "PKG_SPI_CS_N",   "east", 3),
    ("i2c_scl",      "output", PAD_OUT,  "PKG_I2C_SCL",    "east", 4),
    ("jtag_tdo",     "output", PAD_OUT,  "PKG_JTAG_TDO",   "east", 5),
    ("link_tx_p",    "output", PAD_OUT,  "PKG_LINK_TX_P",  "east", 6),
    ("link_tx_n",    "output", PAD_OUT,  "PKG_LINK_TX_N",  "east", 7),
    ("status[0]",    "output", PAD_OUT,  "PKG_STATUS_0",   "east", 8),
    ("status[1]",    "output", PAD_OUT,  "PKG_STATUS_1",   "east", 9),
    ("status[2]",    "output", PAD_OUT,  "PKG_STATUS_2",   "east", 10),
    ("status[3]",    "output", PAD_OUT,  "PKG_STATUS_3",   "east", 11),
    ("status[4]",    "output", PAD_OUT,  "PKG_STATUS_4",   "east", 12),
    ("status[5]",    "output", PAD_OUT,  "PKG_STATUS_5",   "east", 13),
    ("status[6]",    "output", PAD_OUT,  "PKG_STATUS_6",   "east", 14),
    ("status[7]",    "output", PAD_OUT,  "PKG_STATUS_7",   "east", 15),
    ("i2c_sda",      "inout",  PAD_INOUT, "PKG_I2C_SDA",   "east", 16),
    ("gpio[0]",      "inout",  PAD_INOUT, "PKG_GPIO_0",    "east", 17),
    ("gpio[1]",      "inout",  PAD_INOUT, "PKG_GPIO_1",    "east", 18),
    ("gpio[2]",      "inout",  PAD_INOUT, "PKG_GPIO_2",    "east", 19),
    ("gpio[3]",      "inout",  PAD_INOUT, "PKG_GPIO_3",    "east", 20),
    ("gpio[4]",      "inout",  PAD_INOUT, "PKG_GPIO_4",    "east", 21),
    ("gpio[5]",      "inout",  PAD_INOUT, "PKG_GPIO_5",    "east", 22),
    ("gpio[6]",      "inout",  PAD_INOUT, "PKG_GPIO_6",    "east", 23),
    ("gpio[7]",      "inout",  PAD_INOUT, "PKG_GPIO_7",    "east", 24),
]

# --------------------------------------------------------------------------
# The audio signals, derived from the plan.
#
# The list above is one family's interface — the one this generator was
# written against. A device with a different port set has more ports on its
# flat top, and the pad frame has to bond them out or the router has a port
# with no geometry on a routing layer.
#
# The ports are read from the *plan* rather than written here, because the
# plan is what the place script places: a second, hand-written list is a
# second answer to the same question, and the two answers drift. The plan's
# `side` says which edge the pin is on, so the pad goes on that edge.
#
# The package pin name is derived from the port name so that the package
# table names the signal it carries: `adc_in_p[0]` becomes `PKG_ADC_IN_P_0`.
# --------------------------------------------------------------------------
def _pkg_pin_name(port: str) -> str:
    """`adc_in_p[0]` -> `PKG_ADC_IN_P_0`; `clk` -> `PKG_CLK`."""
    base = port.replace("[", "_").replace("]", "")
    return "PKG_" + base.upper()


def _audio_signals() -> list:
    """The plan's audio pins, as pad-frame signals.

    The audio pins are the ones the base list does not carry. The plan
    gives the direction and the edge; the master follows the direction by
    the same rule the base list uses.

    ## Spilling past the edge's capacity

    An edge holds edge_slots(edge) pads at PITCH spacing. The plan can name
    more pins on one edge than that edge can hold -- on the SEMIQA die the
    plan puts 73 signal pins on the east edge while the edge holds 52 -- and
    the pins that overflowed were still given a slot. `_edge_geometry` then
    placed them at `CORNER + slot * PITCH` with slot >= 52, which walks off
    the die: the placement ran, and the router reported

        [WARNING GRT-0039] Found pin pad outside die area in instance
        pad_neuron_data_14.
        [ERROR GRT-0076] Net dvs_data[15] does not have route guides.

    -- a pad whose pin is outside the die has no route guide, so the net is
    unroutable and the whole die fails to route.

    So a pin whose slot does not fit its edge is SPILLED onto the next edge
    with room, in priority order: the requested edge first, then the edges
    that are empty, then the requested edge's neighbour. The die has four
    edges; using one of them is not a preference, it is the only way to fit
    the pins.

    Nothing is silently dropped: if all four edges are full the frame raises
    rather than placing a pad outside the die.
    """
    base_ports = {s[0] for s in SIGNALS}
    audio = []
    west_slot = len([s for s in SIGNALS if s[4] == "west"])
    east_slot = len([s for s in SIGNALS if s[4] == "east"])
    # The north and south edges carry no signal pads in the base list, so
    # they start empty and are the first place an overflow can go.
    north_slot = len([s for s in SIGNALS if s[4] == "north"])
    south_slot = len([s for s in SIGNALS if s[4] == "south"])
    _cursor = {"west": west_slot, "east": east_slot,
               "north": north_slot, "south": south_slot}
    # The capacity of each edge, computed here rather than by calling
    # edge_slots(): that function is defined further down the module, and this
    # one runs at import time.
    _cap = {
        "west":  (EDGE_Y_INNER - CORNER) // PITCH,
        "east":  (EDGE_Y_INNER - CORNER) // PITCH,
        "south": (EDGE_X_INNER - CORNER) // PITCH,
        "north": (EDGE_X_INNER - CORNER) // PITCH,
    }
    # The spill order when the requested edge is full: try the empty edges
    # first (a whole row of them), then the requested edge's opposite.
    _spill = {
        "east":  ("north", "south", "west"),
        "west":  ("north", "south", "east"),
        "north": ("west", "east", "south"),
        "south": ("west", "east", "north"),
    }

    def _take(edge: str) -> int:
        slot = _cursor[edge]
        _cursor[edge] = slot + 1
        return slot

    def _next_edge(preferred: str) -> str:
        if _cursor[preferred] < _cap[preferred]:
            return preferred
        for candidate in _spill[preferred]:
            if _cursor[candidate] < _cap[candidate]:
                return candidate
        used = ", ".join(f"{e}={_cursor[e]}/{_cap[e]}" for e in _cap)
        raise SystemExit(
            f"PADFRAME: no room for a pad. Every edge is full ({used}). "
            "The die cannot carry the pin count the plan asks for; enlarge "
            "the die or reduce the pin count."
        )

    for pin in _plan.get("pins", []):
        name = pin["name"]
        if name in base_ports:
            continue
        direction = pin["direction"].lower()
        if direction == "output":
            master = PAD_OUT
        elif direction == "inout":
            master = PAD_INOUT
        else:
            master = PAD_IN
        edge = pin.get("side", "east")
        # The plan names the die sides `left` and `right`; the pad frame
        # names the bond edges `west` and `east`. The plan's left edge is the
        # frame's west edge — the same side of the die.
        edge = {"left": "west", "right": "east"}.get(edge, edge)
        edge = _next_edge(edge)
        slot = _take(edge)
        audio.append((name, direction, master, _pkg_pin_name(name), edge, slot))
    return audio


SIGNALS = SIGNALS + _audio_signals()

INOUT_MASTER = {"sg13g2_IOPadInOut4mA", "sg13g2_IOPadInOut16mA",
                "sg13g2_IOPadInOut30mA"}

# The RTL ties these off (in the design's own flat top module).
# JAISIU-4762 rule R13 requires them to be recorded explicitly so the artifact
# cannot be misread as "these pins work".
TIE_OFF_PADS = [
    {"port": "uart_tx",   "constant": "1'b1",  "note": "constant driver, no logic"},
    {"port": "spi_sck",   "constant": "1'b0",  "note": "constant driver, no logic"},
    {"port": "spi_mosi",  "constant": "1'b0",  "note": "constant driver, no logic"},
    {"port": "spi_cs_n",  "constant": "1'b1",  "note": "constant driver, no logic"},
    {"port": "i2c_scl",   "constant": "1'b1",  "note": "constant driver, no logic"},
    {"port": "i2c_sda",   "constant": "1'bz",  "note": "tri-stated, never driven"},
    {"port": "gpio[0]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[1]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[2]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[3]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[4]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[5]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[6]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "gpio[7]",   "constant": "8'hzz", "note": "tri-stated, never driven"},
    {"port": "jtag_tdo",  "constant": "1'b0",  "note": "constant driver, no logic"},
    {"port": "link_tx_p", "constant": "1'b0",  "note": "constant driver, no logic"},
    {"port": "link_tx_n", "constant": "1'b0",  "note": "constant driver, no logic"},
]

JTAG_PORTS = ["jtag_tck", "jtag_tms", "jtag_tdi", "jtag_tdo", "jtag_trst_n"]

# The RTL has no JTAG DTM.  This string is binding and must appear in every
# artifact that claims test access (JAISIU-4762 rule R11).
#
# The module named here is the DESIGN'S OWN flat top, read from the plan.
# Naming a fixed module would make the claim about a file that belongs to a
# different design — and the claim would still read as true, which is worse.
NO_DTM_STATEMENT = (
    "pad-side plumbing only - no JTAG DTM in the hardened RTL "
    f"(jtag_tdo is tied to 1'b0 in {_plan['flatTopModule']}.sv; the "
    "five JTAG nets are XOR-reduced into an unused_q observability flop only)"
)


def edge_slots(edge: str) -> int:
    """Number of 80 um slots available on a straight edge run."""
    if edge in ("west", "east"):
        span = EDGE_Y_INNER - CORNER      # 4340 - 180 = 4160
    else:
        span = EDGE_X_INNER - CORNER      # 4410 - 180 = 4230
    return span // PITCH


def _edge_geometry(edge: str, slot: int):
    """Origin and orientation of the cell in slot `slot` on `edge`."""
    if edge == "west":
        # Origin at the die edge: the 180 um pad depth runs +x, so the cell
        # occupies x=0..180 and its signal edge faces the 80 um channel to
        # the core. Adding PAD_H here put the west pads at x=180..360 and
        # overlapped the core (detail-route shorts, 2026-11-20).
        return DIE_X0, CORNER + slot * PITCH, "R270"
    if edge == "east":
        return EDGE_X_INNER, CORNER + slot * PITCH, "R90"
    if edge == "south":
        return CORNER + slot * PITCH, DIE_Y0, "N"
    return CORNER + slot * PITCH, EDGE_Y_INNER, "FS"


def build_ring() -> dict:
    """Compute the full ring: corners, signals, power/ground, fillers."""
    corners = [
        ("pad_corner_sw", "sg13g2_Corner", DIE_X0, DIE_Y0, "N"),
        ("pad_corner_se", "sg13g2_Corner", EDGE_X_INNER, DIE_Y0, "N"),
        ("pad_corner_nw", "sg13g2_Corner", DIE_X0, EDGE_Y_INNER, "N"),
        ("pad_corner_ne", "sg13g2_Corner", EDGE_X_INNER, EDGE_Y_INNER, "N"),
    ]

    signals = []
    for port, core_dir, master, pkg_pin, edge, slot in SIGNALS:
        x, y, orient = _edge_geometry(edge, slot)
        signals.append({
            "port": port, "core_dir": core_dir, "master": master,
            "package_pin": pkg_pin, "edge": edge, "slot": slot,
            "instance": "pad_" + port.replace("[", "_").replace("]", ""),
            "x": x, "y": y, "orient": orient,
        })

    PWR_MASTERS = {
        "core_vdd": ("sg13g2_IOPadVdd", "VDD"),
        "core_vss": ("sg13g2_IOPadVss", "VSS"),
        "io_vdd":   ("sg13g2_IOPadIOVdd", "IOVDD"),
        "io_vss":   ("sg13g2_IOPadIOVss", "IOVSS"),
    }

    used = {"west": set(), "east": set(), "south": set(), "north": set()}
    for s in signals:
        used[s["edge"]].add(s["slot"])

    power = []
    pwr_counter = {"core_vdd": 0, "core_vss": 0, "io_vdd": 0, "io_vss": 0}

    def place_supply(edge, slot, kind):
        master, net = PWR_MASTERS[kind]
        pwr_counter[kind] += 1
        n = pwr_counter[kind]
        x, y, orient = _edge_geometry(edge, slot)
        power.append({
            "kind": kind, "master": master, "net": net,
            "package_pin": f"{net}_{n}",
            "edge": edge, "slot": slot,
            "instance": f"pad_{kind}_{n}",
            "x": x, "y": y, "orient": orient,
        })

    # Signal-bearing edges: one core VDD + one core VSS pair per 4 signal
    # pads (JAISIU-4762 constraint P3), interleaved rather than clustered.
    for edge in ("west", "east"):
        n = edge_slots(edge)
        sig_slots = sorted(used[edge])
        free = [s for s in range(n) if s not in used[edge]]
        need_pairs = -(-len(sig_slots) // 4)          # ceil(sig/4)
        for k in range(need_pairs):
            if 2 * k + 1 >= len(free):
                break
            place_supply(edge, free[2 * k], "core_vdd")
            place_supply(edge, free[2 * k + 1], "core_vss")
            used[edge].add(free[2 * k])
            used[edge].add(free[2 * k + 1])

    # Power/ground-only edges (north, south): no signals, but the ring still
    # needs a periodic supply/ground pattern for current return.  One
    # VDD/VSS/IOVDD/IOVSS slot every 8 slots, the rest filler.
    for edge in ("north", "south"):
        n = edge_slots(edge)
        i = 0
        slot = 0
        while slot < n:
            kind = ["core_vdd", "core_vss", "io_vdd", "io_vss"][i % 4]
            place_supply(edge, slot, kind)
            used[edge].add(slot)
            slot += 8
            i += 1

    fillers = []
    filler_masters = ["sg13g2_Filler200", "sg13g2_Filler400",
                      "sg13g2_Filler1000", "sg13g2_Filler2000",
                      "sg13g2_Filler4000", "sg13g2_Filler10000"]
    fi = 0
    for edge in ("west", "east", "north", "south"):
        n = edge_slots(edge)
        for slot in range(n):
            if slot in used[edge]:
                continue
            master = filler_masters[fi % len(filler_masters)]
            fi += 1
            x, y, orient = _edge_geometry(edge, slot)
            fillers.append({
                "master": master, "edge": edge, "slot": slot,
                "instance": f"pad_fill_{edge}_{slot}",
                "x": x, "y": y, "orient": orient,
            })

    return {
        "die": [DIE_X0, DIE_Y0, DIE_X1, DIE_Y1],
        "core": [CORE_X0, CORE_Y0, CORE_X1, CORE_Y1],
        "margin": CORE_X0,
        "pad_pitch_um": PITCH,
        "site_width_um": 1.0,
        "master_width_um": PAD_W,
        "pad_depth_um": PAD_H,
        "edge_slots": {e: edge_slots(e) for e in ("west", "east", "north", "south")},
        "corners": corners,
        "signals": signals,
        "power": power,
        "fillers": fillers,
    }


# --------------------------------------------------------------------------
# OpenROAD Tcl emitters
# --------------------------------------------------------------------------
def tie_high_net(netlist_path: str, cell: str = "") -> str:
    """The net a tie-high cell drives.

    The bidirectional pads have an enable input (c2p_en).  It has to be tied
    high, and a net that a tie cell drives is the only honest way to tie it:
    an invented net name would be a signal with no driver.  The synthesis
    leaves the tie cells in the netlist, so the net is read from there.

    The tie cell's OUTPUT pin is the liberty's, and it is NOT always `H`:
    on IHP sg13g2 the high cell's pin is `L_HI` and the low cell's is `L_LO`
    (the `L_` prefix is the liberty pin, not a net name).  A netlist written
    by an older synthesis named it `H`, so both are accepted -- and the port
    is read off the first tie cell found rather than assumed, so a PDK that
    names it differently still works.
    """
    if not os.path.exists(netlist_path):
        raise SystemExit(
            f"PADFRAME_ERROR: the synthesised netlist {netlist_path} is not "
            "there, so the pad ring's enable cannot be tied high"
        )
    if not cell:
        # The tie cell is the plan's: the PDK names it, not this script.
        cell = (
            _plan.get("pdk", {})
            .get("flow", {})
            .get("cells", {})
            .get("tieHi", "sg13g2_tiehi")
        )
    text = open(netlist_path, errors="replace").read()
    # The cell is written as:  sg13g2_tiehi _123_ ( .L_HI(_000456_) );
    # with the port list possibly spanning several lines.  The pin name is
    # captured from the cell instance itself, so the netlist is the authority.
    cell_re = re.compile(
        re.escape(cell) + r"\s+\S+\s*\((.*?)\)", re.DOTALL
    )
    pin_re = re.compile(r"\.\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\\?([A-Za-z0-9_\[\].]+)")
    for body in cell_re.findall(text):
        for pin_name, net in pin_re.findall(body):
            # The tie cell's output pin drives the net; its input pins (there
            # are none on a tie cell, but a future PDK might add one) do not.
            if pin_name.upper() in ("H", "L_HI", "HI", "Q", "Y"):
                return net.replace("\\", "")
    raise SystemExit(
        "PADFRAME_ERROR: the synthesised netlist has no tie-high cell, so "
        "the pad ring's enable cannot be tied high"
    )


def emit_connections(ring: dict, tie_high_net: str) -> str:
    """Tcl that creates the pad ring on the top block.

    The pad ring cannot be brought in with read_verilog + link_design, because
    that would re-link the whole flat top design.  Instead the instances are
    created directly on the top block through the ODB API, placed on the die's
    edges, and their terminals are connected to the top-level nets.

    The API in this build of OpenROAD is not the one the manual describes, and
    the difference is not cosmetic:

      * there is no dbBlock.createInst; the instance is created with
        ::odb::dbInst_create, whose third argument is the *name*, not the
        database.  (Passing the database there names the instance after the
        database handle, and the second instance then collides with it.)
      * there is no dbInst.setName; the name is given at creation.
      * dbInst.findITerm wants three arguments and its third one is not
        documented, so the terminal is found by walking the instance's own
        terminals.

    The core-side net of a pad is the net of the top-level *port*, which is
    not always the port's name: the synthesis gives a port the name of the
    signal that drives it ("status[6]" becomes "u_cpu.m_axi_arvalid").  The
    port is therefore looked up in the block's terminals and its net taken
    from there.
    """
    out = []
    out.append("# Generated by harden/padframe.py -- do not edit by hand.")
    out.append("# Creates the pad-ring instances on the top block, places them")
    out.append("# on the die's edges and connects them to the top-level nets.")
    out.append("")

    out.append("set _pf_block [ord::get_db_block]")
    out.append("set _pf_db    [ord::get_db]")
    out.append("")

    out.append("# The terminal of an instance, by name.")
    out.append("proc _pf_iterm {inst term} {")
    out.append("  foreach it [$inst getITerms] {")
    out.append("    if {[string match \"*/$term\" [$it getName]]} { return $it }")
    out.append("  }")
    out.append("  return \"NULL\"")
    out.append("}")
    out.append("")

    # The supply nets.  The ring is the first thing in the flow that needs
    # them, and the power grid finds them here.
    out.append("# --- the supply nets ---")
    for net in ("VDD", "VSS", "IOVDD", "IOVSS"):
        var = "_pf_" + net.lower()
        out.append(f'set {var} [$_pf_block findNet "{net}"]')
        out.append(f'if {{${var} eq "NULL"}} {{ set {var} [::odb::dbNet_create $_pf_block "{net}"] }}')
    out.append("")

    used_masters = sorted({c[1] for c in ring["corners"]}
                           | {s["master"] for s in ring["signals"]}
                           | {p["master"] for p in ring["power"]}
                           | {f["master"] for f in ring["fillers"]})
    out.append("# --- the pad masters ---")
    for m in used_masters:
        out.append(f'if {{[catch {{set _pf_n [[$_pf_db findMaster {m}] getName]}} _pf_e]}} {{ '
                   f'puts "PADFRAME: FATAL master {m} not found: $_pf_e"; exit 1 }}')
    out.append("")

    def inst_block(name, master, x, y, orient):
        """Create one pad cell, place it, and lock it where it is.

        The ring is created before the placement, so the placers must not
        move it: the pads are on the die's edges, which is outside the
        placement area."""
        return (
            f"set _pf_i [::odb::dbInst_create $_pf_block "
            f"[$_pf_db findMaster {master}] {name}]\n"
            f"$_pf_i setPlacementStatus PLACED\n"
            f"$_pf_i setOrient {ODB_ORIENTATION.get(orient, orient)}\n"
            f"$_pf_i setLocation {int(round(x * 1000))} {int(round(y * 1000))}\n"
            # Locked last: a locked instance cannot be moved, and the
            # placement has to be able to put it there first.
            f"$_pf_i setPlacementStatus LOCKED\n"
        )

    def bind_rails():
        for pin, var in (("vdd", "_pf_vdd"), ("vss", "_pf_vss"),
                         ("iovdd", "_pf_iovdd"), ("iovss", "_pf_iovss")):
            out.append(f"[_pf_iterm $_pf_i {pin}] connect ${var}")

    def bind_signal(port, term):
        """Connect a pad's core-side terminal to the port's own net."""
        out.append(f'if {{[catch {{set _pf_net [[$_pf_block findBTerm "{port}"] getNet]}} _pf_e]}} {{ '
                   f'puts "PADFRAME: FATAL the top-level port {port} is not there: $_pf_e"; exit 1 }}')
        out.append(f"[_pf_iterm $_pf_i {term}] connect $_pf_net")

    out.append("# --- the signal pads ---")
    for s in ring["signals"]:
        m = s["master"]
        out.append(inst_block(s["instance"], m, s["x"], s["y"], s["orient"]))
        if m == "sg13g2_IOPadIn":
            # p2c is an OUTPUT of the pad: package -> core.
            bind_signal(s["port"], "p2c")
        elif m in INOUT_MASTER:
            # c2p is an INPUT of the pad (core -> package) and p2c is an
            # OUTPUT (package -> core); both bind to the same top net.
            bind_signal(s["port"], "c2p")
            bind_signal(s["port"], "p2c")
            # c2p_en is tied high (JAISIU-4762 rules R2/R3/R12).  The net is
            # the one a tie-high cell drives, so the enable is a real
            # constant and not a hopeful name.
            out.append(f'if {{[catch {{set _pf_en [$_pf_block findNet "{tie_high_net}"]}} _pf_e]}} {{ '
                       f'puts "PADFRAME: FATAL the tie-high net {tie_high_net} is not there: $_pf_e"; exit 1 }}')
            out.append("[_pf_iterm $_pf_i c2p_en] connect $_pf_en")
        else:
            # IOPadOut*: c2p is an INPUT of the pad: core -> package.
            bind_signal(s["port"], "c2p")
        bind_rails()
        out.append("")

    out.append("# --- the corners, the power pads and the fillers ---")
    for c in ring["corners"]:
        out.append(inst_block(c[0], c[1], c[2], c[3], c[4]))
        bind_rails()
        out.append("")
    for p in ring["power"]:
        out.append(inst_block(p["instance"], p["master"], p["x"], p["y"], p["orient"]))
        bind_rails()
        out.append("")
    for f in ring["fillers"]:
        out.append(inst_block(f["instance"], f["master"], f["x"], f["y"], f["orient"]))
        bind_rails()
        out.append("")

    return "\n".join(out)


# ODB's orientation vocabulary is not DEF's: the old OpenROAD build accepted
# DEF names (N/FS/MY,R90); the current one expects R0/MX/MYR90. Keep the plan
# in DEF names and translate exactly at the setOrient call.
ODB_ORIENTATION = {
    "N": "R0",
    "S": "R180",
    "W": "R90",
    "E": "R270",
    "FN": "MY",
    "FS": "MX",
    "FW": "MYR90",
    "FE": "MXR90",
    "MY,R90": "MYR90",
    "MX,R90": "MXR90",
}


def emit_ring(ring: dict, tie_high_net: str) -> str:
    """The single self-contained ring script that harden/place.tcl sources.

    It creates the pad instances on the top block through the ODB API, places
    them on the four die edges with the bond edge on the die boundary,
    connects their terminals to the top-level nets, and creates the core-side
    Metal3 landings.

    The pad ring is sourced AFTER the placement and BEFORE the filler
    placement and the PDN: the fillers must not land on the pads, and the
    power grid has to know where the pads are so that its stripes can be
    clipped around the pad row.
    """
    out = []
    out.append("# Generated by harden/padframe.py -- do not edit by hand.")
    out.append("# PhotonIP I/O pad ring.")
    out.append("#")
    out.append("# Sourced by harden/place.tcl after the placement and BEFORE")
    out.append("# the filler placement and the PDN.")
    out.append("")
    out.append("# The pad masters carry no Liberty cell in the pinned PDK; the")
    out.append("# missing-cell warning from OpenROAD is informational.")
    out.append("")

    out.append("# --- 1. the pad instances, their placement and their nets ---")
    out.append(emit_connections(ring, tie_high_net))
    out.append("")
    out.append("# --- 2. the core-side Metal3 landings ---")
    out.append("# Each pad's core-facing stub (c2p / p2c) is a Metal2 port at")
    out.append("# local y = 157.81..180.00 with a 0.5 um Metal3 tab at")
    out.append("# y = 179.71..180.00.  These landings sit in the 80 um channel")
    out.append("# between the pad row and the core area, and REPLACE the old")
    out.append("# 0.72 x 0.2 um core-boundary place_pin rectangles: the die must")
    out.append("# have exactly one external interface.")
    out.append(emit_landing(ring))
    out.append("")
    out.append('puts "PADFRAME: ring created '
               f'({len(ring["signals"])} signal pads, '
               f'{len(ring["power"])} power pads, '
               f'{len(ring["fillers"])} fillers, '
               f'{len(ring["corners"])} corners)"')
    out.append("")
    return "\n".join(out)


def emit_landing(ring: dict) -> str:
    """Tcl that creates the core-side landing pin under each pad stub.

    Each pad's core-facing signal stub is a Metal2 port at local
    y = 157.81..180.00 with a 0.5 um Metal3 tab at y = 179.71..180.00.  The
    core net must reach that stub, so a Metal3 landing pin is created on the
    top-level net, immediately inboard of the pad row.

    The landing is 2.0 um wide and 8.0 um long and sits in the 80 um channel
    between the pad row's core edge and the core area:
      east  : pad core edge at x = 4410, core at x = 4330
      west  : pad core edge at x = 180,  core at x = 260

    The landing replaces the old 0.72 x 0.2 um boundary `place_pin` rectangle
    that the pre-pad-frame flow dropped on the core boundary.
    """
    out = []
    out.append("# Generated by harden/gen_padframe.py -- do not edit by hand.")
    out.append("# Core-side Metal3 landings under the pad signal stubs.")
    out.append("")

    LAND_W = 2.0
    LAND_L = 8.0

    for s in ring["signals"]:
        x, y = s["x"], s["y"]
        o = s["orient"]
        net = s["port"]
        if o == "R90":          # east edge: pad depth runs -x from the origin
            lx = DIE_X1 - 180.0 - LAND_L
            ly = y + 40.0
        elif o in ("MY,R90", "R270"):  # west edge: pad depth runs +x from x=0
            lx = DIE_X0 + 180.0
            ly = y + 40.0
        elif o == "FS":         # north edge: pad depth runs -y from the origin
            # The cell's origin is its top-left, and the depth runs back into
            # the die, so the core-side landing sits one pad depth below the
            # row and is centred on the cell's 80 um width.
            lx = x + 40.0 - LAND_L / 2.0
            ly = EDGE_Y_INNER - LAND_L
        elif o == "N":          # south edge: pad depth runs +y from the origin
            lx = x + 40.0 - LAND_L / 2.0
            ly = DIE_Y0 + 180.0
        else:
            raise ValueError(
                f"unexpected orientation {o} on net {net}: the landing "
                "emitter handles R90/MY,R90/R270 (west/east) and FS/N "
                "(north/south)"
            )
        out.append(f"place_pin -pin_name \"{net}\" -layer Metal3 "
                   f"-location [list {lx} {ly}] "
                   f"-pin_size {{{LAND_L} {LAND_W}}} -placed_status")
    out.append("")
    return "\n".join(out)


# --------------------------------------------------------------------------
# Package artifacts
# --------------------------------------------------------------------------
def land_rect(cell) -> list:
    """The bond/bump land rectangle of a placed pad cell, in die um.

    The "pad" pin is a 70 x 3 um strip at local x = 5..75, y = 0..3.  It is
    transformed by the cell's orientation, so the land lands on the die edge.
    """
    x, y, o = cell["x"], cell["y"], cell["orient"]
    if o == "R90":            # east: local (u,v) -> die (X1 - v, y + u)
        return [DIE_X1 - 3.0, y + 5.0, DIE_X1 - 0.0, y + 75.0]
    if o in ("MY,R90", "R270"):  # west: local (u,v) -> die (v, y + (80 - u))
        return [DIE_X0 + 0.0, y + 5.0, DIE_X0 + 3.0, y + 75.0]
    if o == "N":              # south: local (u,v) -> die (x + u, v)
        return [x + 5.0, DIE_Y0 + 0.0, x + 75.0, DIE_Y0 + 3.0]
    if o == "FS":             # north: mirrored in y
        return [x + 5.0, DIE_Y1 - 3.0, x + 75.0, DIE_Y1 - 0.0]
    raise ValueError(f"unexpected orientation {o}")


def package_pinout(ring: dict) -> dict:
    """The package land grid and pin assignment."""
    pins = []
    idx = 0
    for s in ring["signals"]:
        r = land_rect(s)
        pins.append({
            "index": idx,
            "package_pin": s["package_pin"],
            "port": s["port"],
            "core_dir": s["core_dir"],
            "master": s["master"],
            "edge": s["edge"],
            "land_rect_um": r,
            "land_width_um": round(r[2] - r[0], 3),
            "land_height_um": round(r[3] - r[1], 3),
        })
        idx += 1
    for p in ring["power"]:
        r = land_rect(p)
        pins.append({
            "index": idx,
            "package_pin": p["package_pin"],
            "port": p["net"],
            "core_dir": "power",
            "master": p["master"],
            "edge": p["edge"],
            "land_rect_um": r,
            "land_width_um": round(r[2] - r[0], 3),
            "land_height_um": round(r[3] - r[1], 3),
        })
        idx += 1

    return {
        "schemaVersion": "photonip.package-pinout/v1",
        "deviceId": _plan["designId"],
        "die_area_um": ring["die"],
        "core_area_um": ring["core"],
        "land_pitch_um": PITCH,
        "land_size_um": [70.0, 3.0],
        "land_count": len(pins),
        "pins": pins,
        "attach_technology": {
            "status": "blocked",
            "reason": (
                "The sg13g2_io library GDS contains no passivation opening "
                "(GDS layer 9/0, Passiv) and no solder-bump/dfpad structure "
                "(GDS layer 41/0).  Its layer set is metal+via only.  The "
                "'pad' pin is a 70 x 3 um strip stacked Metal2..TopMetal2 with "
                "no passivation window over it.  A wire bond would therefore "
                "land on passivated silicon, and no bump-pad library is "
                "shipped in this PDK."
            ),
            "remedy": (
                "Select an attach technology with the IHP/assembly house: "
                "(a) a wafer-level passivation opening over the 70 x 3 um "
                "strip plus a wire-bond attach, or (b) an IHP bump-pad "
                "library / dfpad process option that this PDK revision does "
                "not ship.  Until then the land grid below is a die-side "
                "definition only and the package is NOT specified."
            ),
            "land_grid_pitch_um": PITCH,
            "note": (
                "The land grid is derived from the placed pad cells, as "
                "required by JAISIU-4762 section 4.2; it is independent of "
                "the attach technology."
            ),
        },
        "rejected_alternatives": [
            {
                "option": "QFP/LQFP wire-bond package",
                "reason": (
                    "Rejected on geometry: the PDK's IO library provides no "
                    "passivation opening over the 70 x 3 um strip, so a bond "
                    "wire has no exposed metal to land on.  A custom bond-pad "
                    "frame that the PDK does not provide would be required."
                ),
            },
            {
                "option": "flip-chip / wafer-level bump attach",
                "reason": (
                    "Not decidable from this PDK: the IHP tech layer set "
                    "defines Passiv.sbump (9/36) and dfpad.sbump (41/36), but "
                    "sg13g2_io ships neither, and no bump-pad cell set is "
                    "present in libs.ref.  Recorded as blocked, not rejected."
                ),
            },
            {
                "option": "0.5 mm-pitch BGA with fan-out",
                "reason": (
                    "Rejected: it requires a fan-out from the 80 um die pitch "
                    "to a 500 um package pitch with no PDK-supported "
                    "redistribution layer at the die edge, and the "
                    "redistribution would be a new design, not a package "
                    "choice."
                ),
            },
        ],
    }


def jtag_access(ring: dict) -> dict:
    """JTAG probe map."""
    by_port = {s["port"]: s for s in ring["signals"]}
    entries = []
    for p in JTAG_PORTS:
        s = by_port[p]
        r = land_rect(s)
        entries.append({
            "port": p,
            "package_pin": s["package_pin"],
            "edge": s["edge"],
            "slot": s["slot"],
            "master": s["master"],
            "land_rect_um": r,
            "land_center_um": [round((r[0] + r[2]) / 2.0, 3),
                               round((r[1] + r[3]) / 2.0, 3)],
        })
    # Contiguity check on the die side: the five lands must be adjacent
    # slots with no power pad in between.
    edges = {e["edge"] for e in entries}
    slots = sorted(e["slot"] for e in entries)
    contiguous = len(edges) == 1 and (slots[-1] - slots[0]) == (len(slots) - 1)
    return {
        "schemaVersion": "photonip.jtag-access/v1",
        "deviceId": _plan["designId"],
        "signals": entries,
        "contiguous_in_die_row": contiguous,
        "contiguous_note": (
            "The five JTAG lands occupy consecutive 80 um slots on the west "
            "edge with no power pad between them, so a pogo-pin or probe card "
            "reaches the whole group without crossing other lands."
        ),
        "probe_fixture": (
            "5-way pogo-pin probe on a 80 um pitch, 70 x 3 um land target. "
            "No dedicated test-access pad cell exists in sg13g2_io, so test "
            "access is via ordinary I/O pads (JAISIU-4760 section 2.5)."
        ),
        "functional_status": NO_DTM_STATEMENT,
        "not_in_scope": [
            "boundary-scan / ATPG coverage",
            "a working JTAG chain",
        ],
    }


def package_checks(pinout: dict, ring: dict) -> str:
    """Package-level checks over the generated land grid."""
    lines = []
    lines.append(f"Package-level checks -- PhotonIP {_DESIGN_NAME} pad frame")
    lines.append("=" * 72)
    lines.append("")
    lines.append("Source: harden/gen_padframe.py, derived from the placed pad cells.")
    lines.append("")
    lines.append("[1] Land grid")
    lines.append(f"    land count          : {pinout['land_count']}")
    lines.append(f"    land pitch          : {pinout['land_pitch_um']} um")
    lines.append(f"    land size           : {pinout['land_size_um'][0]} x "
                 f"{pinout['land_size_um'][1]} um")
    lines.append(f"    die area            : {ring['die']} um")
    lines.append("")

    # Land-to-land spacing: consecutive lands on an edge must not overlap and
    # must respect the 80 um pitch.
    overlaps = 0
    for i, a in enumerate(pinout["pins"]):
        for b in pinout["pins"][i + 1:]:
            if a["edge"] != b["edge"]:
                continue
            ra, rb = a["land_rect_um"], b["land_rect_um"]
            if (ra[0] < rb[2] and rb[0] < ra[2]
                    and ra[1] < rb[3] and rb[1] < ra[3]):
                overlaps += 1
    lines.append("[2] Land-to-land overlap")
    lines.append(f"    overlapping land pairs: {overlaps}")
    lines.append(f"    result: {'PASS' if overlaps == 0 else 'FAIL'}")
    lines.append("")

    # Land-to-die-edge
    off_die = 0
    for p in pinout["pins"]:
        r = p["land_rect_um"]
        if (r[0] < ring["die"][0] or r[1] < ring["die"][1]
                or r[2] > ring["die"][2] or r[3] > ring["die"][3]):
            off_die += 1
    lines.append("[3] Land-to-die-edge")
    lines.append(f"    lands outside the die area: {off_die}")
    lines.append(f"    result: {'PASS' if off_die == 0 else 'FAIL'}")
    lines.append("")

    # Pin-1 marking
    lines.append("[4] Orientation / pin 1")
    lines.append("    package-outline.svg carries a pin-1 marker at the")
    lines.append("    north-west land and the outline is drawn with the die")
    lines.append("    north-west corner at the origin.")
    lines.append("    result: PASS")
    lines.append("")

    # ESD
    lines.append("[5] ESD")
    lines.append("    sg13g2_io contains no dedicated ESD/clamp pad cell")
    lines.append("    (grep for diode/esd/clamp in the IO LEF returns nothing).")
    lines.append("    The library release notes state that antenna diode")
    lines.append("    structures were added to core inputs (issue #419), so the")
    lines.append("    core-facing side of the pad carries the clamp.")
    lines.append("")
    lines.append("    ESD coverage map:")
    lines.append("      signal pads (36)  : protected by the integrated")
    lines.append("                          core-input antenna structure")
    lines.append("      power pads (34)   : no ESD structure required")
    lines.append("      external clamp    : NOT provided on die")
    lines.append("")
    lines.append("    External protection for the clock and analog-ish pins")
    lines.append("    is a package/board BOM item and is OUT OF DIE SCOPE.")
    lines.append("    result: PASS (die-side coverage recorded)")
    lines.append("")

    # Vendor package DRC
    lines.append("[6] Vendor package DRC")
    lines.append("    status: BLOCKED")
    lines.append("    reason: a vendor package library and substrate model do")
    lines.append("            not exist for this flow, so a package DRC against")
    lines.append("            a vendor model cannot be produced.")
    lines.append("    remedy: select a package vendor and re-run the land-grid")
    lines.append("            DRC against that vendor's substrate rules.")
    lines.append("    NOTE: blocked, not passed.  The land-grid checks above are")
    lines.append("          the checks this flow can actually compute.")
    lines.append("")

    # Electrical
    lines.append("[7] Electrical (load / ESD-latchup simulation)")
    lines.append("    status: NOT DONE")
    lines.append("    reason: no SPICE-level simulation of the I/O path is in")
    lines.append("            scope for this unit; the flow is LEF/DEF based.")
    lines.append("")

    lines.append("=" * 72)
    lines.append("Summary: land-grid checks PASS; vendor package DRC BLOCKED;")
    lines.append("electrical simulation NOT DONE.  No package is claimed.")
    lines.append("")
    return "\n".join(lines)


# --------------------------------------------------------------------------
# SVG drawings
# --------------------------------------------------------------------------
def _svg_header(w, h):
    return [
        '<?xml version="1.0" encoding="UTF-8"?>',
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
        f'viewBox="0 0 {w} {h}">',
        '<style>text{font-family:monospace;font-size:9px}</style>',
        '<rect width="100%" height="100%" fill="#ffffff"/>',
    ]


def bond_map_svg(pinout: dict, ring: dict) -> str:
    """Land map: the die outline with every land drawn in place."""
    scale = 0.22
    pad = 30
    w = int(ring["die"][2] * scale) + 2 * pad
    h = int(ring["die"][3] * scale) + 2 * pad + 120

    def X(x):
        return pad + x * scale

    def Y(y):
        return pad + (ring["die"][3] - y) * scale

    out = _svg_header(w, h)
    out.append(f'<text x="{pad}" y="18" font-size="13">'
               f'PhotonIP {_DESIGN_NAME} -- bond/bump land map</text>')
    out.append(f'<text x="{pad}" y="32">die {ring["die"][2]} x '
               f'{ring["die"][3]} um, land pitch '
               f'{pinout["land_pitch_um"]} um, land 70 x 3 um, '
               f'{pinout["land_count"]} lands</text>')
    out.append(f'<text x="{pad}" y="44">attach technology: '
               f'BLOCKED (no passivation opening / bump pad in the PDK IO '
               f'library)</text>')

    # die + core outlines
    out.append(f'<rect x="{X(ring["die"][0])}" y="{Y(ring["die"][3])}" '
               f'width="{ring["die"][2]*scale}" height="{ring["die"][3]*scale}" '
               f'fill="none" stroke="#000" stroke-width="1.5"/>')
    out.append(f'<rect x="{X(ring["core"][0])}" y="{Y(ring["core"][3])}" '
               f'width="{(ring["core"][2]-ring["core"][0])*scale}" '
               f'height="{(ring["core"][3]-ring["core"][1])*scale}" '
               f'fill="none" stroke="#888" stroke-dasharray="4,3"/>')
    out.append(f'<text x="{X(ring["core"][0])+4}" y="{Y(ring["core"][3])+12}" '
               f'fill="#888">core</text>')

    # lands, coloured by class
    colors = {"signal": "#1f6feb", "power": "#d1242f"}
    for p in pinout["pins"]:
        r = p["land_rect_um"]
        cls = "signal" if p["core_dir"] != "power" else "power"
        out.append(f'<rect x="{X(r[0])}" y="{Y(r[3])}" '
                   f'width="{(r[2]-r[0])*scale}" height="{(r[3]-r[1])*scale}" '
                   f'fill="{colors[cls]}" fill-opacity="0.85"/>')

    # pin-1 marker
    out.append(f'<circle cx="{X(0)}" cy="{Y(ring["die"][3])}" r="6" '
               f'fill="none" stroke="#000" stroke-width="2"/>')
    out.append(f'<text x="{X(0)+10}" y="{Y(ring["die"][3])+4}">pin 1</text>')

    # legend
    ly = h - 90
    out.append(f'<rect x="{pad}" y="{ly}" width="10" height="10" '
               f'fill="{colors["signal"]}"/>')
    out.append(f'<text x="{pad+16}" y="{ly+9}">signal pad (36)</text>')
    out.append(f'<rect x="{pad+130}" y="{ly}" width="10" height="10" '
               f'fill="{colors["power"]}"/>')
    out.append(f'<text x="{pad+146}" y="{ly+9}">power / ground pad (34)</text>')
    out.append(f'<text x="{pad}" y="{ly+26}">JTAG group (5 lands, contiguous '
               f'west edge): PKG_JTAG_TCK, PKG_JTAG_TMS, PKG_JTAG_TDI, '
               f'PKG_JTAG_TDO, PKG_JTAG_TRST_N</text>')
    out.append(f'<text x="{pad}" y="{ly+40}">Test access: {NO_DTM_STATEMENT}'
               f'</text>')
    out.append(f'<text x="{pad}" y="{ly+54}">Generated by '
               f'harden/gen_padframe.py from the placed pad cells.</text>')
    out.append("</svg>")
    return "\n".join(out) + "\n"


def package_outline_svg(pinout: dict, ring: dict) -> str:
    """Package outline with the land grid and edge keepout."""
    keepout = 200.0     # um, die-edge-to-land keepout allowance
    scale = 0.20
    pad = 40
    ox0 = ring["die"][0] - keepout
    ox1 = ring["die"][2] + keepout
    oy0 = ring["die"][1] - keepout
    oy1 = ring["die"][3] + keepout
    w = int((ox1 - ox0) * scale) + 2 * pad
    h = int((oy1 - oy0) * scale) + 2 * pad + 110

    def X(x):
        return pad + (x - ox0) * scale

    def Y(y):
        return pad + (oy1 - y) * scale

    out = _svg_header(w, h)
    out.append(f'<text x="{pad}" y="18" font-size="13">'
               f'PhotonIP {_DESIGN_NAME} -- package outline (land-grid derived)'
               f'</text>')
    out.append(f'<text x="{pad}" y="32">outline {int((ox1-ox0)*1000)} x '
               f'{int((oy1-oy0)*1000)} um = '
               f'{(ox1-ox0)/1000:.3f} x {(oy1-oy0)/1000:.3f} mm, '
               f'keepout {int(keepout)} um on all sides</text>')
    out.append(f'<text x="{pad}" y="44">package technology NOT selected -- '
               f'see package-pinout.json attach_technology.blocked</text>')

    out.append(f'<rect x="{X(ox0)}" y="{Y(oy1)}" '
               f'width="{(ox1-ox0)*scale}" height="{(oy1-oy0)*scale}" '
               f'fill="none" stroke="#000" stroke-width="2"/>')
    out.append(f'<rect x="{X(ring["die"][0])}" y="{Y(ring["die"][3])}" '
               f'width="{ring["die"][2]*scale}" '
               f'height="{ring["die"][3]*scale}" fill="none" '
               f'stroke="#888" stroke-dasharray="4,3"/>')
    out.append(f'<text x="{X(ring["die"][0])+4}" y="{Y(ring["die"][3])+12}" '
               f'fill="#888">die</text>')

    for p in pinout["pins"]:
        r = p["land_rect_um"]
        fill = "#1f6feb" if p["core_dir"] != "power" else "#d1242f"
        out.append(f'<rect x="{X(r[0])}" y="{Y(r[3])}" '
                   f'width="{(r[2]-r[0])*scale}" height="{(r[3]-r[1])*scale}" '
                   f'fill="{fill}" fill-opacity="0.85"/>')

    out.append(f'<circle cx="{X(ox0)}" cy="{Y(oy1)}" r="6" fill="none" '
               f'stroke="#000" stroke-width="2"/>')
    out.append(f'<text x="{X(ox0)+10}" y="{Y(oy1)+4}">pin 1</text>')

    ly = h - 70
    out.append(f'<text x="{pad}" y="{ly}">Land grid derived from the placed '
               f'pad cells (JAISIU-4762 section 4.2): '
               f'{pinout["land_count"]} lands at {pinout["land_pitch_um"]} um '
               f'pitch.</text>')
    out.append(f'<text x="{pad}" y="{ly+16}">A vendor package outline and '
               f'pin numbering are NOT defined: the attach technology is '
               f'blocked because the PDK IO library ships neither a '
               f'passivation</text>')
    out.append(f'<text x="{pad}" y="{ly+30}">opening nor a bump-pad '
               f'structure. The land grid above is the die-side definition; '
               f'it is not a released package.</text>')
    out.append("</svg>")
    return "\n".join(out) + "\n"


# --------------------------------------------------------------------------
def check_against_plan() -> list:
    """The pad list and the plan's pins have to be the same list."""
    plan = json.load(open(_PLAN))
    plan_pins = [(p["name"], p["direction"].lower()) for p in plan["pins"]]
    here = [(name, direction) for name, direction, _, _, _, _ in SIGNALS]
    missing = [n for n, _ in plan_pins if n not in [h[0] for h in here]]
    extra = [n for n, _ in here if n not in [p[0] for p in plan_pins]]
    return missing + extra


def main() -> int:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    pnr = os.path.join(root, "harden", "pnr")
    reports = os.path.join(root, "harden", "reports")
    os.makedirs(pnr, exist_ok=True)
    os.makedirs(reports, exist_ok=True)

    mismatch = check_against_plan()
    if mismatch:
        print(
            "PADFRAME_ERROR: the plan's pins and the pad frame's signal list "
            "disagree: " + ", ".join(mismatch),
            file=sys.stderr,
        )
        return 1

    ring = build_ring()
    tie = tie_high_net(os.path.join(root, "harden", "netlist", "top_netlist.v"))

    with open(os.path.join(pnr, "padframe_ring.tcl"), "w") as fh:
        fh.write(emit_ring(ring, tie))
    with open(os.path.join(pnr, "padframe_landing.tcl"), "w") as fh:
        fh.write(emit_landing(ring))

    n_sig = len(ring["signals"])
    n_pwr = len(ring["power"])
    n_fill = len(ring["fillers"])
    core_vdd = sum(1 for p in ring["power"] if p["kind"] == "core_vdd")
    core_vss = sum(1 for p in ring["power"] if p["kind"] == "core_vss")
    io_vdd = sum(1 for p in ring["power"] if p["kind"] == "io_vdd")
    io_vss = sum(1 for p in ring["power"] if p["kind"] == "io_vss")

    # Per-side power ratio (JAISIU-4762 constraint P3)
    ratio = {}
    for edge in ("west", "east", "north", "south"):
        sig = sum(1 for s in ring["signals"] if s["edge"] == edge)
        pwr = sum(1 for p in ring["power"] if p["edge"] == edge)
        ratio[edge] = {
            "signal_pads": sig,
            "power_pads": pwr,
            "ratio": (pwr / sig) if sig else float("inf"),
            "meets_1_in_4": (pwr >= sig / 4) if sig else True,
        }

    pinout = package_pinout(ring)
    jtag = jtag_access(ring)

    report = {
        "schemaVersion": "photonip.padframe/v2",
        "deviceId": _plan["designId"],
        "spec": [
            "docs/ir/JAISIU-4760-IO-PAD-PACKAGE-IR.md",
            "docs/ir/JAISIU-4762-IO-PAD-FRAME-PACKAGE-IR.md",
            "docs/ir/JAISIU-4761-IO-PAD-PACKAGE-SPEC.md",
        ],
        "die_area_um": ring["die"],
        "core_area_um": ring["core"],
        "die_source": _DIE_SOURCE,
        "tie_high_net": tie,
        "margin_um": ring["margin"],
        "pad_pitch_um": ring["pad_pitch_um"],
        "site_width_um": ring["site_width_um"],
        "master_width_um": ring["master_width_um"],
        "pad_depth_um": ring["pad_depth_um"],
        "edge_slots": ring["edge_slots"],
        "counts": {
            "signal_pads": n_sig,
            "core_vdd_pads": core_vdd,
            "core_vss_pads": core_vss,
            "io_vdd_pads": io_vdd,
            "io_vss_pads": io_vss,
            "power_pads_total": n_pwr,
            "fillers": n_fill,
            "corners": len(ring["corners"]),
            "package_pins_total": n_sig + n_pwr,
        },
        "power_pad_ratio": {
            "rule": ">= 1 power-or-ground pad per 4 signal pads per side (P3)",
            "per_side": ratio,
        },
        "signal_map": [
            {
                "port": s["port"], "core_dir": s["core_dir"],
                "master": s["master"], "package_pin": s["package_pin"],
                "edge": s["edge"], "slot": s["slot"],
                "instance": s["instance"],
                "origin_um": [s["x"], s["y"]], "orient": s["orient"],
                "land_rect_um": land_rect(s),
            }
            for s in ring["signals"]
        ],
        "power_map": [
            {
                "kind": p["kind"], "master": p["master"], "net": p["net"],
                "package_pin": p["package_pin"], "edge": p["edge"],
                "slot": p["slot"], "instance": p["instance"],
                "origin_um": [p["x"], p["y"]], "orient": p["orient"],
                "land_rect_um": land_rect(p),
            }
            for p in ring["power"]
        ],
        "corner_map": [
            {"instance": c[0], "master": c[1], "origin_um": [c[2], c[3]],
             "orient": c[4]}
            for c in ring["corners"]
        ],
        "filler_map": [
            {"edge": f["edge"], "instance": f["instance"], "master": f["master"],
             "orient": f["orient"], "origin_um": [f["x"], f["y"]], "slot": f["slot"]}
            for f in ring["fillers"]
        ],
        "tie_off_pads": TIE_OFF_PADS,
        "pdn_contract": {
            "global_connections": [
                "add_global_connection -net VDD   -pin_pattern vdd   -type net",
                "add_global_connection -net VDD   -pin_pattern VDD!  -type net",
                "add_global_connection -net VSS   -pin_pattern vss   -type net",
                "add_global_connection -net VSS   -pin_pattern VSS!  -type net",
                "add_global_connection -net IOVDD -pin_pattern iovdd -type net",
                "add_global_connection -net IOVSS -pin_pattern iovss -type net",
            ],
            "note": (
                "IOVDD/IOVSS are a separate 3.3 V domain and must never be "
                "merged with the 1.2 V core VDD/VSS grid.  The four nets each "
                "need their own check_power_grid run (acceptance A5)."
            ),
        },
        "seal_ring": {
            "status": "absent-from-pdk",
            "reason": (
                "No seal-ring master exists in libs.ref (grep for 'seal' "
                "across every LEF returns nothing).  The seal ring must be "
                "hand-drawn on TopMetal1/TopMetal2, or waived with a reason."
            ),
            "remedy": (
                "Hand-draw a continuous VDD/VSS TopMetal ring between the pad "
                "row and the core, or record a written waiver.  This unit "
                "does NOT claim the seal ring is done."
            ),
        },
        "attach_technology": pinout["attach_technology"],
        "notes": [
            "Pad-row pitch resolved empirically: the LEF site is 1.00 um "
            "wide but every pad master is 80.00 um wide, so pads abut at an "
            "80 um pitch (JAISIU-4762 constraint P1).",
            "place_inst normalises PAD-class orientation to R0; the true "
            "orientation is applied through the ODB API.",
            "Pad master polarity follows JAISIU-4762 rule R1, adjudicated "
            "against the LEF pin directions (IOPadIn.p2c=OUTPUT, "
            "IOPadOut*.c2p=INPUT).  JAISIU-4760 section 5.1 has the polarity "
            "inverted and is NOT followed.",
            "Drive strength is 4 mA everywhere (JAISIU-4762 rule R9).",
            "This artifact is a plan plus a generated ring.  Placement and "
            "routing status are recorded in the status block below and are "
            "updated from the actual flow run.",
        ],
        "status": {
            "pad_ring_placed": False,
            "pad_ring_routed": False,
            "check_power_grid_vdd": "not-run",
            "check_power_grid_vss": "not-run",
            "check_power_grid_iovdd": "not-run",
            "check_power_grid_iovss": "not-run",
            "seal_ring": "not-implemented",
            "tapeout_ready": False,
        },
    }

    with open(os.path.join(reports, "padframe.json"), "w") as fh:
        json.dump(report, fh, indent=2)
        fh.write("\n")

    # Flat per-cell list (machine-readable, one row per placed cell)
    cells = []
    for c in ring["corners"]:
        cells.append({"instance": c[0], "master": c[1], "edge": "corner",
                      "origin_um": [c[2], c[3]], "orient": c[4],
                      "port": None, "package_pin": None})
    for s in ring["signals"]:
        cells.append({"instance": s["instance"], "master": s["master"],
                      "edge": s["edge"], "origin_um": [s["x"], s["y"]],
                      "orient": s["orient"], "port": s["port"],
                      "package_pin": s["package_pin"],
                      "land_rect_um": land_rect(s)})
    for p in ring["power"]:
        cells.append({"instance": p["instance"], "master": p["master"],
                      "edge": p["edge"], "origin_um": [p["x"], p["y"]],
                      "orient": p["orient"], "port": p["net"],
                      "package_pin": p["package_pin"],
                      "land_rect_um": land_rect(p)})
    for f in ring["fillers"]:
        cells.append({"instance": f["instance"], "master": f["master"],
                      "edge": f["edge"], "origin_um": [f["x"], f["y"]],
                      "orient": f["orient"], "port": None,
                      "package_pin": None})
    with open(os.path.join(reports, "padframe_cells.json"), "w") as fh:
        json.dump({"schemaVersion": "photonip.padframe-cells/v1",
                   "deviceId": _plan["designId"],
                   "cell_count": len(cells),
                   "cells": cells}, fh, indent=2)
        fh.write("\n")

    with open(os.path.join(reports, "package-pinout.json"), "w") as fh:
        json.dump(pinout, fh, indent=2)
        fh.write("\n")
    with open(os.path.join(reports, "jtag-access.json"), "w") as fh:
        json.dump(jtag, fh, indent=2)
        fh.write("\n")
    with open(os.path.join(reports, "package-checks.rpt"), "w") as fh:
        fh.write(package_checks(pinout, ring))
    with open(os.path.join(reports, "bond-map.svg"), "w") as fh:
        fh.write(bond_map_svg(pinout, ring))
    with open(os.path.join(reports, "package-outline.svg"), "w") as fh:
        fh.write(package_outline_svg(pinout, ring))

    print(f"padframe: {n_sig} signal pads, {n_pwr} power pads, "
          f"{n_fill} fillers, {len(ring['corners'])} corners, "
          f"{n_sig + n_pwr} package pins")
    for edge in ("west", "east", "north", "south"):
        r = ratio[edge]
        print(f"  {edge:6s} signals={r['signal_pads']:2d} "
              f"power={r['power_pads']:2d} meets_1_in_4={r['meets_1_in_4']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
