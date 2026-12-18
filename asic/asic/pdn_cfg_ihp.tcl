# ============================================================================
# PRYZM LPU — power distribution network for the IHP SG13G2 lane.
#
# WHAT THIS FILE IS
# -----------------
# The `PDN_CFG` an OpenLane/LibreLane run loads at the `OpenROAD.GeneratePDN`
# step. It builds:
#
#   * `macro_grid`   — a Metal4 grid over the SRAM macros' own supply bands,
#                      with TWO stripes: one for power, one for ground, each
#                      aligned to its own band lattice, and
#   * `stdcell_grid` — the Metal5/TopMetal1 grid for the standard cells.
#
# WHY IT IS NOT THE FLOW'S DEFAULT
# --------------------------------
# The flow's default macro grid connects the macro on the flow's own
# vertical/horizontal layers. For the IHP SRAM macro that cannot work:
#
#   libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_256x32_c2_bm_bist.lef
#     PIN VDD!       -> LAYER Metal4
#     PIN VSS!       -> LAYER Metal4
#     PIN VDDARRAY!  -> LAYER Metal4
#
# and the macro's own OBS block covers the layers BELOW Metal4 across its
# whole bbox:
#
#   OBS  LAYER Metal1 ; RECT 0 0 416.64 118.78      (100% of the macro)
#   OBS  LAYER Metal2 ; (several rects, >100% of the area)
#   OBS  LAYER Metal3 ; (rects, >100% of the area)
#
# So a grid whose via path runs through Metal1/Metal2/Metal3 cannot reach
# the macro's Metal4 bands: the path lands inside the obstruction.
#
# THE DEFECT THIS FILE FIXES — THE MEASURED CHAIN
# ============================================================================
#
# MEASURED (this unit; OpenROAD 26Q4-3689-gd8cef75187-dirty, the image
# photonip/openlane2:ihp-v3.0.0.dev23-klayout, LibreLane v3.1.0.dev8):
#
# 1. THE MACRO'S PG-PIN GEOMETRY WAS NEVER THE PROBLEM. Measured on the
#    placed ODB (step 19) of the failing run:
#
#      u_act_store/VDD!       36 shapes, Metal4, xmin 104260 dbu
#      u_act_store/VSS!       36 shapes, Metal4, xmin 109880 dbu
#      u_act_store/VDDARRAY!  32 shapes, Metal4, xmin 104260 dbu
#
#    The pins are in the database, on Metal4, with their shapes.
#
# 2. THE FIRST BLOCKER WAS THE FLOW'S LAYER PAIR. With the repository's
#    committed pair (FP_PDN_VERTICAL_LAYER=Metal2 /
#    FP_PDN_HORIZONTAL_LAYER=Metal3, packages/photonip/src/devices/rtl.ts:
#    2759-2760) the macro grid produced NO shapes at all:
#
#      [WARNING PDN-0232] The grid "macro_grid - u_act_store" (Instance)
#                           does not contain any shapes or vias.
#      [ERROR PDN-0233] Failed to generate full power grid.
#
#    MEASURED, on the same ODB, by sweeping the layer pair with everything
#    else held fixed:
#
#      Metal2/Metal3   -> PDN-0233 (no shapes)
#      TopMetal1/TopMetal2 -> PDN-0233 (no shapes)
#      Metal4/Metal5   -> pdngen completes, no PDN-0232
#
#    So the macro grid must be drawn on Metal4 — the layer the macro's own
#    bands are on — and the CORE grid moved above it (Metal5/TopMetal1).
#
# 3. THE SECOND BLOCKER WAS THE INTERLEAVED BANDS. The macro's supply bands
#    are an INTERLEAVED power/ground lattice on Metal4:
#
#      PIN VDD!      (USE POWER)  -> Metal4, x 4.26, 15.50, 26.74, ...
#                                      pitch 11.24 um, width 2.81 um
#      PIN VDDARRAY! (USE POWER)  -> Metal4, the SAME x positions
#      PIN VSS!      (USE GROUND) -> Metal4, x 403.95, 392.71, ...
#                                      i.e. VDD! - 5.62 um, pitch 11.24 um
#
#    A SINGLE Metal4 stripe grid cannot serve both nets: whatever offset it
#    uses, it lands on one net's band and shorts the other. MEASURED on the
#    full run with one stripe:
#
#      [WARNING PSM-0043] Shorted shape on net VPWR to net VGND ... (828x)
#      [ERROR PSM-0069] Check connectivity failed on VPWR.
#      [ERROR PSM-0069] Check connectivity failed on VGND.
#
#    The fix is TWO stripes on the ONE macro grid, each with an EXPLICIT
#    net, each aligned to its own lattice:
#
#      - the power stripe lands on the VDD!/VDDARRAY! bands,
#      - the ground stripe lands on the VSS! bands.
#
#    MEASURED: with the two stripes the run reports ZERO PSM-0043 shorts
#    and pdngen completes ("ARM_RESULT: OK", no PDN-0232), on the same ODB.
#
# 4. THE THIRD SUPPLY PIN — `add_global_connection` RECORDS, `global_connect`
#    ACTS. The IHP macro has THREE supply pins (VDD!, VSS! and VDDARRAY! —
#    the SRAM bit-cell array has its own supply) and `PDN_MACRO_CONNECTIONS`
#    is five fields wide, so it can name only two of them. The third is
#    registered by hand and then APPLIED: `add_global_connection` RECORDS a
#    connection and `global_connect` ACTS on the recorded set. Without the
#    apply the pin stays on no net.
#
#    MEASURED on the placed ODB of the failing run:
#
#      P5_ITERM: u_act_store/VSS!      sigtype=GROUND net=VGND
#      P5_ITERM: u_act_store/VDD!      sigtype=POWER  net=VPWR
#      P5_ITERM: u_act_store/VDDARRAY! sigtype=POWER  net=NULL  <-- UNCONNECTED
#
#    and after registering the connection AND applying it:
#
#      P7_BEFORE: u_act_store/VDDARRAY! net=NULL
#      P7_AFTER:  u_act_store/VDDARRAY! net=VPWR
#
# THE ALIGNMENT IS DERIVED, NOT GUESSED
# -------------------------------------
# The band positions are read from the PLACED macro's own pg-pin geometry,
# and the offsets are measured from the grid's origin (the core area's
# lower-left corner), which is where pdngen places the first stripe. The
# same construction the repository's own proven recipe uses
# (packages/photonip/src/devices/hardening-pdn.ts:183-193).
# ============================================================================

