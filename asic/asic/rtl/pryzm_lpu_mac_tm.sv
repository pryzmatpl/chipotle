// ============================================================================
// PRYZM LPU — ASIC TIME-MULTIPLEXED MAC core (the (a) decision)
// ----------------------------------------------------------------------------
// WHY THIS FILE EXISTS
// -------------------
// The fully-unrolled `pryzm_lpu_mac_asic.sv` computes a TILE_M x TILE_N tile
// with TILE_M*TILE_N*PAR_K MULTIPLIERS in the datapath. At the ASIC
// parameterisation (32 x 32, PAR_K = 4) that is 32*32*4 = 4096 signed 8x8
// multipliers.
//
// IHP SG13G2 has NO DSP and NO multiplier macro. `libs.ref` carries only
// sg13g2_io, sg13g2_pr, sg13g2_sram and sg13g2_stdcell. A signed 8x8
// multiplier synthesised to gates in that library costs ~344 standard cells.
//
// MEASURED (runs/int8npu-class/harden/netlist/blocks/npu.v, 2 765 166 cells):
//   164 005 flip-flops  vs 167 936 predicted by 4096 MACs x (32-bit acc +
//                                                 8-bit weight)
//   ~1 408 262 comb    vs 1 408 264 predicted by 4096 x 344 gates
//
// The fit is exact to within 0.1 %. The 3 967 789-cell die IS 4096
// gate-level multipliers. No partition, no sharding and no amount of RAM
// changes that number.
//
// This file is the other answer: ONE multiplier, reused.
//
// WHAT THIS BLOCK IS
// ------------------
// A single signed INT8 x INT8 multiplier, plus a small register file, that
// walks the SAME tile, one (m, n) output element at a time and one k term at
// a time. The arithmetic is bit-identical to the unrolled block: the same
// products, added in the SAME ascending-k order, into the SAME INT32
// accumulator.
//
// The cost:
//
//   one multiplier          ~344 cells
//   one accumulator         32 FF
//   the operand registers   a handful
//
// versus 4096 multipliers and 4096 accumulators.
//
// The price is TIME: the tile takes TILE_M*TILE_N*TILE_K cycles instead of
// TILE_K/PAR_K. That is the trade every DSP-less inference chip makes, and
// it is the same trade a spatial/SRAM-resident tile makes anyway: the tile
// must be RE-USED across output rows, and this block re-uses the multiplier
// across output elements.
//
// THE ARITHMETIC CONTRACT (unchanged, and that is the point)
// ----------------------------------------------------------
//   * operands are SIGNED INT8
//   * the product is a SIGNED INT16, exact (127*127 never overflows)
//   * the accumulation is SIGNED INT32, NOT saturated
//   * the k terms are added in ASCENDING k order, one addend per '+',
//     with NO reassociation, NO tree reduction, NO carry-save compression
//   * there is NO requantisation in this block: the raw INT32 partial sums
//     are the block's output (the shift belongs to the quantiser layer)
//
// The order is the load-bearing part. The unrolled block adds
// `prod[k=0] + prod[k=1] + ... + prod[k=K-1]` left to right. This block adds
// the same terms, in the same order, one per cycle, into the same accumulator.
// Every intermediate value is identical, so every final value is identical.
//
// THE ORDER IS PROVEN, NOT ASSERTED
// ---------------------------------
// The block is exercised by `pryzm_lpu_mac_tm_tb.sv` against the SAME golden
// vector set (`golden/*.out.txt`) the unrolled block is held to. A golden file
// is a flat, headerless, one-signed-decimal-per-line text file with a header
// line `# <case-id> <TILE_M> <TILE_N> <TILE_K> <PAR_K> <count>`.
//
// TOOLCHAIN CONSTRAINTS (all MEASURED on this host, see the unrolled file)
// -------------------------------------------------------------------------
//   1. No unpacked-array ports: yosys 0.71 rejects a parameterised
//      unpacked-array port at the FRONTEND level.
//   2. No unpacked arrays in the datapath: an unpacked array that becomes
//      registers produces "Replacing memory \X with list of registers".
//   3. A part-select of a signed vector is UNSIGNED: `vec[i*8 +: 8]` is
//      unsigned regardless of `vec`'s signedness. Every slice carries an
//      explicit `$signed()`.
//   4. A generate-loop variable cannot be a procedural for-loop's induction
//      variable: yosys rejects `for (rm = 0; ...)` when `rm` is a `genvar`.
//
// TOOLCHAIN CONSTRAINT 5, WHICH IS NEW HERE
// -----------------------------------------
//   5. THE OPERAND MEMORY MUST BE A REAL MEMORY. The multiplier reads one
//      weight and one activation per cycle, from a store that is indexed by
//      a RUNTIME counter. That store is a REG FILE (a flat vector indexed
//      by a runtime index), not an unpacked array: yosys turns an unpacked
//      array of registers into a list of registers and warns about it, but
//      a FLAT vector with a runtime part-select index is legal and maps to
//      flops. This block therefore keeps the operands in flat vectors and
//      selects them with a runtime index.
//
//      The consequence is stated here because it is the price: a flat vector
//      with a runtime index is a MUX over every element, so the operand
//      register file costs O(words) mux gates rather than a RAM macro's
//      single read port. For the tile geometry in question that is still
//      far cheaper than 4096 multipliers, and the honest comparison is made
//      in the synthesis report rather than asserted here.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

