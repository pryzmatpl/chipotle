// PRYZM LPU — tiled INT8 MAC array.
//
// Contract (the IR: docs/design/94655e0b-266a-4baf-8ab1-35fbf4c0c93d.md
// §3.3–§3.5):
//
//   * The operand and accumulator buses are FLAT PACKED vectors.  An unpacked
//     array port (`input logic signed [7:0] act [0:N-1]`) is rejected by the
//     yosys 0.71 Verilog frontend (IR §2.3: "syntax error, unexpected '['"),
//     so the file would not elaborate at all.
//   * Every slice of a signed vector is UNSIGNED in Verilog.  A part-select of
//     a signed bus is unsigned regardless of the bus's declared signedness,
//     so `acc_q[(i*16) +: 16]` added into a signed accumulator adds a
//     POSITIVE number (IR §2.4: the probe reported
//     `FAIL m=0 n=4 got=60849 exp=-4687`, 98 mismatches, no error, no
//     warning).  Every slice read here therefore goes through an explicit
//     `$signed()`.
//   * The accumulation order is PINNED: the k terms are added in ASCENDING k
//     order, one addend per `+`, with no reassociation and no tree
//     reduction (IR §3.4).  `PAR_K` changes the SCHEDULE — how many ascending
//     k terms are in flight per cycle — and never the arithmetic.
//   * There is no requantisation in this block (IR §3.3): the output is the
//     raw INT32 dot product and the shift belongs to the quantiser layer
//     above.
//
// SCHEDULE
//
// A tile's full reduction is over all TILE_K k terms, in ascending order,
// grouped into ceil(TILE_K/PAR_K) groups of PAR_K terms.  One group is
// accumulated per cycle.
//
//   cycle S   (start)  : the operands are latched, group 0's products are
//                        registered, the accumulator takes acc_in.
//   cycle S+1           : group 0 is accumulated, group 1's products are
//                        registered.
//   ...
//   cycle S+GROUPS     : the last group is accumulated and `done` rises.
//
// The accumulator is therefore always ONE GROUP BEHIND the product
// register: in the cycle a group is accumulated, the product register still
// holds that group, and it is overwritten with the NEXT group at the same
// edge.  The caller presents `act` and `wgt` for the `start` cycle and the
// block latches them; they need not be held afterwards.
//
// Reset discipline: every sequential element gets a value in the reset
// branch of the same always_ff that assigns it (rule
// PHOTONIP_SENSITIVITY_001, rtl-rules.ts:313).  One clock domain; `start`
// is a data signal and never a clock (rule ARCH_001, rtl-rules.ts:252).

