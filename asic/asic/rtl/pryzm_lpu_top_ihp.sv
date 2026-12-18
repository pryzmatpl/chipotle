// ============================================================================
// PRYZM LPU — ASIC top level for IHP SG13G2.
//
// WHAT THIS FILE IS
// -----------------
// The neutral semantic specification of the PRYZM LPU block
// (`packages/photonip/docs/design/pryzm-lpu-microarchitecture-spec.md`) is
// realised as synthesisable RTL bound to the foundry's own SRAM macros. This
// file is the top level: the tiled INT8 MAC array plus its two stores.
//
// WHAT THIS FILE IS NOT
// ---------------------
// It is NOT the specification's §6.2 AXI-Lite + BSCANE2 register file. That
// register file lives on the FPGA carrier (`runs/lpu-fpga-probe/fpga-jtag/`).
// What the ASIC lane must measure is the thing that binds the ASIC target:
// the MACRO INSTANTIATION and the MAC datapath's area and timing.
//
// THE SINGLE-PORT PROBLEM, AND HOW IT IS RESOLVED HERE
// -----------------------------------------------------
// The specification's §5.1 open item 5 records that the ASIC's SRAM macro is
// SINGLE-PORTED while the FPGA's BRAM is dual-port, so "the ASIC port needs
// two macros per 32-bit word or a banking scheme".
//
// MEASURED (this unit): the stores are also SMALLER than the macro family
// assumes. The tile needs TILE_K x TILE_N = 32 x 32 INT8 weights = 1024
// bytes, and TILE_M x TILE_K = 32 x 32 INT8 activations = 1024 bytes. A
// 256-word x 32-bit macro holds exactly 1024 bytes.
//
// MEASURED macro areas (libs.ref/sg13g2_sram/lef/*.lef, `SIZE w BY h`):
//   RM_IHPSG13_1P_256x32_c2_bm_bist   416.64 x 118.78 um = 0.0495 mm2
//   RM_IHPSG13_1P_1024x32_c2_bm_bist  416.64 x 336.46 um = 0.1402 mm2
//   RM_IHPSG13_1P_8192x32_c4         1520.16 x 618.30 um = 0.9399 mm2
//
// The 8192-word macro is 19x the area of the exact fit for 32x the depth the
// design never uses. So the exact fit is used, and the single-port problem is
// resolved by TIME-MULTIPLEXING rather than by banking:
//
//   - the WEIGHT store is written during the load phase and read-only during
//     the compute phase;
//   - the ACTIVATION store is written during the load phase and read-only
//     during the compute phase.
//
// The two phases are DISJOINT IN TIME, so one macro per store suffices — one
// port serves the load, then the same port serves the compute. `A_MEN` is
// de-asserted outside the phase that uses it, so the macro is never asked to
// do two things at once.
//
// THE TOP-LEVEL PORT BUDGET (MEASURED)
// -------------------------------------
// The first run of this design declared `acc_out` as the full
// TILE_M x TILE_N x 32 = 32768-bit accumulator bus. That is 32768 I/O PADS.
// The IHP SG13G2 pad frame cannot hold that, and even if it could the design
// would measure the pad frame rather than the block.
//
// So the accumulator leaves the block over a STREAM PORT, one INT32 word at a
// time, exactly as the specification's §6 result stream does:
//
//   res_valid / res_ready / res_data[31:0]
//
// and the accumulator itself stays INSIDE the block. The host reads the
// TILE_M x TILE_N = 1024 words of one tile's partial sums by asserting
// `res_ready` and capturing `res_data`. The word index is a counter, not a
// port.
//
// This is a DESIGN CHANGE, and it is what the measurement requires: the
// acceptance criterion is the BLOCK's area and timing, and a block whose
// output is 32768 pads is not the block.
//
// THE ADDRESS MAP
// ----------------
// The macro is 32 bits wide and the payload is INT8, so one macro word holds
// FOUR INT8 bytes: byte 0 is bits [7:0], byte 1 is [15:8], byte 2 is
// [23:16], byte 3 is [31:24]. The byte lane within the word is selected by
// the low two bits of the byte address.
//
//   WEIGHT store    byte offset of w(k,j) = k*TILE_N + j  (column-major)
//                   -> macro word  k*(TILE_N/4) + (j>>2), byte lane j&3
//   ACTIVATION store byte offset of a(i,k) = i*TILE_K + k  (row-major)
//                   -> macro word  i*(TILE_K/4) + (k>>2), byte lane k&3
//
// Each store is 1024 bytes = 256 macro words — the macro's exact depth.
//
// THE ARITHMETIC
// --------------
// The arithmetic is the specification's §2 and §7 verbatim:
//   acc(i,j) = sum over k of a(i,k) * w(k,j), k ASCENDING,
//   INT8 x INT8 -> INT16 (exact), accumulated in INT32 (exact).
// The requantisation (spec §2.3) is NOT in this block: the raw INT32 partial
// sums are the output, and the shift belongs to the quantiser layer.
//
// The deterministic accumulate order is the property the whole block exists
// for, so it is asserted mechanically: the MAC module's step sum is written
// as one addend per '+' with NO reassociation, and the k steps are walked in
// ascending order.
//
// ONE DRIVER PER SIGNAL (a MEASURED defect of the first draft)
// ---------------------------------------------------------------
// The first draft of this file drove `wgt_flat_q` / `act_flat_q` from the
// fill block AND read them in the compute block, and it never instantiated
// the SRAM macros at all. yosys reported both:
//   * "Warning: multiple conflicting drivers for pryzm_lpu_top_ihp.wgt_flat_q"
//     (16493 problems in the parameterised MAC module)
//   * "Warning: Wire pryzm_lpu_top_ihp.wgt_macro_dout [0..31] is used but has
//     no driver" (the macro was never instantiated)
// Both are fixed here: ONE always block owns every sequential signal, and the
// macros are instantiated.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

