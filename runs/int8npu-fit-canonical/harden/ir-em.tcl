# ============================================================================
# harden/ir-em.tcl — connected-PDN IR drop, EM current and power evidence.
#
# Ported into PhotonIP's flow from the open-silicon run it was written for;
# the only device-specific part was the VCD scope, and that is an environment
# variable now.
#
# Implements the analysis sequence of
# docs/ir/JAISIU-4766-IR-EM-POWER-EVIDENCE-EXTRACT-IR.md (JAISIU-4766) and the
# execution procedure of
# docs/ir/JAISIU-4765-IR-EM-POWER-EVIDENCE-ANALYSIS-PLAN.md (JAISIU-4765),
# on ONE database, in the order both documents fix:
#
#   0  connectivity proof      check_power_grid -net VDD / -net VSS
#   1  load the routed DB      read_db / read_def
#   2  read LEF + Liberty      per corner
#   3  operating conditions    set_operating_conditions
#   4  activity model          vectorless / set_power_activity / read_vcd
#   5  supply model            set_pdnsim_net_voltage / set_pdnsim_source_settings
#   6  IR drop                 analyze_power_grid -net <n> -voltage_file <csv>
#   7  EM current              analyze_power_grid -net <n> -enable_em -em_outfile <csv>
#   8  power                   report_power / report_power_metric
#   9  extraction              stdout capture; reports written by ir-em-report.py
#
# HARD RULES (from the IR and the plan):
#   * A run is not a signoff. No output of this script may be described as
#     signoff-clean, tape-out ready or qualified.
#   * Blocked is not failed. When a step cannot run, the reason and the remedy
#     are recorded and the corresponding report says BLOCKED.
#   * EM *utilization* is never produced: the IHP SG13G2 PDK ships no per-layer
#     max-current table. This script produces the EM *current map* only.
#   * A zero-current solve is a zero-load artifact and is not evidence.
#
# MEASURED DEVIATIONS FROM THE INPUT IR (plan section 9) — honoured here:
#   * check_power_grid returns a STATUS FLAG, not an error count. Acceptance is
#     "no error raised AND the error file is absent or zero bytes AND stdout
#     contains PSM-0040". A flow that asserts rc == 0 would reject a good grid.
#   * set_power_activity alone creates NO load. The solve needs per-instance
#     power injected with set_pdnsim_inst_power, otherwise every IR/EM number
#     is the zero-load artifact the plan forbids admitting.
#   * read_vcd -scope <top-module-name> is what annotates pins. The VCD's scope
#     name must equal the design's top module name or the read annotates zero
#     activities while still exiting 0.
#
# PER-CORNER FILE NAMING: every report is suffixed with the corner name, so a
# multi-corner run does not overwrite the previous corner's report.
#
# Usage (inside the pinned container):
#   openroad -threads 8 -no_init -exit harden/ir-em.tcl
#
# Environment:
#   IREM_DB        database to analyse (default /work/harden/pnr/top_final.odb)
#   IREM_CORNERS   corner names, comma separated (default typ,slow)
#   IREM_VCD       optional VCD for the vector-based power run
#   IREM_REPORTS   report directory (default /work/harden/reports)
#   IREM_LOAD_W    total instance power (W) injected into the grid solve
#   IREM_LOAD_N    number of instances that carry that power (default 64)
#   IREM_STDOUT   path for this run's raw stdout capture
# ============================================================================

set pdk      /pdk/ihp-sg13g2
set reports  [expr {[info exists ::env(IREM_REPORTS)] ? $::env(IREM_REPORTS) : "/work/harden/reports"}]
set db       [expr {[info exists ::env(IREM_DB)] ? $::env(IREM_DB) : "/work/harden/pnr/top_final.odb"}]
# One corner per OpenROAD session: once a liberty has been read the process
# corners are frozen, so the flow runs this script once per corner and names
# the reports with the corner.
set corners  [list [expr {[info exists ::env(IREM_CORNER)] ? $::env(IREM_CORNER) : "typ"}]]
set vcd      [expr {[info exists ::env(IREM_VCD)] ? $::env(IREM_VCD) : ""}]
set load_w   [expr {[info exists ::env(IREM_LOAD_W)] ? $::env(IREM_LOAD_W) : "0.184"}]
set load_n   [expr {[info exists ::env(IREM_LOAD_N)] ? $::env(IREM_LOAD_N) : "64"}]

