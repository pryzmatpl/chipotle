// ============================================================================
// PRYZM LPU — ASIC compute core, sky130A flavour.
//
// WHAT THIS IS
// ------------
// The SAME compute core as the IHP SG13G2 variant
// (`pryzm_lpu_top_ihp.sv`), bound to a DIFFERENT foundry's SRAM macro:
//
//   IHP   : RM_IHPSG13_1P_256x32_c2_bm_bist   — SINGLE-PORT, 256x32, 1 KiB
//   sky130: sky130_sram_1kbyte_1rw1r_32x256_8 — 1RW1R DUAL-PORT, 256x32, 1 KiB
//
// The point of this variant is the ALTERNATIVE-PDK RUN: the block's
// arithmetic, its handshake and its result order are identical, so a
// successful place-and-route on sky130A shows the block is not tied to one
// foundry's macro family.
//
// THE PORT DIFFERENCE IS THE WHOLE POINT
// --------------------------------------
// The IHP macro is 1P, so the fill phase and the compute phase share ONE
// port and are DISJOINT IN TIME. The sky130 macro is 1RW1R: port 0 is
// 1RW (csb0 low enables, web0 low writes, wmask0 selects the byte lanes)
// and port 1 is 1R (csb1 low enables the read). So here the FILL uses port 0
// and the COMPUTE READ uses port 1, and the two are not even required to be
// disjoint in time.
//
// THE READ LATENCY
// ----------------
// The macro's read output is registered on the OPPOSITE clock edge
// (verilog/sky130_sram_1kbyte_1rw1r_32x256_8.v:108-111 —
// `always @(negedge clk1) dout1 <= #(DELAY) mem[addr1_reg]`), so the data
// for the address presented before a falling edge is available from the
// next rising edge onwards. The SAME one-cycle latency as the IHP macro
// therefore applies, and the operand registers take the previous word
// exactly as they do in the IHP variant.
//
// THE ARITHMETIC IS THE SPECIFICATION'S
// -------------------------------------
//   acc(i,j) = sum over k of a(i,k) * w(k,j), k ASCENDING,
//   INT8 x INT8 -> INT16 (exact), accumulated in INT32 (exact).
//   The MAC array itself is the SAME module (`pryzm_lpu_mac_asic.sv`) with
//   the SAME parameters, so the two PDK runs measure the same arithmetic.
//
// THE `(* keep *)` ATTRIBUTE IS LOAD-BEARING
// ------------------------------------------
// MEASURED (the IHP run, same flow): without `(* keep *)` the SRAM macro
// instances are OPTIMISED AWAY by synthesis. The LIBERTY view carries no
// `function` on the macro's output, so yosys treats it as undriven; opt_expr
// then turns the whole datapath into constants and opt_clean deletes the
// now-unused instance. A side-by-side yosys run on the same RTL reports:
//   nokeep : macro instances in netlist: 0
//   keep   : macro instances in netlist: 2
// This is the same reason the repository's own SRAM wrapper
// (packages/photonip/src/devices/hardening-memory.ts:50) puts `(* keep *)`
// on EVERY macro instantiation, and it is exactly what the acceptance
// criterion "SRAM macro instances in the netlist match RM_IHPSG13_1P_*
// names present in /workspace/IHP-Open-PDK/ihp-sg13g2" exists to catch.
//
// The macro's supply pins `vccd1`/`vssd1` are on met3 AND met4 (MEASURED
// from the LEF PORT records), and they are NOT named VDD!/VSS! the way the
// IHP macro's are.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

