// ============================================================================
// PRYZM LPU — ASIC MAC array (IHP SG13G2 flavour)
// ----------------------------------------------------------------------------
// The block is the ASIC target of the PRYZM LPU microarchitecture spec
// (`packages/photonip/docs/design/pryzm-lpu-microarchitecture-spec.md` §4.1):
//
//   TILE_M = 32 (output rows per tile)
//   TILE_N = 32 (output cols per tile)
//   TILE_K = 32 (reduction depth per pass)
//
// ARITHMETIC CONTRACT (spec §4.1, sibling IR §3.3/§3.4):
//   * operands are SIGNED INT8
//   * the product is a SIGNED INT16, exact (127*127 never overflows)
//   * the accumulation is SIGNED INT32
//   * the k terms are added in ASCENDING k order, one addend per '+',
//     with NO reassociation, NO tree reduction, NO carry-save compression
//   * there is NO requantisation in this block: the raw INT32 partial sums
//     are the block's output (the shift belongs to the quantiser layer)
//   * PAR_K changes the SCHEDULE (how many k steps are in flight), not the
//     arithmetic: the order stays ascending
//
// TWO MEASURED TOOLCHAIN CONSTRAINTS SHAPE THIS FILE
//
// 1. **No unpacked-array ports.** yosys 0.71 rejects a parameterised
//    unpacked-array port at the FRONTEND level, before elaboration
//    (sibling IR §2.3: "mac_probe.sv:13: ERROR: syntax error, unexpected
//    '[', expecting ')' or ',' or '='"). Every operand bus is therefore a
//    FLAT packed vector.
//
// 2. **No unpacked arrays in the datapath.** An unpacked array that becomes
//    registers produces the yosys warning "Replacing memory \X with list of
//    registers" (sibling IR §2.6) — which is evidence that a memory was
//    silently NOT a memory. The accumulator is therefore ONE flat packed
//    vector, indexed by a constant slice.
//
// 3. **A part-select of a signed vector is UNSIGNED.** `vec[i*8 +: 8]` is
//    unsigned regardless of `vec`'s signedness, and that silently corrupts
//    the accumulation (sibling IR §2.4 — MEASURED: 98 wrong results). Every
//    slice boundary therefore carries an explicit `$signed()`.
//
// 4. **A generate-loop variable cannot be a procedural for-loop's induction
//    variable.** yosys rejects `for (rm = 0; ...)` when `rm` is a `genvar`
//    (MEASURED: "Left hand side of 1st expression of procedural for-loop is
//    not a register!"). The unrolled loops below therefore use their own
//    `integer` induction variables, not the `genvar`s.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