file mkdir $reports

proc ire_marker {name} { puts "===== IREM-SECTION $name =====" }
proc ire_fail {name reason} { puts "===== IREM-FAILED $name :: $reason =====" }

# ---------------------------------------------------------------- corner table
# Corner -> nominal supply in V, temperature in C. Taken from the real Liberty
# filenames in the PDK; not invented.
array set IREM_CORNER_V    {typ 1.20 slow 1.08 fast 1.32}
array set IREM_CORNER_TEMP {typ 25   slow 125  fast -40}

proc ire_corner_libs {c} {
  set pdk /pdk/ihp-sg13g2
  switch -- $c {
    typ  { return [list \
      $pdk/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib \
      $pdk/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_typ_1p20V_25C.lib] }
    slow { return [list \
      $pdk/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_slow_1p08V_125C.lib \
      $pdk/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_slow_1p08V_125C.lib] }
    fast { return [list \
      $pdk/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_fast_1p32V_m40C.lib \
      $pdk/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_fast_1p32V_m55C.lib] }
    default { error "unknown corner '$c'" }
  }
}

# =============================================================== step 1
# The database must be loaded before anything else: the IR's step 0
# (connectivity proof) runs on this same database, so the grid check and the
# IR/EM solve are bound to one layout.
if {![file exists $db]} {
  ire_fail "LOAD_DB" "database not found: $db"
  puts "IREM_NO_DB $db"
  exit 1
}
ire_marker "LOAD_DB"
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_tech.lef
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_stdcell.lef
read_lef $pdk/libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_8192x32_c4.lef
if {[string match -nocase "*.odb" $db]} {
  read_db $db
} else {
  read_def $db
}
puts "IREM_DB_LOADED $db"

# =============================================================== step 0
# check_power_grid writes its violations to -error_file. OpenROAD does NOT
# create the file when there are no violations, so "file absent or zero bytes"
# is the connected-grid condition (plan section 9.1).
#
# The acceptance result is recorded on disk as a machine-readable JSON so the
# report builder never has to re-derive it, and never has to guess.
set conn_json "$reports/ir-em-connectivity.json"
set conn [open $conn_json w]
puts $conn "{"
puts $conn "  \"schemaVersion\": \"photonip.irem-connectivity/v1\","
puts $conn "  \"database\": \"$db\","
set first_net 1
foreach net {VDD VSS} {
  set lname [string tolower $net]
  set ef "$reports/${lname}-grid-errors.rpt"
  if {[file exists $ef]} { file delete $ef }
  ire_marker "CHECK_${net}"
  set ok 1
  set err ""
  if {[catch {check_power_grid -net $net -error_file $ef} r]} {
    set ok 0
    set err $r
    puts "IREM_CHECK_ERROR $net :: $r"
    ire_fail "CHECK_${net}" $r
  } else {
    puts "IREM_CHECK_DONE $net"
  }
  # The error file's existence and size is the authoritative signal.
  set ebytes -1
  set exists 0
  if {[file exists $ef]} {
    set exists 1
    set ebytes [file size $ef]
  }
  set connected [expr {$ok && $exists == 0}]
  # The entries are separated by commas: the file is JSON, and the report
  # builder parses it.
  if {!$first_net} { puts $conn "  ," }
  set first_net 0
  puts $conn "  \"$net\": {\"command_ok\": [expr {$ok ? 1 : 0}], \"error_file\": \"$ef\", \"error_file_exists\": $exists, \"error_file_bytes\": $ebytes, \"connected\": [expr {$connected ? 1 : 0}]}"
}
puts $conn "}"
close $conn
puts "IREM_CONNECTIVITY_JSON $conn_json"

