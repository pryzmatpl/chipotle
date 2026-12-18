// PRYZM LPU — the MAC block's bit-exactness testbench (verification run V4).
//
// THE VERDICT
//
//   PASS: mac bit-exact
//
// on success, and on failure the FIRST mismatches with their coordinates:
//
//   FAIL m=0 n=4 got=60849 exp=-4687
//
// Printing only a count is not enough: a reader must be able to see WHICH
// element and WHAT the two values were, because the signedness defect the
// IR documents (§2.4) produced a PLAUSIBLE wrong number (60849) rather
// than an obvious X.
//
// THE GOLDEN
//
// The golden files use the IR's format (§4.4): a flat, headerless,
// one-value-per-line text file, one file per case, with a header line
//
//   # <case-id> <TILES_M> <TILES_N> <TILE_K> <PAR_K> <count>
//
// and then one signed decimal value per line.  Three files per case:
//
//   <case-id>.act.txt   the INT8 activations, row-major over (m,k)
//   <case-id>.wgt.txt   the INT8 weights, row-major over (n,k)
//   <case-id>.out.txt   the expected INT32 accumulator outputs, row-major
//
// The expected output is the RAW INT32 dot product with NO requantisation
// (IR §3.3): the shift belongs to the quantiser layer above.
//
// THE SELF-CHECK PATH
//
// When no golden directory is supplied, the testbench computes the expected
// values ITSELF, from the same operands, in ascending k order, and compares
// the DUT against that.  That path is the SELF-CHECK path: it is what
// catches the §2.4 signedness defect, and it is the path the committed
// regression log uses.
//
// THE FULL VECTOR SET
//
// When a golden directory IS supplied, the testbench runs EVERY case the
// caller lists with +cases=<id1>,<id2>,... , prints the count it ran, and
// FAILS if a case file is missing.  The caller builds the list from the
// directory, so the printed count must equal the number of case files
// present (IR §4.5).

`timescale 1ns/1ps
`default_nettype none

