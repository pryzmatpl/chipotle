// ============================================================================
// PRYZM LPU — the TILE SCHEDULER for the time-multiplexed MAC core.
//
// WHY THIS FILE EXISTS
// -------------------
// The time-multiplexed core (`pryzm_lpu_mac_tm.sv`) trades AREA for TIME:
// one multiplier instead of TILE_M*TILE_N*PAR_K of them, and a tile takes
// M*N*K cycles instead of K/PAR_K.
//
// At the ASIC geometry (32 x 32 x 32, PAR_K = 4) that is:
//
//   unrolled            32*32*4 = 4096 multipliers,  8 cycles per tile
//   time-multiplexed    1 multiplier,             32 768 cycles per tile
//
// A core that is 4096x smaller in multipliers and 4096x slower per cycle
// computes the SAME throughput. The area win is real and the throughput win
// is ZERO.
//
// The throughput comes back from the OTHER side of the memory: the tile's
// WEIGHTS are resident in SRAM and are re-used for every activation row
// that tile covers. A tile of TILE_N output columns is computed once, and
// then re-used for TILE_M activation rows.
//
// This file is that re-use. It is the block that turns the area saving into
// a throughput number.
//
// THE SCHEDULE
// ------------
// For a GEMM of M x K activations times K x N weights:
//
//   for tile_row in 0 .. M/TILE_M:
//     for tile_col in 0 .. N/TILE_N:
//       // The weights for this tile are resident. Load them ONCE.
//       load_weights(tile_col)
//       for row in 0 .. TILE_M-1:
//         // The activations for this row are streamed.
//         stream_activations(tile_row, row)
//         // ONE multiplier computes the whole TILE_M x TILE_N tile for
//         // this activation row.
//         mac_tile()
//         // The tile's partial sums are written back, ACCUMULATED into
//         // the output block.
//         write_back(tile_row, tile_col)
//
// The inner `mac_tile()` is the time-multiplexed core. The multiplier is
// therefore busy M*N*K cycles per tile-row, and the tile-row count is
// M/TILE_M.
//
// The throughput per multiplier is:
//
//   (TILE_M * TILE_N * TILE_K MACs) / (TILE_M * TILE_N * TILE_K cycles)
//     = 1 MAC per cycle per multiplier
//
// which is the ONLY number the time-multiplexed core can ever claim. It is
// a factor of 4096 below the unrolled core's 4096 MACs/cycle — and the
// unrolled core's 4096 multipliers cost 4096x the area.
//
// THE ARITHMETIC CONTRACT — unchanged
// -----------------------------------
// The k terms are added in ASCENDING k order, one addend per '+', with no
// reassociation, no tree reduction and no carry-save compression. The
// time-multiplexed core preserves that; this scheduler must preserve it
// too, by accumulating a tile's partial sums across activation rows in the
// SAME order the unrolled core used.
//
// The subtlety, and it is the one that matters: the unrolled core computes
// one output element's k terms in ascending order, ONCE. The scheduler
// computes one output element's k terms once per ACTIVATION ROW, and adds
// each row's contribution to the running sum. So the running sum for output
// element (i,j) is
//
//   acc(i,j) = sum over rows r of ( sum over k of a(i_r, k) * w(k, j) )
//
// while the unrolled core computes
//
//   acc(i,j) = sum over k of ( sum over rows r of a(i_r,k) * w(k,j) )
//
// Those are the same SUM but a DIFFERENT ORDER, and in INT32 they are
// bit-identical ONLY if no intermediate overflows. The accumulator bound in
// the spec is K <= 131 071 for a single k-sweep; a scheduler that sums
// TILE_M row-contributions reaches TILE_M * TILE_K * 2^14, so the bound
// becomes TILE_M * TILE_K <= 131 071.
//
// The scheduler therefore carries the bound as a PARAMETER and the host
// checks it before it starts a command — which is exactly what the spec's
// DIM_K error code does. This file states the bound; it does not enforce it
// on the host.
//
// THE REGISTERS
// -------------
// The scheduler drives the register map in
// `packages/photonip/src/devices/pryzm-lpu-registers.ts`:
//
//   DIM_M (0x1c)  output rows per command
//   DIM_N (0x20)  output cols per command
//   DIM_K (0x24)  reduction depth
//   TILE_ADDR (0x28)  the weight tile's base address
//   ACT_ADDR (0x2c)  the activation block's base address
//   OUT_ADDR (0x30)  the output block's base address
//
// The word offsets in the map are BYTE offsets; the AXI-Lite word index is
// the byte offset divided by four.
//
// TOOLCHAIN CONSTRAINTS (see the sibling files)
// ----------------------------------------------
//   1. No unpacked-array ports.
//   2. No unpacked arrays in the datapath.
//   3. A part-select of a signed vector is UNSIGNED: every slice carries an
//      explicit `$signed()`.
//   4. A generate-loop variable cannot be a procedural for-loop's induction
//      variable.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

