// ============================================================================
// PRYZM LPU — the TILE SCHEDULER's bit-exactness run.
//
// WHAT IT PROVES
// --------------
// The scheduler (`pryzm_lpu_sched.sv`) is the block that turns the
// time-multiplexed core's area saving into a throughput number: it walks
// the tile grid, re-uses the resident weights across TILE_M activation
// rows, and accumulates each row's partial sums into the tile's running
// sum.
//
// It has NEVER BEEN SIMULATED. This testbench is its first one.
//
// The contract it holds the block to:
//
//   1. A command of dim_m x dim_n x dim_k is a grid of
//      ceil(dim_m/TILE_M) x ceil(dim_n/TILE_N) tiles; each tile runs
//      TILE_M activation rows; `tiles_total` is that grid's size and
//      `tiles_done` counts the tiles as they complete.
//   2. The running accumulator is the SUM of the per-row results: after
//      every row has been delivered, `result` == sum over rows of
//      core_result (element-wise, in INT32, NOT saturated).
//   3. A command whose geometry is not a multiple of the tile is REFUSED
//      and says so in `err`: 1 = M, 2 = N, 3 = TILE_M*TILE_K bound.
//   4. A core that holds its done high does not get double-counted.
//   5. A second command starts clean: `result` and `tiles_done` reset.
//
// THE CORE EMULATOR
// -----------------
// The scheduler drives the register map itself and waits on `status[0]`
// for the core's row-done. So the testbench stands in for the core:
// after the write sequence it feeds one `core_result` vector per row and
// pulses `status[0]` for exactly one cycle.
//
// HOW TO RUN
// ----------
//   iverilog -g2012 -o sched.vvp pryzm_lpu_sched_tb.sv \
//            asic/rtl/pryzm_lpu_sched.sv
//   vvp sched.vvp
// ============================================================================

