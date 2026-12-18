// ===========================================================================
// pryzm_lpu_top_jtag_tb.sv — the PRYZM LPU FPGA top's functional testbench,
// driven through the SAME 40-bit BSCANE2 scan path the board host uses.
//
// WHAT IT PROVES
//
//   1. The 40-bit frame layout: write flag, 4-bit word index, 32-bit data.
//   2. The scan path -> register-file handshake: every stream write is
//      acknowledged and taken once; the byte pointers advance 0..63.
//   3. The SRAM byte-lane read-modify-write preserves the other three lanes.
//   4. The fetch -> MAC -> accumulator path produces the golden dot product
//      for an 8x8x8 tile: element (0,0) = 140 for w[n][k]=n+k, a[m][k]=m+k.
//   5. STATUS.DONE is latched (not a one-cycle pulse), BUSY is live, and
//      the completion counter advances once per completed command.
//   6. CYCLE_CNT is non-zero and MAC_CNT is 512 = 8*8*8.
//   7. A write to RESULT advances the result window to element (0,1) = 168
//      on the same accumulator.
//   8. A second command clears DONE, re-streams the store and produces 8
//      for an all-ones tile (weights/acts 1), proving the streams wrap and
//      the next tile overwrites the previous operands cleanly.
//
// WHAT IT IS NOT
//
//   * It is not a board measurement: it uses a behavioural BSCANE2 stub for
//     the TAP primitive.  The board's bitstream run is a separate artefact.
//   * It is one tile, not a neural-network inference.
//
// RUN
//
//   iverilog -g2012 -s pryzm_lpu_top_jtag_tb -o /tmp/lpu_top_tb.vvp \
//     pryzm_lpu_mac.sv pryzm_lpu_sram.sv pryzm_lpu_block.sv \
//     pryzm_lpu_top_jtag_x.v pryzm_lpu_top_jtag_tb.sv
//   vvp /tmp/lpu_top_tb.vvp
// ===========================================================================

`timescale 1ns/1ps
`default_nettype none

// Behavioural stand-in for the Xilinx BSCANE2 primitive.  The testbench
// drives its internal stimulus regs hierarchically to shift/capture/update.
module BSCANE2 #(
    parameter DISABLE_JTAG = "FALSE",
    parameter JTAG_CHAIN   = 1
) (
    output wire CAPTURE,
    output wire DRCK,
    output wire RESET,
    output wire RUNTEST,
    output wire SEL,
    output wire SHIFT,
    output wire TDI,
    output wire TCK,
    output wire TMS,
    output wire UPDATE,
    input  wire TDO
);
  reg cap_q = 1'b0;
  reg drck_q = 1'b0;
  reg reset_q = 1'b0;
  reg runtest_q = 1'b0;
  reg sel_q = 1'b0;
  reg shift_q = 1'b0;
  reg tdi_q = 1'b0;
  reg tck_q = 1'b0;
  reg tms_q = 1'b0;
  reg update_q = 1'b0;

  assign CAPTURE = cap_q;
  assign DRCK    = drck_q;
  assign RESET   = reset_q;
  assign RUNTEST = runtest_q;
  assign SEL     = sel_q;
  assign SHIFT   = shift_q;
  assign TDI     = tdi_q;
  assign TCK     = tck_q;
  assign TMS     = tms_q;
  assign UPDATE  = update_q;

  // TDO is sampled by the host at the testbench level; name it so the port
  // is live and not pruned by lint.
  wire tdo_observed = TDO;
endmodule


