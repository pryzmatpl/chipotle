set pdk /pdk/ihp-sg13g2
if {[file exists /work/harden/placement-overrides.tcl]} { source /work/harden/placement-overrides.tcl }
if {![info exists PLACEMENT_DENSITY]} { set PLACEMENT_DENSITY 0.40 }
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_tech.lef
read_lef $pdk/libs.ref/sg13g2_stdcell/lef/sg13g2_stdcell.lef
read_lef $pdk/libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_8192x32_c4.lef
# The I/O cells live in their own LEF: the pad ring cannot be built without
# it.
read_lef $pdk/libs.ref/sg13g2_io/lef/sg13g2_io.lef
read_liberty $pdk/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib
read_liberty $pdk/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_typ_1p20V_25C.lib
read_verilog /work/harden/netlist/top_netlist.v
link_design photonip_granit_npu_fit_flat
# The die is sized by the design that was synthesised, not by an estimate of
# it: the plan's die is the floor, and the measurement says how much room the
# cells need. The measurement is written by harden/measure_area.py after the
# synthesis; without it the plan's floor is used.
set die_w 3200
set die_h 3470
set core_x 260
set core_y 260
set core_w [expr {$die_w - 2 * $core_x}]
set core_h [expr {$die_h - 2 * $core_y}]
if {[file exists /work/harden/physical-die.tcl]} { source /work/harden/physical-die.tcl }
initialize_floorplan -die_area [list 0 0 $die_w $die_h] -core_area [list $core_x $core_y [expr {$core_x + $core_w}] [expr {$core_y + $core_h}]] -site CoreSite
read_sdc /work/harden/constraints/top.sdc
make_tracks Metal1 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal2 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal3 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal4 -x_pitch 0.48 -y_pitch 0.42
make_tracks Metal5 -x_pitch 0.48 -y_pitch 0.42
make_tracks TopMetal1 -x_pitch 3.28 -y_pitch 3.28 -x_offset 1.64 -y_offset 1.64
make_tracks TopMetal2 -x_pitch 4 -y_pitch 4 -x_offset 2 -y_offset 2
if {[file exists /work/harden/macro-overrides.tcl]} {
  source /work/harden/macro-overrides.tcl
} else {
place_inst -name u_sram.u_bank0 -location {264.48 1523.34} -orientation R90 -status FIRM
place_inst -name u_npu_tile_sram.u_sram -location {1102.56 1523.34} -orientation R90 -status FIRM
}
# Keep standard cells clear of the hard-macro boundaries: the placer does not
# enforce macro pin/obstruction spacing in global placement, and a 0.1 µm
# stdcell-to-macro gap is a real M1 spacing violation.
cut_rows -halo_width_x 2 -halo_width_y 2
place_pin -pin_name "clk" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 99.96}]] -pin_size {720 200} -placed_status
place_pin -pin_name "rst_n" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 354.9}]] -pin_size {720 200} -placed_status
place_pin -pin_name "rtc_clk" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 609.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "uart_rx" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 865.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "spi_miso" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1120.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "jtag_tck" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1375.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "jtag_tms" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1630.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "jtag_tdi" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1884.96}]] -pin_size {720 200} -placed_status
place_pin -pin_name "jtag_trst_n" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2139.9}]] -pin_size {720 200} -placed_status
place_pin -pin_name "link_rx_p" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2394.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "link_rx_n" -layer Metal3 -location [list [expr {"left" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2650.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "uart_tx" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 120.96}]] -pin_size {720 200} -placed_status
place_pin -pin_name "spi_sck" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 141.96}]] -pin_size {720 200} -placed_status
place_pin -pin_name "spi_mosi" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 162.96}]] -pin_size {720 200} -placed_status
place_pin -pin_name "spi_cs_n" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 183.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "i2c_scl" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 204.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "jtag_tdo" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 225.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "link_tx_p" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 246.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "link_tx_n" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 267.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[0]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 288.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[1]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 309.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[2]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 330.12}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[3]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 349.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[4]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 370.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[5]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 391.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[6]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 412.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "status[7]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 433.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "i2c_sda" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 454.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[0]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 475.86}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[1]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 496.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[2]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 517.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[3]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 538.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[4]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 559.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[5]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 580.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[6]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 601.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "gpio[7]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 622.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[0]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 643.02}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[1]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 663.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[2]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 684.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[3]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 705.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[4]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 726.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[5]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 747.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[6]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 768.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[7]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 789.18}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[8]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 808.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[9]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 829.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[10]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 850.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[11]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 871.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[12]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 892.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[13]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 913.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[14]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 934.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[15]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 955.92}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[16]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 976.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[17]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 997.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[18]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1018.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[19]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1039.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[20]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1060.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[21]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1081.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[22]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1102.08}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[23]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1121.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[24]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1142.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[25]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1163.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[26]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1184.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[27]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1205.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[28]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1226.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[29]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1247.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[30]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1268.82}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_dq0[31]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1288.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_clk0" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1309.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_cke0" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1330.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_cs0" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1351.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[0]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1372.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[1]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1393.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[2]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1414.98}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[3]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1435.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[4]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1456.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[5]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1477.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[6]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1498.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[7]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1519.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[8]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1540.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[9]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1561.14}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[10]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1580.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[11]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1601.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[12]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1622.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[13]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1643.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[14]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1664.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[15]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1685.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[16]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1706.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[17]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1727.88}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[18]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1748.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[19]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1769.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[20]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1790.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[21]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1811.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[22]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1832.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[23]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1853.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[24]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1874.04}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[25]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1894.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[26]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1915.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[27]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1936.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[28]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1957.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[29]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1978.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[30]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 1999.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[31]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2020.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[32]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2041.2}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[33]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2060.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[34]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2081.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[35]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2102.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[36]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2123.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[37]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2144.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[38]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2165.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[39]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2186.94}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[40]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2207.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[41]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2228.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[42]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2249.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[43]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2270.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[44]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2291.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[45]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2312.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[46]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2333.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[47]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2354.1}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[48]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2373.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[49]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2394.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[50]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2415.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[51]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2436.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[52]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2457.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[53]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2478.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[54]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2499.84}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[55]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2520}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[56]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2541}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[57]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2562}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[58]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2583}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[59]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2604}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[60]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2625}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[61]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2646}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[62]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2667}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_data0[63]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2687.16}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_valid0" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2708.16}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rd_ready0" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2729.16}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rresp_in0[0]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2750.16}]] -pin_size {720 200} -placed_status
place_pin -pin_name "ddr_rresp_in0[1]" -layer Metal3 -location [list [expr {"right" eq "left" ? $core_x : $core_x + $core_w}] [expr {$core_y + 2771.16}]] -pin_size {720 200} -placed_status
# The I/O pad ring: its cells, signal stubs and package-facing landings.
# It is sourced after the core placement and before the fillers/PDN, so the
# router sees the pads and can reach the landings.  padframe.py is a separate
# stage; a missing ring is reported, never silently skipped.
if {[file exists /work/harden/pnr/padframe_ring.tcl]} {
  source /work/harden/pnr/padframe_ring.tcl
} else {
  puts "PADFRAME_WARN: no padframe_ring.tcl; the die has no I/O pads"
}

