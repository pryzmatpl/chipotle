// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// tb_scan_probe.v -- the layout probe.
//
// It shifts in a frame with exactly ONE bit set and reports where it
// lands, and it reads a register and reports where the value ends up in
// the read-out word.
//
// This is the PROVEN project tb (fpga-jtag/tb/tb_scan_map.v) run against
// the Chipotle design, so the two are compared by construction: the same
// probe, the same numbers, the same layout.
// ===========================================================================

`default_nettype none

module tb_scan_probe;

  reg clk = 1'b0;
  reg rst_n = 1'b0;
  always #5 clk = ~clk;

  reg capture = 1'b0;
  reg shift   = 1'b1;
  reg update  = 1'b0;
  reg reset   = 1'b0;
  reg sel     = 1'b1;
  reg runtest = 1'b1;
  reg tck     = 1'b0;
  reg tdi     = 1'b0;
  reg tms     = 1'b0;

  wire drck;
  bscan_tap bscan_tap_inst (
      .CAPTURE(capture), .SHIFT(shift), .UPDATE(update), .RESET(reset),
      .SEL(sel), .RUNTEST(runtest), .TCK(tck), .TDI(tdi), .TMS(tms),
      .DRCK(drck));

  wire        wr_req;
  wire [3:0]  wr_addr;
  wire [31:0] wr_data;
  reg         wr_ack = 1'b0;
  wire [3:0]  rd_addr;
  wire [31:0] rdata;

  reg [31:0] regs [0:3];
  assign rdata = regs[rd_addr];

  chipotle_scan_x dut (
      .clk(clk), .rst_n(rst_n), .wr_req(wr_req), .wr_addr(wr_addr),
      .wr_data(wr_data), .wr_ack(wr_ack), .rdata(rdata), .rd_addr(rd_addr));

  wire dut_tdo;
  assign dut_tdo = dut.bscan_tdo;

  reg [40:0] word;

  task shift_one_bit(input tdi_in);
    begin
      tdi = tdi_in;
      repeat (4) @(posedge clk);
      #5 tck = 1'b1;
      #5 tck = 1'b0;
    end
  endtask

  task shift_frame(input [38:0] frame_in);
    integer k;
    begin
      for (k = 0; k < 39; k = k + 1) begin
        shift_one_bit(frame_in[k]);
        word[k + 1] = dut_tdo;
      end
      shift_one_bit(1'b0);
      word[1] = dut_tdo;
      word[0] = 1'b0;
    end
  endtask

  task do_frame(input [38:0] frame_in);
    begin
      word = 41'd0;
      update = 1'b0;
      capture = 1'b1;
      shift = 1'b0;
      repeat (4) @(posedge clk);
      #5 tck = 1'b1;
      #5 tck = 1'b0;
      capture = 1'b0;
      shift = 1'b1;
      shift_frame(frame_in);
      shift = 1'b0;
      update = 1'b1;
      repeat (4) @(posedge clk);
      #5 tck = 1'b1;
      #5 tck = 1'b0;
      update = 1'b0;
    end
  endtask

  integer n;
  integer idx;
  integer found;
  integer pos;
  reg [39:0] snap;

  initial begin
    for (n = 0; n < 4; n = n + 1) regs[n] = 32'd0;
    regs[3] = 32'hA5C3_69F0;

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    $display("=== where a frame bit lands ===");
    for (pos = 0; pos < 39; pos = pos + 1) begin
      reg [38:0] f;
      f = 39'd0;
      f[pos] = 1'b1;
      do_frame(f);
      snap = dut.scan_sr;
      found = -1;
      for (n = 0; n < 40; n = n + 1)
        if (snap[n] && found < 0) found = n;
      $display("  frame bit %2d -> scan_sr bit %2d", pos, found);
    end

    $display("");
    $display("=== where the capture's value lands ===");
    for (idx = 3; idx >= 0; idx = idx - 1) begin
      $display("  -- register %0d --", idx);
      for (n = 0; n < 8; n = n + 1) do_frame(39'(idx) << 1);
      do_frame(39'(idx) << 1);
      do_frame(39'(idx) << 1);
      $display("  read-out word = %041b", word);
      $display("  read-out word = 0x%011llx", word);
      for (n = 0; n < 41; n = n + 1)
        if (word[n]) $display("    read-out bit %2d is set", n);
      $display("  value at shift 5 = 0x%08x", (word >> 5) & 32'hFFFFFFFF);
      $display("  value at shift 6 = 0x%08x", (word >> 6) & 32'hFFFFFFFF);
    end

    $finish;
  end

endmodule

`default_nettype wire
