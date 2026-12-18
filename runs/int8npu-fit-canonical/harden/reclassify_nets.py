"""Reclassify undriven top-level tie nets in the OpenROAD database.

The top-level inout pads are tied to `1'bz` in the flat reference top, which
OpenROAD represents as an undriven `zero_` net with signal type GROUND.
TritonRoute refuses to route GROUND nets. The net is not a power net in this
reference, so set it to SIGNAL before detailed routing.
"""
from openroad import Tech, Design

SRC = "/work/harden/pnr/top_routed.odb"
DST = "/work/harden/pnr/top_routed_sig.odb"

tech = Tech()
design = Design(tech)
design.readDb(SRC)
block = design.getBlock()
changed = 0
for name in ("zero_", "one_"):
    net = block.findNet(name)
    if net is None:
        continue
    before = net.getSigType()
    if before != "SIGNAL":
        net.setSigType("SIGNAL")
        changed += 1
    print(f"{name}: {before} -> {net.getSigType()}")
design.writeDb(DST)
print(f"reclassified {changed} net(s) -> {DST}")