global_placement -density $PLACEMENT_DENSITY -routability_driven
detailed_placement
set_wire_rc -signal -layer Metal3
set_wire_rc -clock -layer Metal3
# Buffer high-fanout control nets before CTS. The synthesized netlist is
# area-mapped, not fanout-mapped; without this a reset/enable net can fan out
# to hundreds of flops and dominate the critical path.
set_max_fanout 12 [current_design]
set_max_transition 0.8 [current_design]
repair_design
detailed_placement
clock_tree_synthesis -buf_list {sg13g2_buf_1 sg13g2_buf_2 sg13g2_buf_4 sg13g2_buf_8} -root_buf sg13g2_buf_16 -clk_nets {clk rst_n} -sink_clustering_enable
repair_clock_nets
detailed_placement
# Fill empty sites before routing so TritonRoute sees the filler rails as
# obstructions. Placing fillers after routing causes Metal1 spacing violations
# between the filler VDD/VSS rails and signal wires.
filler_placement {sg13g2_fill_1 sg13g2_fill_2 sg13g2_fill_4 sg13g2_fill_8}
# The power grid, before the routing: the router keeps away from the rails,
# and the IR solve is a question about the grid.
source /work/harden/pdn.tcl
write_db /work/harden/pnr/top_placed.odb
write_def /work/harden/pnr/top_placed.def
write_verilog /work/harden/netlist/top_cts_netlist.v
puts "TOP_PLACED_DONE"
exit