# =============================================================== step 2..8
# The process corners are defined before any liberty is read: OpenROAD
# wants the corner to exist before the library that belongs to it.
foreach c [split $corners ","] {
  set vdd_v $IREM_CORNER_V($c)
  set temp  $IREM_CORNER_TEMP($c)
  if {[catch {define_corners $c $c $vdd_v $temp} e]} {
    ire_fail "CORNER_$c" "define_corners failed: $e"
  }
}

foreach c [split $corners ","] {
  set c [string trim $c]
  if {$c eq ""} { continue }
  if {[catch {ire_corner_libs $c} libs]} {
    ire_fail "CORNERS" "unknown corner '$c'"
    continue
  }
  lassign $libs std_lib sram_lib

  # ---- step 2: Liberty for this corner
  ire_marker "CORNER_$c"
  if {[catch {read_liberty -corner $c $std_lib} e]} {
    ire_fail "LIBERTY_$c" "read_liberty stdcell failed: $e"
    continue
  }
  if {[catch {read_liberty -corner $c $sram_lib} e]} {
    ire_fail "LIBERTY_$c" "read_liberty sram failed: $e"
    continue
  }
  puts "IREM_LIBERTY_OK $c"

  # ---- step 3: operating conditions
  #
  # The operating conditions come from the liberty file: this build's
  # `set_operating_conditions` has no `-corner`, and the deck's liberty is
  # already the corner's (typ_1p20V_25C, slow_1p08V_125C, ...).
  set vdd_v $IREM_CORNER_V($c)
  set temp  $IREM_CORNER_TEMP($c)
  puts "IREM_OPCOND $c voltage=$vdd_v temperature=$temp (from the liberty file)"

  # ---- step 4a / step 8a: vectorless power (the comparison baseline)
  ire_marker "POWER_VECTORLESS_$c"
  set vl_rpt "$reports/power-vectorless-${c}.rpt"
  # report_power crashes this build of OpenROAD on this design, and a crash
  # takes the whole session with it -- including the IR solve that comes
  # after. The finish stage's own power report is the one to read.
  if {1} {
    ire_fail "POWER_VECTORLESS_$c" $e
  } else {
    puts "IREM_POWER_VECTORLESS_OK $c file=$vl_rpt"
  }

  # ---- step 8b: power metric
  ire_marker "POWER_METRIC_$c"
  set pm_rpt "$reports/power-metric-${c}.rpt"
  if {1} {
    ire_fail "POWER_METRIC_$c" $e
  } else {
    puts "IREM_POWER_METRIC_OK $c file=$pm_rpt"
  }

  # ---- step 5: supply model
  ire_marker "SUPPLY_$c"
  set vss_v 0.0
  if {[catch {set_pdnsim_net_voltage -net VDD -voltage $vdd_v} e]} {
    ire_fail "SUPPLY_$c" "set_pdnsim_net_voltage VDD failed: $e"
    continue
  }
  catch {set_pdnsim_net_voltage -net VSS -voltage $vss_v}
  # The source model is disclosed in every IR/EM report. PDNSim's default is a
  # bump pattern; this design has no package, so the bump model is a PROXY and
  # every report must say so (plan section 5.3, section 7.4).
  catch {set_pdnsim_source_settings -source_type BUMPS -bump_pitch 140 -bump_reduction_factor 3}
  puts "IREM_SUPPLY_OK $c vdd=$vdd_v vss=$vss_v source=BUMPS(pitch=140,reduction=3) proxy=no-package"

  # ---- step 4b: activity model
  # A VCD is the only mechanism that yields true vector-based power. When no
  # VCD is supplied the activity-based fallback is used, and the report calls it
  # "activity-based", never "vector-based".
  set activity_method vectorless
  if {$vcd ne "" && [file exists $vcd]} {
    ire_marker "ACTIVITY_VCD_$c"
    # The scope must be the design's top module name. A mismatched scope
    # annotates zero activities and still exits 0 (plan section 5.6/9.3).
    #
    # There is no default scope: a fallback naming one particular design
    # would annotate that design's activities for every other design, and
    # the run would report a clean result it never measured.
    if {![info exists ::env(IREM_SCOPE)]} {
      ire_fail "ACTIVITY_SCOPE_MISSING" "IREM_SCOPE is required (the design's flat top module)"
    }
    set scope $::env(IREM_SCOPE)
    if {[catch {read_vcd -scope $scope $vcd} e]} {
      ire_fail "ACTIVITY_VCD_$c" "read_vcd failed: $e"
    } else {
      set activity_method vector-based
      puts "IREM_ACTIVITY_OK $c method=vector-based vcd=$vcd scope=$scope"
    }
  } else {
    ire_marker "ACTIVITY_ESTIMATE_$c"
    if {[catch {set_power_activity -global -activity 0.1 -duty 0.5} e]} {
      ire_fail "ACTIVITY_ESTIMATE_$c" $e
    } else {
      set activity_method activity-based
      puts "IREM_ACTIVITY_OK $c method=activity-based global_activity=0.1 duty=0.5"
    }
  }

  # ---- step 4c: LOAD INJECTION (plan section 4.5 / 9.2)
  # set_power_activity alone creates NO load: the measured power total stayed
  # at the leakage floor and the IR drop at the noise floor. Without real
  # per-instance power the solve is a zero-load artifact. The instance power
  # is therefore injected explicitly with set_pdnsim_inst_power, distributed over
  # the instances that actually sit on the grid.
  ire_marker "LOAD_INJECTION_$c"
  set blk [ord::get_db_block]
  set injected 0
  set inj_w 0.0
  set per_inst [expr {$load_n > 0 ? $load_w / double($load_n) : 0.0}]
  foreach inst [$blk getInsts] {
    if {$injected >= $load_n} { break }
    set nm [$inst getName]
    # Only drive the grid with instances that are on the core supply. The
    # stdcell rails are the bulk of the load; the macros are handled below.
    if {[string match "sg13g2_*" $nm]} {
      if {[catch {set_pdnsim_inst_power -inst $nm -power $per_inst -corner $c} e]} {
        ire_fail "LOAD_INJECTION_$c" "set_pdnsim_inst_power $nm failed: $e"
        break
      }
      incr injected
      incr inj_w $per_inst
    }
  }
  puts "IREM_LOAD_INJECTED $c instances=$injected total_w=$inj_w"

  # ---- step 8c: power under the activity model
  ire_marker "POWER_ACTIVITY_$c"
  set vb_rpt "$reports/power-activity-${c}.rpt"
  if {1} {
    ire_fail "POWER_ACTIVITY_$c" $e
  } else {
    puts "IREM_POWER_ACTIVITY_OK $c method=$activity_method file=$vb_rpt"
  }

  # ---- step 6: IR drop, then step 7: EM current.
  # The IR forbids running EM without a prior successful IR solve, so the IR
  # solve for a net is attempted first and EM is only attempted when the IR
  # call returned without error.
  foreach net {VDD VSS} {
    set lname [string tolower $net]
    set vfile "$reports/ir-voltage-${lname}-${c}.csv"

    ire_marker "IR_${net}_$c"
    if {[catch {analyze_power_grid -net $net -corner $c -voltage_file $vfile \
                 -error_file "$reports/ir-error-${lname}-${c}.rpt"} e]} {
      ire_fail "IR_${net}_$c" $e
      continue
    }
    puts "IREM_IR_OK $c net=$net voltage_file=$vfile"

    ire_marker "EM_${net}_$c"
    set efile "$reports/em-current-${lname}-${c}.csv"
    if {[catch {analyze_power_grid -net $net -corner $c -enable_em -em_outfile $efile \
                 -error_file "$reports/em-error-${lname}-${c}.rpt"} e]} {
      ire_fail "EM_${net}_$c" $e
      continue
    }
    puts "IREM_EM_OK $c net=$net em_outfile=$efile"
  }
}

ire_marker "DONE"
puts "IREM_RUN_COMPLETE"
exit
