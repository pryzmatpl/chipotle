read_db /work/harden/pnr/partition-p0_0.routed.odb
detailed_route -output_drc /work/harden/reports/partition-p0_0.drc.rpt -droute_end_iter 8 -verbose 1
write_db /work/harden/pnr/partition-p0_0.detail.odb
write_def /work/harden/pnr/partition-p0_0.detail.def
puts "PARTITION_DETAIL_DONE p0_0"
exit