module pryzm_lpu_top_jtag_tb;

  localparam integer TILES_M = 8;
  localparam integer TILES_N = 8;
  localparam integer TILE_K  = 8;
  localparam integer DEPTH   = 8192;
  localparam integer DATA_W  = 32;
  localparam integer ADDR_W  = 13;

  reg clk = 1'b0;
  reg rst_n = 1'b0;
  always #10 clk = ~clk;   // 50 MHz

  wire status_valid;
  wire status_busy;

  pryzm_lpu_top_jtag_x #(
      .TILES_M (TILES_M),
      .TILES_N (TILES_N),
      .TILE_K  (TILE_K),
      .PAR_K   (1),
      .BACKEND (1),
      .DEPTH   (DEPTH),
      .DATA_W  (DATA_W),
      .ADDR_W  (ADDR_W)
  ) dut (
      .clk          (clk),
      .rst_n        (rst_n),
      .status_valid (status_valid),
      .status_busy  (status_busy)
  );

  integer errors = 0;
  integer i, j, n;

  task automatic clk_wait(input integer cycles);
    integer k;
    begin
      for (k = 0; k < cycles; k = k + 1) begin
        @(posedge clk);
        #1;
      end
    end
  endtask

  task automatic drck_pulse;
    begin
      #1;
      dut.u_scan.u_bscan.drck_q = 1'b1;
      #1;
      dut.u_scan.u_bscan.drck_q = 1'b0;
      #1;
    end
  endtask

  task automatic jtag_scan_reset;
    begin
      dut.u_scan.u_bscan.reset_q = 1'b1;
      drck_pulse();
      dut.u_scan.u_bscan.reset_q = 1'b0;
    end
  endtask

  // Shift 40 bits, frame bit 0 first (the host's frame() layout).
  task automatic jtag_shift(
      input  logic [39:0] din,
      output logic [39:0] dout
  );
    integer b;
    begin
      dut.u_scan.u_bscan.cap_q    = 1'b0;
      dut.u_scan.u_bscan.update_q = 1'b0;
      dut.u_scan.u_bscan.shift_q  = 1'b1;
      for (b = 0; b < 40; b = b + 1) begin
        dut.u_scan.u_bscan.tdi_q = din[b];
        #1;
        dout[b] = dut.u_scan.bscan_tdo;
        drck_pulse();
      end
      dut.u_scan.u_bscan.shift_q = 1'b0;
    end
  endtask

  // Assert UPDATE across two fabric clocks so the edge detector fires once,
  // then wait for the scan-path write handshake to complete.
  task automatic jtag_update;
    integer waited;
    begin
      dut.u_scan.u_bscan.update_q = 1'b1;
      clk_wait(2);
      dut.u_scan.u_bscan.update_q = 1'b0;
      clk_wait(1);
      waited = 0;
      while ((dut.scan_wr_req === 1'b1) && waited < 2000) begin
        clk_wait(1);
        waited = waited + 1;
      end
      if (waited >= 2000) begin
        $display("FAIL: scan write handshake timed out (state=%0d)", dut.state);
        errors = errors + 1;
      end
      clk_wait(1);
    end
  endtask

  task automatic jtag_capture;
    begin
      dut.u_scan.u_bscan.cap_q = 1'b1;
      drck_pulse();
      dut.u_scan.u_bscan.cap_q = 1'b0;
    end
  endtask

  function automatic [39:0] make_frame(
      input        is_write,
      input [3:0]  addr,
      input [31:0] data
  );
    reg [39:0] f;
    integer b;
    begin
      f = 40'd0;
      f[0] = is_write;
      for (b = 0; b < 4; b = b + 1) f[1 + b] = addr[b];
      for (b = 0; b < 32; b = b + 1) f[5 + b] = data[b];
      make_frame = f;
    end
  endfunction

  task automatic reg_write(input [3:0] addr, input [31:0] data);
    reg [39:0] f;
    reg [39:0] out;
    begin
      f = make_frame(1'b1, addr, data);
      jtag_shift(f, out);
      jtag_update();
    end
  endtask

  task automatic reg_read(input [3:0] addr, output [31:0] data);
    reg [39:0] f;
    reg [39:0] out;
    begin
      // The read names the word in a frame, latches the address on UPDATE,
      // lets the two-flop synchroniser settle, captures rdata, then shifts
      // the captured 40-bit frame back out.
      f = make_frame(1'b0, addr, 32'd0);
      jtag_shift(f, out);
      jtag_update();
      clk_wait(4);
      jtag_capture();
      jtag_shift(40'd0, out);
      data = out[36:5];
    end
  endtask

  reg [31:0] v;

  initial begin
    $display("=== PRYZM LPU FPGA top: JTAG scan-path functional testbench ===");

    // Board power-on: button released, internal reset counter runs 256
    // cycles before the design leaves reset.
    rst_n = 1'b0;
    clk_wait(4);
    rst_n = 1'b1;
    clk_wait(270);
    jtag_scan_reset();

    reg_read(4'h0, v);
    $display("ID      = 0x%08x", v);
    if (v !== 32'h505A_4C50) begin
      $display("FAIL: ID expected 0x505a4c50");
      errors = errors + 1;
    end

    reg_read(4'h1, v);
    $display("VERSION = 0x%08x", v);
    if (v !== 32'h0001_0000) begin
      $display("FAIL: VERSION expected 0x00010000");
      errors = errors + 1;
    end

    $display("--- stream WEIGHTS: w[n][k] = n+k ---");
    for (j = 0; j < TILES_N; j = j + 1) begin
      for (i = 0; i < TILE_K; i = i + 1) begin
        reg_write(4'h4, (j + i) & 32'hFF);
      end
    end

    $display("--- stream ACTIVATIONS: a[m][k] = m+k ---");
    for (j = 0; j < TILES_M; j = j + 1) begin
      for (i = 0; i < TILE_K; i = i + 1) begin
        reg_write(4'h5, (j + i) & 32'hFF);
      end
    end

    // The last byte's RMW write completes two fabric clocks after its
    // handshake; let the FSM return to S_IDLE before reading the pointers.
    clk_wait(4);

    if (dut.wgt_ptr !== 6'd0 || dut.act_ptr !== 6'd0) begin
      $display("FAIL: stream pointers after 64 bytes: wgt=%0d act=%0d (expected wrap to 0)",
               dut.wgt_ptr, dut.act_ptr);
      errors = errors + 1;
    end

    reg_read(4'h0, v);
    if (v !== 32'h505A_4C50) begin
      $display("FAIL: ID changed during streaming");
      errors = errors + 1;
    end

    $display("--- START tile 1 ---");
    reg_write(4'h2, 32'h0000_0001);

    // Poll STATUS until DONE; the tile is ~257 fabric clocks.
    n = 0;
    reg_read(4'h3, v);
    while ((v[0] !== 1'b1) && n < 200) begin
      reg_read(4'h3, v);
      n = n + 1;
    end
    $display("STATUS  = 0x%08x (polled %0d times)", v, n);
    if (v[0] !== 1'b1) begin
      $display("FAIL: DONE never set");
      errors = errors + 1;
    end
    if (v[1] !== 1'b0) begin
      $display("FAIL: BUSY still set after DONE");
      errors = errors + 1;
    end
    if (v[31:16] !== 16'd1) begin
      $display("FAIL: completion counter expected 1, got %0d", v[31:16]);
      errors = errors + 1;
    end

    reg_read(4'h6, v);
    $display("RESULT  = 0x%08x (%0d)  expected 140", v, $signed(v));
    if ($signed(v) !== 32'sd140) begin
      $display("FAIL: tile element (0,0) expected 140");
      errors = errors + 1;
    end

    reg_read(4'hD, v);
    $display("CYCLE_CNT = %0d", v);
    if (v == 0 || v > 400) begin
      $display("FAIL: CYCLE_CNT out of range");
      errors = errors + 1;
    end

    reg_read(4'hE, v);
    $display("MAC_CNT   = %0d  expected 512", v);
    if (v !== 32'd512) begin
      $display("FAIL: MAC_CNT expected 512");
      errors = errors + 1;
    end

    // The result pointer advances on a write to RESULT (documented
    // deviation for the JTAG read protocol): element (0,1) = sum k*(k+1)
    // = 168.
    reg_write(4'h6, 32'd0);
    reg_read(4'h6, v);
    $display("RESULT[1] = 0x%08x (%0d)  expected 168", v, $signed(v));
    if ($signed(v) !== 32'sd168) begin
      $display("FAIL: tile element (0,1) expected 168");
      errors = errors + 1;
    end

    // A new command clears DONE and recomputes with a fresh operand set.
    $display("--- tile 2: all-ones operands ---");
    for (j = 0; j < TILES_N; j = j + 1) begin
      for (i = 0; i < TILE_K; i = i + 1) begin
        reg_write(4'h4, 32'd1);
      end
    end
    for (j = 0; j < TILES_M; j = j + 1) begin
      for (i = 0; i < TILE_K; i = i + 1) begin
        reg_write(4'h5, 32'd1);
      end
    end

    reg_write(4'h2, 32'h0000_0001);
    reg_read(4'h3, v);
    if (v[0] !== 1'b0) begin
      $display("FAIL: DONE was not cleared by the new command (STATUS=0x%08x)", v);
      errors = errors + 1;
    end

    n = 0;
    reg_read(4'h3, v);
    while ((v[0] !== 1'b1) && n < 200) begin
      reg_read(4'h3, v);
      n = n + 1;
    end
    $display("STATUS  = 0x%08x (completion %0d)", v, v[31:16]);
    if (v[0] !== 1'b1) begin
      $display("FAIL: DONE never set for tile 2");
      errors = errors + 1;
    end
    if (v[31:16] !== 16'd2) begin
      $display("FAIL: completion counter expected 2, got %0d", v[31:16]);
      errors = errors + 1;
    end

    // Result pointer is still at element 1; all-ones gives 8 there too.
    reg_read(4'h6, v);
    $display("RESULT  = 0x%08x (%0d)  expected 8", v, $signed(v));
    if ($signed(v) !== 32'sd8) begin
      $display("FAIL: tile 2 result expected 8");
      errors = errors + 1;
    end

    $display("--- the verdict ---");
    if (errors == 0) begin
      $display("PASS: JTAG top functional check (ID, streams, tile, DONE, counters, pointer)");
    end else begin
      $display("FAIL: %0d error(s)", errors);
    end
    $display("=== DONE ===");
    $finish;
  end

  initial begin
    #50_000_000;
    $display("FAIL: testbench timed out");
    $finish;
  end

endmodule

`default_nettype wire