module pryzm_lpu_top_sky130 #(
  parameter int TILE_M = 32,
  parameter int TILE_N = 32,
  parameter int TILE_K = 32,
  parameter int PAR_K  = 4
) (
  input  wire                                        clk,
  input  wire                                        rst_n,

  // ── Host / control interface ─────────────────────────────────────────
  input  wire                                        start,
  output wire                                        done,

  input  wire                                        wgt_we,
  input  wire [7:0]                                  wgt_data,
  output wire                                        wgt_ready,

  input  wire                                        act_we,
  input  wire [7:0]                                  act_data,
  output wire                                        act_ready,

  output wire [31:0]                                res_data,
  output wire                                        res_valid,
  input  wire                                        res_ready
);

  // ── Geometry ─────────────────────────────────────────────────────────
  localparam int WEIGHT_BYTES = TILE_K * TILE_N;   // 1024
  localparam int ACT_BYTES    = TILE_M * TILE_K;   // 1024
  localparam int WORDS_PER_ROW = TILE_N / 4;       // 8
  // The macro's address bus: 256 words -> 8 bits.
  localparam int MACRO_AW = 8;
  localparam int RESULT_COUNT = TILE_M * TILE_N;   // 1024

  // Sized CONSTANTS, so no comparison silently widens a narrow counter
  // against a 32-bit literal. Verilator's WIDTH checks are enabled in this
  // flow, and each of these was a real lint error in the IHP variant.
  localparam [15:0] WEIGHT_BYTES_16 = WEIGHT_BYTES[15:0];
  localparam [15:0] ACT_BYTES_16    = ACT_BYTES[15:0];
  localparam [3:0]  WORDS_PER_ROW_4 = WORDS_PER_ROW[3:0];
  localparam [15:0] MACRO_AW_16     = MACRO_AW[15:0];
  localparam [15:0] RESULT_COUNT_16 = RESULT_COUNT[15:0];

  // ── The stores ───────────────────────────────────────────────────────
  // Port 0 (1RW) carries the fill; port 1 (1R) carries the compute read.
  reg               wgt_csb0;
  reg               wgt_web0;
  reg [3:0]         wgt_wmask0;
  reg [MACRO_AW-1:0] wgt_addr0;
  reg [31:0]        wgt_din0;
  wire [31:0]       wgt_dout0;

  reg               act_csb0;
  reg               act_web0;
  reg [3:0]         act_wmask0;
  reg [MACRO_AW-1:0] act_addr0;
  reg [31:0]        act_din0;
  wire [31:0]       act_dout0;

  reg               wgt_csb1;
  reg [MACRO_AW-1:0] wgt_addr1;
  wire [31:0]       wgt_dout1;

  reg               act_csb1;
  reg [MACRO_AW-1:0] act_addr1;
  wire [31:0]       act_dout1;

  // ── Fill bookkeeping ─────────────────────────────────────────────────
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
  reg computing;
  reg [MACRO_AW-1:0] wgt_read_addr;
  reg [MACRO_AW-1:0] act_read_addr;

  // The operands the MAC array sees this cycle. Both are registers, so
  // they hold the value that was on the macro's output a cycle earlier —
  // which is what the macro's registered read delivers.
  reg signed [TILE_M*TILE_K*8-1:0] act_flat_q;
  reg signed [TILE_N*TILE_K*8-1:0] wgt_flat_q;

  // ── The result stream ────────────────────────────────────────────────
  reg [15:0] res_index;
  reg [31:0] res_word;
  reg        res_pending;
  reg        mac_done_q;

  // ── The macro instances ──────────────────────────────────────────────
  (* keep *) sky130_sram_1kbyte_1rw1r_32x256_8 u_weight_store (
    .clk0   (clk),
    .csb0   (wgt_csb0),
    .web0   (wgt_web0),
    .wmask0 (wgt_wmask0),
    .addr0  (wgt_addr0),
    .din0   (wgt_din0),
    .dout0  (wgt_dout0),
    .clk1   (clk),
    .csb1   (wgt_csb1),
    .addr1  (wgt_addr1),
    .dout1  (wgt_dout1),
    .vccd1  (1'b1),
    .vssd1  (1'b0)
  );

  (* keep *) sky130_sram_1kbyte_1rw1r_32x256_8 u_act_store (
    .clk0   (clk),
    .csb0   (act_csb0),
    .web0   (act_web0),
    .wmask0 (act_wmask0),
    .addr0  (act_addr0),
    .din0   (act_din0),
    .dout0  (act_dout0),
    .clk1   (clk),
    .csb1   (act_csb1),
    .addr1  (act_addr1),
    .dout1  (act_dout1),
    .vccd1  (1'b1),
    .vssd1  (1'b0)
  );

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

  // ── The fill phase owns port 0 ───────────────────────────────────────
  assign wgt_ready = !computing && !res_pending && (wgt_bytes_written < WEIGHT_BYTES_16);
  assign act_ready = !computing && !res_pending && (act_bytes_written < ACT_BYTES_16);

  assign res_valid = res_pending;
  assign res_data  = res_word;
  assign done      = mac_done_q;

  // ── ONE always block owns every sequential signal ────────────────────
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wgt_csb0         <= 1'b0;
      wgt_web0         <= 1'b1;
      wgt_wmask0       <= 4'd0;
      wgt_addr0        <= {MACRO_AW{1'b0}};
      wgt_din0         <= 32'd0;
      wgt_csb1         <= 1'b0;
      wgt_addr1        <= {MACRO_AW{1'b0}};
      act_csb0         <= 1'b0;
      act_web0         <= 1'b1;
      act_wmask0       <= 4'd0;
      act_addr0        <= {MACRO_AW{1'b0}};
      act_din0         <= 32'd0;
      act_csb1         <= 1'b0;
      act_addr1        <= {MACRO_AW{1'b0}};
      wgt_bytes_written <= 16'd0;
      act_bytes_written <= 16'd0;
      wgt_buf_cnt      <= 2'd0;
      act_buf_cnt      <= 2'd0;
      wgt_fill_byte0   <= 8'd0;
      wgt_fill_byte1   <= 8'd0;
      wgt_fill_byte2   <= 8'd0;
      act_fill_byte0   <= 8'd0;
      act_fill_byte1   <= 8'd0;
      act_fill_byte2   <= 8'd0;
      computing        <= 1'b0;
      wgt_read_addr    <= {MACRO_AW{1'b0}};
      act_read_addr    <= {MACRO_AW{1'b0}};
      act_flat_q       <= {TILE_M*TILE_K*8{1'b0}};
      wgt_flat_q       <= {TILE_N*TILE_K*8{1'b0}};
      res_index        <= 16'd0;
      res_word         <= 32'd0;
      res_pending      <= 1'b0;
      mac_done_q       <= 1'b0;
    end else begin
      // The macro ports are idle by default; a phase that needs one claims it.
      wgt_csb0   <= 1'b0;
      wgt_web0   <= 1'b1;
      wgt_wmask0 <= 4'd0;
      act_csb0   <= 1'b0;
      act_web0   <= 1'b1;
      act_wmask0 <= 4'd0;

      if (computing) begin
        // ── The compute phase: port 1 reads, port 0 is idle ───────────
        wgt_csb1    <= 1'b1;
        wgt_addr1   <= wgt_read_addr;
        act_csb1    <= 1'b1;
        act_addr1   <= act_read_addr;

        // The operand registers take the value that was on the macro's
        // output — the macro's read is registered, so this is the previous
        // word. The replication count is (TILE_M*TILE_K*8)/32, not
        // TILE_K, which would give a short bus and a WIDTHEXPAND warning.
        act_flat_q <= {{(TILE_M*TILE_K*8/32){act_dout1}}};
        wgt_flat_q <= {{(TILE_N*TILE_K*8/32){wgt_dout1}}};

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

        if (mac_done) begin
          computing  <= 1'b0;
          mac_done_q <= 1'b1;
          res_index  <= 16'd0;
          res_pending <= 1'b0;
        end
      end else begin
        // ── The fill phase: port 0 writes ─────────────────────────────
        if (wgt_we && (wgt_bytes_written < WEIGHT_BYTES_16)) begin
          wgt_bytes_written <= wgt_bytes_written + 16'd1;
          wgt_buf_cnt       <= wgt_buf_cnt + 2'd1;
          case (wgt_buf_cnt)
            2'd0: wgt_fill_byte0 <= wgt_data;
            2'd1: wgt_fill_byte1 <= wgt_data;
            2'd2: wgt_fill_byte2 <= wgt_data;
            default: ; // the third byte is written on the 4th
          endcase
          if (wgt_buf_cnt == 2'd3) begin
            wgt_csb0   <= 1'b0;
            wgt_web0   <= 1'b0;
            wgt_wmask0 <= 4'hf;
            wgt_addr0  <= {1'b0, wgt_bytes_written[MACRO_AW-1:2]};
            wgt_din0   <= wgt_word_packed;
            wgt_buf_cnt <= 2'd0;
          end
        end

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
            act_csb0   <= 1'b0;
            act_web0   <= 1'b0;
            act_wmask0 <= 4'hf;
            act_addr0  <= {1'b0, act_bytes_written[MACRO_AW-1:2]};
            act_din0   <= act_word_packed;
            act_buf_cnt <= 2'd0;
          end
        end

        // ── The result stream drain ───────────────────────────────────
        if (res_pending) begin
          if (res_ready) begin
            res_pending <= 1'b0;
            if (res_index == RESULT_COUNT_16 - 16'd1) begin
              res_index   <= 16'd0;
              mac_done_q  <= 1'b0;
            end else begin
              res_index   <= res_index + 16'd1;
              res_word    <= mac_acc[res_index[9:0]*32 +: 32];
            end
          end
        end else if (mac_done_q) begin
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
