# ===========================================================================
# pryzm_lpu.xdc — pin and timing constraints for the PRYZM LPU on the
# ALINX AX7010 (Zynq-7000 xc7z010-clg400).
#
# nextpnr-xilinx reads this file with `-o xdc=<file>`.  It is a real XDC
# reader, so the usual Vivado syntax applies.
#
# THE PINS ARE THE CORDIC'S, because the AX7010's four usable indicators
# are the ones the CORDIC already took:
#
#   U18  PL_REFCLK   the board's 50 MHz active crystal oscillator, on an
#                    MRCC pin (IO_L12P_T1_MRCC_34), so it can drive a
#                    global clock buffer directly
#   N15  PL_KEY1     active low
#   M14  PL_LED1     active low
#   M15  PL_LED2     active low
#
# The CORDIC's design is NOT rebuilt by this build -- the CORDIC's
# `build/cordic.*` files are the BASELINE the utilisation delta is
# measured against, and they are left untouched -- but the board's pins
# are physical: two designs cannot both own the same LED.  The LPU is
# what is programmed to the board by this build, so the LPU takes the
# pins and the CORDIC's build is the reference, not the occupant.
#
# THE CLOCK CONSTRAINT IS 50 MHz, the same as the CORDIC's.  The LPU's
# tile is one 8x8 INT8 MAC group per cycle, and the accumulation is
# combinational over the group's addends, so the constraint is not
# tight -- the point is that the design meets timing with margin, not
# that it is at the limit.  The measured fmax is reported by nextpnr in
# `build/pryzm_lpu_report.json` and is NOT assumed here.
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
