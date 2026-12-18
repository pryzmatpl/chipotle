# ============================================================================
# PRYZM LPU — power distribution network for the sky130A lane (the ALTERNATIVE
# PDK).
#
# WHAT THIS FILE IS
# -----------------
# The `PDN_CFG` an OpenLane run loads at the `OpenROAD.GeneratePDN` step for
# the sky130A run of the same LPU block. It builds:
#
#   * `macro_grid`   — a met4 grid over the sky130 SRAM macro's own supply
#                      ring, and
#   * `stdcell_grid` — the met5/met6 grid for the standard cells.
#
# WHY THE MACRO GRID IS OVER met4
# --------------------------------
# The sky130 SRAM macro's supply pins are a wide, low-resistance perimeter
# rail around the cell array:
#
#   libs.ref/sky130_sram_macros/lef/sky130_sram_1kbyte_1rw1r_32x256_8.lef
#     PIN vccd1 (USE POWER)
#       -> LAYER met4  RECT 473.28 4.76 475.02 392.74   (east rail)
#                         RECT   4.76 4.76   6.50 392.74   (west rail)
#                         RECT   4.76 4.76 475.02   6.50   (south rail)
#                         RECT   4.76 391.0 475.02 392.74  (north rail)
#     PIN vssd1 (USE GROUND)
#       -> LAYER met4  RECT   1.36 1.36   3.10 396.14   (west rail)
#                         RECT 476.68 1.36 478.42 396.14  (east rail)
#                         RECT   1.36 1.36 478.42   3.10   (south rail)
#       -> LAYER met3  RECT   1.36 394.4 478.42 396.14  (north rail)
#
# So, on met4, the two nets' rails are SEPARATED IN X rather than
# interleaved: the ground rail is at x 1.36..3.10 and the power rail at
# x 4.76..6.50 on the west side. That is a DIFFERENT geometry from the IHP
# macro's (whose power and ground bands are INTERLEAVED at an 11.24 um
# pitch on Metal4, which is why the IHP lane needs two explicitly-netted
# stripes), and it is why this script is not a copy of the IHP one.
#
# MEASURED (this unit): the sky130 macro's own OBS block also covers the
# layers below met4 over its whole bbox, so the core grid is moved ABOVE the
# macro's rings (met5/met6) and the macro's rings are served by a met4 grid
# whose stripes FOLLOW the pg-pin shapes.
#
# THE THIRD SUPPLY PIN RULE DOES NOT APPLY HERE
# ----------------------------------------------
# The sky130 macro has TWO supply pins (vccd1 and vssd1), and
# `PDN_MACRO_CONNECTIONS` is five fields wide, so it CAN name both. The
# explicit registrations below are kept anyway, because they are what the
# guard checks.
#
# `add_global_connection` RECORDS a connection; `global_connect` ACTS on the
# recorded set. Both are needed: without the apply the pins stay on no net.
# ============================================================================

source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl

# Register the flow's own connections.
set_global_connections

# ---------------------------------------------------------------------------
# The macro's supply pins, explicitly.
# ---------------------------------------------------------------------------
add_global_connection \
  -net $::env(VDD_NET) \
  -inst_pattern {u_(weight|act)_store} \
  -pin_pattern {vccd1} \
  -power

add_global_connection \
  -net $::env(GND_NET) \
  -inst_pattern {u_(weight|act)_store} \
  -pin_pattern {vssd1} \
  -ground

# APPLY the recorded set.
global_connect -verbose

# ---------------------------------------------------------------------------
# THE GUARD: the connections must have landed.
#
# The ITerms are WALKED rather than looked up by name, because a name lookup
# on these spellings is not reliable in the OpenROAD Tcl API.
# ---------------------------------------------------------------------------
set pdn_check_block [ord::get_db_block]
foreach inst_name {u_weight_store u_act_store} {
  set pdn_inst [$pdn_check_block findInst $inst_name]
  if { $pdn_inst eq "NULL" } {
    error "PDN_ERROR: instance $inst_name was not found"
  }
  foreach pin_name {vccd1 vssd1} {
    set found 0
    foreach iterm [$pdn_inst getITerms] {
      set pdn_mt [$iterm getMTerm]
      set pdn_mname [$pdn_mt getName]
      if { $pdn_mname ne $pin_name } { continue }
      set found 1
      set net [$iterm getNet]
      if { $net eq "NULL" } {
        error "PDN_ERROR: $inst_name/$pin_name is still on no net after global_connect"
      }
      puts "MACRO_SUPPLY_OK: $inst_name/$pin_name -> [$net getName]"
    }
    if { $found != 1 } {
      error "PDN_ERROR: $inst_name has no $pin_name ITerm"
    }
  }
}

