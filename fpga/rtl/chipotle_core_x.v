// SPDX-License-Identifier: Apache-2.0
// ===========================================================================
// chipotle_core_x -- the Chipotle INT8 inference core.
//
// A weight-stationary systolic MAC array, in the style of the array OpenAI
// put in Jalapeño (MXFP/INT8 weights held resident in the PEs while the
// activations stream through).
//
// ── Architecture ────────────────────────────────────────────────────────────
//
// The array is DEPTH rows by LANES columns of processing elements.
//
//     PE(r, l) holds the weight  w[r][l]
//     row r of the activation file holds  a[r]
//
// and it computes, for one tile of the weight matrix,
//
//     acc[l] += sum_r  a[r] * w[r][l]        for l = 0 .. LANES-1
//
// The reduction is systolic: the activation travels RIGHT along its row,
// one column per cycle, and the partial sum travels DOWN each column, one
// row per cycle.  A wavefront therefore crosses the array diagonally.
//
// ── The timing, worked out ─────────────────────────────────────────────────
//
// Let the wave start at cycle 0.
//
//   * The activation a[r] enters column 0 of row r during cycle r.  It is
//     registered, so it occupies PE(r, 0) during cycle r+1 and PE(r, l)
//     during cycle r+1+l.
//
//   * prod[r][l] = a[r] * w[r][l] is therefore non-zero exactly during
//     cycle r+1+l.
//
//   * The partial sum at PE(r, l) is ps[r][l] <= ps[r-1][l] + prod[r][l],
//     with ps[-1][l] == 0.  Row 0 OVERWRITES (it has nothing to add to);
//     every other row accumulates.  So the contribution of row r' reaches
//     the bottom row at cycle r'+l+2, and
//
//         ps[DEPTH-1][l] holds the COMPLETE sum during cycle DEPTH+l+1.
//
//   * So each lane is complete at a different cycle, and the capture for
//     lane l fires on the edge that ends cycle DEPTH+l+1.  The last lane
//     (LANES-1) completes at cycle DEPTH+LANES, which is the last cycle of
//     the wave.
//
// The chain is cleared when the wave starts, because the partial sums are
// shifted down as they travel and would otherwise carry stale data from
// the previous wave.
//
// ── Why INT8 x INT8 -> INT32 ───────────────────────────────────────────────
//
// The accumulator is exact.  One term is at most 127*127 = 16129, so a
// DEPTH-term tile is at most 129032 and fits in 18 bits; INT32 leaves room
// for an entire layer.  Because the accumulator is exact, the hardware
// result is compared BIT-EXACTLY against the reference implementation's
// INT32 accumulator -- there is no tolerance to argue about.  The floating
// point error appears only when the host rescales the integer, and that is
// measured separately.
//
// ── Critical path ──────────────────────────────────────────────────────────
//
// One 8x8 multiply (register to register) followed by ONE 32-bit add.  The
// rows are independent and every row's adder is registered, so the array is
// not a long combinational chain -- which is the whole point of a systolic
// layout.
//
// ── Register map (4-bit address, 32-bit data) ──────────────────────────────
//
//   0x0  ID        RO   0x43485054 ("CHPT")
//   0x1  VERSION   RO   0x00010000
//   0x2  CTRL      RW   bit0 START, bit1 ZERO_ACC, bit2 CLR_VALID
//   0x3  STATUS    RO   bit0 VALID, bit1 BUSY, bits[31:16] done counter
//   0x4  CFG       RO   bits[7:0] LANES, [15:8] DEPTH, [23:16] wave cycles
//   0x5  WADDR     RW   weight write pointer; auto-advances by 4 on WDATA
//   0x6  WDATA     RW   4 weight bytes (w[ptr+0..3]); auto-advances ptr
//   0x7  AADDR     RW   activation write pointer; auto-advances by 4
//   0x8  ADATA     RW   4 activation bytes (a[ptr+0..3])
//   0x9  OADDR     RW   accumulator read index
//   0xA  ODATA     RO   acc[OADDR]
//   0xB  AMIN      RO   min(acc[.])
//   0xC  AMAX      RO   max(acc[.])
//   0xD  WCHK      RO   checksum over the weight file
//   0xE  reserved  RO
//   0xF  reserved  RO
// ===========================================================================

