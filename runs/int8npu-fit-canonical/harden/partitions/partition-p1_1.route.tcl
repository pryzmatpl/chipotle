read_db /work/harden/pnr/partition-p1_1.placed.odb
global_route -guide_file /work/harden/pnr/partition-p1_1.route.guide -allow_congestion -congestion_iterations 10
write_db /work/harden/pnr/partition-p1_1.routed.odb
write_def /work/harden/pnr/partition-p1_1.routed.def
puts "PARTITION_ROUTE_DONE p1_1"
exit
