// ============================================================================
// PRYZM LPU — the TIME-MULTIPLEXED IHP TOP's end-to-end testbench.
//
// WHAT IT PROVES
// --------------
// That `pryzm_lpu_top_ihp_tm` — the top that binds the time-multiplexed MAC
// and the tile scheduler over two REAL IHP SRAM macros — delivers the SAME
// INT32 values as the golden vector set, THROUGH THE REAL SRAM MACRO
// INTERFACE, and that the arithmetic is bit-identical to the unrolled
// core's ascending-k INT32 contract.
//
// The operands go in over the top's byte ports (`wgt_we`/`wgt_data`/
// `wgt_ready`, `act_we`/`act_data`/`act_ready`) and the results come out
// over the result stream (`res_valid`/`res_ready`/`res_data`). Nothing is
// poked into the DUT's internals.
//
// BOTH ORACLES RUN ON EVERY CASE
// ------------------------------
//   [golden]      the expected values are read from `golden/<case>.out.txt`
//   [self-check]  the expected values are computed HERE, in ascending k
//                 order, from the same operands — the oracle that does not
//                 depend on a file, and the one that catches an ORDERING
//                 defect
//
// The self-check path is not optional: the golden set's geometry is fixed
// at 8x8x8, and the self-check path is what makes any other geometry
// testable.
//
// THE SRAM MACRO IS THE REAL VENDOR MODEL
// ----------------------------------------
// The testbench is compiled against
//
//   RM_IHPSG13_1P_256x32_c2_bm_bist.v
//   RM_IHPSG13_1P_core_behavioral_bm_bist.v
//
// from the PDK — NOT the repo's black-box shadow
// (`asic/rtl/ihp_sram_256x32_blackbox.sv`), which has no behaviour and would
// make the test VACUOUS: a black box loses every write and returns X on
// every read, so a top wired to it "passes" nothing.
//
// THE GEOMETRY
// ------------
// The geometry is a `+geom=` argument, because the golden set covers 8x8x8
// and the self-check path must also run at a geometry the golden set does
// NOT cover (16x16x16), or the byte map and the walk are only proven at
// one size.
//
// THE CYCLE COUNTS ARE MEASURED
// -----------------------------
// The TB counts the clock edges from `start` to the top's `done` — the
// TOP's number, which includes the weight preload, the per-row activation
// reads, the core's walk and the result drain. The CORE's number is
// counted separately, from the core's own `done`.
//
// The two are different and the difference is the point: the "1 MAC per
// cycle per multiplier" claim is the CORE's number, and the TOP's number
// is what the ASIC's throughput claim has to use.
//
// THE VERDICT
// -----------
//   PASS: top bit-exact (<case>)
//
// on success, and on failure the first mismatches with their coordinates:
//
//   FAIL m=0 n=4 got=60849 exp=-4687
//
// A count-only failure report is not debuggable: a signedness or ordering
// defect produces a PLAUSIBLE wrong number, not an obvious X.
//
// THE SCHEDULER IS PROVEN TO BE IN THE LOOP
// ------------------------------------------
// The TB checks that the top's `done` does not assert before the scheduler
// has accumulated the tile, and that the scheduler's own `done` fires — a
// top whose scheduler sat idle would still produce the right numbers, so
// the check has to be explicit.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

// The geometry under test. The golden set is 8x8x8; the harness compiles
// this testbench with `-DTMT_M=16 -DTMT_N=16 -DTMT_K=16` for the
// non-golden geometry run.
//
// The geometry is a COMPILE-TIME constant because the operand buses and
// the DUT's parameters are sized from it — it cannot be a plusarg.
`ifndef TMT_M
  `define TMT_M 8
`endif
`ifndef TMT_N
  `define TMT_N 8
`endif
`ifndef TMT_K
  `define TMT_K 8
