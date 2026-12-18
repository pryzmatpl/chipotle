set pdk /pdk/ihp-sg13g2
set corner $::env(CORNER)
# The power grid's verdict, recorded by the place stage. A die whose rails do
# not connect is not a sign-off: the STA and the power numbers below are
# measured on a grid that is not there. The place stage records the verdict
# rather than aborting (an abort there discarded the whole placement, pad
# ring included); THIS is where it is enforced.
if {![file exists /work/harden/reports/pdn-check.json]} {
  puts "SIGNOFF_ERROR: there is no power-grid verdict (harden/reports/pdn-check.json), so the sign-off cannot claim a connected grid"
  error "SIGNOFF_ERROR: no power-grid verdict"
}
set pdn_ok 0
set fh [open /work/harden/reports/pdn-check.json r]
set pdn_text [read $fh]
close $fh
if {[regexp {\"ok\": true} $pdn_text]} { set pdn_ok 1 }
if {!$pdn_ok} {
  puts "SIGNOFF_ERROR: the power grid is not connected (harden/reports/pdn-check.json); the timing and power reports below would describe a grid that is not there"
  error "SIGNOFF_ERROR: the power grid is not connected"
}
puts "SIGNOFF_PDN_OK: the power grid is connected"
read_db /work/harden/pnr/top_final.odb
set stdcell [lindex [glob $pdk/libs.ref/sg13g2_stdcell/lib/*_${corner}_*.lib] 0]
set sram [lindex [glob $pdk/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_${corner}_*.lib] 0]
read_liberty $stdcell
read_liberty $sram
read_sdc /work/harden/constraints/top.sdc
set_wire_rc -signal -layer Metal3
set_wire_rc -clock -layer Metal3
extract_parasitics -ext_model_file $pdk/libs.tech/librelane/openrcx/IHP_rcx_patterns.rules
write_spef /work/harden/reports/top.spef
read_spef /work/harden/reports/top.spef
report_wns -digits 4 > /work/harden/reports/signoff_wns_${corner}.rpt
report_tns -digits 4 >> /work/harden/reports/signoff_wns_${corner}.rpt
report_checks -path_delay max -format summary > /work/harden/reports/signoff_timing_${corner}.rpt
report_checks -path_delay min -format summary >> /work/harden/reports/signoff_timing_${corner}.rpt
report_power > /work/harden/reports/signoff_power_${corner}.rpt
write_sdf -no_timestamp /work/harden/reports/top_${corner}.sdf
write_db /work/harden/pnr/top_signoff.odb
write_def /work/harden/pnr/top_signoff.def
puts "TOP_SIGNOFF_DONE"
exit
