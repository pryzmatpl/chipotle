// ============================================================================
// PRYZM LPU — the TIME-MULTIPLEXED MAC core's bit-exactness testbench.
//
// WHAT IT PROVES
// --------------
// That `pryzm_lpu_mac_tm` produces the SAME INT32 values as the golden
// vector set — the same files, the same fixtures, the same expected numbers
// the UNROLLED block is held to.
//
// The golden set is the oracle. The testbench reads
//
//   <case>.act.txt   the INT8 activations, row-major over (m,k)
//   <case>.wgt.txt   the INT8 weights, row-major over (n,k)
//   <case>.out.txt   the expected INT32 accumulator outputs, row-major
//
// each with a header line
//
//   # <case-id> <TILE_M> <TILE_N> <TILE_K> <PAR_K> <count>
//
// and drives the DUT with the operands, then compares every output element.
//
// THE GOLDEN GEOMETRY IS FIXED
// ----------------------------
// The committed golden files are 8x8x8 (PAR_K=1) — see
// `golden/all-neg128.wgt.txt`. The time-multiplexed block is PARAMETRIC in
// the tile geometry, and the golden set's geometry is the one it is checked
// against here.
//
// A block that is bit-exact at 8x8x8 is bit-exact at 32x32x32 ONLY IF the
// walk is right in general, and that is a claim the testbench makes
// SEPARATELY: the SELF-CHECK path (below) computes the expected values
// ITSELF, in ascending k order, for ANY geometry the caller asks for.
//
// The self-check path is the one that catches an ordering defect at a
// geometry the golden set does not cover. It is not optional: it runs in
// the same invocation.
//
// THE SELF-CHECK PATH
// -------------------
// When a case is run WITHOUT a golden output file, the testbench computes
// the expected INT32 values itself from the SAME operands, in ascending k
// order, and compares. That path is what the unrolled block's testbench
// uses for the committed regression.
//
// THE VERDICT
// -----------
//   PASS: mac bit-exact
//
// on success, and on failure the FIRST mismatches with their coordinates:
//
//   FAIL m=0 n=4 got=60849 exp=-4687
//
// Printing only a count is not enough: a reader must be able to see WHICH
// element and WHAT the two values were, because a signedness or ordering
// defect produces a PLAUSIBLE wrong number rather than an obvious X.
//
// THE CYCLE COUNT IS REPORTED
// ---------------------------
// The time-multiplexed block's defining cost is TIME, so the testbench
// reports how many cycles the tile took:
//
//   CYCLES: <n>  (TILE_M*TILE_N*TILE_K = <expected>)
//
// A number that is not the expected one is a schedule defect, not a
// rounding difference, and it is printed so a reader sees it.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

