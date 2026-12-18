// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// chipotle_scan_x -- the BSCANE2 scan path.
//
// This is the transport: the host shifts 40-bit frames in and out of the
// core's register file over the board's JTAG chain.  It is the SAME design
// as the CORDIC's scan path that was proven on this board (see
// fpga-jtag/rtl/cordic_top_x.v and fpga-jtag/tb/tb_scan_map.v), with the
// core swapped out.  The bit layout is therefore MEASURED, not guessed:
//
//   frame bit 0       write flag (1 = write)
//   frame bits 4:1   register address
//   frame bits 36:5  data
//   frame bits 39:37 reserved
//
// and frame bit b lands in scan_sr[39-b].
//
// A read is two frames: the first names the register, the second shifts the
// value out.  The value is loaded into the scan register at CAPTURE time,
// so it comes back in the frame after the one that named it.
//
// The TAP control signals are turned into one-shot pulses on the fabric's
// clock, because CAPTURE and UPDATE are asserted around the TAP's TCK
// edges and never coincide with a DRCK pulse.
//
// The whole scan register lives in the DRCK domain and has exactly one
// driver: two always blocks assigning the same reg is a multiple-driver
// error that the fabric tools rightly reject.
// ===========================================================================

`default_nettype none

module chipotle_scan_x (
    input  wire        clk,          // the fabric's clock (the core's)
    input  wire        rst_n,

    // The write request, in the fabric's clock domain.  The scan path runs
    // on the JTAG clock, so the write crosses the boundary as a level
    // handshake: the request stays up until the core says it has taken it.
    output reg         wr_req,
    output reg  [3:0]  wr_addr,
    output reg  [31:0] wr_data,
    input  wire        wr_ack,

    // The register value, in the fabric's clock domain.
    output wire [3:0]  rd_addr,
    input  wire [31:0] rdata
);

  // The TAP control signals from BSCANE2.
  wire bscan_capture;
  wire bscan_shift;
  wire bscan_update;
  wire bscan_reset;
  wire bscan_sel;
  wire bscan_runtest;
  wire bscan_tck;
  wire bscan_tdi;
  wire bscan_tms;
  wire bscan_tdo;

  // The scan register.  Bit 0 is the first bit shifted in.
  reg [39:0] scan_sr;

  // The address the host is talking about.  It is latched out of the command
  // frame, so the host names the register in the frame it sends.
  reg [3:0]  jtag_rd_addr;

  // The JTAG data clock: the scan path's clock.
  wire bscan_drck;

  // One-shot pulses on the fabric's clock.
  reg capture_seen;
  reg update_seen;
  reg bscan_capture_q;
  reg bscan_update_q;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      capture_seen   <= 1'b0;
      update_seen    <= 1'b0;
      bscan_capture_q<= 1'b0;
      bscan_update_q <= 1'b0;
    end else begin
      // Edge detection on the TAP's own signals, not on the latched copy:
      // bscan_update is held high for several fabric clocks, so a
      // one-shot built on the LATCHED value re-arms while the level is
      // still high and fires again.
      capture_seen    <= bscan_capture & ~bscan_capture_q;
      update_seen     <= bscan_update  & ~bscan_update_q;
      bscan_capture_q <= bscan_capture;
      bscan_update_q  <= bscan_update;
    end
  end

  // The scan register: ONE driver, clocked by DRCK.
  always @(posedge bscan_drck) begin
    if (bscan_reset)
      scan_sr <= 40'd0;
    else if (bscan_capture)
      // The capture loads the addressed register's value into the same
      // field the command frame used for its data (bits 36:5), which is
      // where the host reads it from.
      //
      // MEASURED: frame bit b -> scan_sr[39-b], so
      //   write flag (frame bit 0)   -> scan_sr[39]
      //   address bit d (frame 1+d)  -> scan_sr[38-d]
      //   data    bit d (frame 5+d)  -> scan_sr[34-d]
      scan_sr <= {5'b00000,
                  rdata[0], rdata[1], rdata[2], rdata[3],
                  rdata[4], rdata[5], rdata[6], rdata[7],
                  rdata[8], rdata[9], rdata[10], rdata[11],
                  rdata[12], rdata[13], rdata[14], rdata[15],
                  rdata[16], rdata[17], rdata[18], rdata[19],
                  rdata[20], rdata[21], rdata[22], rdata[23],
                  rdata[24], rdata[25], rdata[26], rdata[27],
                  rdata[28], rdata[29], rdata[30], rdata[31],
                  2'b00, bscan_tdi};
    else if (bscan_shift)
      // One bit in per DRCK edge.  The register shifts towards bit 0, so
      // the incoming bit lands in bit 0 and the frame ends up reversed;
      // the decode below reads it accordingly.
      scan_sr <= {scan_sr[38:0], bscan_tdi};
  end

  // The address is latched at the end of a command frame, so the next
  // CAPTURE loads that register's value.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) jtag_rd_addr <= 4'd0;
    else if (update_seen)
      jtag_rd_addr <= {scan_sr[35], scan_sr[36], scan_sr[37], scan_sr[38]};
  end

  // The write is applied when the host completes the shift with UPDATE.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_req  <= 1'b0;
      wr_addr <= 4'd0;
      wr_data <= 32'd0;
    end else if (wr_req && wr_ack) begin
      wr_req <= 1'b0;
    end else if (update_seen && scan_sr[39]) begin
      wr_req  <= 1'b1;
      wr_addr <= {scan_sr[35], scan_sr[36], scan_sr[37], scan_sr[38]};
      wr_data <= {scan_sr[3],  scan_sr[4],  scan_sr[5],  scan_sr[6],
                  scan_sr[7],  scan_sr[8],  scan_sr[9],  scan_sr[10],
                  scan_sr[11], scan_sr[12], scan_sr[13], scan_sr[14],
                  scan_sr[15], scan_sr[16], scan_sr[17], scan_sr[18],
                  scan_sr[19], scan_sr[20], scan_sr[21], scan_sr[22],
                  scan_sr[23], scan_sr[24], scan_sr[25], scan_sr[26],
                  scan_sr[27], scan_sr[28], scan_sr[29], scan_sr[30],
                  scan_sr[31], scan_sr[32], scan_sr[33], scan_sr[34]};
    end
  end

  assign rd_addr = jtag_rd_addr;

  /* ── the BSCANE2 primitive ───────────────────────────────────────── */

  // The control outputs are driven from registers rather than constants:
  // yosys refuses to build a cell whose output is tied to a constant
  // ("Output port ... is connected to constants"), and a register is also
  // what the hardware wants -- the TAP control lines are sampled by the
  // fabric on the clock edge, so they must not glitch.
  reg bscan_sel_r, bscan_runtest_r, bscan_reset_r;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bscan_sel_r     <= 1'b0;
      bscan_runtest_r <= 1'b1;
      bscan_reset_r   <= 1'b0;
    end else begin
      bscan_sel_r     <= 1'b1;
      bscan_runtest_r <= 1'b1;
      bscan_reset_r   <= 1'b0;
    end
  end

  BSCANE2 #(
      .DISABLE_JTAG ("FALSE"),
      .JTAG_CHAIN   (1)
  ) u_bscan (
      .CAPTURE(bscan_capture),
      .DRCK   (bscan_drck),
      .RESET  (bscan_reset),
      .RUNTEST(bscan_runtest),
      .SEL    (bscan_sel),
      .SHIFT  (bscan_shift),
      .TCK    (bscan_tck),
      .TDI    (bscan_tdi),
      .TMS    (bscan_tms),
      .UPDATE (bscan_update),
      .TDO    (bscan_tdo)
  );

  // TDO is the user's signal INTO the TAP: the scan register's last bit is
  // what the host samples.  The BSCANE2 primitive takes TDO as an input, so
  // the design has to drive it.
  assign bscan_tdo = scan_sr[39];

  wire _unused = &{bscan_tck, bscan_tdi, bscan_tms, bscan_reset, bscan_sel_r,
                   bscan_runtest_r, bscan_reset_r, 1'b0};

endmodule

`default_nettype wire