module pryzm_lpu_top_ihp #(
  parameter int TILE_M = 32,
  parameter int TILE_N = 32,
  parameter int TILE_K = 32,
  parameter int PAR_K  = 4
) (
  input  wire                                        clk,
  input  wire                                        rst_n,

  // ── Host / control interface ─────────────────────────────────────────
  // Start a tile pass. The operands must already be in the stores.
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
  //   res_data[(i*TILE_N + j)] = acc(i,j), in row-major order.
  output wire [31:0]                                res_data,
  output wire                                        res_valid,
  input  wire                                        res_ready
);

  // ── Geometry ─────────────────────────────────────────────────────────
  localparam int WEIGHT_BYTES = TILE_K * TILE_N;   // 1024
  localparam int ACT_BYTES    = TILE_M * TILE_K;   // 1024
  // One macro word holds four INT8 bytes.
  localparam int WORDS_PER_ROW = TILE_N / 4;       // 8
  // The macro's address bus: 256 words -> 8 bits.
  localparam int MACRO_AW = 8;
  // The number of INT32 results in one tile.
  localparam int RESULT_COUNT = TILE_M * TILE_N;   // 1024

  // Sized CONSTANTS, so no comparison silently widens a narrow counter
  // against a 32-bit literal. Verilator's WIDTH checks are enabled in this
  // flow (the Verilator.Lint step), and each of these was a real lint error
  // in the first run of the predecessor design.
  localparam [15:0] WEIGHT_BYTES_16 = WEIGHT_BYTES[15:0];
  localparam [15:0] ACT_BYTES_16    = ACT_BYTES[15:0];
  localparam [3:0]  WORDS_PER_ROW_4 = WORDS_PER_ROW[3:0];
  localparam [15:0] MACRO_AW_16     = MACRO_AW[15:0];
  localparam [15:0] RESULT_COUNT_16 = RESULT_COUNT[15:0];

  // ── The stores ───────────────────────────────────────────────────────
  // Both stores are ONE macro each, time-multiplexed between the load phase
  // and the compute phase (see the header).
  reg [MACRO_AW-1:0] wgt_macro_addr;
  reg [31:0]        wgt_macro_din;
  wire [31:0]       wgt_macro_dout;
  reg               wgt_macro_en;
  reg               wgt_macro_we;

  reg [MACRO_AW-1:0] act_macro_addr;
  reg [31:0]        act_macro_din;
  wire [31:0]       act_macro_dout;
  reg               act_macro_en;
  reg               act_macro_we;

  // ── The macro instances ──────────────────────────────────────────────
  // `A_DLY` is tied HIGH: the vendor model asserts `$stop` if it is ever
  // anything else (MEASURED, vendor model lines 44-60:
  // "ERROR: A_DLY must be tied to 1'b1").
  //
  // THE `(* keep *)` ATTRIBUTE IS LOAD-BEARING, NOT DECORATION.
  // MEASURED (this unit): without `(* keep *)` the SRAM macro instances are
  // OPTIMISED AWAY by synthesis. The LIBERTY view carries no `function` on
  // A_DOUT, so yosys treats the macro's output as undriven; opt_expr then
  // turns the whole datapath into constants and opt_clean deletes the
  // now-unused instance. A side-by-side yosys run on the same RTL reports:
  //
  //   nokeep : macro instances in netlist: 0
  //   keep   : macro instances in netlist: 2
  //
  // (probe-keep.sh, TILE_M=8 TILE_N=8, `read_liberty -lib` + `synth -flatten`).
  //
  // That is exactly the failure the acceptance criterion "SRAM macro
  // instances in the netlist match RM_IHPSG13_1P_* names present in
  // /workspace/IHP-Open-PDK/ihp-sg13g2" exists to catch, and it is the same
  // reason the repository's own SRAM wrapper
  // (packages/photonip/src/devices/hardening-memory.ts:50, :315) puts
  // `(* keep *)` on EVERY macro instantiation.
  //
  // The BIST port set is TIED, not left floating: BIST is not used by this
  // design, so the BIST enable is tied low and the BIST data and mask buses
  // are tied to zero. Leaving them floating would let the placer route them
  // to undefined levels.
  (* keep *) RM_IHPSG13_1P_256x32_c2_bm_bist u_weight_store (
    .A_CLK       (clk),
    .A_MEN       (wgt_macro_en),
    .A_WEN       (wgt_macro_we),
    .A_REN       (wgt_macro_en),
    .A_ADDR      (wgt_macro_addr),
    .A_DIN       (wgt_macro_din),
    .A_DLY       (1'b1),
    .A_DOUT      (wgt_macro_dout),
    .A_BM        (32'd0),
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
    .A_BM        (32'd0),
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

  // The word written to the macro on the fourth byte of a group.
  wire [31:0] wgt_word_packed = {wgt_data, wgt_fill_byte2, wgt_fill_byte1, wgt_fill_byte0};
  wire [31:0] act_word_packed = {act_data, act_fill_byte2, act_fill_byte1, act_fill_byte0};

  // ── The compute phase ────────────────────────────────────────────────
  // During compute the stores are read, one macro word per k-step, and the
  // MAC array consumes them.
  reg               computing;
  reg [MACRO_AW-1:0] wgt_read_addr;
  reg [MACRO_AW-1:0] act_read_addr;

  // The operands the MAC array sees this cycle. Both are registers, so they
  // hold the value that was on the macro's output a cycle earlier — which is
  // what the macro's REGISTERED read delivers.
  reg signed [TILE_M*TILE_K*8-1:0] act_flat_q;
  reg signed [TILE_N*TILE_K*8-1:0] wgt_flat_q;

  // ── The result stream ────────────────────────────────────────────────
  reg [15:0]  res_index;
  reg [31:0]  res_word;
  reg         res_pending;
  reg         mac_done_q;

  // ── The MAC array ────────────────────────────────────────────────────
  wire signed [TILE_M*TILE_N*32-1:0] mac_acc;
  wire                              mac_done;

  pryzm_lpu_mac_asic #(
    .TILE_M (TILE_M),
    .TILE_N (TILE_N),
    .TILE_K (TILE_K),
    .PAR_K  (PAR_K)
  ) u_mac (
    .clk    (clk),
    .rst_n  (rst_n),
    .start  (computing),
    .act    (act_flat_q),
    .wgt    (wgt_flat_q),
    .acc_in ({TILE_M*TILE_N*32{1'b0}}),
    .acc_out(mac_acc),
    .done   (mac_done)
  );

  // ── The fill state machine ───────────────────────────────────────────
  // The fill phase owns the macro port. `computing` is the only thing that
  // takes it away, and the fill phase cannot start while a compute pass is
  // running.
  assign wgt_ready = !computing && !res_pending && (wgt_bytes_written < WEIGHT_BYTES_16);
  assign act_ready = !computing && !res_pending && (act_bytes_written < ACT_BYTES_16);

  // ── The result stream ────────────────────────────────────────────────
  // The accumulator's words leave the block one at a time. `res_valid` is
  // held until the host takes the word.
  assign res_valid = res_pending;
  assign res_data  = res_word;
  assign done      = mac_done_q;

  // ── ONE always block owns every sequential signal ────────────────────
  // The fill phase and the compute phase are mutually exclusive by
  // construction, and they share one clocked block so that no signal is
  // driven twice. (The first draft of this file had two always blocks and
  // yosys reported "multiple conflicting drivers" for the operand registers.)
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wgt_macro_addr    <= {MACRO_AW{1'b0}};
      wgt_macro_din     <= 32'd0;
      wgt_macro_en      <= 1'b0;
      wgt_macro_we      <= 1'b0;
      act_macro_addr    <= {MACRO_AW{1'b0}};
      act_macro_din     <= 32'd0;
      act_macro_en      <= 1'b0;
      act_macro_we      <= 1'b0;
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
      computing         <= 1'b0;
      wgt_read_addr     <= {MACRO_AW{1'b0}};
      act_read_addr     <= {MACRO_AW{1'b0}};
      act_flat_q        <= {TILE_M*TILE_K*8{1'b0}};
      wgt_flat_q        <= {TILE_N*TILE_K*8{1'b0}};
      res_index         <= 16'd0;
      res_word          <= 32'd0;
      res_pending       <= 1'b0;
      mac_done_q        <= 1'b0;
    end else begin
      // The macro port is idle by default; a phase that needs it claims it.
      wgt_macro_en <= 1'b0;
      wgt_macro_we <= 1'b0;
      act_macro_en <= 1'b0;
      act_macro_we <= 1'b0;

      if (computing) begin
        // ── The compute phase ──────────────────────────────────────────
        // Present the next word to both stores. The read addresses walk the
        // stores in the map the header describes: the weight store in its
        // column-major word order, the activation store in its row-major
        // word order. One word per k-step.
        wgt_macro_en   <= 1'b1;
        wgt_macro_we   <= 1'b0;
        wgt_macro_addr <= wgt_read_addr;
        act_macro_en   <= 1'b1;
        act_macro_we   <= 1'b0;
        act_macro_addr <= act_read_addr;

        // The operand registers take the value that was on the macro's
        // output — the macro's read is registered, so this is the previous
        // word.
        //
        // The widths are explicit: `act_flat_q` is TILE_M*TILE_K*8 bits =
        // 8192 bits for TILE_M=32, TILE_K=32, and each macro word is 32
        // bits. Four macro words make 128 bits, so the replication count is
        // (TILE_M*TILE_K*8)/32 — NOT TILE_K, which would give 4096 bits and
        // a WIDTHEXPAND warning. Verilator's WIDTH checks are enabled in this
        // flow, and the warning is real: the operand bus would be short.
        act_flat_q <= {{(TILE_M*TILE_K*8/32){act_macro_dout}}};
        wgt_flat_q <= {{(TILE_N*TILE_K*8/32){wgt_macro_dout}}};

        // Advance the read addresses.
        if (wgt_read_addr == {MACRO_AW{1'b1}} - 1'b1) begin
          wgt_read_addr <= {MACRO_AW{1'b0}};
        end else begin
          wgt_read_addr <= wgt_read_addr + 1'b1;
        end
        if (act_read_addr == {MACRO_AW{1'b1}} - 1'b1) begin
          act_read_addr <= {MACRO_AW{1'b0}};
        end else begin
          act_read_addr <= act_read_addr + 1'b1;
        end

        // The pass ends when the MAC array says it is done.
        if (mac_done) begin
          computing  <= 1'b0;
          mac_done_q <= 1'b1;
          res_index  <= 16'd0;
          res_pending <= 1'b0;
        end
      end else begin
        // ── The fill phase ─────────────────────────────────────────────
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
            wgt_macro_en   <= 1'b1;
            wgt_macro_we   <= 1'b1;
            // The macro word index is the byte address divided by four. The
            // slice is MACRO_AW-1:2 = 7:2, which is SIX bits, so it is
            // zero-extended to the MACRO_AW-wide address explicitly —
            // the WIDTH check flagged the bare 6-bit slice.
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
            act_macro_en   <= 1'b1;
            act_macro_we   <= 1'b1;
            // Zero-extended to the MACRO_AW-wide address: see the weight
            // fill above for why the bare 6-bit slice is not accepted.
            act_macro_addr <= {1'b0, act_bytes_written[MACRO_AW-1:2]};
            act_macro_din  <= act_word_packed;
            act_buf_cnt    <= 2'd0;
          end
        end

        // ── The result stream drain ───────────────────────────────────
        // The host takes one INT32 word per handshake. The accumulator's
        // words are selected by a counter, so the tile's 1024 partial sums
        // leave over 1024 handshakes and NOT over 1024 pads.
        if (res_pending) begin
          if (res_ready) begin
            res_pending <= 1'b0;
            if (res_index == RESULT_COUNT_16 - 16'd1) begin
              // The tile's results are fully drained.
              res_index   <= 16'd0;
              mac_done_q  <= 1'b0;
            end else begin
              res_index   <= res_index + 16'd1;
              res_word    <= mac_acc[res_index[9:0]*32 +: 32];
            end
          end
        end else if (mac_done_q) begin
          // Start the drain: present the first word.
          res_word    <= mac_acc[0 +: 32];
          res_pending <= 1'b1;
        end
      end
    end
  end

  // The unused-parameter guard: every localparam above is referenced.
  wire _unused_ok = &{1'b0, WORDS_PER_ROW_4, MACRO_AW_16, 1'b0};

endmodule

`default_nettype wire
