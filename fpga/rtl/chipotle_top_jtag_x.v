// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// chipotle_top_jtag_x -- the bare-board top level for the Chipotle NPU.
//
// The board: ALINX AX7010, Zynq-7000 xc7z010-clg400.  The PL is programmed
// on its own over JTAG; the PS is not part of this design.
//
// Ports (the pin locations are in synth/chipotle.xdc):
//
//   clk           the 50 MHz board oscillator (U18)
//   rst_n         PL_KEY1 (N15), active low
//   status_valid  PL_LED1 (M14), active low
//   status_busy   PL_LED2 (M15), active low
//
// The core is reached over the BSCANE2 scan path, so the whole thing needs
// no PS software at all: the host shifts frames in and out.
//
// The two LEDs carry the heartbeat and the VALID flag, so the board says
// something even before the host starts talking to it.
// ===========================================================================

`default_nettype none

module chipotle_top_jtag_x #(
    // The FPGA lane's geometry.
    //
    // The array is 4 lanes by 8 reduction elements: 32 INT8 multipliers,
    // which yosys maps onto 32 of the xc7z010's 80 DSP48E1 blocks.  The
    // full 8x8 array (64 multipliers) is the ASIC's geometry; on this
    // FPGA it used 80% of the DSP fabric and the router could not
    // converge on it (13k overused wires after placement, and a routing
    // run that still had 34k of 38k arcs to go after two hours).
    //
    // The core is PARAMETERISED, so the same RTL builds either geometry.
    parameter integer LANES   = 4,
    parameter integer DEPTH   = 8,
    parameter [31:0]  CORE_ID = 32'h4348_5054
) (
    input  wire clk,
    input  wire rst_n,
    output wire status_valid,
    output wire status_busy
);

  // The scan path's handshake with the core.
  wire        scan_wr_req;
  wire        scan_wr_ack;
  wire [3:0]  scan_wr_addr;
  wire [31:0] scan_wr_data;
  wire [3:0]  scan_rd_addr;
  wire [31:0] core_rdata;

  chipotle_scan_x u_scan (
      .clk     (clk),
      .rst_n   (rst_n),
      .wr_req  (scan_wr_req),
      .wr_addr (scan_wr_addr),
      .wr_data (scan_wr_data),
      .wr_ack  (scan_wr_ack),
      .rdata   (core_rdata),
      .rd_addr (scan_rd_addr)
  );

  chipotle_core_x #(
      .LANES  (LANES),
      .DEPTH  (DEPTH),
      .CORE_ID(CORE_ID)
  ) u_core (
      .clk         (clk),
      .rst_n       (rst_n),
      .wr_en       (scan_wr_req),
      .wr_addr     (scan_wr_addr),
      .wr_data     (scan_wr_data),
      .wr_ack      (scan_wr_ack),
      .rd_addr     (scan_rd_addr),
      .rdata       (core_rdata),
      .status_valid(core_valid),
      .status_busy (core_busy)
  );

  wire core_valid;
  wire core_busy;

  /* ── the LEDs ────────────────────────────────────────────────────────── */

  // The heartbeat shows that the clock is running and the design is out of
  // reset.  It is the first thing to look at when the register file does
  // not answer.
  reg [24:0] heartbeat;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) heartbeat <= 25'd0;
    else heartbeat <= heartbeat + 25'd1;
  end

  // LED1 (M14): the heartbeat, so the board blinks whatever the core does.
  assign status_valid = ~heartbeat[24];

  // LED2 (M15): the core's VALID flag, latched so that a short wave is
  // still visible to the eye.
  reg valid_latched;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) valid_latched <= 1'b0;
    else if (core_valid) valid_latched <= 1'b1;
    else if (core_busy) valid_latched <= 1'b0;
  end

  assign status_busy = ~valid_latched;

endmodule

`default_nettype wire
