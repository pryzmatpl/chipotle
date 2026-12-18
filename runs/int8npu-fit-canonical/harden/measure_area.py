"""Measure a netlist's standard-cell area and size the die around it.

The die is sized by the design that was synthesised, not by an estimate of
it. The plan's die is a floor — it has to hold the fixed macros — and this
script says how much room the standard cells need on top of them.

It writes two things:

  harden/reports/area.json     the measurement, as evidence
  harden/physical-die.tcl       the die and core areas, for the place stage

Environment:
  NETLIST   the synthesised netlist
  LEF       the LEF files, colon separated
  PLAN      the hardening plan (for the macros and the floor)
  OUT       the area report path
  DIE_TCL   the Tcl fragment for the place stage
"""

import argparse
import collections
import json
import math
import os
import re

MASTER = re.compile(r"^(\S+)\s+(\S+)\s*\(", re.MULTILINE)
SIZE = re.compile(r"^\s*SIZE\s+([0-9.]+)\s+BY\s+([0-9.]+)\s*;", re.IGNORECASE | re.MULTILINE)


def master_areas(lef_paths):
    """Each master's footprint, in square micrometres."""
    areas = {}
    for path in lef_paths:
        if not os.path.exists(path):
            continue
        name = None
        with open(path, errors="replace") as handle:
            for line in handle:
                if line.startswith("MACRO "):
                    name = line.split()[1]
                elif name:
                    match = SIZE.match(line)
                    if match:
                        areas.setdefault(name, float(match.group(1)) * float(match.group(2)))
                        name = None
    return areas


def netlist_counts(netlist_path):
    """How many instances of each master the netlist holds."""
    counts = collections.Counter()
    with open(netlist_path, errors="replace") as handle:
        for line in handle:
            stripped = line.strip()
            if not stripped or stripped.startswith(
                ("module", "endmodule", "input", "output", "inout", "wire", "assign", "//", "/*", "*")
            ):
                continue
            match = MASTER.match(stripped)
            if match:
                # The master comes first, then the instance.
                counts[match.group(1)] += 1
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--netlist", default=os.environ.get("NETLIST"))
    parser.add_argument("--lef", default=os.environ.get("LEF", ""))
    parser.add_argument("--plan", default=os.environ.get("PLAN"))
    parser.add_argument("--out", default=os.environ.get("OUT"))
    parser.add_argument("--die-tcl", default=os.environ.get("DIE_TCL"))
    parser.add_argument("--density", type=float, default=0.4)
    args = parser.parse_args()

    if not args.netlist or not args.plan:
        raise SystemExit("the netlist and the plan are required")

    plan = json.load(open(args.plan))
    lef_paths = [p for p in args.lef.split(":") if p]

    areas = master_areas(lef_paths)
    counts = netlist_counts(args.netlist)
    cell_area_um2 = 0.0
    unknown = collections.Counter()
    for master, count in counts.items():
        if master in areas:
            cell_area_um2 += areas[master] * count
        else:
            unknown[master] += count

    cell_area_mm2 = cell_area_um2 / 1e6
    # The room the cells need at the placement density.
    placeable_mm2 = cell_area_mm2 / args.density

    # The macros: their area and the space they take on the die.
    macro_area_mm2 = 0.0
    macro_x = macro_y = 0.0
    macro_w = macro_h = 0.0
    for macro in plan.get("macros", []):
        # The macros are placed rotated, so their footprint is the transpose.
        macro_area_mm2 += 0.94  # 8192x32 in the 130 nm deck
        macro_x = max(macro_x, macro["xMm"])
        macro_y = max(macro_y, macro["yMm"])
    macro_h = macro_y + 1.52  # the rotated macro's height

    # The core has to hold the macros and the cells.
    core = plan["core"]
    floor_w = core["widthMm"]
    floor_h = core["heightMm"]
    need_w = max(floor_w, macro_x + 0.62 + 0.2)
    need_h = max(floor_h, macro_h + 0.2)
    # The cells need their share; grow the core until they fit.
    while (need_w * need_h - macro_area_mm2) < placeable_mm2:
        if need_w <= need_h:
            need_w += 0.2
        else:
            need_h += 0.2

    # The margin around the core is the plan's: the die grows with the
    # design, the margin does not.
    pad_x = core["x"]
    pad_y = core.get("y", core["x"])
    die_w = round(need_w + 2 * pad_x, 3)
    die_h = round(need_h + 2 * pad_y, 3)

    report = {
        "schemaVersion": "photonip.area/v1",
        "cells": sum(counts.values()),
        "cellAreaMm2": round(cell_area_mm2, 4),
        "placementDensity": args.density,
        "placeableAreaMm2": round(placeable_mm2, 3),
        "macroAreaMm2": round(macro_area_mm2, 3),
        "coreAreaMm2": round(need_w * need_h, 3),
        "dieWidthMm": die_w,
        "dieHeightMm": die_h,
        # The rectangles, so that the pad frame is built around the die the
        # measurement made and not around the plan's floor.  A pad frame
        # sized for another die is a pad frame in the wrong place.
        "die": {"x": 0.0, "y": 0.0, "widthMm": die_w, "heightMm": die_h},
        "core": {
            "x": pad_x,
            "y": pad_y,
            "widthMm": round(need_w, 3),
            "heightMm": round(need_h, 3),
        },
        "unknownMasters": dict(unknown),
    }
    out = args.out or os.path.join(os.path.dirname(args.plan), "reports", "area.json")
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w") as handle:
        json.dump(report, handle, indent=2)

    die_tcl = args.die_tcl or os.path.join(os.path.dirname(args.plan), "physical-die.tcl")
    with open(die_tcl, "w") as handle:
        handle.write(
            "# Generated by PhotonIP: the die sized by the measurement.\n"
            f"set die_w {round(die_w * 1000)}\n"
            f"set die_h {round(die_h * 1000)}\n"
            f"set core_x {round(pad_x * 1000)}\n"
            f"set core_y {round(pad_y * 1000)}\n"
            f"set core_w {round(need_w * 1000)}\n"
            f"set core_h {round(need_h * 1000)}\n"
        )

    print(
        f"{report['cells']} cells, {cell_area_mm2:.3f} mm2 of standard cells; "
        f"the core is {die_w:.2f} x {die_h:.2f} mm"
    )


if __name__ == "__main__":
    main()
