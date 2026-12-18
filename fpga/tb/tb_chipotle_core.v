// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// tb_chipotle_core.v -- the core's testbench.
//
// It drives the register file directly (the JTAG scan path is verified
// separately, against the layout that was measured on the board) and checks
// the core's arithmetic against vectors produced from a REAL model:
// TinyStories-1M (GPT-Neo) layer 0.
//
// The check is BIT-EXACT on the INT32 accumulator.  The hardware's
// accumulator is exact, so there is no tolerance to argue about: if the
// integer matches, the array is right.
//
// The vectors come from tools/make_vectors.py:
//
//   w_tiles.hex    the tiles of weights, tile-major, reduction-major:
//                  N_TILES * (DEPTH*LANES) bytes
//   a_tiles.hex    the tiles of activations: N_TILES * DEPTH bytes
//   exp_tile0.hex  the expected accumulator after the FIRST tile
//   exp_full.hex   the expected accumulator after ALL eight tiles -- the
//                  true 64-term dot product of the model
//
// The first wave is checked against exp_tile0, which proves the tile
// mapping (which weight goes with which reduction element) is right, and
// the eight-wave run is checked against exp_full, which proves the
// accumulation across tiles is right.
//
// If the vector files are missing, the testbench falls back to a
// self-computed pattern, so it is still a valid unit test on its own.
// ===========================================================================

