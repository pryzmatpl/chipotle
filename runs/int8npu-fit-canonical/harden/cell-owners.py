#!/usr/bin/env python3
"""Read the cell ownership out of the flattened design.

The flat netlist is the design's geometry, but it has lost the one thing
a partitioned flow needs: which block each cell belongs to. After the
optimising passes every standard cell is named `_35477_` with no trace
of where it came from, so the design cannot be cut from it.

The ownership is read from the design as it was written BEFORE the
techmap, where the cell's NAME still carries the instance it was
absorbed from: the flatten renames an absorbed cell to
`$flatten<instance>.<name>`. That is the design's own answer to "which
block is this cell?".

Reading the ownership this way is also the only way to tell two
instances of the SAME module apart. A design that instantiates one
module four times has four distinct blocks; a per-block synthesis of
that module standalone produces the SAME netlist four times -- four
copies of every cell, including the state the real instances never
reach. The flattened design knows that `u_clint` and `u_timer` are two
instances of one module; a standalone synthesis of the module cannot.

The two designs are paired by RUNS rather than by cell. The flattened
design's cells come in CONTIGUOUS RUNS, one per instance: the flatten
absorbs an instance's cells together, and the techmap does not move a
cell across the boundary of the block it came from. So the design's
runs and the netlist's runs line up, and each run's netlist cells
belong to that run's owner.

The pairing is CHECKED: the two designs must have the same number of
runs, and the runs must carry the same owners in the same order. A
disagreement means the two have parted company, and the map would
attribute cells to the wrong block -- so the map is not written.

Usage:
    python3 cell-owners.py <scoped.json> <flat.json> <owners.json> <netlist.v> [top]
"""

from __future__ import annotations

import json
import re
import sys
from collections import defaultdict

FLATTEN_PREFIX = "$flatten"