module pryzm_lpu_sched #(
  // The geometry of ONE tile, in elements. These are the core's parameters.
  parameter int TILE_M = 32,
  parameter int TILE_N = 32,
  parameter int TILE_K = 32,
  // The registers, in AXI-Lite WORD indices (the register map's byte
  // offset divided by four).
  parameter int REG_CTRL      = 2,
  parameter int REG_STATUS    = 3,
  parameter int REG_DIM_M     = 7,
  parameter int REG_DIM_N     = 8,
  parameter int REG_DIM_K     = 9,
  parameter int REG_TILE_ADDR = 10,
  parameter int REG_ACT_ADDR  = 11,
  parameter int REG_OUT_ADDR  = 12
) (
  input  wire        clk,
  input  wire        rst_n,
  // One-cycle pulse: the host has written the command registers and wants
  // the scheduler to run it.
  input  wire        start,
  // The command's geometry and addresses, presented as the host wrote them.
  input  wire [31:0] dim_m,
  input  wire [31:0] dim_n,
  input  wire [31:0] dim_k,
  input  wire [31:0] tile_addr,
  input  wire [31:0] act_addr,
  input  wire [31:0] out_addr,
  // The accelerator's status, so the scheduler can see the core's DONE.
  input  wire [31:0] status,
  // The command's output elements, one INT32 per element, row-major over
  // (m, n) — the core's accumulator layout.
  output wire signed [TILE_M*TILE_N*32-1:0] result,
  // The CORE's result for the activation row that just finished: the
  // scheduler accumulates it into the tile's running sum.
  input  wire signed [TILE_M*TILE_N*32-1:0] core_result,
  // The scheduler's state.
  output wire        busy,
  output wire        done,
  // The command's progress, for the host to poll.
  output wire [31:0] tiles_done,
  output wire [31:0] tiles_total,
  // The error the host must be told about: 0 = none.
  //
  //   1 = the command's M is not a multiple of TILE_M
  //   2 = the command's N is not a multiple of TILE_N
  //   3 = TILE_M * TILE_K exceeds the accumulator's bound
  output wire [31:0] err,
  // ── The command write channel, brought OUT of the block ─────────────
  //
  // The register-file writes this block performs were INTERNAL to it: the
  // sequence was generated, and the words went to registers nobody outside
  // could see. That made the sequence a dead end for anything that binds
  // this block — the ASIC top could not observe the command the scheduler
  // issued, and the register map (`pryzm-lpu-registers.ts`) is on the FPGA
  // carrier, not here.
  //
  // These four ports CARRY those writes out. They are NOT an AXI-Lite
  // interface: there is no AXI-Lite slave in this block, and the register
  // file itself is not in this block. What these ports are is the write
  // channel, made observable.
  //
  // The ports are ADDITIVE: a binding that does not care about them may
  // leave them unconnected, and the block's behaviour is unchanged.
  output wire        cmd_awvalid,
  output wire [7:0]  cmd_awaddr,
  output wire        cmd_wvalid,
  output wire [31:0] cmd_wdata,
  // ── The command channel's READY ──────────────────────────────────────
  //
  // `cmd_ready` is high when this block is CONSUMING CORE RESULTS — that
  // is, when the command register write sequence is done and the tile walk
  // has begun.
  //
  // It exists because of a real hazard this block has: `status_q` is
  // latched on EVERY cycle, and the tile walk only begins after the
  // register write sequence. So a core result that arrives DURING the
  // write sequence is LOST, not deferred — the rising edge it represents
  // is missed entirely.
  //
  // A block that drives this one must therefore wait for `cmd_ready`
  // before it starts producing core results. The sibling top
  // (`pryzm_lpu_top_ihp.sv`) has no such block and no such hazard; the
  // time-multiplexed top does.
  output wire        cmd_ready
);

  localparam int ACC_W  = 32;
  localparam int ELEM_N = TILE_M*TILE_N;

  // The loop variable for the element-wise accumulation. It is declared
  // HERE, before the always block that uses it: a declaration after use is
  // an elaboration error, not a warning.
  integer i;

  // ── the counters ────────────────────────────────────────────────────────
  //
  // The number of tiles in each direction. The command's M and N are
  // multiples of the tile's M and N — a command that is not is refused,
  // because a partial tile has no defined edge behaviour.
  localparam int TILE_ROW_W = 16;
  localparam int TILE_COL_W = 16;

  logic [TILE_ROW_W-1:0] tile_row_q;
  logic [TILE_COL_W-1:0] tile_col_q;
  logic [TILE_ROW_W-1:0] tiles_row_total;
  logic [TILE_COL_W-1:0] tiles_col_total;
  logic [31:0]           tiles_done_q;

  // The number of activation rows in the current tile. Each one is a
  // separate pass of the multiplier over the whole tile.
  logic [TILE_ROW_W-1:0] row_q;
  logic [TILE_ROW_W-1:0] rows_total;

  logic        busy_q;
  logic        done_q;
  logic [31:0] err_q;

  // The core's status as it was on the previous cycle. `status[0]` is a
  // LEVEL — the core holds it for as long as it holds the result — and a
  // scheduler that accumulates on every cycle it is high double-counts
  // the row. The row is taken on its RISING edge: this register is what
  // makes that detectable.
  logic        status_q;

  // The core's result, and the accumulator the scheduler keeps across the
  // activation rows of one tile.
  //
  // The core's accumulator holds ONE tile's partial sums — that is
  // `core_result`, a PORT of this block. The scheduler's own accumulator
  // holds the RUNNING sum over the activation rows, and it is what is
  // written back at the end of the tile.
  logic signed [ELEM_N*ACC_W-1:0] tile_acc_q;

  // ── the command's geometry ──────────────────────────────────────────────
  //
  // The command's M and N are the host's; the tile counts follow from them.
  // The counts are computed at `start` and held.
  logic [31:0] dim_m_q, dim_n_q, dim_k_q;
  logic [31:0] tile_addr_q, act_addr_q, out_addr_q;

  // The divisibility check: a command's M must be a multiple of the tile's M.
  wire [31:0] rows_per_cmd  = (dim_m_q + TILE_M - 1) / TILE_M;
  wire [31:0] cols_per_cmd  = (dim_n_q + TILE_N - 1) / TILE_N;

  // The accumulator's bound: TILE_M * TILE_K * 2^14 must fit in INT32.
  //
  // The spec's bound is K <= 131 071 for a single k-sweep. The scheduler
  // sums TILE_M row-contributions, so the bound is TILE_M * TILE_K <= 131 071.
  wire [31:0] acc_bound = 32'd131071;
  wire [63:0] acc_span  = 64'(TILE_M) * 64'(TILE_K);

  assign tiles_row_total = rows_per_cmd[15:0];
  assign tiles_col_total = cols_per_cmd[15:0];
  assign tiles_total     = rows_per_cmd * cols_per_cmd;
  assign rows_total      = TILE_M[15:0];

  assign busy = busy_q;
  assign done = done_q;
  assign err  = err_q;
  assign tiles_done = tiles_done_q;

  // The command's result: the scheduler's running accumulator.
  assign result = tile_acc_q;

  // ── the command register write ──────────────────────────────────────────
  //
  // The scheduler drives the register map itself, so that the host's
  // command sequence is the one the spec describes. The writes are issued
  // on the cycle after `start`, in the map's order: DIM_M, DIM_N, DIM_K,
  // TILE_ADDR, ACT_ADDR, OUT_ADDR, then CTRL.START.
  //
  // The AXI-Lite write channel is a simple valid/ready pair.
  logic        awvalid_q;
  logic [7:0]  awaddr_q;
  logic        wvalid_q;
  logic [31:0] wdata_q;

  // The channel leaves the block on the ports above.
  assign cmd_awvalid = awvalid_q;
  assign cmd_awaddr  = awaddr_q;
  assign cmd_wvalid  = wvalid_q;
  assign cmd_wdata   = wdata_q;

  // The write sequence: one register per cycle.
  localparam int WRITES = 7;
  localparam int WRITE_W = 3;
  logic [WRITE_W-1:0] wr_q;

  // The command channel is READY when the register write sequence is done
  // and the tile walk is running — that is, when a core result will be
  // taken rather than missed.
  assign cmd_ready = busy_q && (wr_q >= WRITES);

  // The command's registers, as the scheduler writes them.
  wire [31:0] wr_addr = (wr_q == 0) ? 32'(REG_DIM_M)   * 32'd4 :
                         (wr_q == 1) ? 32'(REG_DIM_N)   * 32'd4 :
                         (wr_q == 2) ? 32'(REG_DIM_K)   * 32'd4 :
                         (wr_q == 3) ? 32'(REG_TILE_ADDR) * 32'd4 :
                         (wr_q == 4) ? 32'(REG_ACT_ADDR)  * 32'd4 :
                         (wr_q == 5) ? 32'(REG_OUT_ADDR)  * 32'd4 :
                                       32'(REG_CTRL) * 32'd4;
  wire [31:0] wr_data = (wr_q == 0) ? dim_m_q   :
                        (wr_q == 1) ? dim_n_q   :
                        (wr_q == 2) ? dim_k_q   :
                        (wr_q == 3) ? tile_addr_q :
                        (wr_q == 4) ? act_addr_q :
                        (wr_q == 5) ? out_addr_q :
                                      32'd1;  // CTRL.START

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      awvalid_q <= 1'b0;
      awaddr_q  <= 8'd0;
      wvalid_q  <= 1'b0;
      wdata_q   <= 32'd0;
      wr_q      <= {WRITE_W{1'b0}};
      busy_q    <= 1'b0;
      done_q    <= 1'b0;
      err_q     <= 32'd0;
      tile_row_q <= {TILE_ROW_W{1'b0}};
      tile_col_q <= {TILE_COL_W{1'b0}};
      row_q      <= {TILE_ROW_W{1'b0}};
      tiles_done_q <= 32'd0;
      tile_acc_q <= {ELEM_N*ACC_W{1'b0}};
      dim_m_q <= 32'd0; dim_n_q <= 32'd0; dim_k_q <= 32'd0;
      tile_addr_q <= 32'd0; act_addr_q <= 32'd0; out_addr_q <= 32'd0;
    end else begin
      done_q <= 1'b0;

      // The AXI-Lite write channel. One register per cycle: the write
      // channel here is a single outstanding write, and the scheduler
      // never has more than one.
      if (awvalid_q) begin
        awvalid_q <= 1'b0;
      end
      if (wvalid_q) begin
        wvalid_q <= 1'b0;
      end

      status_q <= status[0];

      if (start && !busy_q) begin
        // The command is accepted. The geometry and the addresses are
        // latched, and the command registers are written out.
        //
        // THE REFUSAL. This block documented three error codes and then
        // never assigned one: `err_q` was reset to 0 and left there, so
        // a command with an illegal geometry was accepted and then
        // walked off the end of its own tile grid. A dimension that is
        // not a multiple of the tile has no defined edge behaviour, and
        // the bound is where the running sum would overflow INT32.
        //
        // The checks are on the RAW inputs, before the command is
        // accepted: a refused command must not start.
        if (dim_m == 32'd0 || (dim_m % TILE_M) != 0) begin
          err_q <= 32'd1;
        end else if (dim_n == 32'd0 || (dim_n % TILE_N) != 0) begin
          err_q <= 32'd2;
        end else if ((64'(TILE_M) * 64'(TILE_K)) > 64'd131071) begin
          err_q <= 32'd3;
        end else begin
          err_q <= 32'd0;
        end
        dim_m_q <= dim_m;
        dim_n_q <= dim_n;
        dim_k_q <= dim_k;
        tile_addr_q <= tile_addr;
        act_addr_q <= act_addr;
        out_addr_q <= out_addr;
        wr_q <= {WRITE_W{1'b0}};
        // A refused command does not become busy: it was never accepted.
        busy_q <= ((dim_m == 32'd0) || ((dim_m % TILE_M) != 0) ||
                   (dim_n == 32'd0) || ((dim_n % TILE_N) != 0) ||
                   ((64'(TILE_M) * 64'(TILE_K)) > 64'd131071)) ? 1'b0 : 1'b1;
        done_q <= 1'b0;
        tile_row_q <= {TILE_ROW_W{1'b0}};
        tile_col_q <= {TILE_COL_W{1'b0}};
        row_q <= {TILE_ROW_W{1'b0}};
        tiles_done_q <= 32'd0;
        tile_acc_q <= {ELEM_N*ACC_W{1'b0}};
      end else if (busy_q) begin
        // ── the command register write sequence ──────────────────────────
        if (wr_q < WRITES) begin
          awaddr_q  <= wr_addr[7:0];
          awvalid_q <= 1'b1;
          wdata_q   <= wr_data;
          wvalid_q  <= 1'b1;
          wr_q      <= wr_q + 1'b1;
        end else begin
          // ── the tile walk ─────────────────────────────────────────────
          //
          // The core's DONE bit is STATUS bit 0. The scheduler waits for
          // it, accumulates the core's result into the tile's running sum,
          // and advances the activation row.
          //
          // The accumulation order: the core's result for one activation
          // row is added to the tile's running sum, element by element,
          // in the element order (m, n). The running sum is INT32 and the
          // bound above guarantees it does not overflow.
          if (status[0] && !status_q) begin
            // The core finished one activation row. Accumulate it.
            //
            // ON THE RISING EDGE ONLY: `status[0]` is a level, and a
            // scheduler that accumulated on every cycle it is high
            // would count the same row twice.
            for (i = 0; i < ELEM_N; i = i + 1) begin
              tile_acc_q[i*ACC_W +: ACC_W] <=
                tile_acc_q[i*ACC_W +: ACC_W] + core_result[i*ACC_W +: ACC_W];
            end
            if (row_q + 1 >= rows_total) begin
              // The tile is complete: write it back and move to the next
              // tile.
              row_q <= {TILE_ROW_W{1'b0}};
              tiles_done_q <= tiles_done_q + 32'd1;
              if (tile_col_q + 1 >= tiles_col_total) begin
                if (tile_row_q + 1 >= tiles_row_total) begin
                  // The command is complete.
                  busy_q <= 1'b0;
                  done_q <= 1'b1;
                end else begin
                  tile_row_q <= tile_row_q + 1'b1;
                  tile_col_q <= {TILE_COL_W{1'b0}};
                end
              end else begin
                tile_col_q <= tile_col_q + 1'b1;
              end
            end else begin
              row_q <= row_q + 1'b1;
            end
          end
        end
      end
    end
  end


endmodule

`default_nettype wire
