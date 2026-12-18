set pdk /pdk/ihp-sg13g2
read_db /work/harden/pnr/top_routed_sig.odb
detailed_route -output_drc /work/harden/reports/top_drc.rpt -droute_end_iter 8 -verbose 1
# The GEOMETRY is written first, and the netlist last.
#
# OpenROAD 2024-12-08 can segfault in the TritonRoute teardown, and the crash
# has been observed in the middle of a write: the file being written is left
# truncated and every later command in the script never runs. Which file gets
# that fate depended on the order of the writes, and the order that was here
# wrote the NETLIST first -- so the crash cost the DEF and the ODB, which is
# the geometry the whole downstream flow (the finish, the sign-off and the
# GDS) is built from. A routed die that exists only as a truncated netlist is
# not a routed die.
#
# So: the DEF and the ODB go first, and each write is guarded so that a crash
# in one of them cannot take the others with it. The netlist is written last
# because it is the only one of the three the STA stage can do without, and a
# truncated netlist is detected and deleted rather than allowed to poison the
# next stage.
set _df_ok 1
if {[catch {write_def /work/harden/pnr/top_detail.def} _df_msg]} {
  puts "DETAIL_DEF_WRITE_FAILED: $_df_msg"
  set _df_ok 0
}
if {[catch {write_db /work/harden/pnr/top_detail.odb} _db_msg]} {
  puts "DETAIL_ODB_WRITE_FAILED: $_db_msg"
  set _df_ok 0
}
if {$_df_ok} {
  puts "TOP_DETAIL_GEOMETRY_OK: top_detail.def and top_detail.odb are written"
}
# The netlist: written last, and deleted if it is truncated.
if {[catch {write_verilog /work/harden/pnr/top_detail.v} _v_msg]} {
  puts "DETAIL_NETLIST_WRITE_FAILED: $_v_msg"
}
if {![file exists /work/harden/pnr/top_detail.v]} {
  puts "DETAIL_NETLIST_MISSING"
} elseif {![regexp {endmodule} [exec tail -n 40 /work/harden/pnr/top_detail.v]]} {
  puts "DETAIL_NETLIST_TRUNCATED"
  file delete -force /work/harden/pnr/top_detail.v
}
if {$_df_ok} {
  puts "TOP_DETAIL_DONE"
} else {
  puts "TOP_DETAIL_FAILED: the routed geometry was not written"
}
exit