def main(argv: list[str]) -> int:
    if len(argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    scoped_path, flat_path, owners_path, netlist_path = argv[0], argv[1], argv[2], argv[3]
    named_top = argv[4] if len(argv) > 4 else None

    scoped = load_top(scoped_path, named_top)
    if scoped is None:
        return 3
    flat = load_top(flat_path, named_top)
    if flat is None:
        return 3

    scoped_runs = runs_of(scoped)
    flat_runs = runs_of(flat)

    if len(scoped_runs) != len(flat_runs):
        print(
            f"the scoped design has {len(scoped_runs)} run(s) and the "
            f"flattened design {len(flat_runs)}, so they cannot be paired",
            file=sys.stderr,
        )
        return 3

    # The netlist's cells, in order: (type, name).
    with open(netlist_path, "r", encoding="utf-8") as f:
        netlist = f.read()
    net_cells = re.findall(r"^\s+(sg13g2_\w+)\s+(\S+)\s*\(", netlist, re.M)
    if not net_cells:
        print(f"the netlist at {netlist_path} carries no standard cell", file=sys.stderr)
        return 3

    owners: dict[str, str] = {}
    net_pos = 0
    flat_pos = 0
    for index, ((scoped_owner, scoped_types), (flat_owner, flat_types)) in enumerate(
        zip(scoped_runs, flat_runs)
    ):
        if scoped_owner != flat_owner:
            print(
                f"the two designs disagree on a run: {scoped_owner} against "
                f"{flat_owner}, so the cells cannot be attributed",
                file=sys.stderr,
            )
            return 3

        # The run's cells in the FLAT design are the run's cells in the
        # netlist: the flat design is the design AFTER the techmap, so
        # its cells ARE the library cells the netlist carries.
        #
        # A MEMORY MACRO is the exception: it is a black box, so the
        # netlist carries it as a module instantiation rather than as
        # an instance, and it has no standard cell in the netlist. The
        # macros are placed as one block, not cut, so the ownership does
        # not need them.
        net_count = sum(1 for t in flat_types if not is_macro(t))
        if net_pos + net_count > len(net_cells):
            print(
                "the netlist carries fewer cells than the design, so the "
                "cells cannot be attributed",
                file=sys.stderr,
            )
            return 3

        # The check that makes the pairing sound: the types must agree
        # at every position. A disagreement means the two have parted
        # company, and the map would attribute cells to the wrong block.
        for flat_type, (net_type, net_name) in zip(
            [t for t in flat_types if not is_macro(t)],
            net_cells[net_pos : net_pos + net_count],
        ):
            if flat_type != net_type:
                print(
                    f"the design and the netlist disagree on the cell named "
                    f"{net_name}: {flat_type} against {net_type}",
                    file=sys.stderr,
                )
                return 3

        if scoped_owner is not None:
            for _, net_name in net_cells[net_pos : net_pos + net_count]:
                owners[net_name] = scoped_owner
        net_pos += net_count
        flat_pos += net_count

    if net_pos != len(net_cells):
        print(
            f"the netlist carries {len(net_cells)} cell(s) and the design "
            f"accounts for {net_pos}, so they cannot be paired by order",
            file=sys.stderr,
        )
        return 3

    with open(owners_path, "w", encoding="utf-8") as f:
        json.dump(owners, f, indent=0, sort_keys=True)
        f.write("\n")

    per_owner: dict[str, int] = defaultdict(int)
    for owner in owners.values():
        per_owner[owner] += 1
    print(f"CELL_OWNERS: {len(owners)} cell(s) in {owners_path}")
    for owner, count in sorted(per_owner.items(), key=lambda kv: -kv[1]):
        print(f"  {owner}: {count}")
    return 0


def load_top(path: str, named: str | None) -> dict | None:
    """The top module's cells, in order."""
    with open(path, "r", encoding="utf-8") as f:
        design = json.load(f)
    modules = design.get("modules") or {}
    if not modules:
        print(f"the design at {path} carries no module", file=sys.stderr)
        return None
    top = pick_top(modules, named)
    cells = modules[top].get("cells") or {}
    if not cells:
        print(f"the module {top} carries no cell", file=sys.stderr)
        return None
    return cells


def runs_of(cells: dict) -> list[tuple[str | None, list[str]]]:
    """The design's runs: (owner, the cell types in it).

    The cells come in contiguous runs, one per instance the flatten
    absorbed. A cell the flatten did not absorb -- one the top
    defines itself -- has no owner, and the run it sits in is the
    top's own.

    The types are kept because the run's length in the NETLIST is not
    the run's length in the design: the techmap makes more cells than
    it consumed, and the netlist is cut by the types.
    """
    runs: list[tuple[str | None, list[str]]] = []
    for name, cell in cells.items():
        owner = owner_of(name, cell)
        cell_type = cell.get("type", "")
        if runs and runs[-1][0] == owner:
            runs[-1][1].append(cell_type)
        else:
            runs.append((owner, [cell_type]))
    return runs


def net_count_of(
    net_cells: list[tuple[str, str]],
    start: int,
    flat_types: list[str],
) -> int | None:
    """How many of the netlist's cells the run at `start` holds.

    The techmap makes more cells than it consumed -- a generic MUX may
    become one library cell or three -- so the run's length in the
    netlist is not the run's length in the design.

    It is found from the FLAT design, which is the design AFTER the
    techmap, so its cell types ARE the library types. The run's cells
    in the netlist are the ones that carry the run's types, and the run
    ends where a type the run does not carry appears.

    Where a type is shared with the next run, the run is cut at the
    first cell of that shared type, which is the only cut that leaves
    the rest of the pairing sound: the next run is cut the same way,
    and the two together cover the netlist.
    """
    if not flat_types:
        return 0
    wanted = set(flat_types)
    pos = start
    taken = 0
    while pos < len(net_cells):
        if net_cells[pos][0] in wanted:
            taken += 1
            pos += 1
            continue
        break
    return taken


def is_macro(cell_type: str) -> bool:
    """Is this cell a memory macro rather than a standard cell?

    A macro is a black box: the netlist carries it as a module
    instantiation, so it has no standard-cell instance in the netlist
    the pairing walks.
    """
    return bool(re.match(r"^RM_", cell_type or ""))


def pick_top(modules: dict, named: str | None) -> str:
    """The module the design is about.

    The flattened design holds the top plus the library macros it
    instantiates. The macros carry no cells of their own, so the top is
    the module with the most cells -- and the one the caller named, when
    it named one.
    """
    if named and named in modules:
        return named
    marked = [
        name
        for name, module in modules.items()
        if "top" in (module.get("attributes") or {})
    ]
    if len(marked) == 1:
        return marked[0]
    return max(modules, key=lambda n: len(modules[n].get("cells") or {}))


def owner_of(cell_name: str, cell: dict) -> str | None:
    """The instance a flattened cell was absorbed from.

    The name is `$flatten<instance>.<name>`, where the instance is
    escaped with a backslash -- `\\u_clint` -- because yosys escapes the
    leading character of a name that would otherwise be a number or a
    keyword.
    """
    attributes = cell.get("attributes") or {}
    hdlname = attributes.get("hdlname")
    if hdlname:
        parts = [p for p in re.split(r"[./]", str(hdlname)) if p]
        if parts:
            return unescape(parts[-1])

    if cell_name.startswith(FLATTEN_PREFIX):
        rest = cell_name[len(FLATTEN_PREFIX) :]
        for sep in (".", "\\"):
            idx = rest.find(sep)
            if idx > 0:
                return unescape(rest[:idx])
        return unescape(rest) or None
    return None


def unescape(name: str) -> str:
    """The name yosys escaped.

    yosys prefixes a name with a backslash when it would otherwise
    start with a digit or be a keyword, and the JSON keeps that
    backslash. The block id in the device is written without it.
    """
    return name[1:] if name.startswith("\\") else name


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