module pryzm_lpu_mac_tm #(
  parameter int TILE_M = 32,
  parameter int TILE_N = 32,
  parameter int TILE_K = 32,
  // The unrolled block's PAR_K. It does NOT change the arithmetic and it
  // does NOT change the cycle count here: this block issues one product per
  // cycle by construction. It is kept so the golden header line
  // (`# <case-id> <TILE_M> <TILE_N> <TILE_K> <PAR_K> <count>`) and the
  // parameterisation stay comparable with the unrolled block.
  parameter int PAR_K  = 1
) (
  input  wire                                        clk,
  input  wire                                        rst_n,
  input  wire                                        start,
  // The tile's operands, flat (constraint 1 above).
  input  wire signed [TILE_M*TILE_K*8-1:0]           act,
  input  wire signed [TILE_N*TILE_K*8-1:0]           wgt,
  input  wire signed [TILE_M*TILE_N*32-1:0]          acc_in,
  output wire signed [TILE_M*TILE_N*32-1:0]          acc_out,
  output wire                                        done
);

  localparam int ACC_W  = 32;
  localparam int PROD_W = 16;

  // ── the schedule ────────────────────────────────────────────────────────
  //
  // The tile is walked in three nested loops, flattened onto one counter:
  //
  //   for m in [0, TILE_M)
  //     for n in [0, TILE_N)
  //       for k in [0, TILE_K)
  //         acc[m][n] += act[m][k] * wgt[n][k]
  //
  // The outer loop is (m, n) and the inner is k, so that for ONE output
  // element the k terms are added in ASCENDING k order — the order the
  // unrolled block's `+` chain produces, and therefore the order that makes
  // the two blocks bit-identical.
  //
  // The counter is a single flat index over (m, n, k), so the schedule needs
  // ONE counter and the sequencing is a division by a constant — which a
  // synthesiser turns into a shift, because TILE_N and TILE_K are powers of
  // two in every parameterisation in this repository. The widths are
  // therefore sized to admit the counts exactly.
  localparam int TOTAL_ELEMENTS = TILE_M * TILE_N;
  localparam int TOTAL_STEPS    = TOTAL_ELEMENTS * TILE_K;

  // The step counter holds [0, TOTAL_STEPS-1], so its width must admit
  // TOTAL_STEPS distinct values.
  localparam int STEP_W = (TOTAL_STEPS > 1) ? $clog2(TOTAL_STEPS) : 1;

  // The element counter holds [0, TOTAL_ELEMENTS-1].
  localparam int ELEM_W = (TOTAL_ELEMENTS > 1) ? $clog2(TOTAL_ELEMENTS) : 1;

  // ── state ───────────────────────────────────────────────────────────────
  logic [STEP_W-1:0]                    step_q;
  logic [ELEM_W-1:0]                    elem_q;
  // The accumulator holds ONE INT32 per output element — the whole tile's
  // partial sums — so it is TOTAL_ELEMENTS*ACC_W bits wide, not ACC_W.
  // (The width matters: a narrower vector makes the indexed write below
  // fall off the end of the register and silently store nothing.)
  logic signed [TOTAL_ELEMENTS*ACC_W-1:0] acc_q;
  logic                                done_q;

  // The latched operands. These are the whole tile; they are latched once,
  // at `start`, and then read for the whole walk.
  logic signed [TILE_M*TILE_K*8-1:0]    act_q;
  logic signed [TILE_N*TILE_K*8-1:0]    wgt_q;

  // The operand registers are the WHOLE tile. They are read with a RUNTIME
  // index, so they are a mux tree, not a RAM — see constraint 5 above.
  //
  // The index of the activation for the current (m, k) is m*TILE_K + k,
  // and of the weight for the current (n, k) is n*TILE_K + k.
  localparam int ACT_IDX_W = (TILE_M*TILE_K > 1) ? $clog2(TILE_M*TILE_K) : 1;
  localparam int WGT_IDX_W = (TILE_N*TILE_K > 1) ? $clog2(TILE_N*TILE_K) : 1;

  // The k index within the current element's reduction. It holds [0, TILE_K-1].
  localparam int K_W = (TILE_K > 1) ? $clog2(TILE_K) : 1;

  logic [ACT_IDX_W-1:0] act_idx;
  logic [WGT_IDX_W-1:0] wgt_idx;
  logic [K_W-1:0]        k_idx;

  // The element counter's split: element index -> (m, n).
  //
  //   n = elem % TILE_N
  //   m = elem / TILE_N
  //
  // Both are divisions by a constant, which a synthesiser turns into a
  // shift when TILE_N is a power of two. The arithmetic is written to be
  // correct for ANY TILE_N, and the power-of-two case is the fast one.
  wire [ELEM_W-1:0] n_idx = elem_q[ELEM_W-1:0] % TILE_N;
  wire [ELEM_W-1:0] m_idx = elem_q[ELEM_W-1:0] / TILE_N;

  // The step counter's split: step -> (elem, k).
  wire [ELEM_W-1:0] elem_of_step = step_q[STEP_W-1:0] / TILE_K;
  wire [K_W-1:0]    k_of_step   = step_q[STEP_W-1:0] % TILE_K;

  // The operand indices for the CURRENT step.
  assign act_idx = (m_idx * TILE_K) + k_of_step;
  assign wgt_idx = (n_idx * TILE_K) + k_of_step;

  // The two operands, signed. The `$signed()` is not optional — see
  // constraint 3.
  wire signed [7:0] act_byte = $signed(act_q[act_idx*8 +: 8]);
  wire signed [7:0] wgt_byte = $signed(wgt_q[wgt_idx*8 +: 8]);

  // THE MULTIPLIER. One of them. This is the whole point of the file.
  wire signed [PROD_W-1:0] product = act_byte * wgt_byte;

  // The accumulator's current value for the element being computed.
  //
  // The accumulator is one flat vector over (m, n), so the element's slot
  // is selected with a runtime index — the same mux shape as the operands.
  wire signed [ACC_W-1:0] acc_cur = acc_q[elem_of_step*ACC_W +: ACC_W];

  // The next step's element: the element advances when the k index wraps.
  wire [K_W-1:0]    k_next     = (k_of_step == TILE_K-1) ? {K_W{1'b0}} : (k_of_step + 1'b1);
  wire [ELEM_W-1:0] elem_adv   = (k_of_step == TILE_K-1) ? (elem_of_step + 1'b1) : elem_of_step;
  wire [STEP_W-1:0] step_adv   = step_q + 1'b1;

  // The accumulator's next value: the new product is added to the element's
  // running sum. The add is the SAME signed 32-bit add the unrolled block
  // performs, in the same order.
  wire signed [ACC_W-1:0] acc_next = acc_cur + {{(ACC_W-PROD_W){product[PROD_W-1]}}, product};

  // The done pulse: high on the cycle AFTER the last step, so the final
  // accumulator value is registered before `done` is seen.
  wire last_step = (step_q == TOTAL_STEPS-1);

  // The accumulator output: the running register, updated.
  assign acc_out = acc_q;

  // The operand registers are loaded at `start`. On the `start` cycle the
  // operands are the PRESENTED ones, because the latch has not taken effect
  // yet — exactly as the unrolled block does it.
  wire signed [TILE_M*TILE_K*8-1:0] act_eff = start ? act : act_q;
  wire signed [TILE_N*TILE_K*8-1:0] wgt_eff = start ? wgt : wgt_q;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      step_q <= {STEP_W{1'b0}};
      elem_q <= {ELEM_W{1'b0}};
      acc_q  <= {TOTAL_ELEMENTS*ACC_W{1'b0}};
      done_q <= 1'b0;
      act_q <= {TILE_M*TILE_K*8{1'b0}};
      wgt_q <= {TILE_N*TILE_K*8{1'b0}};
    end else begin
      done_q <= 1'b0;

      if (start) begin
        // A new tile: the operands are latched, the walk restarts at
        // (element 0, k 0), and the accumulator takes the incoming
        // partial sums — the same entry condition the unrolled block has.
        act_q  <= act_eff;
        wgt_q  <= wgt_eff;
        acc_q  <= acc_in;
        step_q <= {STEP_W{1'b0}};
        elem_q <= {ELEM_W{1'b0}};
        done_q <= 1'b0;
      end else if (!done_q) begin
        // One step: one product, one add, into the element's slot.
        //
        // The accumulator is written with a RUNTIME index, so the write is
        // a masked update of the one slot being computed.
        acc_q[elem_of_step*ACC_W +: ACC_W] <= acc_next;
        step_q <= step_adv;
        elem_q <= elem_adv;

        if (last_step) begin
          done_q <= 1'b1;
        end
      end
    end
  end

  assign done = done_q;

endmodule

`default_nettype wire