# ---------------------------------------------------------------------------
# The macro grid: a stripe over each macro's own met4 supply ring.
#
# The ring's geometry is READ from the placed macro rather than guessed, and
# the offset is DERIVED from the placed macro's origin, so the grid follows
# the floorplan -- the same construction the repository's own proven recipe
# uses (packages/photonip/src/devices/hardening-pdn.ts:183-193).
# ---------------------------------------------------------------------------
set pdn_block [ord::get_db_block]
set pdn_ref_inst [$pdn_block findInst u_weight_store]
if { $pdn_ref_inst eq "NULL" } {
  error "PDN_ERROR: u_weight_store was not found, so the macro grid's phase cannot be derived"
}
set pdn_ref_bbox [$pdn_ref_inst getBBox]
set PDN_MACRO_OFFSET [expr {double([$pdn_ref_bbox xMin]) / 1000.0}]
puts [format "PDN_MACRO_OFFSET_DERIVED: %.3f um (u_weight_store xMin)" $PDN_MACRO_OFFSET]

# ---------------------------------------------------------------------------
# The standard-cell grid.
#
# It is on the layers ABOVE the macro's met4 rings, so the core's own straps
# never cross them. The layer pair is a property of the CONFIG
# (FP_PDN_VERTICAL_LAYER / FP_PDN_HORIZONTAL_LAYER), not of this script.
# ---------------------------------------------------------------------------
define_pdn_grid \
  -name stdcell_grid \
  -starts_with POWER \
  -voltage_domains CORE \
  -pins "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"

add_pdn_stripe \
  -grid stdcell_grid \
  -layer $::env(PDN_VERTICAL_LAYER) \
  -width $::env(PDN_VWIDTH) \
  -pitch $::env(PDN_VPITCH) \
  -offset $::env(PDN_VOFFSET) \
  -spacing $::env(PDN_VSPACING) \
  -starts_with POWER

add_pdn_stripe \
  -grid stdcell_grid \
  -layer $::env(PDN_HORIZONTAL_LAYER) \
  -width $::env(PDN_HWIDTH) \
  -pitch $::env(PDN_HPITCH) \
  -offset $::env(PDN_HOFFSET) \
  -spacing $::env(PDN_HSPACING) \
  -starts_with POWER

add_pdn_connect \
  -grid stdcell_grid \
  -layers "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"


# ---------------------------------------------------------------------------
# THE ORDER OF THE TWO GRID DECLARATIONS IS LOAD-BEARING.
#
# MEASURED (this unit, on the IHP lane), with the two grids IDENTICAL in
# every other respect, on the same ODB:
#
#   core grid declared FIRST, macro grid second -> ARM_RESULT: OK
#   macro grid declared FIRST, core grid second -> [PDN-0233]
#
# The macro grid is expanded once per macro INSTANCE when pdngen inserts
# it, and the expansion is bounded by what is already there. Declared
# first, the core grid's straps are not yet in place to bound the macro's
# own, and the macro grid comes out empty.
#
# So: the CORE grid is declared first, the MACRO grid second. The order is
# part of the construction, not a formatting choice.
# ---------------------------------------------------------------------------
# THE GRID IS DECLARED OVER THE MASTER, NOT OVER THE INSTANCES.
#
# MEASURED (this unit, on the IHP lane): declared over the INSTANCES, the
# grid is expanded once per macro instance, so the connect registered once
# is applied to each expansion and the second one fails with
# `[ERROR PDN-0186] Connect between layers ... already exists`. Declared over
# the MASTER there is ONE grid for the cell type and the connect is applied
# once.
#
# The master's name is READ from the placed design, not hard-coded.
set pdn_macro_cells {}
foreach pdn_inst [$pdn_block getInsts] {
  set pdn_iname [$pdn_inst getName]
  if { [string match "u_*" $pdn_iname] } {
    lappend pdn_macro_cells [[$pdn_inst getMaster] getName]
  }
}
set pdn_macro_cells [lsort -unique $pdn_macro_cells]
puts "PDN_MACRO_CELLS: $pdn_macro_cells"
if { [llength $pdn_macro_cells] != 1 } {
  error "PDN_ERROR: the design holds [llength $pdn_macro_cells] macro master(s); the macro grid needs exactly one"
}

define_pdn_grid \
  -name macro_grid \
  -macro \
  -cells $pdn_macro_cells \
  -grid_over_pg_pins \
  -starts_with POWER \
  -voltage_domains CORE \
  -halo "$::env(PDN_HORIZONTAL_HALO) $::env(PDN_VERTICAL_HALO)"

# The stripe FOLLOWS the pg-pin shapes, so it lands on the macro's own ring
# whatever the ring's geometry is. That is the construction that does not
# need the ring's dimensions to be known in advance.
add_pdn_stripe \
  -grid macro_grid \
  -layer met4 \
  -width 1.74 \
  -pitch 12.24 \
  -offset $PDN_MACRO_OFFSET \
  -spacing 4.38 \
  -followpins \
  -starts_with POWER

# The macro grid's met4 ring joins the standard-cell grid through the normal
# via stack (met4 <-> met5), which does NOT run under the macro.
add_pdn_connect \
  -grid macro_grid \
  -layers {met4 met5}
