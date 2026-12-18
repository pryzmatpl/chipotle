// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// bscan_stub.v — a behavioural BSCANE2 for simulation.
//
// The real BSCANE2 is a hard macro: its outputs come from the JTAG TAP,
// which in hardware is driven by the board's JTAG pins.  In simulation
// there are no pins, so the TAP has to be modelled.
//
// This stub drives the control outputs from the shared TAP model in
// bscan_tap.v (the module instance named `tap`).  The testbench is the
// TAP: it decides when the chain is in CAPTURE-DR, SHIFT-DR and
// UPDATE-DR, and what TDI carries.
//
// The wires are reached by hierarchical reference, because the primitive's
// port list is fixed (yosys's cells_xtra.v declares it, and the RTL
// instantiates it with exactly those ports).
//
// TDO is an INPUT of the primitive: the fabric drives it.  The stub wires
// the design's TDO back to a testbench-visible wire.
// ===========================================================================

`default_nettype none

module BSCANE2 #(
    parameter DISABLE_JTAG = "FALSE",
    parameter integer JTAG_CHAIN = 1
)(
    output CAPTURE,
    output DRCK,
    output RESET,
    output RUNTEST,
    output SEL,
    output SHIFT,
    output TCK,
    output TDI,
    output TMS,
    output UPDATE,
    input  TDO
);

  // The shared TAP model's outputs, reached hierarchically.
  assign CAPTURE = bscan_tap_inst.CAPTURE;
  assign SHIFT   = bscan_tap_inst.SHIFT;
  assign UPDATE  = bscan_tap_inst.UPDATE;
  assign RESET   = bscan_tap_inst.RESET;
  assign SEL     = bscan_tap_inst.SEL;
  assign RUNTEST = bscan_tap_inst.RUNTEST;
  assign TCK     = bscan_tap_inst.TCK;
  assign TDI     = bscan_tap_inst.TDI;
  assign TMS     = bscan_tap_inst.TMS;
  assign DRCK    = bscan_tap_inst.DRCK;

endmodule

`default_nettype wire