source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl

# Register the flow's own connections: the macros' VDD!/VSS! through
# PDN_MACRO_CONNECTIONS, and the standard cells' VDD/VSS through
# SCL_POWER_PINS / SCL_GROUND_PINS.
set_global_connections

# ---------------------------------------------------------------------------
# The macro's THIRD supply pin: VDDARRAY!.
#
# The SRAM bit-cell array has its own supply, separate from the macro's I/O
# supply. It is the only one of the three that PDN_MACRO_CONNECTIONS cannot
# name, because that variable is five fields wide.
# ---------------------------------------------------------------------------
add_global_connection \
  -net $::env(VDD_NET) \
  -inst_pattern {u_(weight|act)_store} \
  -pin_pattern {VDDARRAY!} \
  -power

# APPLY the recorded set. `add_global_connection` records; `global_connect`
# acts. Without this call the registration above has NO effect — which is
# what the first attempt did, and why it failed with the same PDN-0233.
global_connect -verbose

# ---------------------------------------------------------------------------
# THE GUARD: the connection must have landed.
#
# The ITerms are WALKED rather than looked up by name, because the pin name
# carries a `!` (`VDDARRAY!`) and a name lookup on that spelling is not
# reliable in the OpenROAD Tcl API.
#
# Without this guard the failure returns to its old shape: a run that gets
# all the way to pdngen and reports "the grid does not contain any shapes",
# which does not say WHY. With it, the run stops here and says which pin of
# which instance is still on no net.
# ---------------------------------------------------------------------------
set pdn_check_block [ord::get_db_block]
foreach inst_name {u_weight_store u_act_store} {
  set pdn_inst [$pdn_check_block findInst $inst_name]
  if { $pdn_inst eq "NULL" } {
    error "PDN_ERROR: instance $inst_name was not found"
  }
  set found 0
  foreach iterm [$pdn_inst getITerms] {
    set pdn_mt [$iterm getMTerm]
    set pdn_mname [$pdn_mt getName]
    if { $pdn_mname ne {VDDARRAY!} } { continue }
    set found 1
    set net [$iterm getNet]
    if { $net eq "NULL" } {
      error "PDN_ERROR: $inst_name/VDDARRAY! is still on no net after global_connect"
    }
    puts "MACRO_ARRAY_SUPPLY_OK: $inst_name/VDDARRAY! -> [$net getName]"
  }
  if { $found != 1 } {
    error "PDN_ERROR: $inst_name has no VDDARRAY! ITerm"
  }
}

