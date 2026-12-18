set pdk /pdk/ihp-sg13g2
read_db /work/harden/pnr/top_placed.odb
global_route -guide_file /work/harden/pnr/top.route.guide -allow_congestion -congestion_iterations 10
write_db /work/harden/pnr/top_routed.odb
write_def /work/harden/pnr/top_routed.def
puts "TOP_ROUTE_DONE"
exit