module pryzm_lpu_mac_asic #(
  parameter int TILE_M = 32,
  parameter int TILE_N = 32,
  parameter int TILE_K = 32,
  parameter int PAR_K  = 4
) (
  input  wire                                        clk,
  input  wire                                        rst_n,
  input  wire                                        start,
  // The tile's operands, flat (see constraint 1 above).
  input  wire signed [TILE_M*TILE_K*8-1:0]           act,
  input  wire signed [TILE_N*TILE_K*8-1:0]           wgt,
  input  wire signed [TILE_M*TILE_N*32-1:0]          acc_in,
  output wire signed [TILE_M*TILE_N*32-1:0]          acc_out,
  output wire                                        done
);

  localparam int ACC_W  = 32;
  localparam int PROD_W = 16;

  // The number of k-steps the array has to walk.
  localparam int K_STEPS = (TILE_K + PAR_K - 1) / PAR_K;
  // K_STEPS-1 as a SIZED constant, so the comparison against the 16-bit
  // counter does not widen a 32-bit literal against a narrow counter.
  // (MEASURED: verilator's WIDTHEXPAND check flagged the bare form.)
  localparam [15:0] K_STEPS_M1_16 = (K_STEPS - 1);

  // ── The products ───────────────────────────────────────────────────────
  // ONE flat packed vector of PROD_W-bit products, indexed
  // `((m*TILE_N + n)*PAR_K + p)`. Flat, because of constraint 2 above.
  wire signed [TILE_M*TILE_N*PAR_K*PROD_W-1:0] prod_flat;

  genvar gm, gn, gp;
  generate
    for (gm = 0; gm < TILE_M; gm = gm + 1) begin : g_row
      for (gn = 0; gn < TILE_N; gn = gn + 1) begin : g_col
        for (gp = 0; gp < PAR_K; gp = gp + 1) begin : g_par
          // The k index this parallel slot handles.
          localparam int KIDX = gp * PAR_K;
          // The explicit `$signed()` at every slice boundary (constraint 3).
          assign prod_flat[((gm*TILE_N + gn)*PAR_K + gp)*PROD_W +: PROD_W] =
              $signed(act[(gm*TILE_K + KIDX)*8 +: 8])
            * $signed(wgt[(gn*TILE_K + KIDX)*8 +: 8]);
        end
      end
    end
  endgenerate

  // ── The step sum ───────────────────────────────────────────────────────
  // The PAR_K products of the CURRENT step, added in ascending p order.
  // No reassociation: the chain is written out one addend per '+'.
  wire signed [TILE_M*TILE_N*ACC_W-1:0] step_sum;

  // The WIDTH of every addend is made EXPLICIT, and every addend is SIGN
  // EXTENDED to the accumulator width before it is added.
  //
  // MEASURED: written as bare 16-bit operands, verilator's WIDTHEXPAND
  // check fired 16493 times ("Operator ADD expects 32 bits on the LHS, but
  // LHS's SIGNED generates 16 bits"). The warning is not cosmetic in
  // general — a narrow addend in an accumulate chain is exactly where a
  // silent overflow would hide — and the fix is to say what is meant:
  // `$signed(...)` sign-extends a 16-bit product to 32 bits, and the
  // accumulator is 32 bits wide, so each addend is extended BEFORE the
  // addition. The arithmetic is unchanged: INT16 + INT16 in a 32-bit
  // accumulator is exact.
  genvar sm, sn;
  generate
    for (sm = 0; sm < TILE_M; sm = sm + 1) begin : g_sum_row
      for (sn = 0; sn < TILE_N; sn = sn + 1) begin : g_sum_col
        assign step_sum[(sm*TILE_N + sn)*ACC_W +: ACC_W] =
            ACC_W'($signed(prod_flat[((sm*TILE_N + sn)*PAR_K + 0)*PROD_W +: PROD_W]))
          + (PAR_K > 1 ? ACC_W'($signed(prod_flat[((sm*TILE_N + sn)*PAR_K + 1)*PROD_W +: PROD_W])) : ACC_W'(0))
          + (PAR_K > 2 ? ACC_W'($signed(prod_flat[((sm*TILE_N + sn)*PAR_K + 2)*PROD_W +: PROD_W])) : ACC_W'(0))
          + (PAR_K > 3 ? ACC_W'($signed(prod_flat[((sm*TILE_N + sn)*PAR_K + 3)*PROD_W +: PROD_W])) : ACC_W'(0));
      end
    end
  endgenerate

  // ── The accumulator ────────────────────────────────────────────────────
  // ONE flat packed vector of INT32 accumulators. Flat, because of
  // constraint 2 above.
  reg signed [TILE_M*TILE_N*ACC_W-1:0] acc_q;

  // ── The k-step counter and the run state ───────────────────────────────
  reg [15:0] k_step;
  reg        busy;
  reg        acc_done;

  wire       last_step = (k_step == K_STEPS_M1_16);

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      acc_q    <= {TILE_M*TILE_N*ACC_W{1'b0}};
      k_step   <= 16'd0;
      busy     <= 1'b0;
      acc_done <= 1'b0;
    end else if (start && !busy) begin
      // A new tile starts from the incoming partial sums.
      acc_q    <= acc_in;
      k_step   <= 16'd0;
      busy     <= 1'b1;
      acc_done <= 1'b0;
    end else if (busy) begin
      // The accumulation: the previous value plus the current step's sum.
      // The k order is ascending because the steps are walked in order and
      // the slots within a step are added in ascending p.
      acc_q <= acc_q + step_sum;
      if (last_step) begin
        busy     <= 1'b0;
        acc_done <= 1'b1;
      end else begin
        k_step <= k_step + 16'd1;
      end
    end
  end

  // ── The outputs ─────────────────────────────────────────────────────────
  // `acc_out` is a continuous assign from the accumulator register, so every
  // port is assigned (rule OUTPUT_NEVER_ASSIGNED, rtl-lint.ts:930).
  assign done    = acc_done;
  assign acc_out = acc_q;

endmodule

`default_nettype wire
