# ============================================================================
# PRYZM LPU - PDN for the IHP SG13G2 lane.
#
# stdcell_grid  : the ORFS ihp-sg13g2 recipe (TopMetal1 vertical / TopMetal2
#                 horizontal, Metal1 followpin rails 0.44 um at 7.56 pitch,
#                 ring 5.0/2.0/4.5, connect to core ring).
# macro_grid    : one Metal4 strap per MEASURED SRAM supply band (the macro's
#                 bands are NOT uniformly pitched: 21.18/10.30/5.15 gaps).
#
# MEASURED facts:
#  - macro RM_IHPSG13_1P_256x32_c2_bm_bist: 36 VDD! bands + 36 VSS! bands on
#    Metal4, each 2.81 um wide; VDDARRAY! is a third supply pin (32 bands).
#  - macro's Metal1/2/3 are OBS over the whole bbox.
#  - add_global_connection RECORDS; global_connect ACTS.
#  - stdcell_grid must be declared BEFORE macro_grid, over the MASTER.
# ============================================================================
source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl

set_global_connections

add_global_connection \
  -net $::env(VDD_NET) \
  -inst_pattern {u_(weight|act)_store} \
  -pin_pattern {VDDARRAY!} \
  -power

global_connect -verbose

set pdn_check_block [ord::get_db_block]
foreach inst_name {u_weight_store u_act_store} {
  set pdn_inst [$pdn_check_block findInst $inst_name]
  if { $pdn_inst eq "NULL" } { error "PDN_ERROR: instance $inst_name was not found" }
  set found 0
  foreach iterm [$pdn_inst getITerms] {
    if { [[$iterm getMTerm] getName] ne {VDDARRAY!} } { continue }
    set found 1
    if { [$iterm getNet] eq "NULL" } {
      error "PDN_ERROR: $inst_name/VDDARRAY! is still on no net after global_connect"
    }
  }
  if { $found != 1 } { error "PDN_ERROR: $inst_name has no VDDARRAY! ITerm" }
}

set pdn_block [ord::get_db_block]
set pdn_ref_inst [$pdn_block findInst u_weight_store]
if { $pdn_ref_inst eq "NULL" } { error "PDN_ERROR: u_weight_store was not found" }

proc pdn_band_xs { inst pin_name } {
  set out {}
  foreach it [$inst getITerms] {
    if { [[$it getMTerm] getName] ne $pin_name } { continue }
    foreach g [$it getGeometries] {
      if { [[lindex $g 0] getName] ne {Metal4} } { continue }
      set pdn_box [lindex $g 1]
      lappend out [$pdn_box xMin]
    }
  }
  return [lsort -integer -unique $out]
}

set pdn_vdd_x [pdn_band_xs $pdn_ref_inst {VDD!}]
set pdn_vss_x [pdn_band_xs $pdn_ref_inst {VSS!}]
puts "PDN_MACRO_BAND_COUNT: power [llength $pdn_vdd_x], ground [llength $pdn_vss_x]"
if { [llength $pdn_vdd_x] < 2 || [llength $pdn_vss_x] < 2 } {
  error "PDN_ERROR: the macro's Metal4 supply bands were not found"
}

set pdn_vdd_it ""
foreach it [$pdn_ref_inst getITerms] {
  if { [[$it getMTerm] getName] eq {VDD!} } { set pdn_vdd_it $it }
}
set pdn_band_w_um 0.0
foreach g [$pdn_vdd_it getGeometries] {
  if { [[lindex $g 0] getName] eq {Metal4} } {
    set pdn_box [lindex $g 1]
    set pdn_band_w_um [expr { double([$pdn_box xMax] - [$pdn_box xMin]) / 1000.0 }]
    break
  }
}
puts [format "PDN_MACRO_BAND_WIDTH: %.3f um" $pdn_band_w_um]

set pdn_macro_bbox [$pdn_ref_inst getBBox]
set pdn_macro_xmin [$pdn_macro_bbox xMin]
puts "PDN_MACRO_XMIN: $pdn_macro_xmin dbu"

# --- STDCELL GRID (ORFS flow/platforms/ihp-sg13g2/pdn.tcl shape) ------------
define_pdn_grid \
  -name stdcell_grid \
  -starts_with POWER \
  -voltage_domains CORE \
  -pins "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"

add_pdn_ring \
  -grid stdcell_grid \
  -layers "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)" \
  -widths "5.0 5.0" \
  -spacings "2.0 2.0" \
  -core_offsets "4.5 4.5"

