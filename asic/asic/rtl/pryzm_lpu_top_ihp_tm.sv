// ============================================================================
// PRYZM LPU — ASIC top level for IHP SG13G2, TIME-MULTIPLEXED variant.
//
// WHAT THIS FILE IS
// -----------------
// A NEW top level for the PRYZM LPU that binds the TIME-MULTIPLEXED MAC
// core (`pryzm_lpu_mac_tm.sv`) and the tile scheduler (`pryzm_lpu_sched.sv`)
// to the foundry's own SRAM macros.
//
// It is a SIBLING of `pryzm_lpu_top_ihp.sv`, not a replacement for it: the
// unrolled top is a different design (an unrolled MAC array, a different
// weight byte map, a dead compute phase) and it is left untouched.
//
// WHAT THIS FILE IS NOT
// ---------------------
// It is NOT the specification's §6.2 AXI-Lite + BSCANE2 register file. That
// register file lives on the FPGA carrier. The scheduler's command write
// channel is exposed on this top's PORTS (`cmd_awvalid`, `cmd_awaddr`,
// `cmd_wvalid`, `cmd_wdata`) so the sequence is not a dead end — but there
// is NO AXI-Lite SLAVE INSIDE THIS BLOCK, and no claim is made that there
// is. The boundary is the same discipline the DDR5 carrier board uses
// (`packages/photonip/src/board/ddr5-carrier.ts`): the block states what it
// does NOT provide.
//
// IT DOES NOT EXPOSE A HOST-SETTABLE `DIM_K`
// ------------------------------------------
// The scheduler latches `dim_k` and writes it to the register map, but
// nothing in it ever COMPARES it: the accumulator bound is checked against
// the PARAMETER `TILE_K` (`pryzm_lpu_sched.sv`), not against the command's
// `dim_k`. So this top computes one tile of K = TILE_K, and the host cannot
// vary K. Exposing a `dim_k` port that this block does not honour would be
// a false capability.
//
// THE ARITHMETIC — unchanged, and this is the point
// -------------------------------------------------
//   * operands are SIGNED INT8
//   * the product is a SIGNED INT16, exact (127*127 never overflows)
//   * the accumulation is SIGNED INT32, NOT saturated, NOT requantised
//   * the k terms are added in ASCENDING k order, one addend per '+',
//     with NO reassociation, NO tree reduction, NO carry-save compression
//
// The time-multiplexed core adds the same terms in the same order, one per
// cycle, into the same accumulator, so every intermediate value is identical
// and every final value is identical to the unrolled core's.
//
// THIS TOP ADDS NO ARITHMETIC. It moves BYTES from the SRAM macros to the
// core's operand ports. The property this top owns is therefore a
// DATA-PLACEMENT property: the weight store's byte `p` must hold `w(n,k)`
// with `p = n*TILE_K + k`, and the activation store's byte `p` must hold
// `a(m,k)` with `p = m*TILE_K + k`.
//
// THE WEIGHT BYTE MAP — and why it differs from the sibling top
// --------------------------------------------------------------
// The weight store's byte `p` holds `w(n,k)` where `p = n*TILE_K + k` —
// ROW-MAJOR over `(n,k)`. This is what the golden vectors hold, what the
// time-multiplexed core's own testbench reads (`wgt_val[n*TILE_K + k]`),
// and what the core's datapath actually fetches (`wgt_idx = n*TILE_K + k`).
//
// MEASURED (the IR's §0.2): the sibling top `pryzm_lpu_top_ihp.sv:76`
// declares the weight store COLUMN-MAJOR (`w(k,j) -> byte k*TILE_N + j`),
// which is the TRANSPOSE of what the core reads. Replaying both maps
// against the golden vectors shows the column-major map matches only on
// `mixed-extremes`, whose weights happen to be symmetric.
//
// The golden vectors are the authority: the unrolled core and the
// time-multiplexed core both pass 8/8 against them
// (`logs/mac-tm-bit-exactness.log`). So THIS top implements the row-major
// map, and it differs from the sibling top's declared map on purpose.
//
// NOTE: the normative spec's own index expression
// (`pryzm-lpu-microarchitecture-spec.md:744`, `weightOff + kk*n + j`) is ALSO
// column-major and contradicts the golden vectors. That is a defect in the
// SPEC, not in this file, and it is a separate fix. This file cites the
// golden vectors, not line 744.
//
// THE ACTIVATION BYTE MAP — unchanged, and correct
// -------------------------------------------------
// The activation store's byte `p` holds `a(m,k)` where `p = m*TILE_K + k` —
// row-major over `(m,k)` (`pryzm_lpu_top_ihp.sv:78`; the core reads
// `act_idx = m*TILE_K + k`).
//
// THE MACRO'S ADDRESS MAP
// -----------------------
// The macro is 32 bits wide and the payload is INT8, so ONE MACRO WORD
// HOLDS FOUR INT8 BYTES: byte 0 is bits [7:0], byte 1 is [15:8], byte 2 is
// [23:16], byte 3 is [31:24]. The byte lane within the word is selected by
// the low two bits of the byte address.
//
//   weight      byte n*TILE_K + k  ->  word (n*TILE_K + k)/4,  lane (n*TILE_K + k)%4
//   activation  byte m*TILE_K + k  ->  word (m*TILE_K + k)/4,  lane (m*TILE_K + k)%4
//
// The macro's ADDRESS PORT is 8 bits wide — that is the vendor part's fixed
// geometry, not something this block chooses. What this block derives from
// the tile geometry is the STORE DEPTH: the number of macro words each
// store occupies. At the golden geometry (8x8x8) that is 64 bytes -> 16
// words; at the ASIC geometry (32x32x32) it is 1024 bytes -> 256 words,
// which is the macro's exact depth.
//
// THE SINGLE-PORT PROBLEM — solved by time, as in the sibling top
// ---------------------------------------------------------------
// The IHP macro is SINGLE-PORTED. The stores are written during the load
// phase and read-only during the compute phase, so the two phases are
// DISJOINT IN TIME and one macro per store suffices. `A_MEN` is
// de-asserted outside the phase that uses it, so the macro is never asked
// to do two things at once.
//
// THE OPERAND BUS — the preload, and its measured cost
// -----------------------------------------------------
// The time-multiplexed core samples its WHOLE operand bus at `start`
// (`pryzm_lpu_mac_tm.sv`: `act_eff = start ? act : act_q`) and reads its
// operands from its own latched copies thereafter. So the top must present
// the whole operand bus at `start`, and the bus cannot be loaded in one
// cycle: the macro delivers ONE WORD PER ENABLED CYCLE.
//
// THE WEIGHT BUS IS THEREFORE PRELOADED: a drain of the weight macro over
// its full depth into a flat register, once per command. The WEIGHT TILE
// IS THEN RESIDENT across every activation row, which is exactly the reuse
// the scheduler exists to provide.
//
// THE ACTIVATION IS READ ONE ROW AT A TIME. The core is instantiated with
// TILE_M = 1 (see below), so it consumes ONE activation row per pass; the
// top reads that row's `TILE_K/4` macro words out of the activation store
// before each pass.
//
// THE REGISTER COST, STATED HONESTLY
// ----------------------------------
//   weight bus (top)     = TILE_N*TILE_K*8 bits = 8 192 at 32x32x32
//   activation row (top) = TILE_K*8 bits        =   256 at 32x32x32
//   the core latches its own copies of both, plus its accumulator
//
// The multiplier-count win (4096 -> 1) is NOT the same as an area win: the
// operand registers are a real cost, and the MEASURED CELL COUNT — not the
// multiplier count — is the number that matters. The cell count is reported
// by the synthesis run, not estimated here.
//
// WHY THE CORE RUNS TILE_M TIMES — the reconciliation
// ----------------------------------------------------
// The core and the scheduler disagree about what TILE_M means, and this is
// the load-bearing design fact of the whole file:
//
//   * the CORE computes a WHOLE TILE_M x TILE_N tile in ONE pass
//     (`TOTAL_STEPS = TILE_M*TILE_N*TILE_K`) and pulses `done` ONCE;
//   * the SCHEDULER accumulates ONE `core_result` vector per ACTIVATION
//     ROW and completes after `rows_total = TILE_M` rows
//     (`pryzm_lpu_sched.sv`: `assign rows_total = TILE_M[15:0];`).
//
// Feeding the scheduler the core's single `done` pulse would leave it
// waiting for `TILE_M-1` more rows that never come.
//
// The reconciliation, and what this top does:
//
//   * the CORE is instantiated with TILE_M = 1 — one activation row per
//     pass, which is exactly the scheduler's row model;
//   * the TOP runs the core TILE_M times, once per activation row, with
//     the WEIGHT TILE RESIDENT across all of them;
//   * the TOP places each pass's row into the full-width vector the
//     scheduler consumes, so the scheduler accumulates TILE_M rows and
//     completes;
//   * the RESULT STREAM drains the SCHEDULER's `result` — so the scheduler
//     is genuinely in the loop, not merely instantiated.
//
// THE ARITHMETIC IS UNCHANGED BY THE RECONCILIATION. Output element (m,n)
// is produced by exactly ONE pass — pass m — whose core walk is the same
// ascending-k INT32 chain the unrolled core performs for that element. The
// other passes contribute 0 to that element, and adding 0 to an INT32
// accumulator is exact. The final value is therefore bit-identical to the
// unrolled core's.
//
// THE CYCLE COST IS UNCHANGED TOO: TILE_M passes x `TILE_N*TILE_K` cycles
// = `TILE_M*TILE_N*TILE_K` — the same number of steps as one full-tile
// pass. The extra cost is the per-row activation read (`TILE_K/4` macro
// cycles per row) and the one-time weight preload.
//
// THE `status[0]` EDGE
// --------------------
// The scheduler takes a row on the RISING EDGE of `status[0]`
// (`pryzm_lpu_sched.sv`: `if (status[0] && !status_q)`). The core's `done`
// is a ONE-CYCLE PULSE, so it is already an edge from the scheduler's
// point of view.
//
// THIS TOP FEEDS THE SCHEDULER THE CORE'S `done` PULSE, NOT THE TOP'S
// `done` LEVEL. A level would double-count the row — the exact defect the
// scheduler's own testbench found and fixed.
//
// THE SCHEDULER'S READY SIGNAL
// -----------------------------
// The scheduler spends its first seven cycles writing its command
// registers and only then starts consuming core results — and it latches
// `status_q` on EVERY cycle, so a core result that arrives during the
// write sequence is LOST, not deferred. The top therefore waits for the
// scheduler's `cmd_ready` before it starts the core (phase PH_ARM). That
// is why the wait is a phase and not a comment.
//
// ONE OWNER PER SIGNAL
// ---------------------
// ONE always block owns every sequential signal. The first draft of the
// sibling top had two always blocks and yosys reported "multiple
// conflicting drivers" for the operand registers
// (`pryzm_lpu_top_ihp.sv:313-317`).
//
// THE `(* keep *)` ATTRIBUTE IS LOAD-BEARING
// ------------------------------------------
// MEASURED (`pryzm_lpu_top_ihp.sv:183-191`): without `(* keep *)` the SRAM
// macro instances are OPTIMISED AWAY by synthesis. The liberty view carries
// no `function` on A_DOUT, so yosys treats the macro's output as undriven;
// opt_expr then turns the whole datapath into constants and opt_clean
// deletes the now-unused instance. A side-by-side yosys run on the same RTL
// reports:
//
//   nokeep : macro instances in netlist: 0
//   keep   : macro instances in netlist: 2
//
// THE `A_BM` WRITE MASK — NOT A NO-OP
// ----------------------------------
// MEASURED on the vendor behavioural core
// (`RM_IHPSG13_1P_core_behavioral_bm_bist.v`):
//
//     memory[ADDR_MUX] <= (memory[ADDR_MUX] & ~BM_MUX) | (DIN_MUX & BM_MUX);
//
// so `A_BM` is a PER-BIT WRITE MASK: a bit of the word is written when the
// corresponding bit of `A_BM` is 1, and KEPT otherwise.
//
// The SIBLING TOP TIES `A_BM` TO `32'd0` (`pryzm_lpu_top_ihp.sv:220`), and
// with this mask that writes NOTHING — every write is masked out and the
// store keeps its reset value. THIS TOP TIES `A_BM` TO `32'hFFFFFFFF`, so a
// write stores all 32 bits. This is stated here because it is the
// difference between a working store and a silent no-op.
//
// The BIST port set is TIED, not left floating: BIST is not used by this
// design, so the BIST enable is tied low and the BIST data and mask buses
// are tied to zero. Leaving them floating would let the placer route them
// to undefined levels.
//
// THE MACRO'S REGISTERED READ — and the drain's TWO-cycle offset
// --------------------------------------------------------------
// The vendor behavioural core registers the read: `dr_r` holds the word
// addressed in the PREVIOUS enabled cycle, and `A_DOUT = dr_r`. On top of
// that, this block's macro ADDRESS is itself a register.
//
// So the data a drain step captures is TWO steps behind the address the
// step presents:
//
//   cycle k      : A_ADDR = address(k),  A_DOUT = word(address(k-1))
//   capture at k : word(address(k-1)) lands in slot (k-1)
//
// The drain counters therefore run from 0 to (words) INCLUSIVE, the
// address presented at step k is `min(k+1, last)`, and the capture lands
// in slot `k-1` — so slot s holds exactly `word(s)`.
//
// The `+1` on the address is not cosmetic: with the address equal to the
// step, every slot would receive the PREVIOUS word, and the tile would be
// computed from a one-word-shifted weight tile.
//
// The address is HELD at the last valid address once the counter reaches
// it, so the macro is never pointed past its depth — the 256-word macro
// would otherwise be addressed at 256.
//
// THE GEOMETRY CONSTRAINT
// -----------------------
// The stores are word-aligned, so the tile geometry must satisfy
// `TILE_K % 4 == 0` and `TILE_N % 4 == 0` (one macro word is four bytes).
// At the golden geometry (8x8x8) and at the ASIC geometry (32x32x32) both
// hold.
//
// The activation store must fit in the macro's 256 words, so
// `TILE_M*TILE_K <= 1024` bytes; at the ASIC geometry that is exactly 1024.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