`default_nettype none

module pryzm_lpu_mac #(
  // Output rows per tile.
  parameter int TILES_M = 8,
  // Output cols per tile.
  parameter int TILES_N = 8,
  // Reduction depth per tile: the number of k terms summed per output.
  parameter int TILE_K = 8,
  // k-steps computed and summed per cycle.  Changes the schedule, not the
  // arithmetic (IR §3.4).
  parameter int PAR_K = 1
) (
  input  logic                                       clk,
  input  logic                                       rst_n,
  // One-cycle pulse: latches the operands and starts the tile.
  input  logic                                       start,
  // act(m,k) for m in [0,TILES_M), k in [0,TILE_K) — flat, row-major.
  input  logic signed [TILES_M*TILE_K*8-1:0]        act,
  // wgt(n,k) for n in [0,TILES_N), k in [0,TILE_K) — flat, row-major.
  input  logic signed [TILES_N*TILE_K*8-1:0]        wgt,
  // Incoming partial sums, one INT32 per (m,n), row-major.
  input  logic signed [TILES_M*TILES_N*32-1:0]      acc_in,
  // The tile's partial sums.
  output logic signed [TILES_M*TILES_N*32-1:0]      acc_out,
  // High when the tile's last result is registered.
  output logic                                       done
);

  localparam int ACC_N  = TILES_M*TILES_N;
  localparam int ACT_W  = TILES_M*TILE_K*8;
  localparam int WGT_W  = TILES_N*TILE_K*8;
  localparam int ACC_W  = ACC_N*32;
  localparam int PROD_N = ACC_N*PAR_K;

  // The number of k-groups.  The group index counts ASCENDING k blocks of
  // PAR_K terms, so the last group may be partial when TILE_K is not a
  // multiple of PAR_K; the partial group's out-of-range terms are zero and
  // contribute nothing to the sum.
  localparam int GROUPS = (TILE_K + PAR_K - 1) / PAR_K;

  // The group counter holds a value in [0,GROUPS-1], so its width must admit
  // GROUPS distinct values.
  localparam int GROUP_W = (GROUPS > 1) ? $clog2(GROUPS) : 1;

  // The last group index, in the counter's width.
  localparam [GROUP_W-1:0] LAST_GROUP = GROUPS - 1;

  // The absolute k index of a term.  The largest value it can take is
  // GROUPS*PAR_K-1, which is at most TILE_K+PAR_K-2, so this width always
  // admits it.  A zero-width field would be illegal SystemVerilog (rule
  // PHOTONIP_ADDRESS_001, rtl-rules.ts:295), hence the one-bit floor.
  localparam int KIDX_W = (TILE_K + PAR_K >= 2) ? $clog2(TILE_K + PAR_K) : 1;

  // ─────────────────────────── state ───────────────────────────
  //
  // grp_q is the index of the group whose products are in prod_q, i.e. the
  // group the accumulator consumes next.
  logic [GROUP_W-1:0]          grp_q;
  logic signed [PROD_N*16-1:0] prod_q;
  logic signed [ACC_W-1:0]     acc_q;
  logic                        done_q;

  // The latched operands.
  logic signed [ACT_W-1:0] act_q;
  logic signed [WGT_W-1:0] wgt_q;

  // The operands the products are computed from: the presented ones on the
  // `start` cycle (the latch has not taken effect yet), the latched ones
  // afterwards.
  wire signed [ACT_W-1:0] act_eff = start ? act : act_q;
  wire signed [WGT_W-1:0] wgt_eff = start ? wgt : wgt_q;

  // The group whose products are COMPUTED this cycle: group 0 on the
  // `start` cycle, otherwise the group after the one being accumulated.
  wire [GROUP_W-1:0] prod_grp = start ? {GROUP_W{1'b0}} : (grp_q + 1'b1);

  // ─────────────────────────── products ───────────────────────────
  //
  // The geometry is an explicit generate loop over BOTH dimensions, so the
  // cell count is textually derivable from TILES_M/TILES_N/PAR_K (rule
  // PHOTONIP_GEOMETRY_001, rtl-rules.ts:273): TILES_M*TILES_N*PAR_K
  // multipliers and TILES_M*TILES_N*PAR_K product registers.
  wire signed [PROD_N*16-1:0] prod_next;

  genvar gi, gj, gk;
  generate
    for (gi = 0; gi < TILES_M; gi = gi + 1) begin : g_row
      for (gj = 0; gj < TILES_N; gj = gj + 1) begin : g_col
        for (gk = 0; gk < PAR_K; gk = gk + 1) begin : g_k
          // The absolute k index of this term inside its group.  The
          // multiply is done in the int width, so it cannot overflow.
          wire [KIDX_W-1:0] k_abs = prod_grp*PAR_K + gk;
          // The term exists only when its k index is inside the tile.
          wire k_ok = (k_abs < TILE_K);
          // The index actually read: clamped, so the slice is always inside
          // the operand bus.
          wire [KIDX_W-1:0] k_eff = k_ok ? k_abs : {KIDX_W{1'b0}};

          // A part-select of a signed vector is UNSIGNED (IR §2.4).  Both
          // operands are re-signed explicitly, so the product is a signed
          // INT8 x INT8 -> INT16 and never overflows.  An out-of-range term
          // contributes a zero product, which leaves the ascending-k sum
          // unchanged.
          //
          // THE ZERO BRANCH IS A SIGNED LITERAL ON PURPOSE.  A ternary whose
          // operands have MIXED signedness is UNSIGNED (IEEE 1364 §5.4.1:
          // "if any operand is unsigned, the result is unsigned"), and that
          // unsignedness propagates INTO the multiply's operands, so the
          // 8-bit signed slices would be ZERO-extended rather than
          // sign-extended.  With an unsized `'0` the mixed-extremes case
          // computes 127*+128 = +16256 instead of 127*-128 = -16256 — a
          // wrong answer with no warning.  `16'sd0` is signed, so the
          // ternary stays signed and the slices keep their sign.
          wire signed [15:0] p = k_ok
              ? ($signed(act_eff[(gi*TILE_K + k_eff)*8 +: 8]) *
                 $signed(wgt_eff[(gj*TILE_K + k_eff)*8 +: 8]))
              : 16'sd0;

          assign prod_next[((gi*TILES_N + gj)*PAR_K + gk)*16 +: 16] = p;
        end
      end
    end
  endgenerate

  // The product registers.  They advance one group per cycle, so the
  // accumulator always reads the group it is meant to.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      prod_q <= '0;
    end else if (start || !done_q) begin
      prod_q <= prod_next;
    end
  end

  // ─────────────────────────── operand latch ───────────────────────────
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      act_q <= '0;
      wgt_q <= '0;
    end else if (start) begin
      act_q <= act;
      wgt_q <= wgt;
    end
  end

  // ─────────────────────────── accumulation ───────────────────────────
  //
  // The sum is taken in ascending k order: the groups are consumed in
  // ascending order, and within a group the terms are added in ascending
  // kk order.
  //
  // The addition is COMBINATIONAL (`always_comb`, blocking assignments — a
  // combinational block is the correct place for them, rule
  // BLOCKING_IN_SEQUENTIAL) and the clocked block only REGISTERS the result.
  // The order of operations is unchanged: the same ascending-k addend per
  // `+`, no tree, no reassociation.
  logic signed [ACC_W-1:0] acc_next;
  logic signed [31:0] s;
  logic signed [15:0] term;
  integer i;
  integer kk;

  always_comb begin
    s = '0;
    acc_next = '0;
    for (i = 0; i < ACC_N; i = i + 1) begin
      s = $signed(acc_q[i*32 +: 32]);
      for (kk = 0; kk < PAR_K; kk = kk + 1) begin
        // $signed() is REQUIRED here (IR §2.4): without it the product
        // 0xEDB1 (= -4687) is added as +60849.
        term = $signed(prod_q[((i*PAR_K + kk)*16) +: 16]);
        s = s + term;
      end
      acc_next[i*32 +: 32] = s;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      acc_q  <= '0;
      grp_q  <= '0;
      done_q <= 1'b0;
    end else if (start) begin
      // A fresh tile: the accumulator takes the incoming partial sums, and
      // the first group's products are registered this cycle.
      acc_q  <= acc_in;
      grp_q  <= '0;
      done_q <= 1'b0;
    end else if (!done_q) begin
      acc_q <= acc_next;
      if (grp_q == LAST_GROUP) begin
        done_q <= 1'b1;
      end else begin
        grp_q <= grp_q + 1'b1;
      end
    end
  end

  // ─────────────────────────── outputs ───────────────────────────
  //
  // Every output is driven (rule OUTPUT_NEVER_ASSIGNED, rtl-lint.ts:930).
  assign acc_out = acc_q;
  assign done    = done_q;

endmodule

`default_nettype wire