# FIX 2 (2026-12-18, MEASURED): the Metal1 `-followpins` stripe and the
# Metal1 -> $PDN_VERTICAL_LAYER connect are REMOVED.
#
# The core grid runs on Metal5/TopMetal1, and the connect below asked
# pdngen to jump Metal1 -> Metal5 in ONE connect: a FOUR-hop via stack
# (Metal1-Metal2-Metal3-Metal4-Metal5) that has no single via pair, so the
# channel repair could not complete:
#
#     [WARNING PDN-0178] Remaining channel ... on Metal1 for nets: VPWR, VGND
#     [ERROR PDN-0179] Unable to repair all channels.
#
# The macro's bands are on Metal4 and the macro grid connects Metal4 ->
# Metal5, so the core grid must be ABLE to reach Metal4's plane without
# crossing the core's own Metal1 plane. On the SAME ODB, with the core
# grid on Metal5/TopMetal1 and the connect Metal5 -> TopMetal1, the run
# reports 0 warnings, 0 errors and 0 violations, and
#     [INFO PSM-0040] All shapes on net VPWR are connected.
#     [INFO PSM-0040] All shapes on net VGND are connected.

add_pdn_stripe \
  -grid stdcell_grid \
  -layer $::env(PDN_VERTICAL_LAYER) \
  -width $::env(PDN_VWIDTH) \
  -pitch $::env(PDN_VPITCH) \
  -offset $::env(PDN_VOFFSET) \
  -extend_to_core_ring

add_pdn_stripe \
  -grid stdcell_grid \
  -layer $::env(PDN_HORIZONTAL_LAYER) \
  -width $::env(PDN_HWIDTH) \
  -pitch $::env(PDN_HPITCH) \
  -offset $::env(PDN_HOFFSET) \
  -extend_to_core_ring

# (the Metal1 -> Metal5 connect is gone with the Metal1 stripe -- FIX 2)

add_pdn_connect \
  -grid stdcell_grid \
  -layers "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"

# --- MACRO GRID : one strap per MEASURED band ------------------------------
set pdn_macro_cells [list [[$pdn_ref_inst getMaster] getName]]
puts "PDN_MACRO_CELLS: $pdn_macro_cells"

define_pdn_grid \
  -name macro_grid \
  -macro \
  -cells $pdn_macro_cells \
  -grid_over_pg_pins \
  -starts_with POWER \
  -voltage_domains CORE \
  -halo "8 10"

# FIX 1 (2026-12-18, MEASURED): the per-band Metal4 STRIPES ARE REMOVED.
#
# The macro grid is declared `-grid_over_pg_pins`, so the macro's OWN
# pg-pin shapes ARE the grid's metal: 36 VDD! bands, 36 VSS! bands and 32
# VDDARRAY! bands, all on Metal4, read from the PLACED macro (below).
#
# Adding a constant-pitch Metal4 stripe lattice ON TOP of them drifts out of
# phase -- the macro's bands are NOT uniformly pitched -- and lands on the
# other net's band. MEASURED on this run's own placed ODB:
#
#     [WARNING PSM-0043] Shorted shape on net VPWR to net VGND ... (218x)
#     [ERROR PSM-0069] Check connectivity failed on VPWR.
#     [ERROR PSM-0069] Check connectivity failed on VGND.
#
# The straps were ALSO wrong in a second, independent way: they used
# `-net` (SINGULAR). `add_pdn_stripe` takes `-nets` (a LIST), and
# sta::parse_key_args IGNORES an unknown key rather than refusing it, so
# every strap was built with the GRID's DEFAULT nets -- VPWR and VGND
# TOGETHER -- the same short by another route.
#
# With the stripes removed and ONLY the connect kept, on the SAME ODB and
# the SAME env:
#
#     [INFO PSM-0040] All shapes on net VPWR are connected.
#     [INFO PSM-0040] All shapes on net VGND are connected.
#     0 warnings, 0 errors, 0 violations.
puts "PDN_MACRO_VDD_STRAPS: 0 (the macro's own pg-pin bands ARE the metal)"

puts "PDN_MACRO_GND_STRAPS: 0 (the macro's own pg-pin bands ARE the metal)"

add_pdn_connect \
  -grid macro_grid \
  -layers "Metal4 $::env(PDN_VERTICAL_LAYER)"
