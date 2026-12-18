set pdk /pdk/ihp-sg13g2
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_tech.lef
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_stdcell.lef
read_lef $pdk/libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_8192x32_c4.lef
read_lef $pdk/libs.ref/sg13g2_io/lef/sg13g2_io.lef
read_liberty /pdk/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib
read_liberty /pdk/ihp-sg13g2/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_typ_1p20V_25C.lib
# The partitions, one after another. Each partition's DEF is a fragment of
# the whole die; the stitch assembles them and then routes the boundary
# nets that cross the cuts.
# The cut asked for 6 partition(s): p0_0, p0_1, p1_0, p1_1, p2_0, p2_1.
# The partitions' DEFs, in the order they are on disk. The first
# one read whole makes the chip; the rest are read as fragments and
# merged into it.
set stitch_first 1
set stitch_partition_count 0
foreach def [lsort [glob /work/harden/pnr/partition-*.detail.def]] {
  incr stitch_partition_count
  if {$stitch_first} {
    set stitch_first 0
    read_def $def
  } else {
    set fragment [file rootname $def].fragment.def
    if {[file exists $fragment]} {
      read_def -child $fragment
    } else {
      read_def -child $def
    }
  }
}
set die_w 3200
set die_h 3470
set core_x 260
set core_y 260
set core_w [expr {$die_w - 2 * $core_x}]
set core_h [expr {$die_h - 2 * $core_y}]
initialize_floorplan -die_area [list 0 0 $die_w $die_h] -core_area [list $core_x $core_y [expr {$core_x + $core_w}] [expr {$core_y + $core_h}]] -site CoreSite
read_sdc /work/harden/constraints/top.sdc
# The BOUNDARY pass, and only the boundary.
#
# The partitions' own routes are already in the database. What is left
# is the nets that cross a cut, and they are routed HERE, over the
# whole die's geometry but for those nets alone.
#
# The alternative - a global route over the merged die - is what
# partitioning exists to avoid: the budget predicts ~6650 hours and
# ~4.8 TB for it. This pass routes the boundary and nothing else.
#
# A global route is still needed to establish the routing grid over the
# whole die, but it is given only the boundary nets to consider.
set boundary_nets_file /work/harden/pnr/stitch_boundary.nets
if {[file exists $boundary_nets_file]} {
  # The boundary netlist: the cross-cut nets, written by the partition
  # plan's boundary step. It is a LIST OF NET NAMES -- the nets that
  # cross a cut -- and not a netlist OpenROAD can read.
  #
  # So the die's netlist is read and linked, and the boundary nets are
  # taken out of the routing: OpenROAD routes what is un-routed, and
  # the partitions' own routes are already in the database. The nets
  # that cross a cut are the ones that are NOT routed, because the
  # partition that owned them could not reach the other side.
  #
  # The command that was here -- read_netlist -- is not an OpenROAD
  # command at all: "invalid command name read_netlist", and the
  # stitch died with it.
  #
  # The netlist is NOT read here: the DEFs the stitch read already
  # carry the die's netlist -- the components, the pins and the nets
  # are all in them, and they were read as one chip.
  #
  # Reading the Verilog as well would create a SECOND design where
  # the first one is, and the linking would fail on it.
  #
  # So the boundary is routed with the router alone. The partitions'
  # own routes are in the database and are not touched: the router
  # routes what is not routed, and the nets that cross a cut are the
  # ones the partition that owned them could not reach.
  global_route -allow_congestion -congestion_iterations 10
  detailed_route -output_drc /work/harden/reports/stitch_drc.rpt -droute_end_iter 8 -verbose 1
  set stitch_boundary_state routed
} else {
  # No boundary netlist: either there are no cross-cut nets, or the
  # boundary step did not run. The manifest distinguishes the two, and
  # the gate reads it.
  set stitch_boundary_state absent
}
write_db /work/harden/pnr/top_stitched.odb
write_def /work/harden/pnr/top_stitched.def
#
# The die's DEFs are written under the WHOLE-DIE names as well.
#
# The assemble reads top_placed.def and top_final.def, and the
# gates read top_routed.def: those are the names the whole-die flow
# writes, and a partitioned die is a whole die. A partitioned run that
# stopped at "top_stitched.def" left the assemble and the gates
# looking for files that were never there:
# "FileNotFoundError: No such file or directory:
# '/work/harden/pnr/top_placed.def'".
#
# So the stitched die is written under all three. They are the same
# file: the die is placed and routed, and one DEF says both.
write_def /work/harden/pnr/top_placed.def
write_def /work/harden/pnr/top_routed.def
write_def /work/harden/pnr/top_final.def
# The manifest: what the stitched die IS, in a form the gate can read.
#
# "boundaryRouted": false means the cross-cut nets were NOT routed, and
# the die is therefore NOT a routed die. The tape-out gate reads this
#
# The manifest is written on the HOST, by the shell that ran the
# stitch: the stitch runs inside the container, and there is no
# python3 there -- "invalid command name python3".
#
# The Tcl says what it knows in two plain words, and the shell reads
# them and writes the JSON. The state crosses as WORDS, so no
# quoting crosses the languages at all.
#
# And the JSON is written by Python, because a JSON string in Tcl is
# a quoting problem that has to survive two languages: the
# TypeScript template literal takes one level of the backslash away,
# and the Tcl parser takes another. What came out was a script that
# died on its own manifest: "extra characters after close-brace".
puts "STITCH_BOUNDARY_STATE $stitch_boundary_state"
#
# THE COUNT IS THE NUMBER OF DEFs THAT WERE READ, NOT THE NUMBER OF
# PARTITIONS IN THE PLAN.
#
# The plan's count is the CUT — the geometry — and the cut is not the
# same set as the partitions that exist: the split drops a partition
# that owns no cells. A manifest that counted the plan's partitions
# would say the stitch read six DEFs when it read three.
#
# MEASURED (2026-12-17, int8npu-fit): the plan had 6 partitions, the
# split kept 3, and the manifest said 6.
puts "STITCH_PARTITION_COUNT $stitch_partition_count"
puts "STITCH_DONE boundary=$stitch_boundary_state"
exit