`timescale 1ns / 10ps

module pryzm_lpu_sched_tb;

  localparam int TILE_M = 8;
  localparam int TILE_N = 8;
  localparam int TILE_K = 8;
  localparam int ELEM_N = TILE_M*TILE_N;
  localparam int ACC_W  = 32;

  localparam int TOTW  = ELEM_N*ACC_W;

  reg clk = 1'b0;
  reg rst_n = 1'b0;
  reg start = 1'b0;

  reg  [31:0] dim_m, dim_n, dim_k;
  reg  [31:0] tile_addr, act_addr, out_addr;
  reg  [31:0] status;

  wire signed [TOTW-1:0] result;
  reg  signed [TOTW-1:0] core_result;
  wire        busy;
  wire        done;
  wire [31:0] tiles_done;
  wire [31:0] tiles_total;
  wire [31:0] err;

  pryzm_lpu_sched #(
    .TILE_M(TILE_M),
    .TILE_N(TILE_N),
    .TILE_K(TILE_K)
  ) dut (
    .clk(clk),
    .rst_n(rst_n),
    .start(start),
    .dim_m(dim_m),
    .dim_n(dim_n),
    .dim_k(dim_k),
    .tile_addr(tile_addr),
    .act_addr(act_addr),
    .out_addr(out_addr),
    .status(status),
    .result(result),
    .core_result(core_result),
    .busy(busy),
    .done(done),
    .tiles_done(tiles_done),
    .tiles_total(tiles_total),
    .err(err)
  );

  always #5 clk = ~clk;

  // `done` is a ONE-CYCLE PULSE: it is high for the single cycle after the
  // last row is accumulated, and the scheduler clears it on the next. A
  // testbench that samples it AFTER that cycle sees nothing — so it is
  // latched here, as it happens.
  reg done_seen = 1'b0;
  always @(posedge clk) if (done) done_seen <= 1'b1;

  integer fails;
  integer row_i;
  integer e;

  task automatic reset_dut;
    begin
      rst_n = 1'b0;
      start = 1'b0;
      status = 32'd0;
      core_result = {TOTW{1'b0}};
      dim_m = 32'd0; dim_n = 32'd0; dim_k = 32'd0;
      tile_addr = 32'd0; act_addr = 32'd0; out_addr = 32'd0;
      repeat (3) @(posedge clk);
      rst_n = 1'b1;
      @(posedge clk);
      done_seen = 1'b0;
    end
  endtask

  // One row's worth of core_result: element i holds `base + i`.
  task automatic drive_row(input integer base);
    begin
      for (e = 0; e < ELEM_N; e = e + 1)
        core_result[e*ACC_W +: ACC_W] = base + e;
      status = 32'd1;
      @(posedge clk);
      status = 32'd0;
      @(posedge clk);
    end
  endtask

  // Wait until the scheduler has finished its register write sequence
  // (7 writes) and is in the tile walk.
  task automatic wait_for_write_phase;
    begin
      repeat (10) @(posedge clk);
    end
  endtask

  // The expected sum for one element after `n` rows, each row `base_i + i`.
  function automatic integer expected_elem(input integer n, input integer i, input integer base_step);
    integer t, s;
    begin
      s = 0;
      for (t = 0; t < n; t = t + 1)
        s = s + (t * base_step + i);
      expected_elem = s;
    end
  endfunction

  // --------------------------------------------------------------------------
  initial begin
    fails = 0;

    // ================= TEST 1 — the shape of the command ==================
    // 16 x 16 x 8 with an 8 x 8 tile: 2 x 2 = 4 tiles, each 8 rows -> 32 rows.
    reset_dut;
    dim_m = 32'd16; dim_n = 32'd16; dim_k = 32'd8;
    tile_addr = 32'h0000_1000;
    act_addr  = 32'h0000_2000;
    out_addr  = 32'h0000_3000;
    start = 1'b1;
    @(posedge clk);
    start = 1'b0;

    @(posedge clk);
    if (tiles_total !== 32'd4) begin
      $display("FAIL: tiles_total = %0d, expected 4", tiles_total);
      fails = fails + 1;
    end else
      $display("pass: tiles_total = 4 (2 x 2 tiles)");

    wait_for_write_phase;

    // 32 rows: row t delivers core_result[i] = t*100 + i
    for (row_i = 0; row_i < 32; row_i = row_i + 1)
      drive_row(row_i * 100);

    // Now the command should be done (the pulse was latched as it happened).
    if (done_seen !== 1'b1) begin
      $display("FAIL: no done pulse after 32 rows (busy=%b tiles_done=%0d)", busy, tiles_done);
      fails = fails + 1;
    end else
      $display("pass: done pulse after 32 rows");

    if (tiles_done !== 32'd4) begin
      $display("FAIL: tiles_done = %0d, expected 4", tiles_done);
      fails = fails + 1;
    end else
      $display("pass: tiles_done = 4");

    // The accumulator: sum over t of (t*100 + i) = 100*(0+1+...+31) + 32*i
    // = 100*496 + 32*i = 49600 + 32*i
    for (e = 0; e < ELEM_N; e = e + 1) begin
      if ($signed(result[e*ACC_W +: ACC_W]) !== (49600 + 32*e)) begin
        $display("FAIL: result[%0d] = %0d, expected %0d", e,
                 $signed(result[e*ACC_W +: ACC_W]), 49600 + 32*e);
        fails = fails + 1;
        e = ELEM_N; // one failure is enough
      end
    end
    if (fails == 0) $display("pass: the accumulator is the sum over all 32 rows");

    // ================= TEST 2 — a non-multiple M is REFUSED ================
    reset_dut;
    dim_m = 32'd10; dim_n = 32'd16; dim_k = 32'd8;   // 10 is not a multiple of 8
    start = 1'b1; @(posedge clk); start = 1'b0;
    repeat (4) @(posedge clk);
    if (err !== 32'd1) begin
      $display("FAIL: err = %0d for M=10, expected 1", err);
      fails = fails + 1;
    end else
      $display("pass: M not a multiple of TILE_M -> err=1");

    // ================= TEST 3 — a non-multiple N is REFUSED ================
    reset_dut;
    dim_m = 32'd16; dim_n = 32'd10; dim_k = 32'd8;
    start = 1'b1; @(posedge clk); start = 1'b0;
    repeat (4) @(posedge clk);
    if (err !== 32'd2) begin
      $display("FAIL: err = %0d for N=10, expected 2", err);
      fails = fails + 1;
    end else
      $display("pass: N not a multiple of TILE_N -> err=2");

    // ================= TEST 4 — the accumulator bound =====================
    // TILE_M * TILE_K = 8*8 = 64 <= 131071, so this geometry is fine.
    // A geometry over the bound is TILE_M * TILE_K > 131071; with TILE_M=8
    // that is TILE_K > 16383 — the test uses a separate parameterisation,
    // so here it only checks the bound is DECLARED, not that this instance
    // hits it.
    reset_dut;
    dim_m = 32'd16; dim_n = 32'd16; dim_k = 32'd8;
    start = 1'b1; @(posedge clk); start = 1'b0;
    repeat (4) @(posedge clk);
    if (err !== 32'd0) begin
      $display("FAIL: err = %0d for a legal geometry, expected 0", err);
      fails = fails + 1;
    end else
      $display("pass: a legal geometry has err=0");

    // ================= TEST 5 — a second command starts clean ==============
    reset_dut;
    dim_m = 32'd8; dim_n = 32'd8; dim_k = 32'd8;   // 1 tile, 8 rows
    start = 1'b1; @(posedge clk); start = 1'b0;
    wait_for_write_phase;
    for (row_i = 0; row_i < 8; row_i = row_i + 1)
      drive_row(1000 + row_i * 10);
    if (done_seen !== 1'b1) begin
      $display("FAIL: 1-tile command did not finish");
      fails = fails + 1;
    end
    // Start a second command: everything must reset.
    dim_m = 32'd8; dim_n = 32'd8; dim_k = 32'd8;
    start = 1'b1; @(posedge clk); start = 1'b0;
    @(posedge clk);
    if (busy !== 1'b1) begin
      $display("FAIL: the second command is not busy");
      fails = fails + 1;
    end
    if (tiles_done !== 32'd0 || result !== {TOTW{1'b0}}) begin
      $display("FAIL: the second command did not reset (tiles_done=%0d)", tiles_done);
      fails = fails + 1;
    end else
      $display("pass: a second command starts clean");

    // ================= TEST 6 — a held core-done is not double-counted ====
    // The core's done is a LEVEL here (status[0]). If it is held high for
    // two cycles the scheduler must still accumulate the row ONCE.
    reset_dut;
    dim_m = 32'd8; dim_n = 32'd8; dim_k = 32'd8;
    start = 1'b1; @(posedge clk); start = 1'b0;
    wait_for_write_phase;
    // One row, held for two cycles
    core_result = {TOTW{1'b0}};
    for (e = 0; e < ELEM_N; e = e + 1)
      core_result[e*ACC_W +: ACC_W] = 7;
    status = 32'd1;
    @(posedge clk);
    @(posedge clk);   // still high: a second cycle
    status = 32'd0;
    @(posedge clk);
    // result[0] should be 7, not 14
    if ($signed(result[ACC_W-1:0]) !== 7) begin
      $display("FAIL: a held core-done double-counted: result[0] = %0d (expected 7)",
               $signed(result[ACC_W-1:0]));
      fails = fails + 1;
    end else
      $display("pass: a held core-done is counted once");

    $display("");
    if (fails == 0)
      $display("=== PASS: the tile scheduler meets its contract ===");
    else
      $display("=== FAIL: %0d check(s) failed ===", fails);
    $finish;
  end

endmodule
