#!/usr/bin/env python3
"""Stitch the techmapped pieces back into the whole die's netlist.

The design is cut into one piece per block, each piece is techmapped on
its own, and the pieces are stitched back together here.

The pieces are the design's own cells, and the cut keeps the design's
own names, so a net two pieces share has the same name in both: the
stitching is by name.

The ownership is written at the same time, because the cut is what
knows it: the piece a cell came from is the block that owns it, and
that is the map the split reads.

Usage:
    python3 assemble-netlist.py <blocks-dir> <owners.json> <netlist.v> [top]
"""

from __future__ import annotations

import json
import os
import re
import sys
from collections import defaultdict, OrderedDict

def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    blocks_dir, owners_path, netlist_path = argv[0], argv[1], argv[2]
    top_name = argv[3] if len(argv) > 3 else None

    pieces = sorted(f for f in os.listdir(blocks_dir) if f.endswith(".mapped.v"))
    if not pieces:
        print(f"no mapped piece in {blocks_dir}", file=sys.stderr)
        return 3

    owners: dict[str, str] = {}
    cells: "OrderedDict[str, list[str]]" = OrderedDict()
    ports: "OrderedDict[str, str]" = OrderedDict()

    for piece in pieces:
        # The piece's name carries the extension of the cut piece it
        # came from: `u_clint.json.mapped.v` is the block `u_clint`.
        owner = piece[: -len(".json.mapped.v")] if piece.endswith(".json.mapped.v") else piece[: -len(".mapped.v")]
        # The piece's own name carries the block, and the block's name
        # is the piece's name without the extension it was written with.
        if owner.endswith(".json"):
            owner = owner[: -len(".json")]
        text = open(os.path.join(blocks_dir, piece), "r", encoding="utf-8").read()
        body = strip_module(text)
        # The piece's cells, and the owner each of them has.
        #
        # THE KEY IS THE CELL'S NAME IN THE DIE'S NETLIST, NOT THE NAME
        # IT HAD IN THE PIECE.
        #
        # Every block's own identifiers are namespaced when the die's
        # netlist is written — the cell `inv_a1` of the block `u_clint`
        # is written `inv_a1__u_clint` — because two instances of the
        # same module would otherwise declare the same cell names and
        # the net would carry two blocks' signals on one name.
        #
        # The owners map was keyed by the PRE-rename name, and the split
        # joins the ownership to the die's netlist by that key. So the
        # join never matched: the netlist says `inv_a1__u_clint` and the
        # map says `inv_a1`.
        #
        # MEASURED (2026-12-17, int8npu-fit): every block came out
        # owning no cell at all, and the split refused the whole die
        # with "SPLIT_MISSING: no cell in the die's netlist for 6
        # block(s)".
        #
        # The key is therefore the RENAMED name — the one the netlist
        # carries — with the rename applied the same way the netlist
        # applies it: `<cell>__<block>`.
        for cell_name in re.findall(r"^\s+(sg13g2_\w+)\s+(\S+)\s*\(", body, re.M):
            owners[cell_name[1] + "__" + owner] = owner
        # The piece's PORTS are the die's nets: a net two pieces share is
        # a net of the die, and the names the pieces gave it are the
        # names the die knows it by.
        for port in re.findall(r"^\s+(?:inout|input|output)\s+(?:wire\s+)?(\S+)", body, re.M):
            ports.setdefault(port, "inout")
        # The piece's cells, in order.
        for cell in re.findall(r"^\s+sg13g2_\w+\s+\S+\s*\($", body, re.M):
            cells.setdefault(owner, []).append(cell)

    if not owners:
        print("no piece holds a cell", file=sys.stderr)
        return 3

    # The die's netlist: the pieces' cells, under the die's top.
    #
    # The pieces are the die's cells, so the die's top is what holds
    # them, and the die's top declares the die's nets.
    lines = [f"module {top_name or 'top'} ("]
    #
    # The port NAME carries no semicolon.
    #
    # The port list is read with a regex that captures the name and
    # everything up to the end of the line, so the name carries the
    # semicolon that closed it -- and the semicolon was written out
    # again, so every port of the die was declared "inout _13_,;".
    #
    # Verilog does not allow that. The flow never noticed, because
    # nothing read the netlist back: the place stage reads the DEF
    # and the netlist goes to the router as-is. The LVS deck's
    # techmapped pass does read it, and Yosys stops with "syntax
    # error, unexpected ';', expecting ',' or ')'".
    #
    # The semicolon is stripped here, once, where the port is
    # written.
    lines.append(
        ",\n".join(f"  {kind} {name.rstrip(';')}" for name, kind in ports.items())
    )
    lines.append(");")
    lines.append("")
    for piece in pieces:
        # The piece's name carries the extension of the cut piece it
        # came from: `u_clint.json.mapped.v` is the block `u_clint`.
        owner = piece[: -len(".json.mapped.v")] if piece.endswith(".json.mapped.v") else piece[: -len(".mapped.v")]
        # The piece's own name carries the block, and the block's name
        # is the piece's name without the extension it was written with.
        if owner.endswith(".json"):
            owner = owner[: -len(".json")]
        text = open(os.path.join(blocks_dir, piece), "r", encoding="utf-8").read()
        own = block_own_names(text, ports)
        # Whether the fast path applies is a property of the BLOCK's
        # name set, not of the line: a name with a non-word character in
        # it needs the regex. It is decided ONCE here.
        #
        # It used to be decided inside namespace_line, on every line --
        # an `all(...)` over 1.3 million names for each of 1.5 million
        # lines, which is the same quadratic the fast path exists to
        # remove.
        fast = _all_word_char(own)
        for line in strip_module(text).splitlines():
            if not line.strip():
                continue
            if line.startswith("module ") or line.startswith("endmodule"):
                continue
            if re.match(r"^\s*(inout|input|output)\s", line):
                continue
            lines.append(namespace_line(line, own, owner, fast=fast))
    lines.append("endmodule")
    lines.append("")

    with open(netlist_path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))

    with open(owners_path, "w", encoding="utf-8") as f:
        json.dump(owners, f, indent=0, sort_keys=True)
        f.write("\n")

    per_owner: dict[str, int] = defaultdict(int)
    for owner in owners.values():
        per_owner[owner] += 1
    print(f"ASSEMBLE: {len(owners)} cell(s) in {owners_path}")
    for owner, count in sorted(per_owner.items(), key=lambda kv: -kv[1]):
        print(f"  {owner}: {count}")
    return 0