module pryzm_lpu_mac_tb;

  // The geometry under test.  The yosys scripts override these with
  // -chparam when they build a non-default configuration.
  parameter int TILES_M = 8;
  parameter int TILES_N = 8;
  parameter int TILE_K  = 8;
  parameter int PAR_K   = 1;

  localparam int ACC_N = TILES_M*TILES_N;
  localparam int ACT_W = TILES_M*TILE_K*8;
  localparam int WGT_W = TILES_N*TILE_K*8;
  localparam int ACC_W = ACC_N*32;
  localparam int GROUPS = (TILE_K + PAR_K - 1) / PAR_K;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic start = 1'b0;
  logic signed [ACT_W-1:0] act;
  logic signed [WGT_W-1:0] wgt;
  logic signed [ACC_W-1:0] acc_in;
  logic signed [ACC_W-1:0] acc_out;
  logic done;

  always #5 clk = ~clk;

  pryzm_lpu_mac #(
    .TILES_M(TILES_M),
    .TILES_N(TILES_N),
    .TILE_K (TILE_K),
    .PAR_K  (PAR_K)
  ) dut (
    .clk    (clk),
    .rst_n  (rst_n),
    .start  (start),
    .act    (act),
    .wgt    (wgt),
    .acc_in (acc_in),
    .acc_out(acc_out),
    .done   (done)
  );

  // The expectations, one per (m,n).
  integer signed expected [0:ACC_N-1];
  integer errors = 0;
  integer cases_run = 0;
  integer i;
  integer kk;
  integer m;
  integer n;
  integer signed a;
  integer signed b;
  integer signed got;

  // The number of cycles a tile takes: the `start` cycle plus one cycle per
  // group.
  localparam int TILE_CYCLES = GROUPS + 2;

  // ─────────────────────────── the run ───────────────────────────

  // Drive one tile and check it.
  task automatic run_tile;
    begin
      @(negedge clk);
      start = 1'b1;
      @(posedge clk);
      #1;
      @(negedge clk);
      start = 1'b0;

      // Wait for `done`.
      for (i = 0; i < TILE_CYCLES + 8; i = i + 1) begin
        if (done) break;
        @(posedge clk);
        #1;
      end

      if (!done) begin
        $display("FAIL: done never rose within %0d cycles", TILE_CYCLES + 8);
        errors = errors + 1;
      end

      for (m = 0; m < TILES_M; m = m + 1) begin
        for (n = 0; n < TILES_N; n = n + 1) begin
          got = acc_out[(m*TILES_N + n)*32 +: 32];
          if (got !== expected[m*TILES_N + n]) begin
            if (errors < 5) begin
              $display("FAIL m=%0d n=%0d got=%0d exp=%0d",
                       m, n, got, expected[m*TILES_N + n]);
            end
            errors = errors + 1;
          end
        end
      end
      cases_run = cases_run + 1;
    end
  endtask

  // The expectation, computed in ASCENDING k order — the same order the
  // hardware uses (IR §3.4).  The operand slices are re-signed EXPLICITLY:
  // a part-select of a signed bus is unsigned (IR §2.4), and without this
  // the golden and the DUT agree on the wrong thing.
  //
  // The expectation starts from the INCOMING accumulator, because the
  // hardware's accumulator takes acc_in on the `start` cycle and adds the
  // products on top of it (IR §3.3: "acc <- acc + product").
  task automatic compute_expected;
    begin
      for (m = 0; m < TILES_M; m = m + 1) begin
        for (n = 0; n < TILES_N; n = n + 1) begin
          expected[m*TILES_N + n] = $signed(acc_in[(m*TILES_N + n)*32 +: 32]);
          for (kk = 0; kk < TILE_K; kk = kk + 1) begin
            a = $signed(act[(m*TILE_K + kk)*8 +: 8]);
            b = $signed(wgt[(n*TILE_K + kk)*8 +: 8]);
            expected[m*TILES_N + n] = expected[m*TILES_N + n] + a*b;
          end
        end
      end
    end
  endtask

  // ─────────────────────────── the cases ───────────────────────────

  // A deterministic pseudo-random operand fill.  The generator is a plain
  // LCG so the same seed gives the same operands on every simulator.
  task automatic fill_random(input integer seed);
    begin
      act = '0;
      wgt = '0;
      acc_in = '0;
      for (i = 0; i < TILES_M*TILE_K; i = i + 1) begin
        a = (seed*1103515245 + i*12345) % 256;
        if (a > 127) a = a - 256;
        act[i*8 +: 8] = a[7:0];
      end
      for (i = 0; i < TILES_N*TILE_K; i = i + 1) begin
        b = (seed*22695477 + i*69069) % 256;
        if (b > 127) b = b - 256;
        wgt[i*8 +: 8] = b[7:0];
      end
      for (i = 0; i < ACC_N; i = i + 1) acc_in[i*32 +: 32] = 32'sd0;
    end
  endtask

  // The all-zero case.
  task automatic case_zero;
    begin
      act = '0; wgt = '0; acc_in = '0;
      compute_expected();
      run_tile();
    end
  endtask

  // The all-0x80 case: every operand is -128, so every product is +16384.
  // An unsigned accumulation of 0x8080 gives +32896 instead of +16384, so
  // this is the case that catches a signedness bug (IR §4.5).
  task automatic case_all_negative_128;
    begin
      act = '0; wgt = '0; acc_in = '0;
      for (i = 0; i < TILES_M*TILE_K; i = i + 1) act[i*8 +: 8] = 8'h80;
      for (i = 0; i < TILES_N*TILE_K; i = i + 1) wgt[i*8 +: 8] = 8'h80;
      compute_expected();
      run_tile();
    end
  endtask

  // The all-0x7f case: every operand is +127.
  task automatic case_all_positive_127;
    begin
      act = '0; wgt = '0; acc_in = '0;
      for (i = 0; i < TILES_M*TILE_K; i = i + 1) act[i*8 +: 8] = 8'h7f;
      for (i = 0; i < TILES_N*TILE_K; i = i + 1) wgt[i*8 +: 8] = 8'h7f;
      compute_expected();
      run_tile();
    end
  endtask

  // The mixed-extremes case: act is +127, wgt is -128, so every product is
  // -16256.  This is the case that catches a sign-extension bug that the
  // all-0x80 case does not.
  task automatic case_mixed_extremes;
    begin
      act = '0; wgt = '0; acc_in = '0;
      for (i = 0; i < TILES_M*TILE_K; i = i + 1) act[i*8 +: 8] = 8'h7f;
      for (i = 0; i < TILES_N*TILE_K; i = i + 1) wgt[i*8 +: 8] = 8'h80;
      compute_expected();
      run_tile();
    end
  endtask

  // A case that exercises EVERY (m,n) pair with a NON-ZERO result: the
  // operands are staggered so no product is zero.
  task automatic case_all_pairs_nonzero;
    begin
      act = '0; wgt = '0; acc_in = '0;
      for (i = 0; i < TILES_M*TILE_K; i = i + 1) act[i*8 +: 8] = (i % 2 == 0) ? 8'sd7 : 8'sd11;
      for (i = 0; i < TILES_N*TILE_K; i = i + 1) wgt[i*8 +: 8] = (i % 3 == 0) ? 8'sd13 : 8'sd17;
      compute_expected();
      run_tile();
    end
  endtask

  // A case with a NON-ZERO incoming accumulator, so the `acc_in` path is
  // exercised and not just the zero path.
  task automatic case_nonzero_acc_in(input integer seed);
    begin
      fill_random(seed);
      for (i = 0; i < ACC_N; i = i + 1) begin
        a = (seed*69069 + i*1103515245) % 65536;
        if (a > 32767) a = a - 65536;
        acc_in[i*32 +: 32] = a[31:0];
      end
      compute_expected();
      run_tile();
    end
  endtask

  // ─────────────────────────── the golden files ───────────────────────────
  //
  // The golden directory is supplied with +golden=<dir>.  Each case is
  // <case-id>.act.txt, <case-id>.wgt.txt and <case-id>.out.txt.
  //
  // The case list comes from the DIRECTORY, supplied as
  // +cases=<id1>,<id2>,... , because Verilog cannot list a directory.

  string golden_dir;
  string case_list;

  // The values read from the last file.
  integer signed acts [0:TILES_M*TILE_K-1];
  integer signed wgts [0:TILES_N*TILE_K-1];
  integer signed outs [0:ACC_N-1];

  // Read one value file.  `expect_n` is the count the file must hold; the
  // count actually read is left in `read_count`, and a mismatch is an error.
  //
  // Icarus Verilog 14.0 does not support a function with an OUTPUT argument
  // ("Function arguments must be input ports"), so the values land in the
  // module-level arrays above and the count in `read_count`.
  task automatic read_values(input string path, input integer expect_n,
                             output integer signed vals[0:ACC_N-1]);
    integer fh;
    integer code;
    integer count;
    integer value;
    integer sign;
    integer digit;
    integer pos;
    integer len;
    byte ch;
    string line;
    begin
      count = 0;
      fh = $fopen(path, "r");
      if (fh == 0) begin
        $display("FAIL: cannot open %s", path);
        errors = errors + 1;
        vals[0] = 0;
        return;
      end
      // Skip the header line.
      code = $fgets(line, fh);
      // Read the values, one per line.
      forever begin
        code = $fgets(line, fh);
        if (code == 0) break;
        len = line.len();
        if (len == 0) continue;
        // Parse a signed decimal.
        pos = 0;
        sign = 1;
        value = 0;
        if (line.getc(pos) == "-") begin
          sign = -1;
          pos = pos + 1;
        end else if (line.getc(pos) == "+") begin
          pos = pos + 1;
        end
        while (pos < len) begin
          ch = line.getc(pos);
          digit = digit_value(ch);
          if (digit < 0) break;
          value = value*10 + digit;
          pos = pos + 1;
        end
        if (count < ACC_N) begin
          vals[count] = sign*value;
        end
        count = count + 1;
      end
      $fclose(fh);
      if (count != expect_n) begin
        $display("FAIL: %s holds %0d values, expected %0d", path, count, expect_n);
        errors = errors + 1;
      end
    end
  endtask

  // The decimal value of one character, or -1 when it is not a digit.
  function automatic integer digit_value(input byte c);
    begin
      if (c >= "0" && c <= "9") digit_value = c - "0";
      else digit_value = -1;
    end
  endfunction

  // Read a case's three files and check the tile.
  task automatic run_golden_case(input string case_id);
    string apath;
    string wpath;
    string opath;
    begin
      apath = {golden_dir, "/", case_id, ".act.txt"};
      wpath = {golden_dir, "/", case_id, ".wgt.txt"};
      opath = {golden_dir, "/", case_id, ".out.txt"};

      read_values(apath, TILES_M*TILE_K, acts);
      read_values(wpath, TILES_N*TILE_K, wgts);
      read_values(opath, ACC_N, outs);

      act = '0; wgt = '0; acc_in = '0;
      for (i = 0; i < TILES_M*TILE_K; i = i + 1) act[i*8 +: 8] = acts[i][7:0];
      for (i = 0; i < TILES_N*TILE_K; i = i + 1) wgt[i*8 +: 8] = wgts[i][7:0];
      for (i = 0; i < ACC_N; i = i + 1) acc_in[i*32 +: 32] = 32'sd0;

      // The expected values come from the GOLDEN FILE, not from a local
      // recomputation: this is the comparison against the artefact.  The
      // golden's values are the FULL accumulator contents, so they are used
      // as they stand — the DUT's accumulator is seeded with acc_in (which
      // the golden path leaves at zero) and the golden's values already
      // include the incoming partial sums.
      for (i = 0; i < ACC_N; i = i + 1) expected[i] = outs[i];
      run_tile();
    end
  endtask

  // ─────────────────────────── main ───────────────────────────

  string cname;
  string cid;
  integer pos;
  integer found;
  integer q;

  initial begin
    golden_dir = "";
    case_list = "";

    void'($value$plusargs("golden=%s", golden_dir));
    void'($value$plusargs("cases=%s", case_list));

    repeat (3) @(posedge clk);
    rst_n = 1'b1;
    repeat (3) @(posedge clk);

    if (golden_dir != "") begin
      // The golden path: run every case the caller listed.
      //
      // The case list is comma-separated.  Icarus Verilog's `substr(start,
      // finish)` takes an INCLUSIVE end index, and an out-of-range index
      // yields an EMPTY string — so `substr(pos, len())` returns "" and the
      // loop below would run ZERO cases and still report PASS.  That is a
      // false pass, and it is exactly what happened: the first golden run
      // printed `cases run: 0` and `PASS: mac bit-exact` together.
      //
      // So the tail is taken with `substr(pos, len()-1)` (the inclusive last
      // index) and the zero-case guard below makes the whole thing FAIL
      // CLOSED: a golden run that executes no case is an error, not a pass.
      pos = 0;
      while (pos < case_list.len()) begin
        cid = case_list.substr(pos, case_list.len() - 1);
        found = 0;
        for (q = 0; q < cid.len(); q = q + 1) begin
          if (cid.getc(q) == ",") begin
            cname = cid.substr(0, q - 1);
            found = 1;
            pos = pos + q + 1;
            break;
          end
        end
        if (!found) begin
          cname = cid;
          pos = case_list.len();
        end
        if (cname.len() > 0) begin
          run_golden_case(cname);
        end
      end
      $display("cases run: %0d", cases_run);
      // FAIL CLOSED: a golden run that executed no case proves nothing.  The
      // IR §4.5 requires the count of cases run to equal the count of case
      // files present, and a zero count is the signature of the substring
      // defect above rather than of an empty golden directory.
      if (cases_run == 0) begin
        $display("FAIL: the golden run executed 0 cases (cases list len=%0d)",
                 case_list.len());
        errors = errors + 1;
      end
    end else begin
      // The self-check path: the mandatory cases of IR §4.5 plus three
      // randomised ones.
      case_zero();
      case_all_negative_128();
      case_all_positive_127();
      case_mixed_extremes();
      case_all_pairs_nonzero();
      case_nonzero_acc_in(1);
      case_nonzero_acc_in(2);
      case_nonzero_acc_in(3);
      $display("cases run: %0d", cases_run);
    end

    if (errors == 0) begin
      $display("PASS: mac bit-exact");
    end else begin
      $display("FAIL: %0d errors", errors);
    end
    $finish;
  end

endmodule

`default_nettype wire