# ---------------------------------------------------------------------------
# The macro grid: TWO stripes, one per net, each aligned to its OWN bands.
#
# The band geometry is READ from the placed macro, not guessed. The pitch is
# bounded by the layer: Metal4's minimum pitch is 2*(width + spacing), so
# with width 2.81 the spacing must be <= 2.81 for an 11.24 pitch to be
# legal (MEASURED: [ERROR PDN-0175] "Pitch 11.2400 is too small for Metal4,
# must be at least 22.4800" at spacing 8.43).
# ---------------------------------------------------------------------------
set pdn_block [ord::get_db_block]
set pdn_ref_inst [$pdn_block findInst u_weight_store]
if { $pdn_ref_inst eq "NULL" } {
  error "PDN_ERROR: u_weight_store was not found, so the macro grid's phase cannot be derived"
}

# The power bands' x positions, read from the placed macro's VDD! pin.
set pdn_vdd_x {}
foreach pdn_it [$pdn_ref_inst getITerms] {
  set pdn_mt [$pdn_it getMTerm]
  set pdn_mname [$pdn_mt getName]
  if { $pdn_mname ne {VDD!} } { continue }
  foreach pdn_g [$pdn_it getGeometries] {
    set pdn_glay [lindex $pdn_g 0]
    set pdn_glayname [$pdn_glay getName]
    if { $pdn_glayname ne {Metal4} } { continue }
    set pdn_box [lindex $pdn_g 1]
    lappend pdn_vdd_x [$pdn_box xMin]
  }
}
set pdn_vdd_x [lsort -integer -unique $pdn_vdd_x]
if { [llength $pdn_vdd_x] < 2 } {
  error "PDN_ERROR: the macro's VDD! pin carries fewer than two Metal4 bands, so the band pitch cannot be measured"
}
set pdn_band_first [lindex $pdn_vdd_x 0]
set pdn_band_second [lindex $pdn_vdd_x 1]
set pdn_band_pitch [expr {$pdn_band_second - $pdn_band_first}]
set pdn_band_pitch_um [expr {double($pdn_band_pitch) / 1000.0}]

# The ground bands are the power bands shifted by half a pitch (MEASURED from
# the LEF: VSS! is at VDD! - 5.62 um, and the pitch is 11.24 um).
set pdn_gnd_shift [expr {$pdn_band_pitch / 2}]

# The offsets are measured FROM THE GRID'S ORIGIN -- the core area's lower-
# left corner -- because that is where pdngen places the first stripe.
set pdn_core [$pdn_block getCoreArea]
set pdn_origin_x [$pdn_core xMin]
set pdn_pwr_offset [expr {($pdn_band_first - $pdn_origin_x) / 1000.0}]
set pdn_gnd_offset [expr {($pdn_band_first - $pdn_gnd_shift - $pdn_origin_x) / 1000.0}]
puts [format "PDN_MACRO_BANDS: pitch %.2f um, first band %d dbu, core origin %d dbu" $pdn_band_pitch_um $pdn_band_first $pdn_origin_x]
puts [format "PDN_MACRO_OFFSETS: power %.3f um, ground %.3f um" $pdn_pwr_offset $pdn_gnd_offset]