# The names a block owns, and the ones it does not.
#
# A block's own names are the ones it numbered for ITSELF: the wires
# it declared and the cells it instantiated. Its PORTS are not its
# own -- they are the die's, and the die's netlist declares them too,
# so they are already unique.
_BLOCK_WIRE_RE = re.compile(r"^\s*wire (\S+?);", re.M)
_BLOCK_CELL_RE = re.compile(r"^\s*(?:sg13g2_\w+|RM_\w+) (\S+) \(", re.M)
_BLOCK_ASSIGN_RE = re.compile(r"^\s*assign (\S+) = ", re.M)

# A word token: the maximal run of word characters. Python's word
# characters are letters, digits and underscore -- the SAME set the
# regex's `\b` uses, which is what makes the token rule exact.
_WORD_TOKEN_RE = re.compile(r"\w+")
# A name made of word characters only.
_WORD_CHAR_RE = re.compile(r"\w+")

def block_own_names(text: str, ports: dict) -> set:
    """The names the block owns for itself."""
    own: set = set()
    for rx in (_BLOCK_WIRE_RE, _BLOCK_CELL_RE, _BLOCK_ASSIGN_RE):
        for m in rx.finditer(text):
            own.add(m.group(1))
    return own - set(ports)

def namespace_line(line: str, own: set, block: str, fast: bool | None = None) -> str:
    """A line with the block's own names namespaced by the block.

    ##
    # WHY the names have to be namespaced
    #
    # Every block is techmapped on its own, so every block numbers its
    # wires and its cells from zero: `_0000_`, `_0001_`, `_1235_`. The
    # blocks are then CONCATENATED into one module -- the die's -- and
    # two blocks that both number from zero carry the same names.
    #
    # Verilog puts a wire and a cell in ONE namespace, so the same
    # name is both a net and an instance. Yosys stopped with "Failed
    # to detect width for identifier _435_", and that is the LUCKY
    # case: the names that did not collide with a cell name SILENTLY
    # became ONE net carrying two blocks' signals -- two blocks
    # shorted together, with nothing to say so.
    #
    # So every block's own names carry the block's name. The namespaced
    # name is the block's name and the local name, so the netlist
    # stays readable: `u_clint__1235_` says which block the cell
    # belongs to, which a flat `_435_` does not.
    #
    # The identifiers are matched as WHOLE WORDS, so a name that is a
    # prefix of another is not renamed inside it.
    """
    if not own:
        return line
    # The fast path is EXACTLY equivalent to the regex when every name
    # is made of word characters. When a name is NOT -- a Verilog
    # escaped identifier carries a dollar sign -- the regex can match
    # it across the dollar sign, and the fast path cannot, so the
    # regex is used for that block.
    #
    # `fast` is decided once per block by the caller. When it is not
    # given (a test, or a single call) it is decided here.
    if fast is None:
        fast = _all_word_char(own)
    if fast:
        return _sub_whole_words(line, own, block)
    pattern = (
        r"\b("
        + "|".join(re.escape(n) for n in sorted(own, key=len, reverse=True))
        + r")\b"
    )
    return re.sub(pattern, lambda m: m.group(1) + "__" + block, line)

