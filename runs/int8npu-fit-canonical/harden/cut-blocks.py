#!/usr/bin/env python3
"""Cut the flattened design into one piece per block.

The flat design is the whole die: every standard cell of every block, in
one module. It cannot be cut, because the techmap that follows renames
every cell to `_35477_` and the name no longer says which block the cell
came from.

So the cut is made BEFORE the techmap, while the design still says. The
flatten was told to record the scope each cell came from -- the
`scopename` attribute, which names the instance: `u_clint` for the CLINT
and `u_timer` for the timer. That is the design's own answer to "which
block is this cell?", and it tells two instances of the SAME module
apart, which a per-block synthesis of that module cannot.

The design is therefore cut into one piece per block, and each piece is
techmapped on its own. That is the point of the cut: the techmap is the
step that loses the names -- it REPLACES the generic gates with library
cells, and the cells it creates carry no scope at all -- so a techmap
that runs on one block's cells only cannot lose the names of another
block's cells.

A cell the design does not attribute belongs to the top itself: the
top's own logic. The top's cells are not cut.

Usage:
    python3 cut-blocks.py <scoped.json> <out-dir> <top-module>
"""

from __future__ import annotations

import json
import os
import re
import sys
from collections import OrderedDict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from cut_names import base_name, escaped, instance_name, verilog_name


