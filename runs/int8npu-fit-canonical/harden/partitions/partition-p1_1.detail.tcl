read_db /work/harden/pnr/partition-p1_1.routed.odb
detailed_route -output_drc /work/harden/reports/partition-p1_1.drc.rpt -droute_end_iter 8 -verbose 1
write_db /work/harden/pnr/partition-p1_1.detail.odb
write_def /work/harden/pnr/partition-p1_1.detail.def
puts "PARTITION_DETAIL_DONE p1_1"
exit
