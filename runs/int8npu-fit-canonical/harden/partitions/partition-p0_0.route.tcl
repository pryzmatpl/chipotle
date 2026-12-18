read_db /work/harden/pnr/partition-p0_0.placed.odb
global_route -guide_file /work/harden/pnr/partition-p0_0.route.guide -allow_congestion -congestion_iterations 10
write_db /work/harden/pnr/partition-p0_0.routed.odb
write_def /work/harden/pnr/partition-p0_0.routed.def
puts "PARTITION_ROUTE_DONE p0_0"
exit
