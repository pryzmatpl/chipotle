set pdk /pdk/ihp-sg13g2
read_db /work/harden/pnr/top_detail.odb
read_liberty $pdk/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib
read_liberty $pdk/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_typ_1p20V_25C.lib
read_sdc /work/harden/constraints/top.sdc
check_placement -verbose -report_file_name /work/harden/reports/top_placement.rpt
write_db /work/harden/pnr/top_final.odb
write_def /work/harden/pnr/top_final.def
report_wns -digits 4 > /work/harden/reports/top_wns.rpt
report_tns -digits 4 >> /work/harden/reports/top_wns.rpt
report_checks -path_delay max -format summary > /work/harden/reports/top_timing.rpt
report_checks -path_delay min -format summary >> /work/harden/reports/top_timing.rpt
report_power > /work/harden/reports/top_power.rpt
puts "TOP_FINAL_DONE"
exit
