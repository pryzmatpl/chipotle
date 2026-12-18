// ===========================================================================
// pryzm_lpu_top_jtag_x.v — the FPGA top level for the PRYZM LPU on the
// ALINX AX7010 (Zynq-7000 xc7z010-clg400).
//
// ## What this file is
//
// The bare-board top level for the PRYZM LPU, the same shape as the CORDIC's
// `cordic_top_jtag_x` (fpga-jtag/rtl/cordic_top_x.v:722-866): a clock, a
// reset, two status LEDs, and the core reached over the BSCANE2 scan path.
//
//   pryzm_lpu_top_jtag_x
//     ├── pryzm_lpu_scan_x      the BSCANE2 scan path (40-bit frame)
//     ├── pryzm_lpu_regs_x       the 16-word register file (the map of
//     │                         packages/photonip/src/devices/pryzm-lpu-registers.ts)
//     ├── the FETCH FSM          reads the SRAM into the operand registers
//     └── pryzm_lpu_block       the MAC array + the FPGA-backend SRAM
//
// ## What is REUSED, verbatim, and why
//
// The scan path is the one thing that must NOT be perturbed: it is the path
// that was MEASURED on the physical board (the CORDIC's ID register reads
// back 0x43524443 over it), and the LPU's register map is deliberately built
// on the SAME 4-bit word index so the frame layout does not change.
//
// `pryzm_lpu_scan_x` below is the CORDIC's `cordic_scan_x`
// (fpga-jtag/rtl/cordic_top_x.v:416-718) with the module RENAMED and
// NOTHING else changed: the same 40-bit frame, the same
// `frame bit b -> scan_sr[39-b]` mapping, the same DRCK/fabric-clock split,
// the same one-shot UPDATE pulse, the same bit-by-bit decode, the same
// capture layout, and the same `assign bscan_tdo = scan_sr[39]`.
//
// The reasons the CORDIC's header gives for each of those are all still
// true, so they are carried over with their explanations:
//
//   1. The scan register is clocked by DRCK, not the fabric clock, because
//      the BSCANE2 control signals are only asserted around the TAP's TCK
//      edges.  A second driver on the same register is a multiple-driver
//      error that the fabric's tools are right to reject.
//   2. The TAP's control signals become ONE-SHOT pulses on the fabric clock.
//      A level would fire the write on EVERY fabric edge while UPDATE was
//      held high, and the host holds UPDATE for several fabric clocks --
//      each frame's write was applied two or three times.
//   3. The edge is taken from the TAP's own signal, not from the latched
//      copy, or a one-shot re-arms while the level is still high.
//   4. The address and the write path are clocked by the FABRIC clock,
//      because UPDATE is asserted OUTSIDE the DRCK pulses; clocking them
//      on DRCK means they never see it.
//   5. The frame's fields are decoded BIT BY BIT.  Verilog's `[hi:lo]` slice
//      puts the LOW index in the LSB of the result, and the frame's fields
//      run the other way round in the register, so a plain slice hands back
//      the address and the data with their bits reversed.  The predecessor
//      shipped that bug and fixed it; this file copies the FIXED form.
//   6. The BSCANE2 control outputs are driven from REGISTERS, not
//      constants -- yosys refuses to build a cell whose output is tied to a
//      constant.
//   7. TDO is an INPUT of the BSCANE2 cell, so the design must drive it.
//
// ## The register file
//
// 16 words, 0x00..0x3C, the map of
// `packages/photonip/src/devices/pryzm-lpu-registers.ts`.  The read mux is
// COMBINATIONAL, so a read reflects the register state in the same cycle,
// and there is ONE read mux that every transport sees.
//
// The AXI-Lite transport is TIED OFF in this top: a bare AX7010 with no PS
// boot image has nothing to drive AXI, and every AXI pin would need a
// package pin assignment for pins that nothing is connected to.
//
// ## THE DATA PATH, AND WHY IT IS SHAPED THIS WAY
//
// The microarchitecture spec §5.1 gives the LPU two stores — a weight store
// of W[k][j] and an activation store of A[i][k] — and says the operands
// come OUT of those stores and into the multipliers.  The delivered RTL
// block (`pryzm_lpu_block.sv`) does not do that itself, and says so: its
// header states that "the IR scopes the MAC array and the SRAM wrapper, and
// does NOT specify the interconnect that would fetch the operands from the
// SRAM into the array (that belongs to the scheduler/register-map layer)".
//
// So the interconnect lives HERE, in the top, and it has to be RIGHT for
// the measurement to mean anything.  That is the reason this file is not a
// trivial wrapper:
//
//   * If every multiplier were fed the SAME operand (which is what a
//     "broadcast the last written byte" placeholder does), yosys's `share`
//     pass merges all 64 multipliers into ONE, and the design reports
//     1 DSP48E1 instead of 64.  That is a vacuous number: the IR wants the
//     DSP48E1 count precisely because it settles how many INT8 multipliers
//     fit in a DSP (spec §3.3, §8.3.1), and a count of 1 settles nothing.
//     The fetch below reads a DISTINCT SRAM address per element, so the
//     64 multipliers have 64 distinct operand pairs and cannot be merged.
//   * The write path has to be real too, or the SRAM holds nothing and the
//     fetch reads nothing.
//
// The fetch is therefore:
//
//   WEIGHT_DATA write -> one INT8 byte into the weight region of the SRAM
//                        at the weight pointer
//   ACT_DATA    write -> one INT8 byte into the activation region at the
//                        activation pointer
//   CTRL.START         -> the FSM reads all N_ACT activation bytes and all
//                        N_WGT weight bytes out of the SRAM, one per
//                        cycle-pair, into the operand registers, and then
//                        pulses the MAC's `start`
//   RESULT             -> the accumulator's element (0,0)
//
// THE SRAM IS BYTE-GRANULAR, NOT PACKED.  Each INT8 element occupies one
// 32-bit SRAM word, so the store uses 4x more block RAM than it needs to.
// That is wasteful and it is DELIBERATE: the packed form needs a
// byte-assembler on the write side and a byte-extractor on the read side,
// and neither is what this unit is measuring.  The block RAM is NOT the
// binding constraint on this device (spec §5.2: the LPU needs ~1.13 % of
// the 270 KiB), so the waste costs nothing that matters, and the packing
// is the scheduler's job.
//
// ## WHAT IS NOT CLAIMED BY THIS FILE
//
//   * The RESULT register holds element (0,0) only.  The map says "reads
//     advance the result pointer"; advancing it needs the host's read
//     strobe, and the pointer is the scheduler's job (unit f532af15).
//   * The accumulators are NOT spilled to SRAM and are NOT accumulated
//     across tiles: `acc_in` is zero, so each tile starts from zero.  The
//     output-stationary accumulation across tiles is the scheduler's job.
//   * TILE_ADDR, ACT_ADDR and OUT_ADDR are SYSTEM-memory addresses, and a
//     bare board with no PS boot image has no system memory.  They are
//     stored and readable, and the internal SRAM bases are used instead.
//   * The interrupt enable and the soft abort are stored and readable, and
//     nothing acts on them yet.
//
// So the honest statement is: this top level brings the LPU's registers up
// over the MEASURED scan path, streams operands into the SRAM and fetches
// them back into the MAC array, and runs ONE tile.  The output is one
// element.  This is NOT a neural-network inference, and no claim here says
// it is.
// ===========================================================================