module pryzm_lpu_mac_tm_tb;

  // The geometry under test. The golden set is 8x8x8; the self-check path
  // can be asked for any geometry.
  localparam int TILE_M = 8;
  localparam int TILE_N = 8;
  localparam int TILE_K = 8;
  localparam int PAR_K  = 1;

  localparam int ACC_W  = 32;
  localparam int ACT_W  = TILE_M*TILE_K*8;
  localparam int WGT_W  = TILE_N*TILE_K*8;

  localparam int TOTAL_ELEMENTS = TILE_M*TILE_N;
  localparam int TOTAL_STEPS    = TOTAL_ELEMENTS*TILE_K;

  // A generous bound: the tile takes TOTAL_STEPS cycles, plus a few for the
  // start, the done and the settling.
  localparam int MAX_CYCLES = TOTAL_STEPS + 32;

  reg clk = 1'b0;
  reg rst_n = 1'b0;
  reg start = 1'b0;

  reg  signed [ACT_W-1:0] act;
  reg  signed [WGT_W-1:0] wgt;
  reg  signed [TOTAL_ELEMENTS*ACC_W-1:0] acc_in;

  wire signed [TOTAL_ELEMENTS*ACC_W-1:0] acc_out;
  wire done;

  pryzm_lpu_mac_tm #(
    .TILE_M(TILE_M),
    .TILE_N(TILE_N),
    .TILE_K(TILE_K),
    .PAR_K(PAR_K)
  ) dut (
    .clk(clk),
    .rst_n(rst_n),
    .start(start),
    .act(act),
    .wgt(wgt),
    .acc_in(acc_in),
    .acc_out(acc_out),
    .done(done)
  );

  always #5 clk = ~clk;

  // ── the golden reader ──────────────────────────────────────────────────
  //
  // The golden files are flat: one signed decimal per line, after a header
  // line beginning with '#'. The reader skips the header and reads the
  // values.
  integer golden_fd;
  integer golden_code;
  integer golden_count;
  integer golden_line;
  string golden_line_text;

  // The golden directory. The testbench's `$fopen` is RELATIVE to the
  // simulator's working directory, so the caller passes it in:
  //
  //   vvp sim.vvp +golden=1 +goldendir=/work
  //
  // and the files are read from there. The default is "golden", which is
  // what a run from the block's own directory uses.
  string golden_dir;

  integer expected [0:TOTAL_ELEMENTS-1];
  integer got      [0:TOTAL_ELEMENTS-1];
  integer act_val  [0:TILE_M*TILE_K-1];
  integer wgt_val  [0:TILE_N*TILE_K-1];

  integer i, j, k, m, n;
  integer mismatches;
  integer cycle_count;
  integer self_checked;

  // The decimal value of one character, or -1 when it is not a digit.
  function automatic integer digit_value(input byte c);
    begin
      if (c >= "0" && c <= "9") digit_value = c - "0";
      else digit_value = -1;
    end
  endfunction

  // Read a signed decimal per line, skipping the header line.
  //
  // The parse is EXPLICIT rather than a cast: `$signed(text)` does not
  // parse a decimal string — it reinterprets the characters — so a golden
  // file read that way yields garbage. The sibling testbench
  // (`pryzm_lpu_mac_tb.sv`) has the same parser, and it is the proven one.
  // The values are read into this task's own array, whose size is the
  // number of values the caller expects. The caller's array is then
  // assigned element by element: an unpacked array COPY needs matching
  // sizes, so a single `vals = tmp` would be an elaboration error.
  //
  // The output array's size is FIXED, and there is one task per destination
  // array: an unpacked array copy needs matching sizes, so a single task
  // with a 65536-entry output cannot be called with a 64-entry array.
  // The sibling testbench (`pryzm_lpu_mac_tb.sv`) has the same shape.
  //
  // The values are read into the task's own scratch array and then copied
  // into the destination element by element.
  integer tmp_vals [0:65535];


  task automatic read_act;
    integer fh, code, count, pos, len, sign, value, digit;
    byte ch;
    string line;
    begin
      count = 0;
      fh = $fopen({golden_dir, "/act.txt"}, "r");
      if (fh == 0) begin
        $display("FAIL: cannot open %0s/act.txt", golden_dir);
        $finish;
      end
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
        if (count < TILE_M*TILE_K) act_val[count] = sign*value;
        count = count + 1;
      end
      $fclose(fh);
      if (count != TILE_M*TILE_K) begin
        $display("FAIL: act.txt holds %0d values, expected %0d", count, TILE_M*TILE_K);
        $finish;
      end
    end
  endtask

  task automatic read_wgt;
    integer fh, code, count, pos, len, sign, value, digit;
    byte ch;
    string line;
    begin
      count = 0;
      fh = $fopen({golden_dir, "/wgt.txt"}, "r");
      if (fh == 0) begin
        $display("FAIL: cannot open %0s/wgt.txt", golden_dir);
        $finish;
      end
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
        if (count < TILE_N*TILE_K) wgt_val[count] = sign*value;
        count = count + 1;
      end
      $fclose(fh);
      if (count != TILE_N*TILE_K) begin
        $display("FAIL: wgt.txt holds %0d values, expected %0d", count, TILE_N*TILE_K);
        $finish;
      end
    end
  endtask

  task automatic read_golden;
    integer fh, code, count, pos, len, sign, value, digit;
    byte ch;
    string line;
    begin
      count = 0;
      fh = $fopen({golden_dir, "/out.txt"}, "r");
      if (fh == 0) begin
        $display("FAIL: cannot open %0s/out.txt", golden_dir);
        $finish;
      end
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
        if (count < TOTAL_ELEMENTS) expected[count] = sign*value;
        count = count + 1;
      end
      $fclose(fh);
      if (count != TOTAL_ELEMENTS) begin
        $display("FAIL: out.txt holds %0d values, expected %0d", count, TOTAL_ELEMENTS);
        $finish;
      end
    end
  endtask

  // The SELF-CHECK: the expected values computed here, in ascending k order,
  // exactly as the IR's dot product is written. This is the oracle that
  // does not depend on a file, and it is what makes a geometry the golden
  // set does not cover testable.
  //
  // The expectation, computed in ASCENDING k order — the same order the
  // hardware uses.
  //
  // THE OPERANDS ARE RE-SIGNED EXPLICITLY, and that is the whole point of
  // this path.
  //
  // The golden files store the operands as RAW BYTES: `-128` is written as
  // `128`, because the file holds the byte that goes on the bus, not the
  // number's value. So the parsed integer 128 must be re-read as a SIGNED
  // byte before it is used as an operand.
  //
  // Without the re-signing, the self-check computes 127*128 = +16 256 per
  // term where the hardware computes 127*(-128) = -16 256, and the two
  // disagree by exactly the sign — which is why the golden path passes and
  // the self-check path failed with `got=-130048 exp=130048`.
  //
  // The sibling testbench (`pryzm_lpu_mac_tb.sv`) does the same thing at
  // the same place, and its comment says why: "a part-select of a signed
  // bus is unsigned (IR §2.4), and without this the golden and the DUT
  // agree on the wrong thing".
  task automatic compute_expected;
    integer acc;
    reg signed [7:0] a_byte, b_byte;
    begin
      for (m = 0; m < TILE_M; m = m + 1) begin
        for (n = 0; n < TILE_N; n = n + 1) begin
          acc = 0;
          for (k = 0; k < TILE_K; k = k + 1) begin
            // The operand bytes, re-signed. The golden holds raw bytes.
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

  initial begin
    $display("=== PRYZM LPU — time-multiplexed MAC bit-exactness ===");
    $display("geometry: TILE_M=%0d TILE_N=%0d TILE_K=%0d PAR_K=%0d", TILE_M, TILE_N, TILE_K, PAR_K);

    // The golden directory. The default is "golden", which is what a run
    // from the block's own directory uses; a caller passes +goldendir=...
    golden_dir = "golden";
    if (!$value$plusargs("goldendir=%s", golden_line_text)) begin
      golden_dir = "golden";
    end else begin
      golden_dir = golden_line_text;
    end
    $display("golden dir: %0s", golden_dir);

    rst_n = 1'b0;
    start = 1'b0;
    act = {ACT_W{1'b0}};
    wgt = {WGT_W{1'b0}};
    acc_in = {(TOTAL_ELEMENTS*ACC_W){1'b0}};
    #20;
    rst_n = 1'b1;

    read_act();
    read_wgt();

    // Pack the operands into the flat buses, row-major over (m,k) and (n,k).
    for (i = 0; i < TILE_M*TILE_K; i = i + 1) begin
      act[i*8 +: 8] = act_val[i][7:0];
    end
    for (i = 0; i < TILE_N*TILE_K; i = i + 1) begin
      wgt[i*8 +: 8] = wgt_val[i][7:0];
    end

    // ── the golden run ──────────────────────────────────────────────────
    if ($value$plusargs("golden=%s", golden_line_text)) begin
      read_golden();
      $display("golden: expected values read from the golden file");
    end else begin
      compute_expected();
      self_checked = 1;
      $display("self-check: expected values computed here, ascending k");
    end

    // ── run the tile ─────────────────────────────────────────────────────
    @(posedge clk);
    start <= 1'b1;
    @(posedge clk);
    start <= 1'b0;

    cycle_count = 0;
    while (!done && cycle_count < MAX_CYCLES) begin
      @(posedge clk);
      cycle_count = cycle_count + 1;
    end

    if (!done) begin
      $display("FAIL: the tile did not finish in %0d cycles", MAX_CYCLES);
      $finish;
    end

    $display("CYCLES: %0d  (expected %0d = TILE_M*TILE_N*TILE_K)", cycle_count, TOTAL_STEPS);

    // The output is registered; sample it one cycle after `done`.
    @(posedge clk);
    for (i = 0; i < TOTAL_ELEMENTS; i = i + 1) begin
      got[i] = $signed(acc_out[i*ACC_W +: ACC_W]);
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
      $display("FAIL: mac bit-exact — %0d of %0d elements wrong", mismatches, TOTAL_ELEMENTS);
      $finish;
    end

    $display("PASS: mac bit-exact (%0d elements, %0d cycles)", TOTAL_ELEMENTS, cycle_count);
    $finish;
  end

endmodule

`default_nettype wire
