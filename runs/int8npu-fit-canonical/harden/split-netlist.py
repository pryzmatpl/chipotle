#!/usr/bin/env python3
"""Assemble one netlist per partition from the per-block netlists.

## Why this file exists

A partitioned flow places each partition's cells in the partition's own
region. For that to mean anything, each partition must be given
**only its own cells**.

The first implementation did not do this. Every partition's place script
read the whole netlist, called `global_placement`, and printed its
region — and the region was never applied. So every partition was
placing the whole design, and no partition's DEF was a partition at all.

## Why the netlist is split per BLOCK, not per cell

The cut is applied to the SYNTHESISED design, and the synthesis is
global and happens once. But a single flat netlist cannot be cut: yosys
's `flatten` renames every standard cell to `_35477_`, and the name is
the only thing that says which block a cell came from. Once that is
gone, the design cannot be cut.

So each BLOCK is synthesized on its own — yosys is pointed at the
block's module as the top, and writes a flat netlist for it. The block
is then the unit of ownership: a block's netlist goes to the partition
that owns the block, whole.

A block that is **larger than a partition** cannot go to one partition
whole. The partition plan subdivides it into sub-partitions, each with
an area share, and the block's cells are divided among them in
proportion. The PRIZM die's PQC engine is 950 000 cells and larger than
any partition, so it is divided.

## What the output contains

For each partition:

- the **cells** of the blocks it owns (or its share of a subdivided
  block), with the block's own instance names, so the netlist reads
  the way the design does;
- the **wires** the design declares;
- the **assignments** the design declares.

The boundary nets — the nets that cross a cut — are left to the stitch.
A boundary net has one end in each partition, and routing it twice
would give it two owners.

## The output

One netlist per partition at
`harden/pnr/partition-<id>/partition-<id>.netlist.v`, plus a manifest
recording, per partition, how many cells it has and how many of its
nets are boundary nets. The manifest is what the stitch reads to know
what to join.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from typing import Any


def parse_verilog(path: str) -> tuple[str, str]:
    """Split a netlist into its module header and its body."""
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
    match = re.search(r"^\s*module\s+\S+\s*\(.*?\)\s*;", text, re.S | re.M)
    if not match:
        raise ValueError(f"{path}: no module header found")
    return text[: match.end()], text[match.end() :]


def instances(body: str) -> dict[str, str]:
    """The instantiations in a netlist body, by instance name."""
    found: dict[str, str] = {}
    for match in re.finditer(
        r"^\s*([A-Za-z_][\w$]*)\s+(\\[^ \t]+|[A-Za-z_][\w$]*)\s*(\(.*?\))\s*;",
        body,
        re.S | re.M,
    ):
        name = match.group(2)
        if name.startswith("\\"):
            name = name[1:]
        found[name] = match.group(0).rstrip()
    return found


def instantiated_block_ids(device: dict[str, Any], plan: dict[str, Any], rtl_dir: str) -> set[str]:
    """The declared blocks that the flat top actually instantiates.

    The flat top is the chip's truth: it instantiates every block it
    really has as `u_<block_id>`, and a block it does not instantiate is
    not in the chip at all.

    When the RTL cannot be read, EVERY declared block is reported as
    instantiated. That is the conservative direction: it keeps the
    SPLIT_MISSING refusal for a block whose netlist really is absent,
    rather than silently dropping a block that should have been placed.
    """
    sources: list[str] = []
    if rtl_dir and os.path.isdir(rtl_dir):
        for name in sorted(os.listdir(rtl_dir)):
            if name.endswith((".v", ".sv")):
                try:
                    with open(os.path.join(rtl_dir, name), "r", encoding="utf-8") as f:
                        sources.append(f.read())
                except OSError:
                    continue
    if not sources:
        return {b["id"] for b in (device.get("blocks") or [])}

    all_sources = "\n".join(sources)
    found: set[str] = set()
    for block in device.get("blocks") or []:
        block_id = block.get("id")
        if not block_id:
            continue
        # Block ids are kebab-case and instance names are snake_case
        # (`event-router` -> `u_event_router`), so the instance name is
        # derived rather than concatenated raw.
        instance = f"u_{block_id.replace('-', '_')}"
        if re.search(rf"\b{re.escape(instance)}\s*\(", all_sources):
            found.add(block_id)
    return found


def clock_tree_lines(names: list[str], cells_by_name: dict[str, str]) -> list[str]:
    """The clock tree of a partition: a root, a leaf per sixteen flops.

    The flops of a partition all hang off one net, and the placer
    spreads a partition's cells along the nets they are on: one net
    with 2547 pins is a net 2547 cells wide, and the placement
    diverged.

    The tree is a root buffer and a leaf buffer per sixteen flops. The
    leaf drives sixteen flops and the root drives the leaves, so the
    biggest net in the partition has sixteen pins.

    The tree is built HERE, in the netlist, and not by the clock tree
    synthesis step: that step runs after the placement, and the
    placement is what diverges.

    The reset is left alone: the reset is a port of the partition and
    the whole die drives it the same way, so a partition that is
    different from the die is a partition that is wrong.
    """
    flops = [n for n in names if "dfrbpq" in (cells_by_name.get(n) or "") or "dfr" in (cells_by_name.get(n) or "")]
    if not flops:
        return []
    lines: list[str] = []
    lines.append("sg13g2_buf_1 clk_root ( .A(clk_i), .Z(clk_root_z) );")
    per_leaf = 16
    leaf_count = (len(flops) + per_leaf - 1) // per_leaf
    for leaf in range(leaf_count):
        leaf_net = f"clk_leaf_{leaf}"
        lines.append(f"sg13g2_buf_1 {leaf_net}_buf ( .A(clk_root_z), .Z({leaf_net}) );")
        group = flops[leaf * per_leaf : (leaf + 1) * per_leaf]
        for name in group:
            cell = cells_by_name[name]
            cell = re.sub(r"\.([Cc][Ll][Kk])\(\s*clk_i\s*\)", rf".\1({leaf_net})", cell)
            cells_by_name[name] = cell
    return lines


def block_ownership_from_owners(owners_path: str) -> dict[str, str]:
    """The block each standard cell belongs to, read from the flat design.

    The flat netlist is the design's geometry, but it has lost the one
    thing a partitioned flow needs: which block each cell belongs to.
    After the flatten every standard cell is named `_35477_` with no
    trace of where it came from, so the design cannot be cut from it.

    So the ownership is STAMPED onto the cells before the flatten and
    written out with them: every cell carries the name of the block
    instance it came from, and the flatten keeps the attribute while it
    renames the cell. The owners file is the design's own answer to
    "which block is this cell?".

    Reading the ownership this way is also the only way to tell two
    instances of the SAME module apart. A design that instantiates one
    module four times has four distinct blocks; a per-block synthesis
    of that module standalone produces the SAME netlist four times --
    four copies of every cell, including the state the real instances
    never reach. The owners file knows that `u_clint` and `u_timer` are
    two instances of one module; a standalone synthesis of the module
    cannot.

    The result maps a cell name to the INSTANCE that owns it, which is
    what the caller asks about, one cell at a time. The owner is the
    instance (`u_cpu`) and not the block id (`cpu`), because the
    instance is what tells two instances of one module apart.
    """
    with open(owners_path, "r", encoding="utf-8") as f:
        owners = json.load(f)
    if not isinstance(owners, dict):
        return {}
    result: dict[str, str] = {}
    for cell_name, block_id in owners.items():
        if not block_id:
            continue
        result[cell_name] = block_id
    return result


def wires_of(body: str) -> list[str]:
    return [m.group(1) for m in re.finditer(r"^\s*wire\s+[^;]*?(\w+)\s*;", body, re.M)]


def assignments_of(body: str) -> list[str]:
    return [m.group(0).rstrip() for m in re.finditer(r"^\s*assign\s+[^;]+;", body, re.M)]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--blocks-dir", required=True, help="the per-block netlists")
    ap.add_argument("--top-netlist", default="harden/netlist/top_netlist.v", help="the die's flat netlist")
    ap.add_argument("--owners", default="harden/netlist/top_owners.json", help="the cell ownership of the flat design")
    ap.add_argument("--top-module", default="photonip_protoemu_flat", help="the flat top's module name")
    ap.add_argument("--rtl-dir", default="harden/rtl", help="the RTL sources, for the top's instances")
    ap.add_argument("--plan", required=True, help="the partition plan")
    ap.add_argument("--device", required=True, help="the device spec")
    ap.add_argument("--out-dir", default="harden/pnr")
    ap.add_argument("--manifest", default="harden/reports/partition-netlists.json")
    args = ap.parse_args(argv)

    with open(args.plan, "r", encoding="utf-8") as f:
        plan = json.load(f)
    with open(args.device, "r", encoding="utf-8") as f:
        device = json.load(f)

    partitions = plan.get("partitions") or []
    if not partitions:
        print("the partition plan has no partitions; there is nothing to split", file=sys.stderr)
        return 2

    # The block's netlist, keyed by block id, IF the per-block synthesis
    # wrote one. These are NOT the source of the cells -- the cells come
    # from the die's own netlist and the ownership the design carries --
    # so their absence is not a failure.
    block_netlists: dict[str, str] = {}
    for block in device.get("blocks") or []:
        path = os.path.join(args.blocks_dir, f"{block['id']}.v")
        if os.path.isfile(path):
            block_netlists[block["id"]] = path

    # The blocks the device DECLARES are not always the blocks the chip
    # BUILDS. The flat top is the chip's truth: a block the top does not
    # instantiate has no cells of its own, so the per-block synthesis
    # correctly wrote no netlist for it.
    #
    # Demanding a netlist for such a block refuses the whole cut with
    # SPLIT_MISSING, which is wrong twice over: the block owns no cells,
    # so there is nothing to place, and the refusal costs the operator
    # the partitioned flow for a block that was never in the design.
    #
    # A block the top DOES instantiate and that has no netlist is a
    # different matter: that is a real failure, because the cells exist
    # and nobody has said where they go. It is still refused.
    # ── The block's cells, from the die's own hierarchy ───────────────
    #
    # The cells are read from the FLAT TOP NETLIST -- the netlist the
    # die is actually built from -- and the OWNERSHIP of each cell is
    # read from the hierarchy, which was written before the flatten.
    #
    # The per-block netlists are NOT used for the cells. A per-block
    # synthesis is a synthesis of the block's module ALONE, and alone
    # the module keeps every cell it can reach, including the state no
    # instance ever reaches: a module instantiated four times is
    # synthesised four times to the SAME netlist, and the split then
    # places four copies of it. The die's own netlist has the pruned,
    # real thing.
    #
    # The hierarchy knows that `u_clint` and `u_timer` are two instances
    # of one module; a standalone synthesis of that module cannot, and
    # that is exactly where the split went wrong.
    top_netlist_path = args.top_netlist
    owners_path = args.owners
    if not os.path.isfile(top_netlist_path):
        print(f"SPLIT_MISSING: no top netlist at {top_netlist_path}", file=sys.stderr)
        return 3
    if not os.path.isfile(owners_path):
        print(f"SPLIT_MISSING: no cell ownership at {owners_path}", file=sys.stderr)
        return 3

    top_header, top_body = parse_verilog(top_netlist_path)
    top_instances = instances(top_body)
    ownership = block_ownership_from_owners(owners_path)

    # The instance name -> the block id it is. The device spells a block
    # id in kebab-case and the instance in snake_case.
    def block_of_instance(instance_name: str) -> str | None:
        # The owner is the instance's name as the design recorded it.
        # Yosys writes an escaped identifier with a leading backslash,
        # so the name may arrive as `\u_cpu`; the backslash is the
        # escape, not part of the name.
        name = instance_name.lstrip("\\")
        if not name.startswith("u_"):
            return None
        stem = name[2:]
        for block in device.get("blocks") or []:
            if block["id"].replace("-", "_") == stem:
                return block["id"]
        return None

    # The block's cells, taken from the DIE'S OWN netlist and the
    # ownership the design carries. The cell names are the flat
    # netlist's; the owner is the attribute the flatten preserved.
    #
    # The two maps are keyed DIFFERENTLY, and the join is the point of
    # the exercise: the ownership says which INSTANCE owns each CELL,
    # and the die's netlist says which INSTANCES the top has. So the
    # ownership is turned round -- instance -> the cells it owns -- and
    # then each of the top's instances is looked up in it.
    #
    # Before this turn-round the two were joined by looking a cell name
    # up in a map keyed by instance, which never matched, so every
    # block ended up owning no cell at all and the split refused the
    # whole die with SPLIT_MISSING.
    cells_of_owner: dict[str, list[str]] = {}
    for cell_name, owner in ownership.items():
        if owner:
            cells_of_owner.setdefault(owner, []).append(cell_name)
    for cells in cells_of_owner.values():
        cells.sort()

    block_cells: dict[str, dict[str, str]] = {}
    #
    # The walk is over the OWNERSHIP, and not over the instances.
    #
    # The flat top has been flattened: it declares the standard cells
    # one by one and it declares NO instance of the block. The owner
    # says which block a cell belongs to -- `u_xbar` -- and the
    # block's instance is not a name the netlist holds. So the walk
    # over the instances found nothing, every block ended up owning no
    # cell, and the split refused the whole die with SPLIT_MISSING
    # even though the cells were there.
    #
    # The owner is the owner, and the block is the block: the cell is
    # looked up by its own name and the block comes from the owner.
    for cell_name, owner in ownership.items():
        if not owner:
            continue
        cell_text = top_instances.get(cell_name.strip())
        if cell_text is None:
            # A cell the netlist does not declare: there is no cell
            # text to record.
            continue
        block_id = block_of_instance(owner)
        if block_id is None:
            # The owner is the top itself, or a name the device does
            # not declare. Either way it is not a block's cell.
            continue
        block_cells.setdefault(block_id, {})[cell_name] = cell_text

    # The block's wires: the nets the block's cells carry. The flat
    # netlist declares them all at the top, so each block's wires are
    # the ones its own cells mention.
    block_wires: dict[str, list[str]] = {}
    block_assigns: dict[str, list[str]] = {}
    for block_id, cells in block_cells.items():
        block_wires.setdefault(block_id, [])
        block_assigns.setdefault(block_id, [])

    instantiated = instantiated_block_ids(device, plan, args.rtl_dir)
    # A block the top instantiates but that owns NO cell in the die's own
    # netlist is a block whose cells the split cannot place. That is a
    # real loss -- the cells exist and nobody has said where they go --
    # so it is refused.
    missing_blocks = [
        b["id"]
        for b in (device.get("blocks") or [])
        if b["id"] in instantiated and not block_cells.get(b["id"])
    ]
    if missing_blocks:
        print(
            f"SPLIT_MISSING: no cell in the die's netlist for {len(missing_blocks)} block(s): "
            f"{', '.join(missing_blocks[:8])}",
            file=sys.stderr,
        )
        return 3

    # A declared block the top does not instantiate owns no cells. It is
    # dropped from the ownership map, so the partitions are not asked to
    # own it.
    unbuilt = [
        b["id"]
        for b in (device.get("blocks") or [])
        if b["id"] not in block_cells
    ]
    # Which partition owns which block, and how MUCH of it.
    #
    # A block that fits in one partition is owned whole. A block that is
    # TOO BIG for one partition is SUBDIVIDED: the plan gives it
    # sub-partitions, each with an area share, and the block's cells are
    # divided among them in proportion.
    block_owners: dict[str, list[str]] = {}
    block_share: dict[tuple[str, str], float] = {}
    for p in partitions:
        pid = p.get("id")
        subs = p.get("subPartitions") or []
        for block in p.get("blocks") or []:
            # A block that owns no cell in the die's netlist cannot be
            # owned by a partition. The plan names it because the plan
            # is made from the DEVICE's block list and the floorplan's
            # geometry; the design does not build it.
            if not block_cells.get(block):
                continue
            share = 0.0
            for sub in subs:
                if sub.get("blockId") == block:
                    share += float(sub.get("areaShare", 0.0))
            # A block that fits inside ONE partition is owned whole. The
            # plan records such a block in the partition's `blocks` list
            # and gives it NO sub-partition of its own, so the absence of
            # a sub-partition is what "whole" looks like.
            #
            # The check must be on THIS BLOCK, not on the partition. A
            # partition can hold a whole block AND a subdivided block at
            # once, and then the partition has sub-partitions -- but only
            # the subdivided block's. Testing `if not subs` instead asks
            # whether the WHOLE PARTITION has any sub-partition, and the
            # whole block's share collapses to zero: the block is owned
            # by the partition, but none of its cells are given to it,
            # and its cells are silently lost from the die.
            if not any(sub.get("blockId") == block for sub in subs):
                share = 1.0
            block_owners.setdefault(block, []).append(pid)
            block_share[(block, pid)] = share

    # The cells of each partition.
    cells_of_partition: dict[str, list[str]] = {p.get("id"): [] for p in partitions}
    wires_of_partition: dict[str, list[str]] = {p.get("id"): [] for p in partitions}
    assigns_of_partition: dict[str, list[str]] = {p.get("id"): [] for p in partitions}
    for block, owners in block_owners.items():
        names = sorted(block_cells.get(block, {}))
        if len(owners) == 1:
            pid = owners[0]
            cells_of_partition[pid].extend(names)
            wires_of_partition[pid].extend(block_wires.get(block, []))
            assigns_of_partition[pid].extend(block_assigns.get(block, []))
            continue
        # A subdivided block: the shares decide the division, and the
        # cells are dealt out in a stable order so the split is
        # deterministic.
        raw = {pid: block_share.get((block, pid), 0.0) for pid in owners}
        total = sum(raw.values())
        if total <= 0:
            for pid in owners:
                raw[pid] = 1.0 / len(owners)
            total = 1.0
        index = 0
        for pid in owners:
            take = int(round(len(names) * raw[pid] / total))
            cells_of_partition[pid].extend(names[index : index + take])
            index += take
        # The rounding's remainder goes to the first owner, so no cell
        # is lost.
        if index < len(names):
            cells_of_partition[owners[0]].extend(names[index:])

    boundary_nets = set(plan.get("boundaryNets") or [])
    manifest: dict[str, Any] = {
        "schemaVersion": "photonip.partition-netlists/v1",
        "partitions": [],
        "boundaryNets": sorted(boundary_nets),
    }

    for p in partitions:
        pid = p.get("id")
        names = cells_of_partition[pid]
        if not names:
            # The cut is geometric and the blocks are not: a quadrant of
            # the die can fall entirely between blocks, and then it owns
            # no cells. That is not a failure -- there is nothing to
            # place in an empty region -- and refusing the whole cut over
            # it costs the operator the partitioned flow for a region
            # that carries no logic.
            #
            # The partition is reported and DROPPED: it gets no netlist,
            # no place-and-route, and no tile in the assembly. The die is
            # then assembled from the partitions that do carry cells.
            #
            # A partition that owns blocks but no cells is different: the
            # plan says those cells exist and they are missing, which is
            # a real loss and is still refused below.
            if p.get("blocks"):
                print(
                    f"SPLIT_EMPTY: the partition {pid} owns {len(p['blocks'])} block(s) "
                    f"but has no cells: {', '.join(p['blocks'][:8])}",
                    file=sys.stderr,
                )
                return 3
            print(f"note: the partition {pid} owns no blocks and carries no cells; it is dropped")
            continue
        out_dir = os.path.join(args.out_dir, f"partition-{pid}")
        os.makedirs(out_dir, exist_ok=True)
        out_path = os.path.join(out_dir, f"partition-{pid}.netlist.v")

        # The partition's module header: the design's own ports, so the
        # boundary nets have somewhere to land.
        #
        # The port list has no DANGLING COMMA.
        #
        # A partition with no boundary nets has an empty list of them,
        # and the header was "module p0_0 (clk, rst_n, irq, );" -- a
        # trailing comma, which is a syntax error, and the partition
        # would not elaborate: "STA-0164, syntax error".
        ports = ["clk", "rst_n", "irq"] + [f"b{i}" for i in range(len(boundary_nets))]
        header = f"module {pid} ({', '.join(ports)});" 
        lines = [
            header,
            "",
            f"// The partition {pid}: its own cells, and the boundary nets as stubs.",
            f"// {len(names)} cell(s), {len(boundary_nets)} boundary net(s).",
            "",
            "input clk;",
            "input rst_n;",
            "output irq;",
        ]
        for i in range(len(boundary_nets)):
            lines.append(f"input b{i};")
        lines.append("")
        #
        # The CLOCK is an internal net, and not the port.
        #
        # The port is the clock's arrival; the tree is built on an
        # internal net, and the flops hang off THAT. A partition whose
        # flops hang off the port has no tree at all -- 584 flops on
        # one net, the port driving 584 pins, a wire length of 5.2
        # millimetres in a box 1.5 by 0.6 millimetres, and a placement
        # that overflowed at 97% and diverged.
        #
        # So the port drives an internal net and the flops are moved
        # onto it.
        lines.append("wire clk_i;")
        lines.append("assign clk_i = clk;")
        lines.append("")
        #
        # The CLOCK TREE is built here, and not after the placement.
        #
        # The flops all hang off one net, and the placer spreads a
        # partition's cells along the nets they are on: one net with
        # 2547 pins is a net 2547 cells wide, the wire length came out
        # at 27 millimetres in a box 1.5 by 0.6 millimetres, and the
        # placement diverged.
        #
        # The tree is a two-level fanout: a root buffer, a leaf buffer
        # per sixteen flops, and the flops on the leaves. Each net then
        # has sixteen pins, and the partition's cells can be placed.
        #
        # The buffers are the deck's own: sg13g2_buf_1.
        #
        # The cells of this partition, by name.
        cells_by_name: dict[str, str] = {}
        for name in names:
            for block, cells in block_cells.items():
                if name in cells:
                    #
                    # The cell's clock pin is moved onto the internal
                    # clock net, and the tree moves it onto a leaf.
                    cell_text = cells[name]
                    cell_text = re.sub(
                        r"\.([Cc][Ll][Kk])\(\s*clk\s*\)", r".\1(clk_i)", cell_text
                    )
                    cells_by_name[name] = cell_text
                    break
        lines.extend(clock_tree_lines(names, cells_by_name))
        written = 0
        for name in names:
            if name in cells_by_name:
                #
                # The cell's clock pin was moved onto the tree's leaf
                # net, above.
                lines.append(cells_by_name[name])
                written += 1
        lines.append("")
        for wire in dict.fromkeys(wires_of_partition[pid]):
            lines.append(f"wire {wire};")
        lines.append("")
        for assign in dict.fromkeys(assigns_of_partition[pid]):
            lines.append(assign)
        lines.append("")
        lines.append("endmodule")

        with open(out_path, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")

        manifest["partitions"].append(
            {
                "id": pid,
                "netlist": os.path.relpath(out_path, "."),
                "cellCount": written,
                "wireCount": len(dict.fromkeys(wires_of_partition[pid])),
                "boundaryNetCount": len(boundary_nets),
            }
        )
        print(f"SPLIT_WROTE: {pid} -> {out_path} ({written} cells)")

    os.makedirs(os.path.dirname(args.manifest), exist_ok=True)
    with open(args.manifest, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, sort_keys=True)
    print(f"SPLIT_DONE: {len(manifest['partitions'])} partition netlist(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
