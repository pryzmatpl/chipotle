// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// tb_chipotle_scan.v -- the scan path's testbench.
//
// It drives the BSCANE2 primitive through the shared TAP model and checks
// that a register's value lands where the host expects to read it.
//
// The bit layout is the one MEASURED on this board by the CORDIC project
// (fpga-jtag/tb/tb_scan_map.v): frame bit b lands in scan_sr[39-b], so
//
//   the write flag (frame bit 0)   -> scan_sr[39]
//   address bit d (frame bit 1+d)  -> scan_sr[38-d]
//   data    bit d (frame bit 5+d)  -> scan_sr[34-d]
//
// and the value comes back at bits 5..36 of the shifted-out word.
//
// The frame structure and the read sequence are the SAME as the proven
// host emulation (fpga-jtag/tb/tb_scan_host.v), because that emulation is
// what agrees with the board:
//
//   * the frame is 39 bits, and the ARM's bypass bit is shifted in LAST
//     (the ARM is nearest TDO, so its bit comes out first);
//   * the read-out word is 41 bits: bit 0 is the ARM's bypass bit and
//     bits 1..40 are the PL's, in the order they came out;
//   * TDO is SAMPLED DURING THE SHIFT, not read from the register
//     afterwards -- that is how the real chain works, and it is why a
//     register read is ten frames rather than two.
// ===========================================================================