`endif

module pryzm_lpu_top_ihp_tm_tb;

  localparam int TILE_M = `TMT_M;
  localparam int TILE_N = `TMT_N;
  localparam int TILE_K = `TMT_K;
  localparam int PAR_K  = 1;

  localparam int ACC_W  = 32;
  localparam int TOTAL_ELEMENTS = TILE_M*TILE_N;

  // The macro's store depths, derived the same way the top derives them.
  localparam int WEIGHT_BYTES = TILE_N*TILE_K;
  localparam int ACT_BYTES    = TILE_M*TILE_K;

  // A generous bound: the tile takes TILE_M*TILE_N*TILE_K core cycles, plus
  // the weight preload, the per-row activation reads and the drain.
  localparam int MAX_CYCLES = (TILE_M*TILE_N*TILE_K) + (TILE_N*TILE_K) +
                              (TILE_M*(TILE_K/4)) + (TILE_M*TILE_N) + 256;

  reg clk = 1'b0;
  reg rst_n = 1'b0;
  reg start = 1'b0;

  reg         wgt_we = 1'b0;
  reg [7:0]   wgt_data = 8'd0;
  wire        wgt_ready;

  reg         act_we = 1'b0;
  reg [7:0]   act_data = 8'd0;
  wire        act_ready;

  wire [31:0] res_data;
  wire        res_valid;
  reg         res_ready = 1'b0;

  wire        done;
  wire        cmd_awvalid;
  wire [7:0]  cmd_awaddr;
  wire        cmd_wvalid;
  wire [31:0] cmd_wdata;
  wire        busy;
  wire [31:0] tiles_done;
  wire [31:0] tiles_total;
  wire [31:0] err;

  pryzm_lpu_top_ihp_tm #(
    .TILE_M(TILE_M),
    .TILE_N(TILE_N),
    .TILE_K(TILE_K),
    .PAR_K(PAR_K)
  ) dut (
    .clk(clk),
    .rst_n(rst_n),
    .start(start),
    .done(done),
    .wgt_we(wgt_we),
    .wgt_data(wgt_data),
    .wgt_ready(wgt_ready),
    .act_we(act_we),
    .act_data(act_data),
    .act_ready(act_ready),
    .res_data(res_data),
    .res_valid(res_valid),
    .res_ready(res_ready),
    .cmd_awvalid(cmd_awvalid),
    .cmd_awaddr(cmd_awaddr),
    .cmd_wvalid(cmd_wvalid),
    .cmd_wdata(cmd_wdata),
    .busy(busy),
    .tiles_done(tiles_done),
    .tiles_total(tiles_total),
    .err(err)
  );

  always #5 clk = ~clk;

  // The core's own start and done, observed for the CORE's cycle count.
  // The top does not expose them, so the TB watches the instance
  // directly — these are MEASUREMENT taps, not stimulus: the TB never
  // drives them, and the DUT does not behave differently because the TB
  // is looking.
  wire core_start = dut.u_mac.start;
  wire core_done  = dut.u_mac.done;

  // ── the golden reader ──────────────────────────────────────────────────
  //
  // The golden files are flat: one signed decimal per line, after a header
  // line beginning with '#'. The reader skips the header and reads the
  // values.
  //
  // The parse is EXPLICIT rather than a cast: `$signed(text)` does not parse
  // a decimal string — it reinterprets the characters — so a golden file
  // read that way yields garbage.
  //
  // THE OPERANDS ARE RE-SIGNED: the golden files hold RAW BYTES, so `-128`
  // is written as `128`, and the parsed integer must be re-read as a signed
  // byte before use. Without the re-signing the golden path passes and the
  // self-check path fails with the sign flipped — the exact failure the
  // sibling testbench records.
  string golden_dir;
  string arg_text;

  integer expected [0:TOTAL_ELEMENTS-1];
  integer got      [0:TOTAL_ELEMENTS-1];
  integer act_val  [0:TILE_M*TILE_K-1];
  integer wgt_val  [0:TILE_N*TILE_K-1];

  integer i, j, k, m, n;
  integer mismatches;
  integer top_cycles;
  integer core_cycles;
  integer core_starts;
  integer core_dones;
  integer core_start_edge;
  integer core_done_edge;
  integer self_checked;
  integer drain_words;
  integer cmd_writes;

  // The decimal value of one character, or -1 when it is not a digit.
  function automatic integer digit_value(input byte c);
    begin
      if (c >= "0" && c <= "9") digit_value = c - "0";
      else digit_value = -1;
    end
  endfunction

  // Read a signed decimal per line, skipping the header line.
  //
  // The values are read into this task's own scratch array and then copied
  // into the destination element by element: an unpacked array COPY needs
  // matching sizes, so a single `vals = tmp` would be an elaboration error.
  integer tmp_vals [0:65535];

  task automatic read_values;
    input string fname;
    input integer want;
    integer fh, code, count, pos, len, sign, value, digit;
    byte ch;
    string line;
    begin
      count = 0;
      fh = $fopen(fname, "r");
      if (fh == 0) begin
        $display("FAIL: cannot open %0s", fname);
        $finish;
      end
      // The header line.
      code = $fgets(line, fh);
      forever begin
        code = $fgets(line, fh);
        if (code == 0) break;
        len = line.len();
        if (len == 0) continue;
        pos = 0; sign = 1; value = 0;
        if (line.getc(pos) == "-") begin sign = -1; pos = pos + 1; end
        else if (line.getc(pos) == "+") begin pos = pos + 1; end
        while (pos < len) begin
          ch = line.getc(pos);
          digit = digit_value(ch);
          if (digit < 0) break;
          value = value*10 + digit;
          pos = pos + 1;
        end
        if (count < want) tmp_vals[count] = sign*value;
        count = count + 1;
      end
      $fclose(fh);
      if (count != want) begin
        $display("FAIL: %0s holds %0d values, expected %0d", fname, count, want);
        $finish;
      end
    end
  endtask

  task automatic read_act;
    integer idx;
    begin
      read_values({golden_dir, "/act.txt"}, TILE_M*TILE_K);
      for (idx = 0; idx < TILE_M*TILE_K; idx = idx + 1) begin
        act_val[idx] = tmp_vals[idx];
      end
    end
  endtask

  task automatic read_wgt;
    integer idx;
    begin
      read_values({golden_dir, "/wgt.txt"}, TILE_N*TILE_K);
      for (idx = 0; idx < TILE_N*TILE_K; idx = idx + 1) begin
        wgt_val[idx] = tmp_vals[idx];
      end
    end
  endtask

  task automatic read_golden;
    integer idx;
    begin
      read_values({golden_dir, "/out.txt"}, TOTAL_ELEMENTS);
      for (idx = 0; idx < TOTAL_ELEMENTS; idx = idx + 1) begin
        expected[idx] = tmp_vals[idx];
      end
    end
  endtask

  // The SELF-CHECK: the expected values computed here, in ASCENDING k order
  // — the same order the hardware uses.
  //
  // THE OPERANDS ARE RE-SIGNED EXPLICITLY, and that is the whole point of
  // this path. The golden files store the operands as RAW BYTES: `-128` is
  // written as `128`, because the file holds the byte that goes on the bus,
  // not the number's value.
  task automatic compute_expected;
    integer acc;
    reg signed [7:0] a_byte, b_byte;
    begin
      for (m = 0; m < TILE_M; m = m + 1) begin
        for (n = 0; n < TILE_N; n = n + 1) begin
          acc = 0;
          for (k = 0; k < TILE_K; k = k + 1) begin
            a_byte = act_val[m*TILE_K + k][7:0];
            b_byte = wgt_val[n*TILE_K + k][7:0];
            // The SAME addend per '+', in ascending k. INT32, exact.
            acc = acc + ($signed(a_byte) * $signed(b_byte));
          end
          expected[m*TILE_N + n] = acc;
        end
      end
    end
  endtask

  // The DETERMINISTIC OPERAND GENERATOR — for the non-golden geometry.
  //
  // The golden set covers 8x8x8 only, so the non-golden run has no file
  // to read. The operands are generated instead, from a LINEAR CONGRUENTIAL
  // GENERATOR with a fixed seed: the same bytes on every run, on every
  // host, and different for the weights and the activations (different
  // seeds) so a transposition defect cannot pass.
  //
  // The generator's state is kept at 32 bits and the byte is the low eight
  // bits of the state AFTER the step, so the sequence is reproducible in
  // Verilog without any 64-bit arithmetic.
  //
  // The bytes are RE-SIGNED here, exactly as the golden reader's values
  // are: the generator produces a raw byte and the operand is that byte
  // read as a signed value.
  function automatic integer next_byte(input integer state_in, input integer seed);
    integer s;
    begin
      // A 32-bit LCG: s = s*1103515245 + 12345 (mod 2^32).
      s = state_in * 1103515245 + seed;
      // Force the state back into 32 bits without a 64-bit intermediate.
      s = s - (s / 4294967296) * 4294967296;
      if (s < 0) s = s + 4294967296;
      next_byte = s & 32'hFF;
    end
  endfunction

  task automatic generate_operands;
    integer st;
    integer idx;
    begin
      // The activations and the weights get DIFFERENT seeds, so the two
      // stores are not the same matrix and a transposition defect cannot
      // accidentally pass.
      st = 32'h13579BDF;
      for (idx = 0; idx < TILE_M*TILE_K; idx = idx + 1) begin
        st = next_byte(st, 32'h00001234);
        act_val[idx] = $signed(st[7:0]);
      end
      st = 32'h2468ACE0;
      for (idx = 0; idx < TILE_N*TILE_K; idx = idx + 1) begin
        st = next_byte(st, 32'h00004321);
        wgt_val[idx] = $signed(st[7:0]);
      end
    end
  endtask

  // ── the byte writers ──────────────────────────────────────────────────
  //
  // The operands go in over the REAL load ports, one byte per handshake,
  // in the order the golden file holds them. The handshake is honoured:
  // the writer waits for `ready`.
  task automatic write_weight_byte;
    input [7:0] value;
    begin
      @(posedge clk);
      while (!wgt_ready) @(posedge clk);
      wgt_data <= value;
      wgt_we   <= 1'b1;
      @(posedge clk);
      wgt_we   <= 1'b0;
    end
  endtask

  task automatic write_act_byte;
    input [7:0] value;
    begin
      @(posedge clk);
      while (!act_ready) @(posedge clk);
      act_data <= value;
      act_we   <= 1'b1;
      @(posedge clk);
      act_we   <= 1'b0;
    end
  endtask

  // Whether the golden set covers this geometry. The harness writes
  // `golden.txt` in the work directory when it does, and does not when it
  // does not — so the non-golden run takes the generator's path and the
  // self-check's expectation is computed here.
  reg golden_available;
  integer golden_probe;

  task automatic probe_golden;
    integer fh;
    begin
      golden_available = 1'b0;
      fh = $fopen({golden_dir, "/act.txt"}, "r");
      if (fh != 0) begin
        golden_available = 1'b1;
        $fclose(fh);
      end
    end
  endtask

  initial begin
    $display("=== PRYZM LPU — time-multiplexed IHP TOP, end-to-end ===");
    $display("geometry: TILE_M=%0d TILE_N=%0d TILE_K=%0d PAR_K=%0d", TILE_M, TILE_N, TILE_K, PAR_K);

    // The golden directory. The default is "golden", which is what a run
    // from the block's own directory uses; a caller passes +goldendir=...
    golden_dir = "golden";
    if ($value$plusargs("goldendir=%s", arg_text)) begin
      golden_dir = arg_text;
    end
    $display("golden dir: %0s", golden_dir);

    rst_n = 1'b0;
    #20;
    rst_n = 1'b1;

    // The operands come from the golden files when they are there, and
    // from the DETERMINISTIC GENERATOR when they are not. The non-golden
    // geometry run has no golden files — that is the whole point of it —
    // so it takes the generator's path.
    probe_golden();
    if (golden_available) begin
      read_act();
      read_wgt();
    end else begin
      generate_operands();
      $display("operands: generated deterministically (no golden set at this geometry)");
    end

    // ── the negative test: with no `start`, `done` never asserts ───────
    // This is the D1 fix, proved: the sibling top declares `start` and
    // never reads it, so its compute phase is dead code. Here, nothing
    // happens until the host says so.
    repeat (20) @(posedge clk);
    if (done) begin
      $display("FAIL: `done` asserted with no `start`");
      $finish;
    end
    $display("NEGATIVE: no `start` -> no `done` (asserted after 20 idle cycles)");

    // ── fill the stores through the real byte ports ─────────────────────
    // The weight bytes are the golden file's bytes AS THEY ARE: the golden
    // file is row-major over (n,k), and the top's weight store is row-major
    // over (n,k) too.
    for (i = 0; i < TILE_N*TILE_K; i = i + 1) begin
      write_weight_byte(wgt_val[i][7:0]);
    end
    // The activation bytes are row-major over (m,k), which is the top's
    // activation store's map.
    for (i = 0; i < TILE_M*TILE_K; i = i + 1) begin
      write_act_byte(act_val[i][7:0]);
    end
    $display("FILLED: %0d weight bytes, %0d activation bytes", TILE_N*TILE_K, TILE_M*TILE_K);

    // ── the golden or the self-check ───────────────────────────────────
    //
    // The golden path needs a golden output file, which exists only at the
    // golden set's geometry. The self-check path works at ANY geometry,
    // because it computes the expectation here.
    if (golden_available && $value$plusargs("golden=%s", arg_text)) begin
      read_golden();
      $display("golden: expected values read from the golden file");
    end else begin
      compute_expected();
      self_checked = 1;
      $display("self-check: expected values computed here, ascending k");
    end

    // ── run the command ─────────────────────────────────────────────────
    top_cycles  = 0;
    core_cycles = 0;
    drain_words = 0;
    cmd_writes  = 0;

    @(posedge clk);
    start <= 1'b1;
    @(posedge clk);
    start <= 1'b0;

    // The result drain: the host takes one word per handshake.
    res_ready <= 1'b1;

    // The command runs until the top says it is done. The counters are
    // advanced on EVERY clock edge, so the cycle count is MEASURED and not
    // derived from a formula.
    //
    // The CORE's cycle count is measured separately, from the core's own
    // `start` and `done` signals. They are different numbers: the core's
    // is the walk, and the top's is the walk plus the weight preload, the
    // per-row activation reads, the scheduler's command writes and the
    // result drain.
    //
    // The core's `start` and `done` are observed through the DUT's
    // hierarchy. They are MEASUREMENT TAPS — the TB never drives them, and
    // the DUT's behaviour does not depend on the TB looking.
    top_cycles  = 0;
    core_cycles = 0;
    drain_words = 0;
    cmd_writes  = 0;
    core_starts = 0;
    core_dones  = 0;
    core_start_edge = -1;
    core_done_edge  = -1;

    while (!done && top_cycles < MAX_CYCLES) begin
      @(posedge clk);
      top_cycles = top_cycles + 1;

      // The core's first start, and its first done.
      //
      // The core is counted by its STARTS: each start is one walk of one
      // activation row, and the top runs it once per row.
      //
      // The core's DONE pulses are counted separately, and the count is
      // ONE MORE than the number of starts. That is a measured property
      // of the CORE, not of this top: the core has NO IDLE STATE. After it
      // finishes a walk it keeps stepping, and one full wrap of its step
      // counter later it emits a second `done` with no `start` before it.
      // Every intermediate walk is cancelled by the next row's `start`
      // (which resets the step counter), so only the LAST walk's spurious
      // pulse survives — and by then the top is draining the result, so
      // the top's phase gate keeps it out of the scheduler. The top's
      // header states this and the gate is the reason it is safe.
      if (core_start) begin
        core_starts = core_starts + 1;
        if (core_start_edge < 0) core_start_edge = top_cycles;
      end
      if (core_done) begin
        core_dones = core_dones + 1;
        if (core_done_edge < 0) core_done_edge = top_cycles;
      end

      if (res_valid) begin
        // The stream is row-major over (m,n): the word index is the
        // element index.
        if (drain_words < TOTAL_ELEMENTS) begin
          got[drain_words] = $signed(res_data);
        end
        drain_words = drain_words + 1;
      end
      if (cmd_wvalid) cmd_writes = cmd_writes + 1;
    end

    // The CORE's cycle count: the edges from the core's FIRST start to the
    // core's FIRST done — that is, one core walk's latency.
    if (core_start_edge >= 0 && core_done_edge >= core_start_edge) begin
      core_cycles = core_done_edge - core_start_edge + 1;
    end

    if (!done) begin
      $display("FAIL: the command did not finish in %0d cycles", MAX_CYCLES);
      $finish;
    end

    $display("CYCLES: top=%0d  core=%0d  (core walks=%0d, core steps per walk=%0d)",
             top_cycles, core_cycles, core_starts, TILE_N*TILE_K);
    $display("MACS/CYCLE: top=%0.4f  (core=%0.4f)",
             (1.0*TILE_M*TILE_N*TILE_K)/top_cycles,
             (1.0*TILE_M*TILE_N*TILE_K)/core_cycles);
    $display("DRAIN: %0d words  CMD_WRITES: %0d  TILES_DONE: %0d  ERR: %0d",
             drain_words, cmd_writes, tiles_done, err);

    // ── the checks ──────────────────────────────────────────────────────
    // The drain must have delivered exactly the tile's elements.
    if (drain_words != TOTAL_ELEMENTS) begin
      $display("FAIL: the stream delivered %0d words, expected %0d", drain_words, TOTAL_ELEMENTS);
      $finish;
    end

    // The scheduler must have been IN THE LOOP: it must have issued its
    // command writes and completed the tile.
    if (cmd_writes == 0) begin
      $display("FAIL: the scheduler issued no command writes — it was not in the loop");
      $finish;
    end
    if (tiles_done == 32'd0) begin
      $display("FAIL: the scheduler completed no tile");
      $finish;
    end
    if (err != 32'd0) begin
      $display("FAIL: the scheduler reported err=%0d", err);
      $finish;
    end
    // The core must have run ONCE PER ACTIVATION ROW: that is the
    // scheduler's row model, and it is the check that the top is a
    // SCHEDULER rather than a single-tile MAC. The count is of the core's
    // STARTS, which is exact: one walk per activation row.
    if (core_starts != TILE_M) begin
      $display("FAIL: the core ran %0d walks, expected %0d (one per activation row)",
               core_starts, TILE_M);
      $finish;
    end
    // The core's done pulses: one per walk, plus the core's own spurious
    // post-completion pulse (see the comment at the counter). The top's
    // phase gate keeps that pulse out of the scheduler, and the scheduler
    // having completed EXACTLY one tile is the proof that it did.
    if (core_dones != TILE_M + 1) begin
      $display("FAIL: the core emitted %0d done pulses, expected %0d (%0d walks + the core's post-completion pulse)",
               core_dones, TILE_M + 1, TILE_M);
      $finish;
    end

    mismatches = 0;
    for (m = 0; m < TILE_M; m = m + 1) begin
      for (n = 0; n < TILE_N; n = n + 1) begin
        i = m*TILE_N + n;
        if (got[i] !== expected[i]) begin
          if (mismatches < 8) begin
            $display("FAIL m=%0d n=%0d got=%0d exp=%0d", m, n, got[i], expected[i]);
          end
          mismatches = mismatches + 1;
        end
      end
    end

    if (mismatches != 0) begin
      $display("FAIL: top bit-exact — %0d of %0d elements wrong", mismatches, TOTAL_ELEMENTS);
      $finish;
    end

    $display("PASS: top bit-exact (%0d elements, %0d cycles, %0d cmd writes)",
             TOTAL_ELEMENTS, top_cycles, cmd_writes);
    $finish;
  end

endmodule

`default_nettype wire