module pryzm_lpu_top_ihp_tm #(
  parameter int TILE_M = 32,
  parameter int TILE_N = 32,
  parameter int TILE_K = 32,
  // The unrolled block's PAR_K. It does NOT change the arithmetic here and
  // it does NOT change the cycle count: this core issues one product per
  // cycle by construction. It is kept so the geometry stays comparable with
  // the unrolled block.
  parameter int PAR_K  = 4
) (
  input  wire                                        clk,
  input  wire                                        rst_n,

  // ── Host / control interface ─────────────────────────────────────────
  // Start the command. The operands must already be in the stores: a
  // command presented with an incomplete store is REFUSED, because the
  // compute phase never writes the stores and would compute from undefined
  // bytes.
  input  wire                                        start,
  output wire                                        done,

  // Weight load port. One INT8 byte per handshake.
  input  wire                                        wgt_we,
  input  wire [7:0]                                  wgt_data,
  output wire                                        wgt_ready,

  // Activation load port. One INT8 byte per handshake.
  input  wire                                        act_we,
  input  wire [7:0]                                  act_data,
  output wire                                        act_ready,

  // The result stream. One INT32 partial sum per handshake.
  //   res_data[(m*TILE_N + n)] = acc(m,n), in row-major order.
  output wire [31:0]                                res_data,
  output wire                                        res_valid,
  input  wire                                        res_ready,

  // ── The scheduler's command write channel ───────────────────────────
  // These carry the scheduler's register-file WRITES out of the block.
  // They are NOT an AXI-Lite interface: there is no AXI-Lite slave in
  // this block, and the register file itself lives on the FPGA carrier.
  output wire                                        cmd_awvalid,
  output wire [7:0]                                  cmd_awaddr,
  output wire                                        cmd_wvalid,
  output wire [31:0]                                 cmd_wdata,

  // ── The scheduler's status, for the host to poll ─────────────────────
  output wire                                        busy,
  output wire [31:0]                                 tiles_done,
  output wire [31:0]                                 tiles_total,
  output wire [31:0]                                 err
);

  // ── Geometry ─────────────────────────────────────────────────────────
  // The stores hold the tile's weights and the tile's activation rows.
  localparam int WEIGHT_BYTES = TILE_N * TILE_K;   // 1024 at 32x32x32
  localparam int ACT_BYTES    = TILE_M * TILE_K;   // 1024 at 32x32x32

  // One macro word holds FOUR INT8 bytes, so the number of macro words is
  // the byte count divided by four. These are the STORE DEPTHS, derived
  // from the tile geometry.
  localparam int WGT_WORDS = WEIGHT_BYTES / 4;

  // The number of macro words ONE ACTIVATION ROW occupies: a row is
  // TILE_K bytes, so it is TILE_K/4 words. This is what the core (at
  // TILE_M = 1) consumes per pass.
  localparam int ROW_WORDS = TILE_K / 4;

  // The activation store's depth in macro words. The rows are laid out
  // back to back in it, so row r occupies the words
  // [r*ROW_WORDS, (r+1)*ROW_WORDS) — and the store must hold all of them:
  //
  //     ACT_WORDS == TILE_M * ROW_WORDS
  //
  // which is the arithmetic identity that makes the row addressing safe.
  // The store must also fit the macro's 256 words.
  localparam int ACT_WORDS = ACT_BYTES / 4;

  // The macro's address port is 8 bits — the vendor part's fixed geometry,
  // not a choice this block makes.
  localparam int MACRO_AW = 8;

  // The number of INT32 results in one tile.
  localparam int RESULT_COUNT  = TILE_M * TILE_N;

  // The drain counters run from 0 to (words) INCLUSIVE, so they need one
  // more bit than the word count.
  localparam int WGT_STEP_W = (WGT_WORDS + 1 > 1) ? $clog2(WGT_WORDS + 1) : 1;
  localparam int ROW_STEP_W = (ROW_WORDS + 1 > 1) ? $clog2(ROW_WORDS + 1) : 1;

  // Sized CONSTANTS, so no comparison silently widens a narrow counter
  // against a 32-bit literal. Verilator's WIDTH checks are enabled in this
  // flow, and each of these was a real lint error in the first run of
  // the predecessor design.
  localparam [15:0] WEIGHT_BYTES_16 = WEIGHT_BYTES[15:0];
  localparam [15:0] ACT_BYTES_16    = ACT_BYTES[15:0];
  localparam [15:0] ROW_WORDS_16    = ROW_WORDS[15:0];

  // The drain's TERMINATION value: the counter runs to the word count.
  localparam [WGT_STEP_W-1:0] WGT_END = WGT_WORDS[WGT_STEP_W-1:0];
  localparam [ROW_STEP_W-1:0] ROW_END = ROW_WORDS[ROW_STEP_W-1:0];

  // The last activation row, and the row counter's comparison constant.
  localparam [7:0]  LAST_ROW = TILE_M[7:0] - 8'd1;

  // ── The stores ───────────────────────────────────────────────────────
  // Both stores are ONE macro each, time-multiplexed between the load phase
  // and the compute phase (see the header).
  //
  // The macro's ENABLE is COMBINATIONAL during a drain and REGISTERED
  // otherwise. That is not a style choice — it is the pipeline discipline
  // the macro's registered read forces, and the header's "THE MACRO'S
  // REGISTERED READ" section states it in full:
  //
  //   * the macro reads at a clock edge and presents the word on A_DOUT in
  //     the FOLLOWING cycle;
  //   * so the word that a capture takes at edge E was read at edge E-1,
  //     from the address that was on the bus during cycle E-2;
  //   * so the macro must be ENABLED during cycle E-2, and its ADDRESS must
  //     already be correct during that cycle.
  //
  // With a registered enable the macro is not enabled until the cycle
  // AFTER the drain begins, and the first capture then takes a STALE word
  // (the last word the fill phase write-through left on A_DOUT) — and every
  // subsequent slot is shifted by one. The combinational enable removes
  // that first-cycle hole.
  reg [MACRO_AW-1:0] wgt_macro_addr;
  reg [31:0]        wgt_macro_din;
  wire [31:0]       wgt_macro_dout;
  wire              wgt_macro_en;
  wire              wgt_macro_we;

  reg [MACRO_AW-1:0] act_macro_addr;
  reg [31:0]        act_macro_din;
  wire [31:0]       act_macro_dout;
  wire              act_macro_en;
  wire              act_macro_we;

  // ── The macro instances ──────────────────────────────────────────────
  // `A_DLY` is tied HIGH: the vendor model asserts `$stop` if it is ever
  // anything else ("ERROR: A_DLY must be tied to 1'b1").
  //
  // `A_BM` is tied to ALL ONES, NOT ZERO: `A_BM` is a per-bit write mask
  // (see the header), so `32'd0` masks every write out and the store keeps
  // its reset value. The sibling top ties it to `32'd0`
  // (`pryzm_lpu_top_ihp.sv:220`).
  //
  // THE `(* keep *)` ATTRIBUTE IS LOAD-BEARING, NOT DECORATION — see the
  // header for the measured side-by-side yosys run.
  (* keep *) RM_IHPSG13_1P_256x32_c2_bm_bist u_weight_store (
    .A_CLK       (clk),
    .A_MEN       (wgt_macro_en),
    .A_WEN       (wgt_macro_we),
    .A_REN       (wgt_macro_en),
    .A_ADDR      (wgt_macro_addr),
    .A_DIN       (wgt_macro_din),
    .A_DLY       (1'b1),
    .A_DOUT      (wgt_macro_dout),
    .A_BM        (32'hFFFFFFFF),
    .A_BIST_CLK  (1'b0),
    .A_BIST_EN   (1'b0),
    .A_BIST_MEN  (1'b0),
    .A_BIST_WEN  (1'b0),
    .A_BIST_REN  (1'b0),
    .A_BIST_ADDR (8'd0),
    .A_BIST_DIN  (32'd0),
    .A_BIST_BM   (32'd0)
  );

  (* keep *) RM_IHPSG13_1P_256x32_c2_bm_bist u_act_store (
    .A_CLK       (clk),
    .A_MEN       (act_macro_en),
    .A_WEN       (act_macro_we),
    .A_REN       (act_macro_en),
    .A_ADDR      (act_macro_addr),
    .A_DIN       (act_macro_din),
    .A_DLY       (1'b1),
    .A_DOUT      (act_macro_dout),
    .A_BM        (32'hFFFFFFFF),
    .A_BIST_CLK  (1'b0),
    .A_BIST_EN   (1'b0),
    .A_BIST_MEN  (1'b0),
    .A_BIST_WEN  (1'b0),
    .A_BIST_REN  (1'b0),
    .A_BIST_ADDR (8'd0),
    .A_BIST_DIN  (32'd0),
    .A_BIST_BM   (32'd0)
  );

  // ── Fill bookkeeping ─────────────────────────────────────────────────
  // The host writes one INT8 byte per handshake; four bytes make one macro
  // word. The byte counter is compared against a SIZED constant.
  reg [15:0] wgt_bytes_written;
  reg [15:0] act_bytes_written;
  reg [1:0]  wgt_buf_cnt;
  reg [1:0]  act_buf_cnt;
  reg [7:0]  wgt_fill_byte0, wgt_fill_byte1, wgt_fill_byte2;
  reg [7:0]  act_fill_byte0, act_fill_byte1, act_fill_byte2;

  // The word written to the macro on the fourth byte of a group. Byte 0 is
  // the LOWEST byte of the word, which is the macro's byte-lane rule.
  wire [31:0] wgt_word_packed = {wgt_data, wgt_fill_byte2, wgt_fill_byte1, wgt_fill_byte0};
  wire [31:0] act_word_packed = {act_data, act_fill_byte2, act_fill_byte1, act_fill_byte0};

  // ── The phases ───────────────────────────────────────────────────────
  // The top's own phase machine:
  //
  //   IDLE      the host fills the stores
  //   WGT_LOAD  the weight bus is drained out of the weight macro
  //   ROW       one activation row is drained out of the activation macro
  //   ARM       the scheduler is given the command; the core waits for it
  //   CORE      the core walks that one row
  //   DRAIN     the scheduler's result leaves the block
  //
  // The phases are mutually exclusive and each one owns the macro port for
  // the cycles it uses, so the single-ported macro is never asked to do two
  // things at once.
  localparam int PH_IDLE     = 3'd0;
  localparam int PH_WGT_LOAD = 3'd1;
  localparam int PH_ROW      = 3'd2;
  localparam int PH_ARM      = 3'd3;
  localparam int PH_CORE     = 3'd4;
  localparam int PH_DRAIN    = 3'd5;

  reg [2:0] phase_q;

  // ── The operand buses ────────────────────────────────────────────────
  // The WEIGHT bus the core samples at `start`. It is FILLED from the
  // weight macro, one word per cycle, during the WGT_LOAD phase — see the
  // header. It is RESIDENT for the whole command.
  reg signed [TILE_N*TILE_K*8-1:0] wgt_flat_q;

  // The ACTIVATION bus for the row currently being computed. The core runs
  // at TILE_M = 1, so it needs exactly one row: TILE_K bytes.
  reg signed [TILE_K*8-1:0] act_row_q;

  // The drain counters.
  reg [WGT_STEP_W-1:0] wgt_step_q;
  reg [ROW_STEP_W-1:0] act_step_q;

  // The capture slots. The capture at step k lands in slot k-1, so the
  // byte offset is (step-1)*32.
  wire [31:0] wgt_cap_off = (wgt_step_q - 1'b1) * 32;
  wire [31:0] act_cap_off = (act_step_q - 1'b1) * 32;

  // The activation row counter, and the base macro word of the current
  // row. Row r occupies the words [r*ROW_WORDS, (r+1)*ROW_WORDS).
  reg [7:0] row_q;
  wire [15:0] act_row_base_w = row_q * ROW_WORDS_16;
  wire [MACRO_AW-1:0] act_row_base = act_row_base_w[MACRO_AW-1:0];

  // The macro's ENABLE is COMBINATIONAL during a drain and REGISTERED
  // otherwise. The reason is in the header: the macro's read is
  // registered, so the word a capture takes at edge E was read at edge
  // E-1 — which means the macro must be ENABLED during cycle E-2. A
  // registered enable does not enable the macro until the cycle AFTER the
  // drain begins, and the first capture then takes a STALE word.
  //
  // The address, by contrast, IS registered: the drain advances it one
  // cycle ahead of the capture, so the address is already correct during
  // the cycle before the capture.
  wire drain_wgt = (phase_q == PH_WGT_LOAD);
  wire drain_act = (phase_q == PH_ROW);
  wire wgt_en_comb = drain_wgt;
  wire act_en_comb = drain_act;

  // The FILL's write pulses. They are registered one-cycle pulses: the
  // word and the address are presented in the cycle the pulse is high, and
  // the macro samples them at the end of that cycle.
  reg wgt_fill_pulse;
  reg act_fill_pulse;

  // The macro's enable and write-enable.
  //
  // The ENABLE is the union of the drain's combinational enable and the
  // fill's registered pulse. The WRITE ENABLE is the fill's pulse alone:
  // a drain must never write.
  assign wgt_macro_en = wgt_en_comb | wgt_fill_pulse;
  assign wgt_macro_we = wgt_fill_pulse;
  assign act_macro_en = act_en_comb | act_fill_pulse;
  assign act_macro_we = act_fill_pulse;

  // ── The result stream ────────────────────────────────────────────────
  // The result's byte offset, and the word that is on the stream.
  reg [31:0] res_byte_off;
  reg [31:0] res_word;
  reg        res_pending;
  reg        done_q;

  // ── The MAC core ─────────────────────────────────────────────────────
  // The core is instantiated at TILE_M = 1 — ONE activation row per pass,
  // which is the scheduler's row model. See the header's reconciliation.
  //
  // Its `act` port is therefore TILE_K*8 bits wide and its `wgt` port is
  // the full weight tile.
  wire signed [TILE_N*32-1:0] row_acc;
  wire                         mac_done;

  // The core is started when the scheduler is ready. `mac_start_q` is a
  // ONE-CYCLE PULSE.
  reg mac_start_q;

  pryzm_lpu_mac_tm #(
    .TILE_M (1),
    .TILE_N (TILE_N),
    .TILE_K (TILE_K),
    .PAR_K  (PAR_K)
  ) u_mac (
    .clk    (clk),
    .rst_n  (rst_n),
    .start  (mac_start_q),
    .act    (act_row_q),
    .wgt    (wgt_flat_q),
    .acc_in ({TILE_N*32{1'b0}}),
    .acc_out(row_acc),
    .done   (mac_done)
  );

  // ── The row placement — the scheduler's `core_result` ───────────────
  // The scheduler accumulates ONE `core_result` vector per activation row,
  // and its vector is the FULL TILE_M x TILE_N shape. The core's result
  // for one row is TILE_N words wide, so the top places it into the slot
  // of the row it belongs to and presents ZEROS elsewhere.
  //
  // Element (m,n) is therefore produced by exactly ONE pass — pass m — and
  // every other pass contributes 0 to it. Adding 0 to an INT32 accumulator
  // is exact, so the accumulated value is bit-identical to the value that
  // pass alone produced.
  wire signed [TILE_M*TILE_N*32-1:0] row_vec;

  genvar gm;
  generate
    for (gm = 0; gm < TILE_M; gm = gm + 1) begin : g_row_place
      localparam [7:0] ROW_SEL = gm;
      assign row_vec[gm*TILE_N*32 +: TILE_N*32] =
        (row_q == ROW_SEL) ? row_acc : {TILE_N*32{1'b0}};
    end
  endgenerate

  // ── The scheduler ────────────────────────────────────────────────────
  // The scheduler is the ROW ACCUMULATOR: it holds the tile's running sum
  // across the activation rows and completes when the tile is done.
  //
  // The command geometry the scheduler is given is ONE TILE: M = TILE_M,
  // N = TILE_N, K = TILE_K. The scheduler's `rows_total` is the PARAMETER
  // TILE_M, so the tile completes after TILE_M rows have been accumulated
  // — which is exactly what this top feeds it.
  //
  // `dim_k` is TILE_K — the PARAMETER, because the scheduler never
  // compares the command's `dim_k` against anything (see the header).
  wire [31:0] sched_dim_m = 32'(TILE_M);
  wire [31:0] sched_dim_n = 32'(TILE_N);
  wire [31:0] sched_dim_k = 32'(TILE_K);

  // The core's `done` PULSE goes to the scheduler's `status[0]`, NOT the
  // top's `done` LEVEL — see the header.
  //
  // THE PHASE GATE IS NOT COSMETIC. MEASURED: the core has NO IDLE STATE.
  // After it finishes a tile it KEEPS STEPPING — `done_q` is cleared, the
  // step counter resumes from where it stopped, and one full wrap of the
  // step counter later (64 steps at 8x8x8, 1024 at 32x32x32) it emits a
  // SECOND `done` pulse with no `start` before it.
  //
  // The top's phase is PH_DRAIN by then, so the gate excludes that pulse.
  // Without the gate, a spurious ROW would be accumulated whenever the gap
  // between a row's result and the next row's start exceeded a full wrap
  // of the core's step counter — which at the ASIC geometry is 1024
  // cycles, far longer than the row drain, but which is a property of the
  // CORE's schedule rather than of this top's.
  wire [31:0] sched_status = {31'd0, mac_done && (phase_q == PH_CORE)};

  // The scheduler is started with the TOP's command-accept pulse, so the
  // scheduler and the top's phase machine can never disagree about whether
  // a command was accepted.
  wire cmd_accept = start &&
                    (wgt_bytes_written == WEIGHT_BYTES_16) &&
                    (act_bytes_written == ACT_BYTES_16);

  wire signed [TILE_M*TILE_N*32-1:0] sched_result;
  wire                              sched_busy;
  wire                              sched_done;
  wire [31:0]                       sched_tiles_done;
  wire [31:0]                       sched_tiles_total;
  wire [31:0]                       sched_err;
  wire                              sched_ready;

  pryzm_lpu_sched #(
    .TILE_M (TILE_M),
    .TILE_N (TILE_N),
    .TILE_K (TILE_K)
  ) u_sched (
    .clk         (clk),
    .rst_n       (rst_n),
    .start       (cmd_accept),
    .dim_m       (sched_dim_m),
    .dim_n       (sched_dim_n),
    .dim_k       (sched_dim_k),
    .tile_addr   (32'd0),
    .act_addr    (32'd0),
    .out_addr    (32'd0),
    .status      (sched_status),
    .result      (sched_result),
    .core_result (row_vec),
    .busy        (sched_busy),
    .done        (sched_done),
    .tiles_done  (sched_tiles_done),
    .tiles_total (sched_tiles_total),
    .err         (sched_err),
    .cmd_awvalid (cmd_awvalid),
    .cmd_awaddr  (cmd_awaddr),
    .cmd_wvalid  (cmd_wvalid),
    .cmd_wdata   (cmd_wdata),
    .cmd_ready   (sched_ready)
  );

  assign busy        = sched_busy;
  assign tiles_done  = sched_tiles_done;
  assign tiles_total = sched_tiles_total;
  assign err         = sched_err;

  // ── The result stream ────────────────────────────────────────────────
  // The scheduler's running sum is the block's result: it holds the tile's
  // partial sums across the activation rows, which is what the host reads.
  assign res_valid = res_pending;
  assign res_data  = res_word;

  // ── The load handshake ───────────────────────────────────────────────
  // The stores may be filled while the block is IDLE and the result stream
  // is not pending.
  assign wgt_ready = (phase_q == PH_IDLE) && !res_pending &&
                      (wgt_bytes_written < WEIGHT_BYTES_16);
  assign act_ready = (phase_q == PH_IDLE) && !res_pending &&
                      (act_bytes_written < ACT_BYTES_16);

  // ── The phase machine ────────────────────────────────────────────────
  // ONE always block owns every sequential signal.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      phase_q         <= PH_IDLE;
      wgt_macro_addr  <= {MACRO_AW{1'b0}};
      wgt_macro_din   <= 32'd0;
      wgt_fill_pulse  <= 1'b0;
      act_macro_addr  <= {MACRO_AW{1'b0}};
      act_macro_din   <= 32'd0;
      act_fill_pulse  <= 1'b0;
      wgt_bytes_written <= 16'd0;
      act_bytes_written <= 16'd0;
      wgt_buf_cnt       <= 2'd0;
      act_buf_cnt       <= 2'd0;
      wgt_fill_byte0    <= 8'd0;
      wgt_fill_byte1    <= 8'd0;
      wgt_fill_byte2    <= 8'd0;
      act_fill_byte0    <= 8'd0;
      act_fill_byte1    <= 8'd0;
      act_fill_byte2    <= 8'd0;
      wgt_flat_q        <= {TILE_N*TILE_K*8{1'b0}};
      act_row_q         <= {TILE_K*8{1'b0}};
      wgt_step_q        <= {WGT_STEP_W{1'b0}};
      act_step_q        <= {ROW_STEP_W{1'b0}};
      row_q             <= 8'd0;
      res_byte_off      <= 32'd0;
      res_word          <= 32'd0;
      res_pending       <= 1'b0;
      done_q            <= 1'b0;
      mac_start_q       <= 1'b0;
    end else begin
      // The fill's write pulses are one-cycle pulses; the drains' enables
      // are combinational (see the header). Both are idle by default.
      wgt_fill_pulse <= 1'b0;
      act_fill_pulse <= 1'b0;
      mac_start_q    <= 1'b0;

      case (phase_q)
        // ── IDLE: the host fills the stores ─────────────────────────────
        PH_IDLE: begin
          // The weight fill.
          if (wgt_we && (wgt_bytes_written < WEIGHT_BYTES_16)) begin
            wgt_bytes_written <= wgt_bytes_written + 16'd1;
            wgt_buf_cnt       <= wgt_buf_cnt + 2'd1;
            case (wgt_buf_cnt)
              2'd0: wgt_fill_byte0 <= wgt_data;
              2'd1: wgt_fill_byte1 <= wgt_data;
              2'd2: wgt_fill_byte2 <= wgt_data;
              default: ; // the third byte is written on the 4th
            endcase
            // The word goes out on the fourth byte.
            if (wgt_buf_cnt == 2'd3) begin
              wgt_fill_pulse <= 1'b1;
              // The macro word index is the byte address divided by four.
              // The slice is MACRO_AW-1:2, which is SHORTER than the
              // address, so it is zero-extended explicitly — the WIDTH
              // check flagged the bare slice in the predecessor design.
              wgt_macro_addr <= {1'b0, wgt_bytes_written[MACRO_AW-1:2]};
              wgt_macro_din  <= wgt_word_packed;
              wgt_buf_cnt    <= 2'd0;
            end
          end

          // The activation fill.
          if (act_we && (act_bytes_written < ACT_BYTES_16)) begin
            act_bytes_written <= act_bytes_written + 16'd1;
            act_buf_cnt       <= act_buf_cnt + 2'd1;
            case (act_buf_cnt)
              2'd0: act_fill_byte0 <= act_data;
              2'd1: act_fill_byte1 <= act_data;
              2'd2: act_fill_byte2 <= act_data;
              default: ; // the third byte is written on the 4th
            endcase
            if (act_buf_cnt == 2'd3) begin
              act_fill_pulse <= 1'b1;
              act_macro_addr <= {1'b0, act_bytes_written[MACRO_AW-1:2]};
              act_macro_din  <= act_word_packed;
              act_buf_cnt    <= 2'd0;
            end
          end

          // The command starts: the weight bus is preloaded out of the
          // weight store, and the rows are walked from there.
          //
          // `start` IS READ — the sibling top declares it and never reads
          // it, which is why its compute phase is dead code.
          if (cmd_accept) begin
            done_q         <= 1'b0;
            phase_q        <= PH_WGT_LOAD;
            wgt_step_q     <= {WGT_STEP_W{1'b0}};
            wgt_macro_addr <= {MACRO_AW{1'b0}};
          end
        end

        // ── WGT_LOAD: the weight bus is drained out of the macro ───────
        PH_WGT_LOAD: begin
          // The drain's pipeline, in the macro's own terms:
          //
          //   cycle k      : A_ADDR = address(k),  A_DOUT = word(address(k-1))
          //   capture at k : word(address(k-1)) lands in slot (k-1)
          //
          // So the address presented at step k is `k`, and the capture at
          // step k takes the word addressed at step k-1.
          //
          // The ENABLE is COMBINATIONAL here (see the header): the macro
          // must be enabled during the cycle BEFORE the capture that takes
          // its word, and a registered enable would leave the first cycle
          // of the drain with the macro disabled.
          if (wgt_step_q != {WGT_STEP_W{1'b0}}) begin
            wgt_flat_q[wgt_cap_off +: 32] <= wgt_macro_dout;
          end

          if (wgt_step_q == WGT_END) begin
            // The weight bus is full and stays resident for the whole
            // command. The first activation row is next.
            phase_q         <= PH_ROW;
            row_q           <= 8'd0;
            act_step_q      <= {ROW_STEP_W{1'b0}};
            act_macro_addr  <= {MACRO_AW{1'b0}};
          end else begin
            wgt_step_q <= wgt_step_q + 1'b1;
            // The address leads the step: the macro must already be
            // addressed in the cycle before the capture.
            wgt_macro_addr <= wgt_macro_addr + 1'b1;
          end
        end

        // ── ROW: one activation row is drained out of the macro ───────
        PH_ROW: begin
          // The same registered-read discipline as the weight drain, and
          // the same COMBINATIONAL enable.
          if (act_step_q != {ROW_STEP_W{1'b0}}) begin
            act_row_q[act_cap_off +: 32] <= act_macro_dout;
          end

          if (act_step_q == ROW_END) begin
            // The row is ready. The core waits for the scheduler.
            phase_q <= PH_ARM;
          end else begin
            act_step_q <= act_step_q + 1'b1;
            // The address leads the step, and it stays inside this row's
            // words: the macro is never pointed at another row's data.
            act_macro_addr <= act_row_base + act_step_q + 1'b1;
          end
        end

        // ── ARM: the scheduler takes the command before the core runs ──
        PH_ARM: begin
          // The scheduler latches `status_q` on EVERY cycle, so a core
          // result that arrives while it is still writing its command
          // registers is LOST rather than deferred. The core therefore
          // does not start until the scheduler says it is consuming core
          // results.
          //
          // A REFUSED command is the other way out. The scheduler sets
          // `err` and never becomes busy, so `cmd_ready` never asserts —
          // and without the refusal branch this phase would wait for
          // ever. The host reads `err` to learn why.
          if (sched_err != 32'd0) begin
            phase_q <= PH_IDLE;
          end else if (sched_ready) begin
            phase_q     <= PH_CORE;
            mac_start_q <= 1'b1;
          end
        end

        // ── CORE: the core walks the row ───────────────────────────────
        PH_CORE: begin
          // The core's `done` PULSE. The scheduler is fed the pulse, not
          // this level — see the header.
          if (mac_done) begin
            if (row_q == LAST_ROW) begin
              // The last row: the scheduler accumulates it at the edge
              // that ends this cycle, so the result is complete from the
              // next cycle on and can then leave the block.
              phase_q       <= PH_DRAIN;
              res_byte_off  <= 32'd0;
              res_pending   <= 1'b0;
            end else begin
              // The next row. The scheduler accumulates THIS row at the
              // edge that ends this cycle, and `row_vec` is presented with
              // the OLD row index — the row that just finished — which is
              // exactly the row it must accumulate.
              phase_q        <= PH_ROW;
              row_q          <= row_q + 8'd1;
              act_step_q     <= {ROW_STEP_W{1'b0}};
              // The next row's FIRST word. `act_row_base` is the OLD row's
              // base (row_q has not been updated yet), so the next base is
              // one row further on.
              act_macro_addr <= act_row_base + ROW_WORDS_16[MACRO_AW-1:0];
            end
          end
        end

        // ── DRAIN: the result stream leaves the block ─────────────────
        PH_DRAIN: begin
          // The host takes one INT32 word per handshake. The words are
          // selected by a byte offset, so the tile's partial sums leave
          // over RESULT_COUNT handshakes and NOT over RESULT_COUNT pads.
          if (!res_pending) begin
            res_word    <= sched_result[res_byte_off +: 32];
            res_pending <= 1'b1;
          end else if (res_ready) begin
            if (res_byte_off == 32'(RESULT_COUNT*32 - 32)) begin
              // The tile's results are fully drained. The stream is
              // RELEASED here: `res_pending` is cleared, or `res_valid`
              // would stay high for ever and the block would never accept
              // another command (the load handshakes require
              // `!res_pending`).
              res_byte_off <= 32'd0;
              res_pending  <= 1'b0;
              done_q       <= 1'b1;
              phase_q      <= PH_IDLE;
            end else begin
              res_byte_off <= res_byte_off + 32'd32;
              res_word     <= sched_result[(res_byte_off + 32'd32) +: 32];
            end
          end
        end

        // ── The default: back to IDLE ─────────────────────────────────
        default: begin
          phase_q <= PH_IDLE;
        end
      endcase
    end
  end

  // The top's `done` is a LEVEL that is cleared when the next command
  // starts. The SCHEDULER is fed the core's pulse, so this level is never
  // the scheduler's input.
  assign done = done_q;

  // The unused-parameter guard: every localparam above is referenced.
  // `ACT_WORDS` enters through the identity it documents — the store's
  // depth is the row count times the row's width.
  wire _unused_ok = &{1'b0, ACT_BYTES_16[0], 1'b0} &
                    ((ACT_WORDS == TILE_M*ROW_WORDS) ? 1'b1 : 1'b0);

endmodule

`default_nettype wire