`default_nettype none

module tb_chipotle_scan;

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  always #5 clk = ~clk;   // 100 MHz

  // The TAP's input wires: the testbench IS the TAP.
  //
  // The initial values matter and they are the PROVEN project's values
  // (fpga-jtag/tb/tb_scan_map.v): SHIFT is high and SEL/RUNTEST are high
  // from the start.  Starting SHIFT low leaves the chain's DRCK in a
  // different state for the first frame, and the first frame is the one
  // that captures the register the test reads back.
  reg tap_cap = 1'b0;
  reg tap_shi = 1'b1;
  reg tap_upd = 1'b0;
  reg tap_res = 1'b0;
  reg tap_sel = 1'b1;
  reg tap_run = 1'b1;
  reg tap_tck = 1'b0;
  reg tap_tdi = 1'b0;
  reg tap_tms = 1'b0;

  // The shared TAP model, which the BSCANE2 stub reaches by hierarchy.
  //
  // The stub's hierarchical references are to an instance named
  // `bscan_tap_inst`, so the instance MUST carry that name.
  wire drck;

  bscan_tap bscan_tap_inst (
      .CAPTURE(tap_cap),
      .SHIFT  (tap_shi),
      .UPDATE (tap_upd),
      .RESET  (tap_res),
      .SEL    (tap_sel),
      .RUNTEST(tap_run),
      .TCK    (tap_tck),
      .TDI    (tap_tdi),
      .TMS    (tap_tms),
      .DRCK   (drck)
  );

  // The design under test: the scan path and a tiny register file.
  wire        wr_req;
  wire [3:0]  wr_addr;
  wire [31:0] wr_data;
  reg         wr_ack = 1'b0;
  wire [3:0]  rd_addr;
  wire [31:0] rdata;
  reg         wr_en_r;

  // A two-register file, so the scan path has something to read.
  reg [31:0] reg0 = 32'hA5A5_0000;
  reg [31:0] reg1 = 32'h1234_5678;

  assign rdata = (rd_addr == 4'h0) ? reg0 :
                 (rd_addr == 4'h1) ? reg1 : 32'hDEAD_BEEF;

  chipotle_scan_x u_scan (
      .clk     (clk),
      .rst_n   (rst_n),
      .wr_req  (wr_req),
      .wr_addr (wr_addr),
      .wr_data (wr_data),
      .wr_ack  (wr_ack),
      .rdata   (rdata),
      .rd_addr (rd_addr)
  );

  // The design's TDO, reached by hierarchy: the stub wires it back out
  // of the primitive.
  wire dut_tdo;
  assign dut_tdo = u_scan.bscan_tdo;

  // The core's acknowledge, mirroring the real handshake.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) wr_ack <= 1'b0;
    else if (wr_en_r && !wr_ack) wr_ack <= 1'b1;
    else if (!wr_en_r) wr_ack <= 1'b0;
  end

  integer errors = 0;
  integer checks = 0;

  // The read-out word, 41 bits: bit 0 is the ARM's bypass bit, bits
  // 1..40 are the PL's, in the order they came out.
  reg [40:0] word;

  // Shift one bit through the chain.
  task shift_one_bit(input tdi_in);
    begin
      tap_tdi = tdi_in;
      repeat (4) @(posedge clk);
      #5 tap_tck = 1'b1;
      #5 tap_tck = 1'b0;
    end
  endtask

  // Shift the ARM's bit in last, like the host does: the ARM is nearest
  // TDO, so its bit comes out first.
  task shift_frame(input [38:0] frame_in);
    integer k;
    begin
      for (k = 0; k < 39; k = k + 1) begin
        shift_one_bit(frame_in[k]);
        word[k + 1] = dut_tdo;    // sampled before the edge
      end
      shift_one_bit(1'b0);         // the ARM's bypass bit
      word[1] = dut_tdo;           // the PL's first bit out
      word[0] = 1'b0;              // the ARM's bit (bypass = 0)
    end
  endtask

  // One complete frame: the capture pulse, the shift, the update.
  task do_frame(input [38:0] frame_in);
    begin
      word = 41'd0;
      tap_upd = 1'b0;
      // The capture is a pulse of its own: the real BSCANE2 gates DRCK
      // with CAPTURE and SHIFT, so the capture edge loads the register
      // and shifts nothing.  The whole frame then shifts in.
      tap_cap = 1'b1;
      tap_shi = 1'b0;
      repeat (4) @(posedge clk);
      #5 tap_tck = 1'b1;
      #5 tap_tck = 1'b0;
      tap_cap = 1'b0;
      tap_shi = 1'b1;
      shift_frame(frame_in);
      tap_shi = 1'b0;
      tap_upd = 1'b1;
      repeat (4) @(posedge clk);
      #5 tap_tck = 1'b1;
      #5 tap_tck = 1'b0;
      tap_upd = 1'b0;
    end
  endtask

  // The host's read.
  //
  // The design latches the address out of EVERY frame it is sent, so the
  // address frames repeat it: a frame that named no register would clear
  // it.  Then a frame that CAPTUREs (the value is loaded into the scan
  // register at the capture at the start of a frame), and then the frame
  // that reads the value out.
  //
  // The value cannot be read in the frame that captures it: the frame's
  // own bits are shifted in while the value is shifted out, and they
  // overwrite it before it has all come out.
  //
  // This is the sequence the PROVEN host uses, measured on the board.
  task do_read(input [3:0] a, output [31:0] value);
    reg [38:0] f;
    integer i;
    begin
      for (i = 0; i < 8; i = i + 1)
        do_frame({2'b0, 32'd0, a, 1'b0});   // the address frames
      do_frame({2'b0, 32'd0, a, 1'b0});      // the capture frame
      do_frame({2'b0, 32'd0, a, 1'b0});      // the read frame
      // The value comes back at bits 5..36 of the read-out word.
      value = (word >> 5) & 32'hFFFF_FFFF;
    end
  endtask

  task do_write(input [3:0] a, input [31:0] d);
    begin
      // The frame is packed LSB first:
      //   bit 0       the write flag (1 = write)
      //   bits 4:1    the register index
      //   bits 36:5   the data (32 bits)
      //   bits 38:37  reserved
      do_frame({2'b0, d[31:0], a, 1'b1});
    end
  endtask

  reg [31:0] value;

  initial begin
    $display("=== tb_chipotle_scan ===");
    $fflush;

    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // ---- a read of register 0 ----------------------------------------
    do_read(4'h0, value);
    checks = checks + 1;
    if (value !== 32'hA5A5_0000) begin
      $display("  FAIL: reg0 = 0x%08x, expected 0xA5A50000", value);
      $display("        read-out word = %041b", word);
      errors = errors + 1;
    end else
      $display("  ok: reg0 = 0x%08x", value);

    // ---- a read of register 1 ----------------------------------------
    do_read(4'h1, value);
    checks = checks + 1;
    if (value !== 32'h1234_5678) begin
      $display("  FAIL: reg1 = 0x%08x, expected 0x12345678", value);
      $display("        read-out word = %041b", word);
      errors = errors + 1;
    end else
      $display("  ok: reg1 = 0x%08x", value);

    // ---- a write, then the core sees it -----------------------------
    do_write(4'h1, 32'hDEAD_BEEF);
    repeat (4) @(posedge clk);
    checks = checks + 1;
    if (wr_addr !== 4'h1 || wr_data !== 32'hDEAD_BEEF) begin
      $display("  FAIL: the write produced addr=0x%0x data=0x%08x",
               wr_addr, wr_data);
      errors = errors + 1;
    end else
      $display("  ok: the write reached the core (addr 0x%0x, data 0x%08x)",
               wr_addr, wr_data);

    $display("=== %0d checks, %0d errors ===", checks, errors);
    if (errors == 0) $display("TB PASS");
    else             $display("TB FAIL");
    $finish;
  end

  initial begin
    #200000;
    $display("TB TIMEOUT");
    $finish;
  end

endmodule

`default_nettype wire
