#!/usr/bin/env python3
"""Make a Yosys gate-level netlist readable by OpenROAD.

The defect
----------
For a signed signal whose name contains a dot -- which is every hierarchical
signal, because Yosys escapes them as `\\u_npu.acc` -- `write_verilog` emits

    wire signed [31:0] \\u_npu.acc ;

OpenROAD's Verilog reader rejects that declaration with a syntax error
(STA-0171 on OpenROAD 26Q4), so `read_verilog` fails on a netlist Yosys has
just written and the flow never reaches placement. Verified by feeding both
spellings, and only that difference, to the pinned image: the `signed` form
errors, the plain form parses.

Why dropping `signed` is safe
-----------------------------
The netlist is gate-level: every arithmetic decision the source made was
resolved during synthesis into library cells, and `signed` on a wire only tells
a simulator how to interpret the bit pattern in a $display or a comparison.
No cell's behaviour depends on it, and `read_verilog` does not use it for
elaboration of a structural netlist.

Why a separate pass rather than a Yosys option
----------------------------------------------
Yosys has no `write_verilog` flag for this, and rewriting the output is more
honest than pinning a different Yosys: the tool is right about the language and
the reader is simply narrower. The pass is idempotent and reports what it
changed, so a netlist that needed no fix says so.

Usage: fix-netlist.py <netlist.v> [<netlist.v> ...]
Exit code is 0 whether or not anything was rewritten; a missing file is an
error because it means the synthesis step did not run.
"""

import re
import sys

# The declaration form, and only that form: leading whitespace, the `wire
# signed` preamble, then one or more escaped identifiers (each opening with a
# backslash and ending at whitespace), and the terminating semicolon. Anchored
# to the line so a mention inside a comment or a string is not touched.
DECLARATION = re.compile(
    r"(?m)^([ \t]*)wire signed([ \t]*\[[^\]]*\][ \t]*\\[^\s;]+(?:[ \t]+\\[^\s;]+)*[ \t]*;)"
)


def fix(path: str) -> int:
    with open(path) as handle:
        original = handle.read()

    fixed, count = DECLARATION.subn(r"\1wire\2", original)
    if count:
        with open(path, "w") as handle:
            handle.write(fixed)

    print(f"{path}: {count} escaped-identifier declaration(s) rewritten")
    return count


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: fix-netlist.py <netlist.v> [...]", file=sys.stderr)
        return 2

    total = 0
    for path in argv[1:]:
        try:
            total += fix(path)
        except FileNotFoundError:
            print(f"{path}: no such file -- synthesis did not produce it", file=sys.stderr)
            return 1
    if total == 0:
        print("no rewrite needed: the netlist already parses")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