def main(argv: list[str]) -> int:
    if len(argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    scoped_path, flat_path, out_dir, top_name = argv[0], argv[1], argv[2], argv[3]

    # The SCOPED design is the one the ownership is read from: it was
    # written before the techmap, so every cell still carries the
    # instance it was absorbed from.
    with open(scoped_path, "r", encoding="utf-8") as f:
        scoped_design = json.load(f)
    scoped_modules = scoped_design.get("modules") or {}
    if not scoped_modules:
        print(f"the design at {scoped_path} carries no module", file=sys.stderr)
        return 3
    top = pick_top(scoped_modules, top_name)
    scoped_cells = scoped_modules[top].get("cells") or {}
    if not scoped_cells:
        print(f"the module {top} carries no cell", file=sys.stderr)
        return 3

    # The FLAT design is the one the CELLS come from: it was written
    # after the techmap, so its cells are the library cells the die is
    # made of.
    with open(flat_path, "r", encoding="utf-8") as f:
        flat_design = json.load(f)
    flat_modules = flat_design.get("modules") or {}
    if not flat_modules:
        print(f"the design at {flat_path} carries no module", file=sys.stderr)
        return 3
    flat_top = pick_top(flat_modules, top_name)
    flat_cells = flat_modules[flat_top].get("cells") or {}
    if not flat_cells:
        print(f"the module {flat_top} carries no cell", file=sys.stderr)
        return 3
    # The design's cells come in contiguous RUNS, one per instance the
    # flatten absorbed: the flatten absorbs an instance's cells
    # together, and nothing that follows moves a cell across the
    # boundary of the block it came from. A cell the flatten did not
    # absorb -- one the top defines itself -- has no owner, and the run
    # it sits in is the top's own.
    scoped_runs = runs_of(scoped_cells)

    # The piece is cut from the SCOPED design, and the mapping is done
    # ONE GATE TO ONE CELL, IN PLACE: the flat design's cells carry the
    # scoped design's names, so the two designs are the same design, and
    # the piece's cells are the flat design's cells -- the library cells
    # the die is made of.
    #
    # The mapping is one-for-one because the tool's own mapping step is
    # used, and not abc: abc RE-SYNTHESIZES, and the logic it rebuilds
    # is not the logic that was there. So the CPU's arithmetic and the
    # timer's arithmetic are merged into one network, and the design's
    # blocks are gone: the CPU went from 13,980 cells to 2,344.
    #
    # The scope is therefore read BEFORE the mapping, and it rides with
    # its cell through it.

    # The scoped design's cells, grouped by the instance they came
    # from, with the FLAT design's cell -- the library cell the die is
    # made of -- as the piece's cell.
    #
    # The mapping is one gate to one cell and it keeps the name, so the
    # flat design's cell of a given name IS the scoped design's cell of
    # that name, mapped. A cell the flat design does not have -- one the
    # mapping dropped -- is not in the piece.
    cells: "OrderedDict[str, list]" = OrderedDict()
    top_cells: list = []
    for cell_name, cell in scoped_cells.items():
        owner = owner_of(cell_name, cell)
        mapped = flat_cells.get(cell_name)
        if mapped is None:
            continue
        _assign(cells, top_cells, owner, [(cell_name, mapped)])

    # Every block of the scoped design must be represented, or a block's
    # cells would be missing and the die would be cut wrong.
    for owner, _count in scoped_runs:
        if owner is not None and owner not in cells:
            print(
                f"the block {owner} owns no cell of the flat design, so the "
                f"design cannot be cut",
                file=sys.stderr,
            )
            return 3

    # The piece is rendered from the SCOPED module: its cells, its
    # nets, and the design's own names for them.
    # The NETS are read from the FLAT design, because the CELLS are the
    # flat design's cells, and a cell's connection names a bit of the
    # design it belongs to.
    #
    # The two designs have their own bit indices -- the flat design is
    # the one the techmap produced, and the scoped design is the one
    # before it -- and a bit index means nothing in the other one. So
    # the names have to come from the design the cells come from, or
    # every net is given the wrong name, and a net two pieces share
    # stops being the same net in both.
    module = flat_modules[flat_top]

    os.makedirs(out_dir, exist_ok=True)

    if not cells:
        print(
            "no cell carries a scope, so the design cannot be cut: the "
            "flatten has to record it",
            file=sys.stderr,
        )
        return 3

    # The nets a piece SHARES with another piece.
    #
    # A net that only ONE piece reaches is that piece's own wire, and it
    # is declared inside the piece. A net two pieces reach is a net of
    # the die, and it is a PORT of both.
    #
    # The distinction is not cosmetic. A piece whose every net is a port
    # has no inside: the optimiser sees a piece whose inputs it cannot
    # trace and whose outputs it cannot trace, and it concludes the
    # piece computes nothing and deletes the piece's logic. The piece
    # comes back with its flip-flops and nothing else.
    shared = shared_nets(cells, top_cells, module)

    # One piece per block. The piece is written in the tool's OWN
    # design format, so the generic gates it holds survive the trip
    # back into the tool exactly.
    for owner, block_cells in cells.items():
        path = os.path.join(out_dir, f"{owner}.json")
        with open(path, "w", encoding="utf-8") as f:
            f.write(render_json(owner, block_cells, module, shared))

    if top_cells:
        path = os.path.join(out_dir, "top.json")
        with open(path, "w", encoding="utf-8") as f:
            # The piece's MODULE is named after the FILE, because that
            # is how the techmap finds it: the piece is read and the
            # module named by the piece's own name is the top of it.
            f.write(render_json("top", top_cells, module, shared))

    print(f"CUT_BLOCKS: {len(cells)} block(s) in {out_dir}")
    for owner, block_cells in cells.items():
        print(f"  {owner}: {len(block_cells)} cell(s)")
    if top_cells:
        print(f"  (top): {len(top_cells)} cell(s)")
    return 0




def render_module(name: str, cells: list, module: dict, port_nets=None) -> str:
    """A Verilog module holding the given cells of the flat design.

    The flat design declares every net at the top, and the names are the
    design's own, so a cell that reaches a net another block's cell
    reaches names the same net in both. Every net a cell touches is
    therefore declared as a port of the piece, and the pieces are
    stitched back together by those names.

    The connections in the design's JSON are net INDICES, and the
    netnames table says which name each index carries. A piece names its
    nets the way the design does, so the two agree.
    """
    netnames = module.get("netnames") or {}

    # The bit index -> the net's name.
    #
    # The design's JSON writes a connection as a list of bit INDICES and
    # the netnames table separately: each netname names a list of bits.
    # The two together give the name of every wire.
    #
    # The lookup is by INDEX, not by the name: the index is what a
    # connection carries.
    index_to_name: dict[int, str] = {}
    for net_name, entry in netnames.items():
        bits = entry.get("bits") or []
        if len(bits) == 1 and isinstance(bits[0], int):
            index_to_name.setdefault(bits[0], net_name)
        else:
            # A vector's bits are named after the bit, because a port
            # cannot be a slice of a vector.
            for bit in bits:
                if isinstance(bit, int):
                    index_to_name.setdefault(bit, f"\\unnamed_{bit}")

    def net_name(bit: object) -> str:
        """The design's own name for the net this bit is on.

        A connection bit is either a net's index -- a NUMBER -- or a
        constant, written as a one-bit constant. The netnames table maps
        the index to the net's name.

        A name that is not a legal Verilog identifier is given one that
        is, derived from a hash of it, so that the SAME net gets the
        SAME name in every piece and the pieces are still stitched
        together by the names.
        """
        if isinstance(bit, str):
            # A constant, or a name the design wrote as a name.
            return verilog_name(bit.strip())
        name = index_to_name.get(bit)
        if name is None:
            name = f"\\unnamed_{bit}"
        return verilog_name(base_name(name).strip())

    # The nets the cells touch, in the order they first appear.
    nets: "OrderedDict[str, None]" = OrderedDict()
    for _, cell in cells:
        for bits in (cell.get("connections") or {}).values():
            for bit in bits or []:
                nets.setdefault(net_name(bit), None)

    # A net that no OTHER piece reaches is an INTERNAL wire of this
    # piece.
    #
    # Every net a piece touches cannot be a port: a port is a place
    # where the piece's logic meets the outside, and a piece whose every
    # net is a port has no inside. The optimiser sees a piece whose
    # inputs it cannot trace and whose outputs it cannot trace, and it
    # concludes the piece computes nothing and DELETES the piece's
    # logic:
    #
    #     Number of cells: 584
    #
    # where the piece holds 1,677. The combinational logic is what the
    # piece is, and it is gone.
    #
    # So a net is a port when another piece reaches it, and an internal
    # wire otherwise. The die's own nets -- the clock, the reset -- are
    # ports of every piece, because every piece reaches them.
    if port_nets is None:
        port_nets = set(nets)
    ports = [net for net in nets if net in port_nets]
    internals = [net for net in nets if net not in port_nets]

    lines = [f"// piece module: {name}"]
    lines.append(f"module {name} (")
    # The nets a piece SHARES are INOUTs: a piece reaches a net another
    # piece reaches, and the two are stitched back together by the name.
    #
    # An ESCAPED identifier runs from the backslash to the next
    # whitespace, so the comma that follows it has to stand on its own.
    # Without the space the name swallows the comma and the parser reads
    # a port it cannot read.
    port_lines = [f"  inout wire {escaped(net)}" for net in ports]
    lines.append(",\n".join(port_lines))
    lines.append(");")
    lines.append("")

    # The internal wires, declared in the piece.
    for net in internals:
        lines.append(f"  wire {escaped(net)};")
    if internals:
        lines.append("")
    lines.extend(gate_definitions())

    for cell_name, cell in cells:
        ctype = cell.get("type", "")
        connections = cell.get("connections") or {}
        parts = []
        for port, bits in connections.items():
            if not bits:
                continue
            names = [escaped(net_name(b)) for b in bits]
            value = names[0] if len(names) == 1 else "{" + ", ".join(names) + "}"
            parts.append(f".{port}({value})")
        # The instance name goes through the Verilog naming: the
        # synthesis tool names an absorbed cell after the instance it
        # came from, with the instance's path in it, and the dots and
        # the backslash in that path are not legal in a Verilog name.
        # The instance name goes through the Verilog naming: the
        # synthesis tool names an absorbed cell after the instance it
        # came from, with the instance's path in it, and the dots and
        # the backslash in that path are not legal in a Verilog name.
        lines.append(f"  {ctype} {verilog_name(base_name(cell_name))} (")
        lines.append("    " + ",\n    ".join(parts))
        lines.append("  );")

    lines.append("endmodule")
    lines.append("")
    return "\n".join(lines)


# The design's GENERIC gates, as modules the piece declares for itself.
#
# A piece holds the design's generic gates -- the `$_MUX_` and the
# `$_AND_` that the synthesis made -- and a generic gate is NOT a cell a
# Verilog parser can read back:
#
#     ERROR: Module `$_OR_' referenced in module `top' in cell
#     `n_b9cbe88fe3' is not part of the design.
#
# The tool has the gates in its own library, but the library is not
# reachable from here: the piece is written on the host, and the tool
# runs in a container. So the piece carries the gates with it.
#
# The definitions are the tool's own semantics, written out: a gate is
# what it does. The techmap that follows replaces each of them with
# the library cell that implements it, and what the techmap does with
# the gate is what the library cell does.
GATES = {
    "$_NOT_": ("Y = ~A;", ["A"]),
    "$_BUF_": ("Y = A;", ["A"]),
    "$_AND_": ("Y = A & B;", ["A", "B"]),
    "$_NAND_": ("Y = ~(A & B);", ["A", "B"]),
    "$_OR_": ("Y = A | B;", ["A", "B"]),
    "$_NOR_": ("Y = ~(A | B);", ["A", "B"]),
    "$_XOR_": ("Y = A ^ B;", ["A", "B"]),
    "$_XNOR_": ("Y = ~(A ^ B);", ["A", "B"]),
    "$_ANDNOT_": ("Y = A & ~B;", ["A", "B"]),
    "$_ORNOT_": ("Y = A | ~B;", ["A", "B"]),
    "$_MUX_": ("Y = S ? B : A;", ["A", "B", "S"]),
    "$_NMUX_": ("Y = ~(S ? B : A);", ["A", "B", "S"]),
}

# The sequential gates: a flop and its enable and its reset.
FLOPS = {
    "$_DFF_P_": ("Q <= D;", ["D"], "C", None),
    "$_DFF_N_": ("Q <= ~D;", ["D"], "C", None),
    "$_DFF_PN0_": ("Q <= D ? 1'b0 : Q;", ["D"], "C", None),
    "$_DFF_PN1_": ("Q <= D ? 1'b1 : Q;", ["D"], "C", None),
    "$_DFF_NN0_": ("Q <= ~D ? 1'b0 : Q;", ["D"], "C", None),
    "$_DFFE_PP_": ("Q <= E ? D : Q;", ["D", "E"], "C", None),
    "$_DFFE_PN0_": ("Q <= E ? (D ? 1'b0 : Q) : Q;", ["D", "E"], "C", None),
    "$_DFFE_NP_": ("Q <= E ? ~D : Q;", ["D", "E"], "C", None),
    "$_DFFE_NN0_": ("Q <= E ? (~D ? 1'b0 : Q) : Q;", ["D", "E"], "C", None),
    "$_DFF_PP0_": ("Q <= D ? 1'b0 : Q;", ["D"], "C", None),
    "$_DFF_PN0P_": ("Q <= D ? 1'b0 : Q;", ["D"], "C", None),
    "$_DFF_PN1P_": ("Q <= D ? 1'b1 : Q;", ["D"], "C", None),
    "$_DFFE_PP0P_": ("Q <= E ? (D ? 1'b0 : Q) : Q;", ["D", "E"], "C", None),
    "$_DFFE_PN0P_": ("Q <= E ? (D ? 1'b0 : Q) : Q;", ["D", "E"], "C", None),
    "$_DFFE_PN1P_": ("Q <= E ? (D ? 1'b1 : Q) : Q;", ["D", "E"], "C", None),
    "$_SDFF_PP0_": ("Q <= S ? 1'b0 : Q;", ["D", "S"], "C", None),
    "$_SDFF_PN0_": ("Q <= S ? (D ? 1'b0 : Q) : Q;", ["D", "S"], "C", None),
    "$_SDFF_PN1_": ("Q <= S ? 1'b1 : Q;", ["D", "S"], "C", None),
    "$_SDFFE_PP0P_": ("Q <= E ? (S ? 1'b0 : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_SDFFE_PN0P_": ("Q <= E ? (S ? (D ? 1'b0 : Q) : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_SDFFE_PN1P_": ("Q <= E ? (S ? 1'b1 : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_SDFFCE_PP0P_": ("Q <= E ? (C ? (S ? 1'b0 : Q) : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_SDFFCE_PN0P_": ("Q <= E ? (C ? (S ? (D ? 1'b0 : Q) : Q) : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_SDFFCE_PP1P_": ("Q <= E ? (C ? (S ? 1'b1 : Q) : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_SDFFCE_PN0P_": ("Q <= E ? (C ? (S ? (D ? 1'b0 : Q) : Q) : Q) : Q;", ["D", "E", "S"], "C", None),
    "$_DFFSR_PPP_": ("Q <= R ? 1'b1 : (S ? 1'b0 : Q);", ["D", "R", "S"], "C", None),
    "$_DFFSR_NPP_": ("Q <= ~R ? (S ? 1'b0 : Q) : 1'b1;", ["D", "R", "S"], "C", None),
}


def gate_definitions() -> list[str]:
    """The generic gates, as modules the piece declares for itself."""
    lines: list[str] = []
    for name, (body, ports) in GATES.items():
        decl = ", ".join(f"input {p}" for p in ports)
        lines.append(f"module {name} ({decl}, output Y);")
        lines.append(f"  assign {body}")
        lines.append("endmodule")
        lines.append("")
    for name, (body, data_ports, clock, _reset) in FLOPS.items():
        decl = ", ".join(f"input {p}" for p in data_ports) + f", input {clock}, output reg Q"
        lines.append(f"module {name} ({decl});")
        lines.append(f"  always @(posedge {clock}) begin")
        lines.append(f"    {body}")
        lines.append("  end")
        lines.append("endmodule")
        lines.append("")
    return lines


def pick_top(modules: dict, named: str) -> str:
    """The module the design is about.

    The flattened design holds the top plus the library macros it
    instantiates. The macros carry no cells of their own, so the top is
    the module with the most cells -- and the one the caller named, when
    it named one.
    """
    if named and named in modules:
        return named
    marked = [
        n for n, m in modules.items() if "top" in (m.get("attributes") or {})
    ]
    if len(marked) == 1:
        return marked[0]
    return max(modules, key=lambda n: len(modules[n].get("cells") or {}))


# The OUTPUT port of each generic gate the synthesis makes.
#
# A generic gate does not carry its port directions -- it is a type, not
# a cell -- so the port the gate drives is named by the convention of
# the gate: the output of a gate is its Y, or its Q for a flip-flop, and
# for a gate with several outputs it is the one the gate names.
GENERIC_OUTPUTS = {
    "$_AND_": "Y", "$_NAND_": "Y", "$_OR_": "Y", "$_NOR_": "Y",
    "$_XOR_": "Y", "$_XNOR_": "Y", "$_ANDNOT_": "Y", "$_ORNOT_": "Y",
    "$_NOT_": "Y", "$_MUX_": "Y", "$_NMUX_": "Y",
    "$_AOI3_": "Y", "$_OAI3_": "Y", "$_AOI4_": "Y", "$_OAI4_": "Y",
    "$_DFF_P_": "Q", "$_DFF_N_": "Q", "$_DFF_PN0_": "Q", "$_DFF_PN1_": "Q",
    "$_DFF_NN0_": "Q", "$_DFF_NN1_": "Q", "$_DFF_NP0_": "Q", "$_DFF_NP1_": "Q",
    "$_DFF_PP0_": "Q", "$_DFF_PP1_": "Q", "$_DFF_NP1_": "Q",
    "$_DFFE_PP_": "Q", "$_DFFE_PN0_": "Q", "$_DFFE_PN1_": "Q",
    "$_DFFE_NN0_": "Q", "$_DFFE_NN1_": "Q", "$_DFFE_NP0_": "Q",
    "$_DFFE_NP1_": "Q", "$_DFFSR_PNN_": "Q", "$_DFFSR_PNP_": "Q",
    "$_DFFSR_PPN_": "Q", "$_DFFSR_PPP_": "Q", "$_DFFSR_NNN_": "Q",
    "$_DFFSR_NNP_": "Q", "$_DFFSR_NPN_": "Q", "$_DFFSR_NPP_": "Q",
    "$_SDFF_PP0_": "Q", "$_SDFF_PN0_": "Q", "$_SDFF_NP0_": "Q",
    "$_SDFF_PP1_": "Q", "$_SDFF_PN1_": "Q", "$_SDFF_NP1_": "Q",
    "$_SDFFCE_PP0P_": "Q", "$_SDFFCE_PN0P_": "Q", "$_SDFFCE_NP0P_": "Q",
    "$_SDFFE_PP0P_": "Q", "$_SDFFE_PN0P_": "Q", "$_SDFFE_NP0P_": "Q",
    "$_SDFFE_PP1P_": "Q", "$_SDFFE_PN1P_": "Q", "$_SDFFE_NP1P_": "Q",
}


def driven_nets(cells: list) -> set:
    """The nets the piece's cells drive.

    The net a cell drives is the one on the cell's output port, and the
    output port is named by the cell's own directions when it carries
    them, and by the convention of the cell's type when it does not.
    """
    driven: set = set()
    for _cell_name, cell in cells:
        connections = cell.get("connections") or {}
        directions = cell.get("port_directions") or {}
        outputs = [p for p, d in directions.items() if d == "output"]
        if not outputs:
            outputs = [GENERIC_OUTPUTS.get(cell.get("type", ""))]
        for port in outputs:
            if not port:
                continue
            for bit in connections.get(port) or []:
                if isinstance(bit, int):
                    driven.add(bit)
    return driven


def shared_nets(cells: dict, top_cells: list, module: dict) -> set:
    """The nets two or more pieces reach.

    A net that only one piece reaches is that piece's own wire. A net
    two pieces reach is a net of the die, and it is a PORT of both.
    """
    netnames = module.get("netnames") or {}
    index_to_name: dict[int, str] = {}
    for net_name, entry in netnames.items():
        bits = entry.get("bits") or []
        if len(bits) == 1 and isinstance(bits[0], int):
            index_to_name.setdefault(bits[0], net_name)
        else:
            for bit in bits:
                if isinstance(bit, int):
                    index_to_name.setdefault(bit, f"unnamed_{bit}")

    # The net each piece reaches, and how many pieces reach it.
    reached: dict[str, int] = {}
    all_pieces = list(cells.items()) + [("top", top_cells)]
    for _owner, block_cells in all_pieces:
        seen = set()
        for _cell_name, cell in block_cells:
            for bits in (cell.get("connections") or {}).values():
                for bit in bits or []:
                    if not isinstance(bit, int):
                        continue
                    name = index_to_name.get(bit, f"unnamed_{bit}")
                    if name in seen:
                        continue
                    seen.add(name)
                    reached[name] = reached.get(name, 0) + 1
    return {name for name, count in reached.items() if count > 1}


def render_json(name: str, cells: list, module: dict, shared=None) -> str:
    """A design holding the given cells of the flat design, as JSON.

    The piece is written as the tool's OWN design format, and read back
    with the tool's own reader, so nothing is lost on the way: a
    generic gate is not a cell a Verilog parser can read back, but it is
    a cell the design format carries exactly.

    Every net the cells touch is declared, with the design's own names,
    so a net two pieces reach is the same net in both and the pieces
    are stitched back together by the names.
    """
    netnames = module.get("netnames") or {}

    # The net each index carries.
    index_to_name: dict[int, str] = {}
    for net_name, entry in netnames.items():
        bits = entry.get("bits") or []
        if len(bits) == 1 and isinstance(bits[0], int):
            index_to_name.setdefault(bits[0], net_name)
        else:
            for bit in bits:
                if isinstance(bit, int):
                    index_to_name.setdefault(bit, f"unnamed_{bit}")

    # The nets the piece touches, in the order they first appear.
    nets: "OrderedDict[int, str]" = OrderedDict()
    for cell_name, cell in cells:
        for bits in (cell.get("connections") or {}).values():
            for bit in bits or []:
                if isinstance(bit, int):
                    nets.setdefault(bit, index_to_name.get(bit, f"unnamed_{bit}"))

    # The wires: every net, declared under the design's own name.
    wires = {}
    for index, net_name in nets.items():
        wires[net_name] = {"hide_name": 0, "bits": [index], "attributes": {}}

    # The PORTS of the piece: the nets it SHARES with another piece.
    #
    # A net that only this piece reaches stays inside the piece. A piece
    # whose every net is a port has no inside, and the optimiser
    # concludes the piece computes nothing and deletes its logic.
    if shared is None:
        shared = set(nets.values())

    # The DIRECTION of each shared net.
    #
    # A piece whose ports are all inputs computes nothing that anyone
    # can read: the optimiser sees a piece with inputs it cannot trace
    # and no outputs at all, and it concludes the piece computes nothing
    # and deletes its logic. The piece comes back with its flip-flops
    # and nothing else.
    #
    # So a shared net that a cell of this piece DRIVES is an output of
    # the piece, and a shared net that only the piece READS is an input.
    # The driver is found from the cell's own port directions, and where
    # a cell does not carry them -- a generic gate does not -- the
    # convention of the gate is used.
    driven = driven_nets(cells)
    ports = {}
    for index, net_name in nets.items():
        if net_name in shared:
            direction = "output" if net_name in driven else "input"
            ports[net_name] = {"direction": direction, "bits": [index]}

    # The cell is the design's own cell, renamed so that it is UNIQUE in
    # the die.
    #
    # The pieces are stitched back into one netlist, and a netlist may
    # not hold two cells of the same name. The pieces come from one
    # design, so their cell names ARE the design's cell names, and two
    # blocks can hold cells of the same name -- the four register files
    # are four instances of one module, so their cells have the same
    # names. Stitched back as they are, the netlist holds 1,014 names
    # twice, and the ownership map -- which is keyed by the cell's name
    # -- keeps only one of the two, so a block's cells are lost.
    #
    # So each cell's name carries the piece it is in. The name is
    # otherwise the design's own, so the netlist still says which cell
    # it is.
    #
    # The cell is otherwise the design's own cell, unchanged: the
    # tool's format is strict, and a cell with a key the tool did not
    # write is a cell the tool cannot read back.
    piece_cells = {}
    for cell_name, cell in cells:
        entry = dict(cell)
        unique = f"{name}_{instance_name(cell_name)}" if name != "top" else cell_name
        entry["name"] = unique
        piece_cells[unique] = entry

    # A MEMORY MACRO is a black box: the piece holds a cell of it, and
    # the reader needs to know the cell type exists. So the macro is
    # declared, as a black box with the ports it is connected to.
    #
    #     ERROR: Module `RM_IHPSG13_1P_8192x32_c4' referenced in
    #     module `u_sram' in cell `u_sram.u_bank0' is not part of the
    #     design.
    macros: dict[str, dict] = {}
    for cell_name, cell in piece_cells.items():
        cell_type = cell.get("type", "")
        if not cell_type.startswith("RM_"):
            continue
        macro = macros.setdefault(
            cell_type,
            {
                "attributes": {"blackbox": "00000000000000000000000000000001"},
                "ports": {},
                "cells": {},
                "netnames": {},
            },
        )
        directions = cell.get("port_directions") or {}
        for port, direction in directions.items():
            macro["ports"].setdefault(
                port, {"direction": direction, "bits": cell["connections"].get(port) or []}
            )

    modules = {
        name: {
            "attributes": {"top": "00000000000000000000000000000001"},
            "ports": ports,
            "cells": piece_cells,
            "netnames": wires,
        }
    }
    for macro_name, macro in macros.items():
        modules[macro_name] = macro

    design = {
        "creator": "photonip cut-blocks",
        "modules": modules,
    }
    return json.dumps(design, indent=1)


def owner_from_name(cell_name: str) -> str | None:
    """The instance a cell's NAME says it came from.

    The flatten renames an absorbed cell to `$flatten<instance>.<name>`,
    and the techmap leaves the names of the cells it did not replace
    alone. So a cell whose name still carries the prefix is an anchor:
    the instance it came from is known exactly.
    """
    if not cell_name.startswith("$flatten"):
        return None
    rest = cell_name[len("$flatten"):]
    for sep in (".", "\\"):
        index = rest.find(sep)
        if index > 0:
            return unescape(rest[:index])
    return unescape(rest) or None


def _assign(cells, top_cells, owner: str, run: list) -> None:
    """Put a run of cells with the block that owns them."""
    if owner is None:
        top_cells.extend(run)
    else:
        cells.setdefault(owner, []).extend(run)


def runs_of(cells: dict) -> list[tuple[str | None, int]]:
    """The design's runs: (owner, number of cells).

    The cells come in contiguous runs, one per instance the flatten
    absorbed: the flatten absorbs an instance's cells together, and
    nothing that follows moves a cell across the boundary of the block
    it came from. A cell the flatten did not absorb -- one the top
    defines itself -- has no owner, and the run it sits in is the top's
    own.
    """
    runs: list[tuple[str | None, int]] = []
    for name, cell in cells.items():
        owner = owner_of(name, cell)
        if runs and runs[-1][0] == owner:
            runs[-1] = (owner, runs[-1][1] + 1)
        else:
            runs.append((owner, 1))
    return runs


def owner_of(cell_name: str, cell: dict) -> str | None:
    """The instance a flattened cell was absorbed from.

    The flatten with -scopename records the scope on every cell it
    absorbs: the `scopename` attribute names the instance, and it
    travels with the cell through every renaming pass.
    """
    attributes = cell.get("attributes") or {}
    scope = attributes.get("scopename") or attributes.get("hdlname")
    if scope:
        # The scope is the path of the instance the cell came from,
        # space separated: `u_cpu picorv32_core genblk1.pcpi_mul` for a
        # cell of the multiplier inside the CPU. The FIRST element is
        # the instance of the BLOCK, because the block is what the
        # device declares and the rest is the block's own innards.
        parts = [p for p in re.split(r"[ .]", str(scope)) if p]
        if parts:
            return unescape(parts[0])

    if cell_name.startswith("$flatten"):
        rest = cell_name[len("$flatten") :]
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