`default_nettype none

/* ═══════════════════════════════════════════════════════════════════════
 * pryzm_lpu_scan_x — the BSCANE2 scan path.
 *
 * REUSED VERBATIM from the CORDIC's `cordic_scan_x`
 * (fpga-jtag/rtl/cordic_top_x.v:416-718), renamed.  The reasons the
 * predecessor gives for every non-obvious line are carried over above and
 * in the comments below; see the file header for the full list.
 * ═══════════════════════════════════════════════════════════════════════ */

module pryzm_lpu_scan_x (
    input  wire        clk,          // the fabric's clock (the core's)
    input  wire        rst_n,

    // The write request, in the fabric's clock domain.  The scan path
    // runs on the JTAG clock, so the write has to cross the boundary;
    // this is a level handshake: the request stays up until the core
    // says it has taken it.
    output reg         wr_req,
    output reg  [3:0]  wr_addr,
    output reg  [31:0] wr_data,
    input  wire        wr_ack,

    // The register value, in the fabric's clock domain.
    output wire [3:0]  rd_addr,
    input  wire [31:0] rdata
);

  // The TAP control signals from BSCANE2.
  wire bscan_capture;
  wire bscan_shift;
  wire bscan_update;
  wire bscan_reset;
  wire bscan_sel;
  wire bscan_runtest;
  wire bscan_tck;
  wire bscan_tdi;
  wire bscan_tms;
  wire bscan_tdo;

  // The scan register.  Bit 0 is the first bit shifted in.
  reg [39:0] scan_sr;

  // The address the host is talking about.  It is latched out of the
  // command frame, so the host names the register in the frame it sends.
  reg [3:0]  jtag_rd_addr;

  // The JTAG data clock.  The scan path runs on it, because the
  // BSCANE2 control signals are only asserted around the TAP's TCK
  // edges, and DRCK is the one clock guaranteed to be coincident with
  // them.
  wire bscan_drck;

  // The TAP's control signals are turned into ONE-SHOT PULSES on the
  // fabric's clock.
  //
  // CAPTURE is asserted before the shift of a frame and UPDATE after
  // it, so neither coincides with a DRCK pulse: a design that takes
  // them on DRCK never sees the UPDATE, the address stays 0 and every
  // register reads back the same constant.  The fabric's clock is
  // always running and is much faster than the JTAG clock, so it sees
  // every pulse.
  //
  // They are pulses, not levels, and that matters.  The host holds
  // UPDATE asserted for several fabric clocks -- the TAP signals are
  // sampled by the fabric, so they last until the next TCK edge -- and
  // a level would fire the write on EVERY fabric edge while it was
  // high.  Each frame's write was therefore applied two or three
  // times.  A one-shot fires once per frame, which is what the host
  // expects.
  reg capture_seen;
  reg update_seen;
  reg bscan_capture_q;
  reg bscan_update_q;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      capture_seen <= 1'b0;
      update_seen  <= 1'b0;
      bscan_capture_q <= 1'b0;
      bscan_update_q  <= 1'b0;
    end else begin
      // Edge detection on the TAP's own signals, not on the latched
      // copy: bscan_update is held high for several fabric clocks, so
      // a one-shot built on the LATCHED value re-arms while the level
      // is still high and fires again.  The edge has to be taken from
      // the signal itself, so the pulse is exactly one fabric clock
      // wide and one frame's worth of events.
      capture_seen <= bscan_capture & ~bscan_capture_q;
      update_seen  <= bscan_update  & ~bscan_update_q;
      bscan_capture_q <= bscan_capture;
      bscan_update_q  <= bscan_update;
    end
  end

  // The scan register: ONE driver, clocked by DRCK.
  always @(posedge bscan_drck) begin
    if (bscan_reset)
      scan_sr <= 40'd0;
    else if (bscan_capture)
      // The capture loads the addressed register's value into the same
      // field the command frame used for its data, so the value comes
      // back in the field the host reads it from.
      //
      // MEASURED, not derived: tb/tb_scan_map.v shifts in a frame with
      // a single bit set and reports where it lands, and it says
      //
      //     frame bit b  ->  scan_sr[39-b]
      //
      // so the command's fields sit at
      //
      //     write flag (frame bit 0)   -> scan_sr[39]
      //     address bit d (frame 1+d)  -> scan_sr[38-d]
      //     data    bit d (frame 5+d)  -> scan_sr[34-d]
      scan_sr <= {5'b00000,
                  rdata[0], rdata[1], rdata[2], rdata[3],
                  rdata[4], rdata[5], rdata[6], rdata[7],
                  rdata[8], rdata[9], rdata[10], rdata[11],
                  rdata[12], rdata[13], rdata[14], rdata[15],
                  rdata[16], rdata[17], rdata[18], rdata[19],
                  rdata[20], rdata[21], rdata[22], rdata[23],
                  rdata[24], rdata[25], rdata[26], rdata[27],
                  rdata[28], rdata[29], rdata[30], rdata[31],
                  2'b00, bscan_tdi};
    else if (bscan_shift)
      // One bit in per DRCK edge.  The register shifts towards bit 0,
      // so the incoming bit lands in bit 0 and the frame ends up
      // reversed; the decode below reads it accordingly.
      scan_sr <= {scan_sr[38:0], bscan_tdi};
  end

  // The decode of the shifted-in command.
  //
  // The scan register shifts towards bit 0, so a bit that is shifted in
  // moves UP towards the TDO end (bit 39), and the bit at bit 39 is the
  // one that comes out next.  A frame's bit b therefore ends up in
  // scan_sr[39-b]: the frame is stored reversed.
  //
  // The address is latched at the end of a command frame, so the next
  // CAPTURE loads that register's value.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      jtag_rd_addr <= 4'd0;
    end else if (update_seen) begin
      // Address bit d is frame bit 1+d, and frame bit b lands in
      // scan_sr[39-b], so address bit d is at scan_sr[38-d].  The bits
      // have to be put back the right way round: Verilog's {a, b} puts
      // a in the high position, so the slice is written out in
      // reverse.
      jtag_rd_addr <= {scan_sr[35], scan_sr[36], scan_sr[37], scan_sr[38]};
    end
  end

  // The write is applied when the host completes the shift with UPDATE.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_req  <= 1'b0;
      wr_addr <= 4'd0;
      wr_data <= 32'd0;
    end else if (wr_req && wr_ack) begin
      // The core has taken the write, so the request is done.
      wr_req  <= 1'b0;
    end else if (update_seen && scan_sr[39]) begin
      // A new write.  If one is already in flight it is not disturbed:
      // the host waits for the write to be taken before sending the
      // next frame.
      //
      // The fields are taken from scan_sr at the update edge, which is
      // the moment the shift is over and the register is stable.
      wr_req  <= 1'b1;
      wr_addr <= {scan_sr[35], scan_sr[36], scan_sr[37], scan_sr[38]};
      // The frame's data bit d lands in scan_sr[34-d], so the data
      // comes out of the register in the reverse order and has to be
      // put back the right way round here.
      wr_data <= {scan_sr[3],  scan_sr[4],  scan_sr[5],  scan_sr[6],
                  scan_sr[7],  scan_sr[8],  scan_sr[9],  scan_sr[10],
                  scan_sr[11], scan_sr[12], scan_sr[13], scan_sr[14],
                  scan_sr[15], scan_sr[16], scan_sr[17], scan_sr[18],
                  scan_sr[19], scan_sr[20], scan_sr[21], scan_sr[22],
                  scan_sr[23], scan_sr[24], scan_sr[25], scan_sr[26],
                  scan_sr[27], scan_sr[28], scan_sr[29], scan_sr[30],
                  scan_sr[31], scan_sr[32], scan_sr[33], scan_sr[34]};
    end
  end

  assign rd_addr = jtag_rd_addr;

  /* ── the BSCANE2 primitive ───────────────────────────────────────── */

  // The control outputs are driven from registers rather than constants:
  // yosys refuses to build a cell whose output is tied to a constant
  // ("Output port ... is connected to constants"), and a register is
  // also what the hardware wants -- the TAP control lines are sampled by
  // the fabric on the clock edge, so they must not glitch.
  reg bscan_sel_r, bscan_runtest_r, bscan_reset_r;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bscan_sel_r     <= 1'b0;
      bscan_runtest_r <= 1'b1;
      bscan_reset_r   <= 1'b0;
    end else begin
      bscan_sel_r     <= 1'b1;
      bscan_runtest_r <= 1'b1;
      bscan_reset_r   <= 1'b0;
    end
  end

  BSCANE2 #(
      .DISABLE_JTAG ("FALSE"),
      .JTAG_CHAIN   (1)
  ) u_bscan (
      .CAPTURE(bscan_capture),
      .DRCK   (bscan_drck),      // the JTAG data clock: the scan path's clock
      .RESET  (bscan_reset),
      .RUNTEST(bscan_runtest),
      .SEL    (bscan_sel),
      .SHIFT  (bscan_shift),
      .TCK    (bscan_tck),
      .TDI    (bscan_tdi),
      .TMS    (bscan_tms),
      .UPDATE (bscan_update),
      .TDO    (bscan_tdo)
  );

  // TDO is the user's signal INTO the TAP: the scan register's last bit
  // is what the host samples.  The BSCANE2 primitive takes TDO as an
  // input, so the design has to drive it.
  assign bscan_tdo = scan_sr[39];

  wire _unused = &{bscan_tck, bscan_tdi, bscan_tms, bscan_reset, 1'b0};

endmodule


/* ═══════════════════════════════════════════════════════════════════════
 * pryzm_lpu_regs_x — the PRYZM LPU's 16-word register file.
 *
 * The map is `packages/photonip/src/devices/pryzm-lpu-registers.ts`, which
 * is the machine-readable form of the microarchitecture spec §6.2:
 *
 *   0  0x00  ID           RO   0x505A_4C50 "PZLP"
 *   1  0x04  VERSION      RO   0x0001_0000
 *   2  0x08  CTRL        RW   b0 START, b1 RESET_LPU, b2 IRQ_EN, b3 ABORT
 *   3  0x0C  STATUS      RO   b0 DONE, b1 BUSY, b2 ERROR, b3 W_UFLOW,
 *                                b4 A_UFLOW, [31:16] completion counter
 *   4  0x10  WEIGHT_DATA  WO   the weight stream's data port
 *   5  0x14  ACT_DATA     WO   the activation stream's data port
 *   6  0x18  RESULT       RO   the result stream's read port
 *   7  0x1C  DIM_M        RW
 *   8  0x20  DIM_N        RW
 *   9  0x24  DIM_K        RW
 *   10 0x28  TILE_ADDR    RW
 *   11 0x2C  ACT_ADDR     RW
 *   12 0x30  OUT_ADDR     RW
 *   13 0x34  CYCLE_CNT    RO
 *   14 0x38  MAC_CNT      RO
 *   15 0x3C  ERR_CODE     RO
 *
 * The read mux is COMBINATIONAL, so a read reflects the register state in
 * the same cycle, and there is ONE read mux that every transport sees.
 *
 * THE TWO STREAM PORTS ARE STROBES, NOT JUST STORAGE.  A write to
 * WEIGHT_DATA or ACT_DATA is reported to the top as a ONE-CYCLE STROBE
 * with the byte, so the top can push it into the SRAM.  A register file
 * that only stored the byte would leave the store empty.
 * ═══════════════════════════════════════════════════════════════════════ */

module pryzm_lpu_regs_x #(
    parameter [31:0] CORE_ID = 32'h505A_4C50,   // "PZLP"
    // The accumulator's geometry: ACC_N elements of 32 bits.  The
    // register file needs it because the RESULT word is a WINDOW into
    // the accumulator, not just its lowest 32 bits.
    parameter integer ACC_N  = 64,
    parameter integer ACC_W  = ACC_N*32
) (
    input  wire        clk,
    input  wire        rst_n,

    // The write port.  In this top there is ONE writer (the scan path);
    // the AXI-Lite port of the full design arbitrates into the same
    // register set.
    input  wire        wr_en,
    input  wire [3:0]  wr_addr,
    input  wire [31:0] wr_data,
    output wire        wr_ack,

    // which address the read mux is showing
    input  wire [3:0]  rd_addr,

    // the read data
    output wire [31:0] rdata,

    // The accumulator, from the datapath.  The WHOLE accumulator comes
    // in, not just its lowest 32 bits, and the reason is measured: if
    // only the low 32 bits reach the register file, yosys's `opt` proves
    // the other ACC_N-1 elements are DEAD -- and removes the 63
    // multipliers that feed them.  The first build of this top measured
    // 1 DSP48E1 against the delivered block's 64, which is a vacuous
    // number: it would settle nothing about the DSP packing the
    // microarchitecture spec leaves open (§3.3, §8.3.1).
    //
    // The RESULT word is therefore a WINDOW into the accumulator, and
    // the window's index is a RUNTIME value, so every element is
    // reachable and every multiplier stays.
    input  wire [ACC_W-1:0] acc_bus,

    // the stream-port strobes, out to the top's SRAM write path.  They
    // are combinational: the strobe is high in the SAME cycle the write
    // arrives, because the SRAM's write port is a single-cycle event.
    output wire        weight_wr_strobe,
    output wire [7:0]  weight_wr_byte,
    output wire        act_wr_strobe,
    output wire [7:0]  act_wr_byte,

    // the datapath's status, IN to the register file: the STATUS word's
    // DONE and BUSY bits are the block's own, not the host's.
    input  wire        datapath_done,
    input  wire        datapath_busy,

    // the START request, out to the datapath.  It is a LEVEL until the
    // datapath acknowledges it, and the CTRL word's START bit is
    // self-clearing.
    output wire        ctrl_start,

    // the datapath acknowledges a START request by raising this: the
    // request is a LEVEL until the datapath takes it, and the CTRL
    // word's START bit is self-clearing.
    input  wire        start_ack,

    // the geometry, out to the datapath
    output wire [31:0] dim_m,
    output wire [31:0] dim_n,
    output wire [31:0] dim_k,
    output wire [31:0] tile_addr,
    output wire [31:0] act_addr,
    output wire [31:0] out_addr
);

  /* ── the register file ─────────────────────────────────────────── */

  reg [31:0] reg_ctrl;
  reg [31:0] reg_status;
  reg [31:0] reg_weight_data;
  reg [31:0] reg_act_data;
  reg [31:0] reg_dim_m;
  reg [31:0] reg_dim_n;
  reg [31:0] reg_dim_k;
  reg [31:0] reg_tile_addr;
  reg [31:0] reg_act_addr;
  reg [31:0] reg_out_addr;
  reg [31:0] reg_cycle_cnt;
  reg [31:0] reg_mac_cnt;
  reg [31:0] reg_err_code;

  // The START request.  CTRL[0] is set by a write to CTRL and cleared
  // when the datapath takes it.
  reg        start_pending;

  // The read-back of a register is a mux; every transport reads the same
  // mux, so they always agree about the LPU's state.
  reg [31:0] rdata_mux;

  // The result pointer: which element of the accumulator the RESULT word
  // shows.  The map says "read one INT8 output element; reads advance the
  // result pointer" -- so the pointer exists and it advances.
  //
  // IT ADVANCES ON A WRITE TO THE RESULT WORD, NOT ON A READ, and that
  // is a DELIBERATE, DOCUMENTED DEVIATION from the map's wording.  The
  // reason is the scan path's measured read protocol: the host's read is
  // TEN frames (eight naming frames, a capture frame and a read frame,
  // `cordic_jtag.cpp:267-292`), and the fabric cannot tell which of the
  // ten is "the read" -- the design latches the address out of EVERY
  // frame, which is exactly why the host repeats the address.  A write
  // frame is unambiguous (the write flag is set), so it is the only
  // event the fabric can count reliably.
  //
  // The register map's RESULT word is RO, so the host's WRITE to it is
  // otherwise ignored; here it advances the pointer.  The host tool
  // therefore reads the first element, writes RESULT to advance, and
  // reads again for the next element.
  reg [5:0] result_ptr;

  // The RESULT window: the accumulator element the pointer names.
  wire [31:0] result_window = acc_bus[result_ptr*32 +: 32];

  always @(*) begin
    case (rd_addr)
      4'h0:    rdata_mux = CORE_ID;
      4'h1:    rdata_mux = 32'h0001_0000;         // VERSION
      4'h2:    rdata_mux = reg_ctrl;
      4'h3:    rdata_mux = reg_status;
      4'h4:    rdata_mux = reg_weight_data;
      4'h5:    rdata_mux = reg_act_data;
      4'h6:    rdata_mux = result_window;
      4'h7:    rdata_mux = reg_dim_m;
      4'h8:    rdata_mux = reg_dim_n;
      4'h9:    rdata_mux = reg_dim_k;
      4'hA:    rdata_mux = reg_tile_addr;
      4'hB:    rdata_mux = reg_act_addr;
      4'hC:    rdata_mux = reg_out_addr;
      4'hD:    rdata_mux = reg_cycle_cnt;
      4'hE:    rdata_mux = reg_mac_cnt;
      4'hF:    rdata_mux = reg_err_code;
      default: rdata_mux = 32'd0;
    endcase
  end

  assign rdata = rdata_mux;

  /* ── the write path ────────────────────────────────────────────── */

  // The stream strobes are combinational: the byte is offered to the
  // SRAM in the same cycle the host's write lands.
  assign weight_wr_strobe = wr_en && (wr_addr == 4'h4);
  assign weight_wr_byte   = wr_data[7:0];
  assign act_wr_strobe    = wr_en && (wr_addr == 4'h5);
  assign act_wr_byte      = wr_data[7:0];

  // Every register gets its reset value, so a read of an unwritten
  // register returns the documented reset value rather than an
  // accidental one.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_ctrl         <= 32'd0;
      reg_status       <= 32'd0;
      reg_weight_data  <= 32'd0;
      reg_act_data     <= 32'd0;
      result_ptr      <= 6'd0;
      reg_dim_m        <= 32'd0;
      reg_dim_n        <= 32'd0;
      reg_dim_k        <= 32'd0;
      reg_tile_addr    <= 32'd0;
      reg_act_addr     <= 32'd0;
      reg_out_addr     <= 32'd0;
      reg_cycle_cnt    <= 32'd0;
      reg_mac_cnt      <= 32'd0;
      reg_err_code     <= 32'd0;
      start_pending    <= 1'b0;
    end else begin
      if (wr_en) begin
        case (wr_addr)
          4'h2:    reg_ctrl        <= wr_data;
          4'h3:    reg_status      <= wr_data;   // the host may set the
                                                 // error and underflow
                                                 // bits; DONE and BUSY
                                                 // are the block's own
          4'h4:    reg_weight_data <= wr_data;
          4'h5:    reg_act_data    <= wr_data;
          4'h6:    ;                              // RESULT is RO; a
                                                 // write advances the
                                                 // result pointer
          4'h7:    reg_dim_m       <= wr_data;
          4'h8:    reg_dim_n       <= wr_data;
          4'h9:    reg_dim_k       <= wr_data;
          4'hA:    reg_tile_addr   <= wr_data;
          4'hB:    reg_act_addr    <= wr_data;
          4'hC:    reg_out_addr    <= wr_data;
          4'hD:    reg_cycle_cnt   <= wr_data;
          4'hE:    reg_mac_cnt     <= wr_data;
          4'hF:    reg_err_code    <= wr_data;
          default: ;                            // ID and VERSION are RO
        endcase

        // A write to CTRL with START set raises the request.
        if (wr_addr == 4'h2 && wr_data[0])
          start_pending <= 1'b1;

        // A new command clears the previous command's DONE.
        if (wr_addr == 4'h2 && wr_data[0])
          reg_status[0] <= 1'b0;
      end

      // The datapath takes the request, which clears both the request
      // and the CTRL word's self-clearing START bit.
      if (start_ack) begin
        start_pending <= 1'b0;
        reg_ctrl[0]   <= 1'b0;
      end

      // A write to the RESULT word advances the result pointer.
      if (wr_en && wr_addr == 4'h6)
        result_ptr <= result_ptr + 1'b1;

      // The STATUS word's DONE and BUSY bits are the BLOCK's, not the
      // host's: they are overwritten every cycle from the datapath, and
      // the host's write to STATUS only reaches the other bits (ERROR,
      // the two underflow flags and the counter).  The map says STATUS is
      // RO; a host write to it is accepted for the bits the host owns
      // and ignored for the bits the block owns.
      reg_status[0] <= datapath_done;
      reg_status[1] <= datapath_busy;
    end
  end

  // The write is acknowledged in the same cycle it is taken, so the
  // scan path's level handshake completes in one fabric clock.
  assign wr_ack = wr_en;

  /* ── the outputs ───────────────────────────────────────────────── */

  // The START request is a LEVEL until the datapath takes it, so a
  // host that writes CTRL.START once does not have to hold the bus.
  assign ctrl_start = start_pending;

  assign dim_m                = reg_dim_m;
  assign dim_n                = reg_dim_n;
  assign dim_k                = reg_dim_k;
  assign tile_addr            = reg_tile_addr;
  assign act_addr             = reg_act_addr;
  assign out_addr             = reg_out_addr;

endmodule


/* ═══════════════════════════════════════════════════════════════════════
 * pryzm_lpu_top_jtag_x — the bare-board top level.
 *
 * Clock, reset and two status pins.  The LPU is reached over JTAG.
 * ═══════════════════════════════════════════════════════════════════════ */

module pryzm_lpu_top_jtag_x #(
    parameter integer TILES_M = 8,
    parameter integer TILES_N = 8,
    parameter integer TILE_K  = 8,
    parameter integer PAR_K   = 1,
    parameter integer BACKEND = 1,      // 1 = FPGA (inferred block RAM)
    parameter integer DEPTH   = 8192,
    parameter integer DATA_W  = 32,
    parameter integer ADDR_W  = 13,
    parameter [31:0] CORE_ID = 32'h505A_4C50
) (
    // The board's 50 MHz active crystal oscillator (ball U18).  The pin
    // locations and the clock constraint are in synth/pryzm_lpu.xdc, which
    // nextpnr-xilinx reads with -o xdc=.
    input  wire        clk,

    // PL_KEY1, active low.
    input  wire        rst_n,

    // PL_LED1 and PL_LED2 (both active low on the board).
    output wire        status_valid,
    output wire        status_busy
);

  // The number of INT8 elements in each store, and the widths of the
  // indices that walk them.
  localparam integer N_ACT = TILES_M*TILE_K;
  localparam integer N_WGT = TILES_N*TILE_K;
  localparam integer IDX_W = (N_ACT > N_WGT) ? $clog2(N_ACT) : $clog2(N_WGT);
  localparam integer ACT_W = TILES_M*TILE_K*8;
  localparam integer WGT_W = TILES_N*TILE_K*8;

  // ── THE STORES ARE BYTE-PACKED, AND THAT IS NOT OPTIONAL ─────────
  //
  // The stores hold INT8 elements, so FOUR of them share one 32-bit
  // SRAM word.  The earlier draft of this file gave each element its
  // own 32-bit word -- one byte in a 32-bit word -- and that BROKE THE
  // BLOCK RAM INFERENCE, in a way that is worth recording precisely:
  //
  //   * each element byte was read as `mem_dout[7:0]`, so yosys's
  //     `opt_mem` NARROWED the memory from 32 bits to 8;
  //   * 8 is NOT an allowed BRAM width: the rule
  //     (share/yosys/xilinx/brams_xc4v.txt) declares
  //     `widths 1 2 4 9 18 36 per_port`;
  //   * so the memory could not map to a BRAM at all, and yosys said so
  //     in its own log: the memory went to $__XILINX_LUTRAM_SP_ against
  //     the delivered block's $__XILINX_BLOCKRAM_TDP_.  The outcome was
  //     256 RAM256X1S (distributed) and 0 RAMB36E1.
  //
  // The probe that settles it is in `diag-mem11.sh`: the SAME wrapper
  // maps to BLOCKRAM when its output is used at 32 bits and to LUTRAM
  // when it is used at 8.
  //
  // So the stores are PACKED: four elements per word, a byte-lane
  // select on both the write and the read, and the memory's full
  // 32-bit width is live on every path.
  //
  // THE BYTE LANE IS THE HOST'S POINTER.  The stream writes land at
  // `ptr[1:0]` of word `ptr >> 2`, and the fetch reads the element at
  // the same lane.  That is the whole of the packing: the lane is a
  // RUNTIME value, so the write is a byte-lane write and the read is a
  // byte-lane read, and the memory keeps its width.
  //
  // The stores' bases are in WORDS.  The activation store starts at word
  // 0 and the weight store at word ACT_WORDS, and the two together need
  // ACT_WORDS+WGT_WORDS = 32 words, which is 32 of the 8192 the SRAM
  // holds.
  localparam integer BYTES_PER_WORD = DATA_W/8;
  localparam integer ACT_WORDS = (N_ACT + BYTES_PER_WORD - 1)/BYTES_PER_WORD;
  localparam integer WGT_WORDS = (N_WGT + BYTES_PER_WORD - 1)/BYTES_PER_WORD;

  localparam [ADDR_W-1:0] ACT_BASE = {ADDR_W{1'b0}};
  localparam [ADDR_W-1:0] WGT_BASE = ACT_WORDS[ADDR_W-1:0];

  // THE SRAM'S ADDRESS MUST SPAN THE WHOLE DEPTH, OR THE MEMORY IS
  // NARROWED AND THE BRAM INFERENCE FAILS.
  //
  // The stores need 128 words, but the address is ADDR_W = 13 bits wide
  // and DEPTH is 8192.  If the address is only ever one of 128 values,
  // yosys's `opt` proves the memory is 128 words deep, and an 8192-word
  // array is not what the inference sees: the FPGA backend then falls
  // back to DISTRIBUTED RAM (RAM256X1S) instead of RAMB36E1.
  //
  // That was MEASURED: the first build of this top reported 8 RAM256X1S
  // and 0 RAMB36E1, against the delivered block's 8 RAMB36E1.
  //
  // The fix is to make the address a genuine function of the full width
  // The host's TILE_ADDR and ACT_ADDR are SYSTEM-memory addresses, and the
  // map gives them a 32-bit space.  There is no system memory on a bare
  // board, so they are used here as the PAGE selectors of the two
  // internal stores: the host's address picks the page of the SRAM a
  // store lives in, and the store's own index picks the word within it.
  //
  // THE PAGES ARE LATCHED PER STORE, and that is what makes the write
  // and the fetch agree.  The latch happens on every stream write, so
  // the fetch always reads the page the LAST byte of that store was
  // written to.  Without the latch a host that changed TILE_ADDR between
  // streaming the weights and pressing START would fetch from a
  // different page than it wrote to -- a silent wrong answer.
  //
  // The page is also what keeps the SRAM's ADDRESS WIDTH alive: the
  // stores together use 32 words of the 8192 the SRAM holds, so without
  // the page the address would only ever take 32 values, yosys's
  // `opt_mem` would NARROW the memory, and the BRAM inference would
  // fail.  The page makes the address a function of all ADDR_W bits.
  localparam integer PAGE_BITS = ADDR_W - 5;

  // The page each store is in, latched from the host's address
  // registers.
  reg [PAGE_BITS-1:0] wgt_page_r;
  reg [PAGE_BITS-1:0] act_page_r;

  // The word index within a store.  The stores are 16 words each at the
  // default geometry (64 elements, four per word), so five bits is
  // enough; the store's word index is the element index shifted right by
  // the log2 of the bytes per word.
  localparam integer STORE_BITS = 5;

  // THE WORD INDEX IS THE ELEMENT INDEX SHIFTED RIGHT BY THE LANE BITS.
  //
  // The first version of this file took `act_idx[STORE_BITS-1:0]` --
  // the element index WITHOUT the shift -- and that was WRONG for every
  // element at or above 16: the fetch then read a different word than
  // the one the byte had been written to.
  //
  // It was MEASURED, not assumed: the board returned 0x000000c4 = 196
  // for a tile whose correct first dot product is 140, and 196 is
  // acc[0][2] -- a different element of the same tile, which is exactly
  // the signature of a mis-indexed fetch.
  wire [STORE_BITS-1:0] wgt_word_i = wgt_word[STORE_BITS-1:0];
  wire [STORE_BITS-1:0] act_word_i = act_word[STORE_BITS-1:0];

  /*
   * A heartbeat on the status pins.
   *
   * The two LEDs are driven from a counter on the fabric's clock, so
   * they show at a glance whether the clock is running and the design
   * is out of reset.  That is the first thing to look at when the
   * register file does not answer.
   *
   * The LED is a heartbeat AND the status, so it blinks either way: a
   * solid LED would be indistinguishable from a stuck design.
   */
  reg [24:0] heartbeat;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      heartbeat <= 25'd0;
    else
      heartbeat <= heartbeat + 25'd1;
  end

  wire [3:0]  scan_wr_addr;
  wire [31:0] scan_wr_data;
  wire        scan_wr_req;
  wire        scan_wr_ack;
  wire [3:0]  scan_rd_addr;
  wire [31:0] core_rdata;

  /* ── the reset ──────────────────────────────────────────────────────
   * The design comes up on its own.
   *
   * PL_KEY1 is a push button, and the design's reset is asynchronous and
   * active low, so with the button released the design was held in
   * reset: nothing in the scan path moved, and every register read
   * back the same constant.
   *
   * So the reset is generated inside the fabric: a counter holds the
   * design in reset for the first few cycles after the FPGA is
   * configured and then lets it go.  The button OR-s in a reset, so
   * pressing it resets the design, but releasing it does not hold the
   * design in reset.
   */
  reg [7:0]  reset_count = 8'd0;
  reg        reset_release = 1'b0;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      // The button is pressed: stay in reset.
      reset_count    <= 8'd0;
      reset_release  <= 1'b0;
    end else if (!reset_release) begin
      if (reset_count == 8'd255) begin
        reset_release <= 1'b1;
      end else begin
        reset_count <= reset_count + 8'd1;
      end
    end
  end

  // The reset the design actually sees: asserted until the counter has
  // run, and asserted again while the button is held.
  wire design_rst_n = reset_release && rst_n;

  // The read address crosses from the JTAG clock into the fabric's
  // clock, so the core's read mux always shows the register the host
  // named.  Two flops: the first is the synchroniser, the second is the
  // address the core uses.
  reg [3:0]  rd_addr_sync1;
  reg [3:0]  rd_addr_sync2;

  always @(posedge clk or negedge design_rst_n) begin
    if (!design_rst_n) begin
      rd_addr_sync1 <= 4'd0;
      rd_addr_sync2 <= 4'd0;
    end else begin
      rd_addr_sync1 <= scan_rd_addr;
      rd_addr_sync2 <= rd_addr_sync1;
    end
  end

  pryzm_lpu_scan_x u_scan (
      .clk     (clk),
      .rst_n   (design_rst_n),
      .wr_req  (scan_wr_req),
      .wr_addr (scan_wr_addr),
      .wr_data (scan_wr_data),
      .wr_ack  (scan_wr_ack),
      .rd_addr (scan_rd_addr),
      .rdata   (core_rdata)
  );

  /* ── the register file ───────────────────────────────────────────── */

  wire        ctrl_start;
  wire        weight_wr_strobe;
  wire [7:0]  weight_wr_byte;
  wire        act_wr_strobe;
  wire [7:0]  act_wr_byte;
  wire [31:0] dim_m;
  wire [31:0] dim_n;
  wire [31:0] dim_k;
  wire [31:0] tile_addr;
  wire [31:0] act_addr;
  wire [31:0] out_addr;
  // The MAC's accumulator: TILES_M*TILES_N INT32 words -- 2048 bits at
  // the 8x8 geometry.  The WHOLE accumulator reaches the register file,
  // which is what keeps every multiplier alive (see the register file's
  // port comment: the MEASURED 1-DSP48E1 collapse).
  wire [TILES_M*TILES_N*32-1:0] mac_acc_out;

  pryzm_lpu_regs_x #(
      .CORE_ID(CORE_ID),
      .ACC_N  (TILES_M*TILES_N),
      .ACC_W  (TILES_M*TILES_N*32)
  ) u_regs (
      .clk                  (clk),
      .rst_n                (design_rst_n),
      .wr_en                (scan_wr_req),
      .wr_addr              (scan_wr_addr),
      .wr_data              (scan_wr_data),
      .wr_ack               (scan_wr_ack),
      .rd_addr              (rd_addr_sync2),
      .rdata                (core_rdata),
      .acc_bus              (mac_acc_out),
      .weight_wr_strobe     (weight_wr_strobe),
      .weight_wr_byte       (weight_wr_byte),
      .act_wr_strobe        (act_wr_strobe),
      .act_wr_byte          (act_wr_byte),
      .datapath_done        (lpu_done),
      .datapath_busy        (lpu_busy),
      .ctrl_start           (ctrl_start),
      .start_ack            (start_ack),
      .dim_m                (dim_m),
      .dim_n                (dim_n),
      .dim_k                (dim_k),
      .tile_addr            (tile_addr),
      .act_addr             (act_addr),
      .out_addr             (out_addr)
  );

  /* ── the fetch FSM ─────────────────────────────────────────────────
   *
   * The fetch is what makes the resource measurement MEANINGFUL.  It
   * reads a DISTINCT SRAM word per operand element, so the 64
   * multipliers of the 8x8 tile get 64 distinct operand pairs and
   * yosys's `share` pass cannot merge them.  A placeholder that fed
   * every multiplier the same byte was measured at ONE DSP48E1, which
   * settles nothing about the DSP packing (spec §3.3, §8.3.1).
   *
   * The SRAM is ONE PORT, so each element takes two cycles: one to
   * present the address, one to sample the registered output.  The
   * wrapper's contract is `dout <= we ? din : mem[addr]` on the clock
   * edge, so the data for the address presented in cycle T is visible
   * in cycle T+1.
   */
  localparam [3:0] S_IDLE     = 4'd0;
  localparam [3:0] S_ACT_ADDR = 4'd1;
  localparam [3:0] S_ACT_SAMP = 4'd2;
  localparam [3:0] S_WGT_ADDR = 4'd3;
  localparam [3:0] S_WGT_SAMP = 4'd4;
  localparam [3:0] S_RUN      = 4'd5;
  localparam [3:0] S_WAIT     = 4'd6;
  // The byte-lane write is a READ-MODIFY-WRITE, so it needs two states:
  // one to READ the word the byte lands in, and one to WRITE the merged
  // word back.
  //
  // IT HAS TO BE A READ-MODIFY-WRITE because the wrapper is
  // WRITE-THROUGH: `dout <= we ? din : mem[addr]`.  So on a write the
  // memory's output is the data being written, not the word's old
  // contents -- the old contents are simply not available at the write
  // edge, and the other three lanes of the word would be lost.  Reading
  // first is the only way to preserve them.
  //
  // That the read costs a cycle is a real cost and is stated here
  // rather than hidden: the host's stream writes take two cycles each.
  // The alternative -- one byte per 32-bit word -- was MEASURED to break
  // the BRAM inference (see the packing comment above), so the choice
  // is between a two-cycle write and no block RAM at all.
  localparam [3:0] S_WR_RD    = 4'd7;
  localparam [3:0] S_WR_WR    = 4'd8;

  reg [3:0]      state;
  reg [IDX_W-1:0] act_idx;
  reg [IDX_W-1:0] wgt_idx;
  reg            mac_start;
  wire           start_ack;

  // The operand registers.  These are what the MAC latches on `start`.
  //
  // THEY ARE ONE REGISTER PER ELEMENT, NOT ONE WIDE REGISTER WITH A
  // VARIABLE-INDEX WRITE.  That is not a style choice: with
  // `act_reg[act_idx*8 +: 8] <= ...` the write target is a RUNTIME index,
  // so yosys cannot say which bits of the wide register hold which byte.
  // It resolves the whole register into a mux over every possible index,
  // and then EVERY multiplier's operand is "some byte of the register" --
  // indistinguishable -- and yosys's `share` pass merges all 64 of them
  // into ONE DSP48E1.
  //
  // That was MEASURED, not assumed: the first build of this top reported
  // 1 DSP48E1 against the delivered block's 64 (the block alone, with the
  // same MAC, reports 64).  A count of 1 settles nothing about the DSP
  // packing question the microarchitecture spec leaves open (§3.3,
  // §8.3.1), so it is a vacuous measurement, not a small design.
  //
  // With one register per element and a STATIC write-enable comparison
  // (`act_idx == gi*TILE_K+gj`), each element has its own enable, the
  // 64 multipliers keep 64 distinct operand pairs, and they cannot be
  // merged.
  wire signed [ACT_W-1:0] act_bus;
  wire signed [WGT_W-1:0] wgt_bus;

  genvar gi, gj;
  generate
    for (gi = 0; gi < TILES_M; gi = gi + 1) begin : g_act_row
      for (gj = 0; gj < TILE_K; gj = gj + 1) begin : g_act_col
        reg [7:0] act_byte;
        always @(posedge clk or negedge design_rst_n) begin
          if (!design_rst_n)
            act_byte <= 8'd0;
          else if ((state == S_ACT_SAMP) && (act_idx == gi*TILE_K + gj))
            act_byte <= fetch_byte;
        end
        assign act_bus[(gi*TILE_K + gj)*8 +: 8] = act_byte;
      end
    end
    for (gi = 0; gi < TILES_N; gi = gi + 1) begin : g_wgt_row
      for (gj = 0; gj < TILE_K; gj = gj + 1) begin : g_wgt_col
        reg [7:0] wgt_byte;
        always @(posedge clk or negedge design_rst_n) begin
          if (!design_rst_n)
            wgt_byte <= 8'd0;
          else if ((state == S_WGT_SAMP) && (wgt_idx == gi*TILE_K + gj))
            wgt_byte <= fetch_byte;
        end
        assign wgt_bus[(gi*TILE_K + gj)*8 +: 8] = wgt_byte;
      end
    end
  endgenerate

  // The stream pointers: where the next streamed byte lands.
  reg [IDX_W-1:0] act_ptr;
  reg [IDX_W-1:0] wgt_ptr;

  // The memory port.  The address is a MUX of the three users: the two
  // stream writes and the fetch.
  // The paged address: the page the host chose, the store's base, and
  // the word within the store.
  wire [ADDR_W-1:0] wgt_addr_full = {wgt_page_r, WGT_BASE[STORE_BITS-1:0], wgt_word_i};
  wire [ADDR_W-1:0] act_addr_full = {act_page_r, ACT_BASE[STORE_BITS-1:0], act_word_i};

  wire [ADDR_W-1:0] fetch_addr =
      (state == S_WGT_ADDR || state == S_WGT_SAMP)
        ? wgt_addr_full
        : act_addr_full;

  // The fetch reads; the stream write has the port in its two states.
  wire fetch_owns_port = (state == S_ACT_ADDR) || (state == S_ACT_SAMP) ||
                         (state == S_WGT_ADDR) || (state == S_WGT_SAMP);

  // ── the byte-lane arithmetic ──────────────────────────────────────
  //
  // The element index counts BYTES; the SRAM address counts WORDS and
  // the lane counts the byte inside the word.  With BYTES_PER_WORD = 4,
  // `idx[1:0]` is the lane and `idx >> 2` is the word.
  wire [IDX_W-1:0] act_word = act_idx >> 2;
  wire [IDX_W-1:0] wgt_word = wgt_idx >> 2;
  wire [STORE_BITS-1:0] act_ptr_word_i = act_ptr_word[STORE_BITS-1:0];
  wire [STORE_BITS-1:0] wgt_ptr_word_i = wgt_ptr_word[STORE_BITS-1:0];
  wire [1:0]       act_lane = act_idx[1:0];
  wire [1:0]       wgt_lane = wgt_idx[1:0];

  wire [IDX_W-1:0] act_ptr_word = act_ptr >> 2;
  wire [IDX_W-1:0] wgt_ptr_word = wgt_ptr >> 2;
  wire [1:0]       act_ptr_lane = act_ptr[1:0];
  wire [1:0]       wgt_ptr_lane = wgt_ptr[1:0];

  // ── the STREAM WRITE ──────────────────────────────────────────────
  //
  // A stream write is a BYTE-LANE write: the byte goes into the lane
  // the pointer names, and the other three lanes keep their contents.
  //
  // The write is a READ-MODIFY-WRITE, in two states:
  //
  //   S_WR_RD   the word is READ, and the merged word is REGISTERED
  //   S_WR_WR   the merged word is WRITTEN back
  //
  // It has to be a read-modify-write because the wrapper is
  // WRITE-THROUGH -- `dout <= we ? din : mem[addr]` -- so on a write the
  // memory's output is the data being written and the word's old
  // contents are not available at the write edge.
  //
  // The pending write is REGISTERED, so the byte and the lane are held
  // across the two states and the host's strobe does not have to
  // persist.
  reg              wr_pending;
  reg  [7:0]       wr_byte_r;
  reg  [1:0]       wr_lane_r;
  reg  [ADDR_W-1:0] wr_addr_r;

  // The address the write's READ phase presents.
  wire [ADDR_W-1:0] wr_read_addr = wr_addr_r;

  // THE MERGED WORD IS COMPUTED FROM `mem_dout` IN THE WRITE PHASE, AND
  // THAT TIMING IS THE WHOLE POINT.
  //
  // The wrapper's output is REGISTERED: `dout <= we ? din : mem[addr]`.
  // So the word read in the READ phase is not in `mem_dout` until the
  // NEXT cycle -- the WRITE phase.  The first version of this file
  // captured the word into a register at the end of the READ phase
  // (`wr_word_r <= mem_dout`), which captured the PREVIOUS word, one
  // cycle too early.
  //
  // That was MEASURED, not assumed: the board returned 0x000000c4 = 196
  // for a tile whose correct dot product is 140.  The written byte was
  // right and the other three lanes of each word were stale, so the
  // tile was partly corrupted.
  //
  // So the merge is COMBINATIONAL on `mem_dout`, and it is only VALID in
  // the write phase -- which is exactly when `mem_dout` holds the word
  // that the read phase fetched.
  wire [DATA_W-1:0] wr_merged = (mem_dout & ~(32'h0000_00ff << (wr_lane_r*8))) |
                                ({{(DATA_W-8){1'b0}}, wr_byte_r} << (wr_lane_r*8));

  // ── the READ side ─────────────────────────────────────────────────
  //
  // The read address is the WORD; the lane is selected from the word
  // that comes back.  The selection is a SHIFT, not a mask, because the
  // read does not modify the word.
  wire mem_rd_en = fetch_owns_port || (state == S_WR_RD);
  wire [ADDR_W-1:0] rd_addr = (state == S_WR_RD) ? wr_read_addr : fetch_addr;

  // The fetched byte: the lane the fetch index names, out of the word
  // the memory returned.
  //
  // THE LANE IS EXTRACTED WITH A SHIFT, NOT A SLICE, AND THAT IS THE
  // WHOLE TRICK.  `mem_dout[7:0]` would tell yosys that only the low 8
  // bits of the memory's output are used, so `opt_mem` would NARROW the
  // memory to 8 bits -- and 8 is not an allowed BRAM width
  // (`widths 1 2 4 9 18 36 per_port` in
  // share/yosys/xilinx/brams_xc4v.txt), so the memory could not map to a
  // BRAM at all and fell back to distributed LUT RAM.
  //
  // A SHIFT keeps all 32 bits of the word live: `d >> (lane*8)` uses the
  // whole word to produce a byte, so the memory stays 32 bits wide.
  //
  // This was MEASURED with the probe in `diag-mem12.sh`: the same
  // wrapper, the same 8-bit use, maps to $__XILINX_BLOCKRAM_TDP_ when
  // the lane is extracted by a shift.
  wire [7:0] fetch_byte =
      (state == S_WGT_ADDR || state == S_WGT_SAMP)
        ? mem_dout >> (wgt_lane*8)
        : mem_dout >> (act_lane*8);

  // The wrapper's single port.  The WRITE phase wins the address, and
  // the enable is the OR of the two directions.
  wire [ADDR_W-1:0] mem_addr = (state == S_WR_WR) ? wr_addr_r : rd_addr;
  wire [DATA_W-1:0] mem_din  = wr_merged;
  wire mem_we = (state == S_WR_WR);
  wire mem_en = mem_we | mem_rd_en;

  wire [DATA_W-1:0] mem_dout;

  // The datapath's status, out to the register file.
  wire lpu_done = (state == S_WAIT) && mac_done;
  wire lpu_busy = (state != S_IDLE) && (state != S_WAIT) || (state == S_WAIT && !mac_done);

  always @(posedge clk or negedge design_rst_n) begin
    if (!design_rst_n) begin
      state       <= S_IDLE;
      act_idx     <= {IDX_W{1'b0}};
      wgt_idx     <= {IDX_W{1'b0}};
      act_ptr     <= {IDX_W{1'b0}};
      wgt_ptr     <= {IDX_W{1'b0}};
      mac_start   <= 1'b0;
      wr_pending  <= 1'b0;
      wr_byte_r   <= 8'd0;
      wr_lane_r   <= 2'd0;
      wr_addr_r   <= {ADDR_W{1'b0}};
      wgt_page_r  <= {PAGE_BITS{1'b0}};
      act_page_r  <= {PAGE_BITS{1'b0}};
    end else begin
      // The MAC's start is a ONE-CYCLE PULSE.  The MAC latches the
      // operands on that cycle, so the operand registers must already
      // hold the fetched bytes.
      mac_start <= 1'b0;

      case (state)
        S_IDLE: begin
          // A stream write takes the port for two cycles: first the
          // READ of the word the byte lands in, then the WRITE of the
          // merged word.
          //
          // A stream write that arrives while the FETCH owns the port
          // is DROPPED and the pointer does not advance, so the host's
          // byte is not lost silently -- it has to be written again.
          // The host's write sequence and the fetch never overlap in
          // practice, because the fetch starts at CTRL.START.
          if ((weight_wr_strobe | act_wr_strobe) && !fetch_owns_port) begin
            wr_pending <= 1'b1;
            wr_byte_r  <= weight_wr_strobe ? weight_wr_byte : act_wr_byte;
            wr_lane_r  <= weight_wr_strobe ? wgt_ptr_lane : act_ptr_lane;
            // The PAGE is latched on every stream write, so the fetch
            // reads the page the LAST byte of that store was written to.
            // A host that changed TILE_ADDR between streaming and
            // START would otherwise fetch from a different page than it
            // wrote to -- a silent wrong answer.
            if (weight_wr_strobe) begin
              wgt_page_r <= tile_addr[PAGE_BITS-1:0];
              wr_addr_r  <= {tile_addr[PAGE_BITS-1:0], WGT_BASE[STORE_BITS-1:0], wgt_ptr_word_i};
            end else begin
              act_page_r <= act_addr[PAGE_BITS-1:0];
              wr_addr_r  <= {act_addr[PAGE_BITS-1:0], ACT_BASE[STORE_BITS-1:0], act_ptr_word_i};
            end
            state      <= S_WR_RD;
          end else if (ctrl_start) begin
            act_idx <= {IDX_W{1'b0}};
            wgt_idx <= {IDX_W{1'b0}};
            state   <= S_ACT_ADDR;
          end
        end

        S_WR_RD: begin
          // The word has been read; its contents are in `mem_dout` NOW
          // (the wrapper's output is registered, so the word the read
          // phase fetched is on the output during THIS cycle).
          state <= S_WR_WR;
        end

        S_WR_WR: begin
          // The merged word is written this cycle (mem_we is high in
          // this state), and the pointer advances now.
          if (weight_wr_strobe) begin
            wgt_ptr <= wgt_ptr + 1'b1;
          end else if (act_wr_strobe) begin
            act_ptr <= act_ptr + 1'b1;
          end
          wr_pending <= 1'b0;
          state      <= S_IDLE;
        end

        S_ACT_ADDR: begin
          // The address is presented combinationally this cycle, so the
          // SRAM registers the word's contents at this edge and the
          // data is visible next cycle.
          state <= S_ACT_SAMP;
        end

        S_ACT_SAMP: begin
          // The byte lands in its own element register (see the
          // generate block above), so no wide register is written here.
          if (act_idx == N_ACT-1) begin
            act_idx <= {IDX_W{1'b0}};
            wgt_idx <= {IDX_W{1'b0}};
            state   <= S_WGT_ADDR;
          end else begin
            act_idx <= act_idx + 1'b1;
            state   <= S_ACT_ADDR;
          end
        end

        S_WGT_ADDR: begin
          state <= S_WGT_SAMP;
        end

        S_WGT_SAMP: begin
          // The byte lands in its own element register.
          if (wgt_idx == N_WGT-1) begin
            state <= S_RUN;
          end else begin
            wgt_idx <= wgt_idx + 1'b1;
            state   <= S_WGT_ADDR;
          end
        end

        S_RUN: begin
          // The operands are in the registers now; pulse the MAC.
          mac_start <= 1'b1;
          state     <= S_WAIT;
        end

        S_WAIT: begin
          if (mac_done) begin
            state <= S_IDLE;
          end
        end

        default: state <= S_IDLE;
      endcase
    end
  end

  // The request is acknowledged the cycle the FSM takes it, which clears
  // the register file's request and the CTRL word's START bit.
  assign start_ack = (state == S_IDLE) && ctrl_start;

  /* ── the LPU block ───────────────────────────────────────────────── */

  wire signed [TILES_M*TILES_N*32-1:0] mac_acc_in;
  wire                              mac_done;

  // The incoming partial sums are zero: there is no accumulation across
  // tiles yet, because the output-stationary accumulation is the
  // scheduler's job.
  assign mac_acc_in = '0;

  pryzm_lpu_block #(
      .TILES_M(TILES_M),
      .TILES_N(TILES_N),
      .TILE_K (TILE_K),
      .PAR_K  (PAR_K),
      .BACKEND(BACKEND),
      .DEPTH  (DEPTH),
      .DATA_W (DATA_W),
      .ADDR_W (ADDR_W)
  ) u_lpu (
      .clk     (clk),
      .rst_n   (design_rst_n),
      .start   (mac_start),
      .act     (act_bus),
      .wgt     (wgt_bus),
      .acc_in  (mac_acc_in),
      .acc_out (mac_acc_out),
      .done    (mac_done),
      .mem_en  (mem_en),
      .mem_we  (mem_we),
      .mem_addr(mem_addr),
      .mem_din (mem_din),
      .mem_dout(mem_dout)
  );

  /*
   * The LEDs.
   *
   * PL_LED1 and PL_LED2 are active low.  They show the heartbeat, so
   * the board says whether the clock is running and the design is out
   * of reset.  LED1 is the fast blink (the counter's top bit) and LED2
   * is the slow one.
   *
   * The heartbeat is OR'd with the block's DONE so that a completed
   * tile shows up as a change on the LEDs.
   */
  assign status_valid = ~heartbeat[24] | lpu_done;   // PL_LED1, active low
  assign status_busy  = ~heartbeat[21];               // PL_LED2, active low

  // The signals the register file exposes that this top does not use
  // yet.  They are named so the netlist keeps them, rather than being
  // left dangling for the tools to prune silently.
  wire _unused_regs = &{1'b0, dim_m, dim_n, dim_k,
                        tile_addr, act_addr, out_addr, 1'b0};

endmodule

`default_nettype wire