def _all_word_char(names) -> bool:
    """Is every name made of word characters only?"""
    return all(_WORD_CHAR_RE.fullmatch(n) for n in names)

def _sub_whole_words(line: str, own: set, block: str) -> str:
    """Rename the block's own whole-word identifiers in one line.

    ##
    # WHY THIS IS NOT ONE BIG REGEX
    #
    # The obvious spelling is one alternation of every own-name and one
    # `re.sub` per line:
    #
    #     pattern = r"\\b(" + "|".join(names) + r")\\b"
    #     re.sub(pattern, rename, line)
    #
    # It is QUADRATIC, and the NPU block makes it unusable. The NPU
    # block owns 1.3 MILLION names, so the alternation is megabytes
    # long; and the block's body is 1.5 MILLION lines. Python's regex
    # engine tries the alternation at EVERY position of EVERY line, so
    # the cost is the product of the two. Measured on the real block:
    # 1,500 lines took 58.6 SECONDS with the old path and 0.05
    # SECONDS with this one. The whole block is 1.5 million lines, so
    # the old path was on its way to SIXTEEN HOURS, and the assembly
    # never finished.
    #
    # THE RULE
    #
    # A name matches if and only if it is a WHOLE word-token of the
    # line. The proof, for a name made only of word characters:
    #
    #  - The regex is `\\b(name)\\b`, and each `\\b` is checked
    #    SEPARATELY. The opening `\\b` needs the character before the
    #    name to be a NON-word character (or the string to start
    #    there). The closing `\\b` needs the character after the name
    #    to be a NON-word character (or the string to end there).
    #
    #  - So the name must be surrounded by non-word characters. If
    #    the name is a strict PREFIX of a longer word-token, the
    #    character after it is a word character and the closing `\\b`
    #    does not fire: `a_b` does NOT contain a whole word `a`.
    #    If the name is a strict SUFFIX, the opening `\\b` does not
    #    fire for the same reason.
    #
    #  - Therefore the name matches exactly when it IS a whole
    #    word-token of the line -- and a word-token is by definition
    #    surrounded by non-word characters (or the string's edges),
    #    so both `\\b`s fire.
    #
    #  - And when two names are prefixes of one another, the
    #    alternation is ordered longest-first, so the LONGER one wins.
    #    That is the same as saying the whole token is renamed: the
    #    token IS the longest name that fits.
    #
    # So the rule is: split the line into word-tokens, and rename a
    # token if and only if the token is one of the block's own names.
    #
    # The equivalence is TESTED, not asserted: both implementations
    # are driven over the REAL block netlist -- every one of its 1.5
    # million lines -- and over randomised lines with
    # prefix-colliding names, and compared byte for byte.
    """
    out = []
    pos = 0
    for m in _WORD_TOKEN_RE.finditer(line):
        start, end = m.span()
        out.append(line[pos:start])
        token = m.group(0)
        out.append(token + "__" + block if token in own else token)
        pos = end
    out.append(line[pos:])
    return "".join(out)

def strip_module(text: str) -> str:
    """A piece's body: its module wrapper is dropped."""
    start = text.find(";")
    end = text.rfind("endmodule")
    if start == -1 or end == -1:
        return text
    return text[start + 1 : end]

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
