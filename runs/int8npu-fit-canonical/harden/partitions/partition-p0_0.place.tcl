set pdk /pdk/ihp-sg13g2
if {[file exists /work/harden/placement-overrides.tcl]} { source /work/harden/placement-overrides.tcl }
# The placement density, defaulted the same way the whole-die script
# defaults it.
#
# The partition script USES the density (global_placement -density) and
# did not DEFINE it, so every partition's place stage died on
# "can't read PLACEMENT_DENSITY: no such variable". The whole-die
# script defines it; a partition is a whole-die script over a smaller
# region, and it has to define it too.
#
# The density leaves room for the CLOCK TREE.
#
# The tree is built after the placement, and it is built INSIDE the
# partition, so a partition of flops gets a tree that is a large
# fraction of it. The tree of a partition of 2000 flops is a few
# hundred buffers, and at the whole die's 0.40 the partition's cells
# alone fill the box and the tree has nowhere to go: the placement
# overflowed at 97% and the placer diverged -- "GPL-0305, RePlAce
# diverged at newStepLength".
#
# The partition's density is therefore LOWER than the whole die's, so
# that the cells and the tree together sit at the density the whole
# die uses.
if {![info exists PLACEMENT_DENSITY]} { set PLACEMENT_DENSITY 0.30 }
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_tech.lef
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_stdcell.lef
read_lef $pdk/libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_8192x32_c4.lef
read_lef $pdk/libs.ref/sg13g2_io/lef/sg13g2_io.lef
read_liberty /pdk/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib
read_liberty /pdk/ihp-sg13g2/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_typ_1p20V_25C.lib
read_verilog /work/harden/pnr/partition-p0_0/partition-p0_0.netlist.v
# The partition's netlist declares the PARTITION as its top module, not
# the whole-die flat top: the splitter names each cut after its own id
# (module p0_0 (...)), because that is what it wrote -- a netlist
# holding only this partition's cells, with the partition's boundary as
# its ports. Linking the whole-die flat top here asks OpenROAD for a
# module the file does not contain, and it reports the whole-die name
# as "not a verilog module" -- which is exactly true, of that file.
link_design p0_0
# The die is the PLAN's die here, and that is KNOWN TO BE WRONG for a
# design whose synthesis grew.
#
# MEASURED 2026-12-17, on the PRYZM NPU: the plan's core was 3.62 x 13.22 mm
# (47.86 mm2) and the measured core was 9.634 x 13.511 mm (130.16 mm2) --
# the synthesis made the design 2.7x larger than the floorplan assumed. The
# partition grid, the partition regions AND this die all come from the plan,
# so they are consistent with each other and all of them are too small for
# the cells: the partition's cells do not fit the region it was given.
#
# Sourcing harden/physical-die.tcl (the measured die) here ALONE would NOT
# fix it: the partition's region is still the plan's region, so the die and
# the region would disagree, and the stitch would place fragments at
# coordinates that no longer belong to the die they are stitched into.
#
# The fix has to move all three together: the grid, the regions and the net
# list split must be re-derived from the MEASURED core, after the
# measurement, not from the plan's floor before it. That is recorded as the
# first item of the NPU attack (see
# docs/design/int8npu-place-failure-diagnosis.md), and it is deliberately
# NOT half-applied here: a die and a region that disagree is a worse failure
# than one that is consistently too small.
set die_w 3200
set die_h 3470
set core_x 260
set core_y 260
set core_w [expr {$die_w - 2 * $core_x}]
set core_h [expr {$die_h - 2 * $core_y}]
initialize_floorplan -die_area [list 0 0 $die_w $die_h] -core_area [list $core_x $core_y [expr {$core_x + $core_w}] [expr {$core_y + $core_h}]] -site CoreSite
make_tracks Metal1 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal2 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal3 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal4 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal5 -x_pitch 0.48 -y_pitch 0.42
make_tracks TopMetal1 -x_pitch 3.28 -y_pitch 3.28 -x_offset 1.64 -y_offset 1.64
make_tracks TopMetal2 -x_pitch 4 -y_pitch 4 -x_offset 2 -y_offset 2
read_sdc /work/harden/constraints/top.sdc
# The partition's own region, in the die's coordinates. Everything this
# partition places is inside it, and everything another partition places
# is outside it.
set partition_x 260
set partition_y 260
set partition_w 732.67
set partition_h 983.335
puts "PARTITION_REGION [list $partition_x $partition_y [expr {$partition_x + $partition_w}] [expr {$partition_y + $partition_h}]]"
# The boundary pins are placed BEFORE the placement: they are FIXED
# points on the partition's edge, and the placer has to route to them.
# A pin placed after the placement would be outside the placed region.
place_pin -pin_name "b0" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.02083333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b1" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.02083333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b2" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.06250000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b3" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.06250000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b4" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.10416667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b5" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.10416667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b6" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.14583333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b7" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.14583333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b8" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.18750000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b9" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.18750000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b10" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.22916667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b11" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.22916667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b12" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.27083333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b13" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.27083333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b14" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.31250000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b15" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.31250000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b16" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.35416667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b17" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.35416667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b18" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.39583333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b19" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.39583333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b20" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.43750000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b21" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.43750000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b22" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.47916667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b23" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.47916667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b24" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.52083333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b25" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.52083333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b26" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.56250000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b27" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.56250000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b28" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.60416667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b29" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.60416667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b30" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.64583333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b31" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.64583333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b32" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.68750000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b33" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.68750000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b34" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.72916667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b35" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.72916667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b36" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.77083333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b37" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.77083333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b38" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.81250000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b39" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.81250000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b40" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.85416667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b41" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.85416667 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b42" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.89583333 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b43" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.89583333 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b44" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.93750000 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b45" -layer Metal1 -location [list [expr {round($partition_w * 1000 * 0.93750000 / 5) * 5 / 1000.0}] [expr {$partition_h - 10}]] -pin_size {20 20} -placed_status
place_pin -pin_name "b46" -layer Metal1 -location [list [expr {$partition_w - 10}] [expr {round($partition_h * 1000 * 0.97916667 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "clk" -layer Metal1 -location [list 10 [expr {round($partition_h * 1000 * 0.17730496 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "rst_n" -layer Metal1 -location [list 10 [expr {round($partition_h * 1000 * 0.51063830 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
place_pin -pin_name "irq" -layer Metal1 -location [list 10 [expr {round($partition_h * 1000 * 0.84397163 / 5) * 5 / 1000.0}]] -pin_size {20 20} -placed_status
global_placement -density $PLACEMENT_DENSITY -routability_driven
detailed_placement
set_wire_rc -signal -layer Metal3
set_wire_rc -clock -layer Metal3
set_max_fanout 12 [current_design]
set_max_transition 0.8 [current_design]
repair_design
# The clock tree is BUILT here, the way the whole-die flow builds it.
#
# A partition is given the clock as a port -- the clock reaches it from
# the die's source, the way it reaches every other partition -- and a
# port is not a tree. Without a tree the clock drives the partition's
# flops directly, the fanout is the whole partition, and the clock
# transition is a timing failure the STA would report.
#
# The whole-die script builds the tree with the same buffers, so the
# partition's tree matches the die's.
clock_tree_synthesis -buf_list {sg13g2_buf_1 sg13g2_buf_2 sg13g2_buf_4 sg13g2_buf_8} -root_buf sg13g2_buf_16 -clk_nets {clk} -sink_clustering_enable
# The clock nets are repaired the way the whole-die flow repairs them:
# a partition's clock reaches it from the same source, and an
# unrepaired clock tree is a timing failure the STA would report.
repair_clock_nets
detailed_placement
filler_placement {sg13g2_fill_1 sg13g2_fill_2 sg13g2_fill_4 sg13g2_fill_8}
write_db /work/harden/pnr/partition-p0_0.placed.odb
write_def /work/harden/pnr/partition-p0_0.placed.def
puts "PARTITION_PLACE_DONE p0_0"
exit