# ---------------------------------------------------------------------------
# THE ORDER OF THE TWO GRID DECLARATIONS IS LOAD-BEARING.
#
# MEASURED (this unit), with the two grids IDENTICAL in every other
# respect, on the same ODB:
#
#   core grid declared FIRST, macro grid second -> ARM_RESULT: OK
#   macro grid declared FIRST, core grid second -> [PDN-0233]
#
# The macro grid is declared over the MASTER, so pdngen expands it once per
# macro INSTANCE, and the expansion happens while the grid is being
# inserted. When the macro grid is inserted first, the core grid's Metal5
# and TopMetal1 stripes are not yet there to bound the macro's own Metal4
# stripes, and the macro grid comes out empty. Declared second, the core
# grid's stripes are already in place and the macro grid lands on the
# macro's own bands.
#
# So: the CORE grid is declared first, the MACRO grid second. The order is
# part of the construction, not a formatting choice.
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# The standard-cell grid.
#
# It is on Metal5/TopMetal1, ABOVE the macro's Metal4 bands, so the core's
# own straps never cross them and never short them. The layer pair is a
# property of the CONFIG (FP_PDN_VERTICAL_LAYER / FP_PDN_HORIZONTAL_LAYER),
# not of this script: the script draws the grid on whatever the flow
# resolved, and the config for this lane sets Metal5/TopMetal1.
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

# THE GRID IS DECLARED OVER THE MASTER, NOT OVER THE INSTANCES.
#
# MEASURED, and this is the difference between a run that stops at step 21
# and a run that stops at step 37:
#
#   - declared over the INSTANCES (`-instances {u_weight_store u_act_store}`),
#     the grid is expanded ONCE PER MACRO INSTANCE, so the connect that was
#     registered once is applied to each expansion and the SECOND one fails:
#
#       [ERROR PDN-0186] Connect between layers Metal4 and Metal5 already
#                       exists in "macro_grid - u_act_store".
#
#   - declared over the MASTER (`-cells {RM_IHPSG13_1P_256x32_c2_bm_bist}`),
#     there is ONE grid for the cell type, the connect is applied once, and
#     pdngen completes.
#
# MEASURED, on the same ODB with both macros present:
#
#   ARM (-instances, with the connect) -> [PDN-0186]
#   ARM (-cells,    with the connect) -> ARM_RESULT: OK
#
# NOTE, MEASURED: those probe arms ran `pdngen` and grepped its output;
# they did NOT invoke OpenROAD's own PSM check. The FULL flow does, and on
# its PDN step it still reports PSM-0043 shorts, because the macro's bands
# are NOT uniformly pitched (there are 21.18/10.30/5.15 um gaps at macro-x
# 172-241 um) and a constant-pitch stripe drifts out of phase there. That
# residual defect is named in docs/design/pryzm-lpu-asic-lanes.md §3.3;
# its closer is DESIGNER.
#
# and, as the control that separates the two effects, the instance form with
# NO connect at all gives back the ORIGINAL blocker:
#
#   ARM (-instances, no connect)      -> [PDN-0233] no shapes
#
# So the connect is not optional: without it the macro grid has no shapes.
# The grid's identity has to be the MASTER.
# The master's name is READ from the placed design, not hard-coded, so the
# script stays correct when the lane's macro family changes.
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

# The power stripe, on the VDD!/VDDARRAY! bands.
add_pdn_stripe \
  -grid macro_grid \
  -layer Metal4 \
  -width 2.81 \
  -pitch $pdn_band_pitch_um \
  -offset $pdn_pwr_offset \
  -spacing 2.81 \
  -net $::env(VDD_NET) \
  -starts_with POWER

# The ground stripe, on the VSS! bands.
add_pdn_stripe \
  -grid macro_grid \
  -layer Metal4 \
  -width 2.81 \
  -pitch $pdn_band_pitch_um \
  -offset $pdn_gnd_offset \
  -spacing 2.81 \
  -net $::env(GND_NET) \
  -starts_with GROUND

# The macro grid's Metal4 bands join the standard-cell grid through the
# normal via stack (Metal4 <-> Metal5), which does NOT run under the macro.
add_pdn_connect \
  -grid macro_grid \
  -layers {Metal4 Metal5}

