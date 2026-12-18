// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// bscan_tap.v — the shared TAP model.
//
// Both scan-path testbenches (tb_scan_x and tb_scan_probe) drive the
// BSCANE2 primitive's control outputs through an instance of this module,
// so the stub in bscan_stub.v can reach them without knowing which
// testbench it is in.
//
// The testbench owns the state: it drives the TAP's input wires, and this
// module passes them straight through to the primitive's outputs.  The
// testbench is therefore the authority on the TAP's state.
//
// DRCK is GATED, and that matters.
//
// The real BSCANE2's DRCK is the TAP's clock gated by CAPTURE and SHIFT:
// there is a clock pulse during CAPTURE-DR, and then one pulse per bit
// during SHIFT-DR.  The capture is therefore a pulse of its own, and
// every bit of the frame arrives during the shift.
//
// The stub used to drive DRCK straight from TCK, with no gate.  That made
// the capture edge double as the frame's first shift -- the design
// loaded the register AND took the frame's bit 0 on the same edge -- and
// the frame came out one bit position away from where the real hardware
// puts it.  The layout was measured on the board and the simulation
// disagreed with it by one bit, which is how a read came back with its
// value shifted by one.
//
// Gating DRCK the way the real primitive does makes the simulation and
// the board agree, so there is ONE layout and one host.
// ===========================================================================

`default_nettype none

module bscan_tap (
    input  wire CAPTURE,
    input  wire SHIFT,
    input  wire UPDATE,
    input  wire RESET,
    input  wire SEL,
    input  wire RUNTEST,
    input  wire TCK,
    input  wire TDI,
    input  wire TMS,
    // The DR clock: the TAP's clock, gated by CAPTURE and SHIFT.
    output wire DRCK
);
  assign DRCK = TCK & (CAPTURE | SHIFT);
endmodule

`default_nettype wire
