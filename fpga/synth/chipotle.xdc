# ===========================================================================
# chipotle.xdc -- pin and timing constraints for the Chipotle NPU on the
# ALINX AX7010 (Zynq-7000 xc7z010-clg400).
#
# nextpnr-xilinx reads this file with `-o xdc=<file>`.  It is a real XDC
# reader, so the usual Vivado syntax applies.
#
# The board's 50 MHz active crystal oscillator is on PL_REFCLK, ball U18,
# which is an MRCC pin (IO_L12P_T1_MRCC_34) so it can drive a global clock
# buffer directly.  PL_KEY1 is on N15 and is active low; PL_LED1 and
# PL_LED2 are on M14 and M15 and are active low as well.
#
# The NPU is a systolic array: its critical path is one 8x8 multiply
# followed by one 32-bit add, and every row's adder is registered.  The
# constraint is therefore generous -- the point is that the design meets
# timing with margin, not that it is at the limit.  (The prior CORDIC
# design on this board achieved 109 MHz against a 50 MHz constraint.)
# ===========================================================================

set_property PACKAGE_PIN U18 [get_ports clk]
set_property IOSTANDARD LVCMOS33 [get_ports clk]

create_clock -name clk -period 20.000 -waveform {0.000 10.000} [get_ports clk]

set_property PACKAGE_PIN N15 [get_ports rst_n]
set_property IOSTANDARD LVCMOS33 [get_ports rst_n]

set_property PACKAGE_PIN M14 [get_ports status_valid]
set_property IOSTANDARD LVCMOS33 [get_ports status_valid]

set_property PACKAGE_PIN M15 [get_ports status_busy]
set_property IOSTANDARD LVCMOS33 [get_ports status_busy]