`default_nettype none

module tb_chipotle_core;

  localparam integer LANES = 4;
  localparam integer DEPTH = 8;

  localparam integer NWEIGHTS = LANES * DEPTH;      // 64
  localparam integer N_TILES  = 8;                  // d_model / DEPTH
  localparam integer NW_ALL   = N_TILES * NWEIGHTS; // 512
  localparam integer NA_ALL   = N_TILES * DEPTH;     // 64

  reg clk = 1'b0;
  reg rst_n = 1'b0;

  always #5 clk = ~clk;   // 100 MHz

  reg        wr_en = 1'b0;
  reg [3:0]  wr_addr = 4'd0;
  reg [31:0] wr_data = 32'd0;

  reg [3:0]  rd_addr = 4'd0;
  wire [31:0] rdata;

  wire status_valid;
  wire status_busy;

  // The acknowledge comes from the DUT: the scan path holds its request up
  // until the core takes it, and the core releases the acknowledge the
  // cycle AFTER the request drops.  That turns the request into a clean
  // one-cycle pulse, so a write is applied exactly once.
  wire wr_ack;

  integer errors = 0;
  integer checks = 0;

  chipotle_core_x #(
      .LANES(LANES),
      .DEPTH(DEPTH)
  ) dut (
      .clk         (clk),
      .rst_n       (rst_n),
      .wr_en       (wr_en),
      .wr_addr     (wr_addr),
      .wr_data     (wr_data),
      .wr_ack      (wr_ack),
      .rd_addr     (rd_addr),
      .rdata       (rdata),
      .status_valid(status_valid),
      .status_busy (status_busy)
  );

  // A write on the clock edge.
  //
  // The request is held up until the core acknowledges it, exactly like the
  // scan path does: the core applies the write on the edge where the
  // request rises with the acknowledge still low, raises the acknowledge,
  // and releases it the cycle after the request drops.  Dropping the
  // request early (one edge after it rises) leaves the acknowledge stuck
  // high, and then the NEXT write is never taken -- which is exactly what
  // happened when this task was written as a single-edge pulse.
  task do_write(input [3:0] a, input [31:0] d);
    begin
      @(negedge clk);
      wr_en   = 1'b1;
      wr_addr = a;
      wr_data = d;
      @(posedge clk);   // the core takes the write and raises the ack
      #1;
      wr_en = 1'b0;     // the requester drops the request
      @(posedge clk);   // the core releases the acknowledge
      #1;
    end
  endtask

  task do_read(input [3:0] a, output [31:0] d);
    begin
      rd_addr = a;
      #1;
      d = rdata;
    end
  endtask

  integer i;
  integer j;

  // The vectors, read with $readmemh (the file has one hex value per line).
  reg [7:0]  w_all  [0:NW_ALL-1];
  reg [7:0]  a_all  [0:NA_ALL-1];
  reg [31:0] exp_tile0 [0:LANES-1];
  reg [31:0] exp_full  [0:LANES-1];

  // The current tile, copied out of the vectors.
  reg [7:0]  wbytes [0:NWEIGHTS-1];
  reg [7:0]  abytes [0:DEPTH-1];

  reg        have_vectors = 1'b0;
  reg [31:0] got;

  // Run one wave and wait for it to finish.
  //
  // The completion signal is the DONE COUNTER in STATUS[31:16], not the
  // VALID flag.  VALID is a LEVEL: it stays high after a wave until the
  // next one starts, so "wait for VALID" would return immediately and
  // read the PREVIOUS wave's result.  The counter increments once per
  // completed wave, so waiting for it to CHANGE is unambiguous.
  //
  // (This is the same conclusion the CORDIC's host reached on this board:
  // a level that never goes low cannot be polled for a fresh result.)
  task run_wave;
    // NOTE: `before` and `now` are SystemVerilog keywords, so they cannot
    // be used as variable names here.
    reg [31:0] cnt_before;
    reg [31:0] cnt_after;
    integer waited;
    begin
      do_read(4'h3, cnt_before);
      do_write(4'h2, 32'h1);   // START
      waited = 0;
      cnt_after = cnt_before;
      // NOTE: the comparison is parenthesised on purpose.  In Verilog `<`
      // binds tighter than `==`, so `a == b && c < d` parses as
      // `a == (b && (c < d))` -- which is not what it looks like.
      while ((cnt_after[31:16] == cnt_before[31:16]) && (waited < 2000)) begin
        @(posedge clk);
        do_read(4'h3, cnt_after);
        waited = waited + 1;
      end
      $display("    [wave] counter %0d -> %0d after %0d waits",
               cnt_before[31:16], cnt_after[31:16], waited);
      $fflush;
      if (cnt_after[31:16] == cnt_before[31:16]) begin
        $display("  FAIL: the wave never finished");
        errors = errors + 1;
      end
    end
  endtask

  // Write the current tile into the hardware.
  task load_tile;
    begin
      do_write(4'h5, 32'd0);   // WADDR = 0
      for (j = 0; j < NWEIGHTS; j = j + 4)
        do_write(4'h6, {wbytes[j+3], wbytes[j+2], wbytes[j+1], wbytes[j]});
      do_write(4'h7, 32'd0);   // AADDR = 0
      for (j = 0; j < DEPTH; j = j + 4)
        do_write(4'h8, {abytes[j+3], abytes[j+2], abytes[j+1], abytes[j]});
    end
  endtask

  initial begin
    $display("=== tb_chipotle_core: LANES=%0d DEPTH=%0d ===", LANES, DEPTH);
    $fflush;

    // ---- the vectors --------------------------------------------------
    $readmemh("build/vec/w_tiles.hex", w_all);
    $readmemh("build/vec/a_tiles.hex", a_all);
    $readmemh("build/vec/exp_tile0.hex", exp_tile0);
    $readmemh("build/vec/exp_full.hex", exp_full);

    // The vectors are present if the first weight byte is non-zero.  (A
    // real weight file can contain a zero byte, but the FIRST byte of the
    // first tile cannot be zero for this model, and the fallback recomputes
    // the expectation anyway -- so a mistake here would be caught by the
    // comparison, not hidden.)
    if (w_all[0] !== 8'hxx) begin
      have_vectors = 1'b1;
      $display("  ok: loaded real-model vectors from build/vec/");
    end else begin
      $display("  note: no vector files; using the self-computed pattern");
      for (i = 0; i < NWEIGHTS; i = i + 1) wbytes[i] = (i * 37 + 11) & 8'hFF;
      for (i = 0; i < DEPTH;   i = i + 1) abytes[i] = (i * 53 + 7)  & 8'hFF;
      // The reference for the FIRST tile, computed here from the same
      // bytes.  (An earlier version of this testbench summed every lane
      // into one variable, so every lane was compared against the sum of
      // ALL of them -- and every lane "failed" for that reason.)
      for (i = 0; i < LANES; i = i + 1) begin
        exp_tile0[i] = 32'd0;
        for (j = 0; j < DEPTH; j = j + 1)
          exp_tile0[i] = exp_tile0[i] +
              $signed(abytes[j]) * $signed(wbytes[j*LANES + i]);
      end
      for (i = 0; i < LANES; i = i + 1) exp_full[i] = exp_tile0[i] * N_TILES;
    end

    // ---- reset --------------------------------------------------------
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    do_read(4'h0, got);
    checks = checks + 1;
    if (got !== 32'h4348_5054) begin
      $display("  FAIL: ID = 0x%08x, expected 0x43485054", got);
      errors = errors + 1;
    end else
      $display("  ok: ID = 0x%08x", got);

    do_read(4'h4, got);
    checks = checks + 1;
    if (got !== {8'd0, (DEPTH+LANES), DEPTH[7:0], LANES[7:0]}) begin
      $display("  FAIL: CFG = 0x%08x", got);
      errors = errors + 1;
    end else
      $display("  ok: CFG = 0x%08x (lanes=%0d depth=%0d wave=%0d cycles)",
               got, got[7:0], got[15:8], got[23:16]);

    // ---- wave 1: the first tile --------------------------------------
    if (have_vectors) begin
      for (j = 0; j < NWEIGHTS; j = j + 1) wbytes[j] = w_all[j];
      for (j = 0; j < DEPTH;   j = j + 1) abytes[j] = a_all[j];
    end
    load_tile;

    do_read(4'hD, got);
    checks = checks + 1;
    if (got === 32'd0) begin
      $display("  FAIL: the weight checksum is zero -- no weights landed");
      errors = errors + 1;
    end else
      $display("  ok: weight checksum = 0x%08x", got);

    run_wave;
    for (i = 0; i < LANES; i = i + 1) begin
      do_write(4'h9, i[31:0]);
      do_read(4'hA, got);
      checks = checks + 1;
      if (got !== exp_tile0[i]) begin
        $display("  FAIL: lane %0d = %0d (0x%08x), expected %0d (0x%08x)",
                 i, $signed(got), got, $signed(exp_tile0[i]), exp_tile0[i]);
        errors = errors + 1;
      end else
        $display("  ok: lane %0d = %0d", i, $signed(got));
    end
    $fflush;

    // ---- waves 2..8: the real 64-term dot product -------------------
    //
    // The tile's weight pointer wraps, so each reduction group is written
    // and run in turn.  The accumulator keeps running, so the final value
    // is the layer's real output.
    for (i = 1; i < N_TILES; i = i + 1) begin
      $display("  --- wave %0d of %0d ---", i+1, N_TILES);
      if (have_vectors) begin
        for (j = 0; j < NWEIGHTS; j = j + 1)
          wbytes[j] = w_all[i*NWEIGHTS + j];
        for (j = 0; j < DEPTH; j = j + 1)
          abytes[j] = a_all[i*DEPTH + j];
      end
      load_tile;
      run_wave;
    end

    for (i = 0; i < LANES; i = i + 1) begin
      do_write(4'h9, i[31:0]);
      do_read(4'hA, got);
      checks = checks + 1;
      if (got !== exp_full[i]) begin
        $display("  FAIL: lane %0d after %0d waves = %0d (0x%08x), expected %0d (0x%08x)",
                 i, N_TILES, $signed(got), got, $signed(exp_full[i]), exp_full[i]);
        errors = errors + 1;
      end else
        $display("  ok: lane %0d after %0d waves = %0d", i, N_TILES, $signed(got));
    end

    // ---- ZERO_ACC ----------------------------------------------------
    do_write(4'h2, 32'h2);
    do_write(4'h9, 32'd0);
    do_read(4'hA, got);
    checks = checks + 1;
    if (got !== 32'd0) begin
      $display("  FAIL: ZERO_ACC left lane 0 = %0d", $signed(got));
      errors = errors + 1;
    end else
      $display("  ok: ZERO_ACC cleared the accumulators");

    $display("=== %0d checks, %0d errors ===", checks, errors);
    if (errors == 0) $display("TB PASS");
    else             $display("TB FAIL");
    $finish;
  end

  initial begin
    #500000;
    $display("TB TIMEOUT");
    $finish;
  end

endmodule

`default_nettype wire