`default_nettype none

module chipotle_core_x #(
    parameter integer LANES   = 8,
    parameter integer DEPTH   = 8,
    parameter [31:0]  CORE_ID = 32'h4348_5054,
    parameter [31:0]  VERSION = 32'h0001_0000
) (
    input  wire        clk,
    input  wire        rst_n,

    // Register write port.  One write per cycle, applied on the clock edge.
    input  wire        wr_en,
    input  wire [3:0]  wr_addr,
    input  wire [31:0] wr_data,

    // The write acknowledge.  The scan path holds its request up until the
    // core takes it, so the core has to say when it has.
    output wire        wr_ack,

    // Register read port.
    input  wire [3:0]  rd_addr,
    output wire [31:0] rdata,

    // Status pins (for the board LEDs).
    output wire        status_valid,
    output wire        status_busy
);

  localparam integer NWEIGHTS = LANES * DEPTH;
  localparam integer CYC_W    = 5;
  // The last cycle of a wave: DEPTH+LANES.
  localparam [CYC_W-1:0] CYC_LAST = DEPTH[4:0] + LANES[4:0];

  // The write acknowledge, and the "take" strobe.
  //
  // The scan path's write request is a LEVEL held up until it is taken, so
  // the acknowledge has to be released the cycle AFTER the request drops.
  // That turns the request into a clean one-cycle pulse, so the write is
  // applied exactly once -- otherwise it would be applied again on every
  // clock until the acknowledge got back to the scan side.
  reg wr_ack_r;
  wire wr_take = wr_en && !wr_ack_r;
  assign wr_ack = wr_ack_r;

  // ── the weight file ─────────────────────────────────────────────────────
  //
  // w[r*LANES + l] is the weight in PE(r, l): the weight for reduction
  // element r and output channel l.  The host writes the tile
  // reduction-major, so four consecutive bytes are one row of the tile.
  reg signed [7:0] w_reg [0:NWEIGHTS-1];

  // ── the activation file ─────────────────────────────────────────────────
  //
  // a[r] is the activation for reduction element r of the tile.
  reg signed [7:0] a_val [0:DEPTH-1];

  // ── the systolic state ──────────────────────────────────────────────────
  //
  // a_shift[r][l]: the activation travelling right along row r.
  // ps_reg[r][l]:  the partial sum travelling down column l.
  // acc[l]:       the running lane accumulator.
  reg signed [7:0]  a_shift [0:DEPTH-1][0:LANES-1];
  reg signed [31:0] ps_reg  [0:DEPTH-1][0:LANES-1];
  reg signed [31:0] acc     [0:LANES-1];

  // Write pointers.
  reg [7:0] w_ptr;
  reg [3:0] a_ptr;
  reg [7:0] o_addr;

  // Readback of the last written words, so the host can verify a transfer.
  reg [31:0] w_last;
  reg [31:0] a_last;

  // Control and status.
  reg        busy;
  reg        valid;
  reg [15:0] done_count;
  reg [31:0] ctrl_reg;
  reg [CYC_W-1:0] cyc;

  // The start pulse, in the core's clock domain.  It clears the partial
  // sums and the valid flag.
  reg start_pulse;

  // ── the products ────────────────────────────────────────────────────────
  //
  // prod[r][l] is the contribution of row r on lane l.  It is non-zero only
  // during the cycle when the activation reaches PE(r, l), which is what
  // makes the wavefront travel diagonally instead of everything
  // accumulating at once.
  wire signed [15:0] prod [0:DEPTH-1][0:LANES-1];

  genvar gr, gc;
  generate
    for (gr = 0; gr < DEPTH; gr = gr + 1) begin : g_prod
      for (gc = 0; gc < LANES; gc = gc + 1) begin : g_prod_col
        assign prod[gr][gc] = $signed(a_shift[gr][gc]) * $signed(w_reg[gr*LANES + gc]);
      end
    end
  endgenerate

  // ── the activation wavefront ────────────────────────────────────────────
  //
  // Column 0 takes a[r] during cycle r; every other column takes the value
  // from the column to its left.  So a[r] occupies PE(r, l) during cycle
  // r+1+l.
  generate
    for (gr = 0; gr < DEPTH; gr = gr + 1) begin : g_a
      for (gc = 0; gc < LANES; gc = gc + 1) begin : g_a_col
        if (gc == 0) begin : g_a_head
          always @(posedge clk or negedge rst_n) begin
            if (!rst_n) a_shift[gr][gc] <= 8'sd0;
            else if (busy && (cyc == gr[CYC_W-1:0])) a_shift[gr][gc] <= a_val[gr];
            else if (!busy) a_shift[gr][gc] <= 8'sd0;
          end
        end else begin : g_a_body
          always @(posedge clk or negedge rst_n) begin
            if (!rst_n) a_shift[gr][gc] <= 8'sd0;
            else if (busy) a_shift[gr][gc] <= a_shift[gr][gc-1];
            else a_shift[gr][gc] <= 8'sd0;
          end
        end
      end
    end
  endgenerate

  // ── the partial sum chain ───────────────────────────────────────────────
  //
  // Row 0 overwrites (there is nothing above it to add); the rows below
  // accumulate.  The chain is cleared when a wave starts, because the sums
  // are shifted down as they travel and would otherwise carry stale data
  // from the previous wave.
  generate
    for (gr = 0; gr < DEPTH; gr = gr + 1) begin : g_ps
      for (gc = 0; gc < LANES; gc = gc + 1) begin : g_ps_col
        wire signed [31:0] prod_ext = {{16{prod[gr][gc][15]}}, prod[gr][gc]};
        if (gr == 0) begin : g_ps_head
          always @(posedge clk or negedge rst_n) begin
            if (!rst_n) ps_reg[gr][gc] <= 32'sd0;
            else if (start_pulse) ps_reg[gr][gc] <= 32'sd0;
            else if (busy) ps_reg[gr][gc] <= prod_ext;
          end
        end else begin : g_ps_body
          always @(posedge clk or negedge rst_n) begin
            if (!rst_n) ps_reg[gr][gc] <= 32'sd0;
            else if (start_pulse) ps_reg[gr][gc] <= 32'sd0;
            else if (busy) ps_reg[gr][gc] <= ps_reg[gr-1][gc] + prod_ext;
          end
        end
      end
    end
  endgenerate

  // ── the lane accumulators ───────────────────────────────────────────────
  //
  // Lane l captures its tile sum on the edge that ends cycle DEPTH+l+1,
  // which is exactly when ps_reg[DEPTH-1][l] holds the complete sum.
  generate
    for (gc = 0; gc < LANES; gc = gc + 1) begin : g_acc
      localparam [CYC_W-1:0] CAP_CYC = DEPTH[CYC_W-1:0] + gc[CYC_W-1:0] + {{(CYC_W-1){1'b0}}, 1'b1};
      always @(posedge clk or negedge rst_n) begin
        if (!rst_n) acc[gc] <= 32'sd0;
        else if (wr_take && wr_addr == 4'h2 && wr_data[1]) acc[gc] <= 32'sd0;
        else if (busy && cyc == CAP_CYC) acc[gc] <= acc[gc] + ps_reg[DEPTH-1][gc];
      end
    end
  endgenerate

  // ── the write acknowledge ──────────────────────────────────────────────
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) wr_ack_r <= 1'b0;
    else if (wr_en && !wr_ack_r) wr_ack_r <= 1'b1;
    else if (!wr_en) wr_ack_r <= 1'b0;
  end

  // ── the write path ─────────────────────────────────────────────────────
  //
  // The registers are written on the clock edge, so a write takes effect
  // one cycle after the request is presented.

  // ── the weight file write path ──────────────────────────────────────────
  //
  // Four weights per write, because the scan frame carries 32 bits of data
  // and an INT8 weight is a byte.  The pointer advances by four and wraps
  // at the end of the file, so a tile is written as DEPTH*LANES/4
  // back-to-back WDATA writes with no address in between.
  integer wi;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      w_ptr  <= 8'd0;
      w_last <= 32'd0;
    end else if (wr_take) begin
      case (wr_addr)
        4'h5: w_ptr <= wr_data[7:0];
        4'h6: begin
          w_last <= wr_data;
          for (wi = 0; wi < 4; wi = wi + 1) begin
            if ((w_ptr + wi[7:0]) < NWEIGHTS)
              w_reg[w_ptr + wi[7:0]] <= wr_data[8*wi +: 8];
          end
          w_ptr <= ((w_ptr + 8'd4) >= NWEIGHTS) ? 8'd0 : (w_ptr + 8'd4);
        end
        default: ;
      endcase
    end
  end

  // ── the activation write path ───────────────────────────────────────────
  integer ai;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      a_ptr  <= 4'd0;
      a_last <= 32'd0;
    end else if (wr_take) begin
      case (wr_addr)
        4'h7: a_ptr <= wr_data[3:0];
        4'h8: begin
          a_last <= wr_data;
          for (ai = 0; ai < 4; ai = ai + 1) begin
            if ((a_ptr + ai[3:0]) < DEPTH)
              a_val[a_ptr + ai[3:0]] <= wr_data[8*ai +: 8];
          end
          a_ptr <= ((a_ptr + 4'd4) >= DEPTH) ? 4'd0 : (a_ptr + 4'd4);
        end
        default: ;
      endcase
    end
  end

  // ── control ─────────────────────────────────────────────────────────────
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy       <= 1'b0;
      done_count <= 16'd0;
      ctrl_reg   <= 32'd0;
      cyc        <= {CYC_W{1'b0}};
      o_addr     <= 8'd0;
      start_pulse<= 1'b0;
    end else begin
      start_pulse <= 1'b0;

      if (wr_take) begin
        case (wr_addr)
          4'h2: begin
            ctrl_reg <= wr_data;
            if (wr_data[0]) begin             // START
              busy        <= 1'b1;
              cyc         <= {CYC_W{1'b0}};
              start_pulse <= 1'b1;
            end
          end
          4'h9: o_addr <= wr_data[7:0];
          default: ;
        endcase
      end

      // The wave runs from cycle 0 to cycle DEPTH+LANES.
      if (busy) begin
        if (cyc == CYC_LAST) begin
          busy <= 1'b0;
          done_count <= done_count + 16'd1;
        end else begin
          cyc <= cyc + {{(CYC_W-1){1'b0}}, 1'b1};
        end
      end
    end
  end

  // ── valid ───────────────────────────────────────────────────────────────
  //
  // VALID is a LEVEL, not a pulse: the host reads it over JTAG, which is
  // far slower than the wave.  It is set on the last cycle of the wave and
  // cleared when the next wave starts or when the host asks.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) valid <= 1'b0;
    else if (start_pulse) valid <= 1'b0;
    else if (wr_take && wr_addr == 4'h2 && wr_data[2]) valid <= 1'b0;
    else if (busy && cyc == CYC_LAST) valid <= 1'b1;
  end

  // ── the read path ───────────────────────────────────────────────────────

  // min and max over the accumulators, so the host can check the shape of
  // the result without reading every lane.
  reg signed [31:0] acc_min;
  reg signed [31:0] acc_max;
  integer ci;
  always @(*) begin
    acc_min = acc[0];
    acc_max = acc[0];
    for (ci = 1; ci < LANES; ci = ci + 1) begin
      if (acc[ci] < acc_min) acc_min = acc[ci];
      if (acc[ci] > acc_max) acc_max = acc[ci];
    end
  end

  // A checksum over the weight file, so the host can prove the tile landed
  // in the PEs before it starts the wave.
  reg [31:0] w_chk;
  integer cj;
  always @(*) begin
    w_chk = 32'd0;
    for (cj = 0; cj < NWEIGHTS; cj = cj + 1)
      w_chk = w_chk ^ {24'd0, w_reg[cj]};
  end

  wire [7:0] o_idx = (o_addr < LANES) ? o_addr[7:0] : 8'd0;

  reg [31:0] rdata_r;
  always @(*) begin
    case (rd_addr)
      4'h0: rdata_r = CORE_ID;
      4'h1: rdata_r = VERSION;
      4'h2: rdata_r = ctrl_reg;
      4'h3: rdata_r = {done_count, 14'd0, busy, valid};
      4'h4: rdata_r = {8'd0, CYC_LAST, DEPTH[7:0], LANES[7:0]};
      4'h5: rdata_r = {24'd0, w_ptr};
      4'h6: rdata_r = w_last;
      4'h7: rdata_r = {28'd0, a_ptr};
      4'h8: rdata_r = a_last;
      4'h9: rdata_r = {24'd0, o_addr};
      4'hA: rdata_r = acc[o_idx];
      4'hB: rdata_r = acc_min;
      4'hC: rdata_r = acc_max;
      4'hD: rdata_r = w_chk;
      default: rdata_r = 32'd0;
    endcase
  end

  assign rdata        = rdata_r;
  assign status_valid = valid;
  assign status_busy  = busy;

endmodule

`default_nettype wire
