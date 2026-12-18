// PRYZM LPU — the SRAM backend differential testbench (verification run V5).
//
// THE VERDICT
//
//   PASS: sram backends agree
//
// WHAT IT PROVES
//
// The two backends of `pryzm_lpu_sram` — the IHP macro (BACKEND=0) and the
// inferred array (BACKEND=1) — are BIT-IDENTICAL under the same stimulus.
//
// This is the only test that can catch a write-through bug: the vendor
// macro drives A_DOUT <= A_DIN in the same cycle as a write with A_REN
// asserted (the IR §2.7 quotes the vendor model), so the inferred backend
// must read `we ? din : mem[addr]` and not `mem[addr]`.  A test that only
// writes and then reads never sees the difference.
//
// The ASIC backend is instantiated against the VENDOR model, not the
// synthesis shadow, so the simulation proves the vendor's semantics and the
// shadow's port list is checked by the compiler (a width mismatch is a
// warning, and the committed log must show it absent).
//
// The differential is checked in TWO ways:
//   1. cycle by cycle, inside the DUT, so a divergence is caught on the
//      cycle it happens; and
//   2. against an independent expectation, so the two backends cannot agree
//      on the WRONG thing (which is what would happen if the vendor model
//      were replaced by the shadow in this test).

`timescale 1ns/1ps
`default_nettype none

module pryzm_lpu_sram_diff_tb;

  // The REFERENCE geometry, which is the macro's own: the IHP part is
  // 8192 words x 32 bits with a 13-bit address, so the wrapper's ADDR_W must
  // be 13 for the ASIC backend to connect with no port-width warning.
  //
  // This is why the differential uses the reference geometry and not a
  // smaller one: with ADDR_W=10, iverilog reports
  //   warning: Port 5 (A_ADDR) of module RM_IHPSG13_1P_8192x32_c4 expects 13 bit(s), given 10.
  // and the committed log must show that warning ABSENT (IR §5.3).  The
  // address width is a MACRO property, not a free parameter.
  localparam int DEPTH  = 8192;
  localparam int DATA_W = 32;
  localparam int ADDR_W = 13;

  logic clk = 1'b0;
  logic en = 1'b0;
  logic we = 1'b0;
  logic [ADDR_W-1:0] addr = '0;
  logic [DATA_W-1:0] din = '0;

  logic [DATA_W-1:0] dout_asic;
  logic [DATA_W-1:0] dout_fpga;

  always #5 clk = ~clk;

  // The ASIC backend, against the vendor model.
  pryzm_lpu_sram #(
    .BACKEND(0),
    .DEPTH  (DEPTH),
    .DATA_W (DATA_W),
    .ADDR_W (ADDR_W)
  ) u_asic (
    .clk (clk),
    .en  (en),
    .we  (we),
    .addr(addr),
    .din (din),
    .dout(dout_asic)
  );

  // The FPGA backend, the inferred array.
  pryzm_lpu_sram #(
    .BACKEND(1),
    .DEPTH  (DEPTH),
    .DATA_W (DATA_W),
    .ADDR_W (ADDR_W)
  ) u_fpga (
    .clk (clk),
    .en  (en),
    .we  (we),
    .addr(addr),
    .din (din),
    .dout(dout_fpga)
  );

  integer errors = 0;
  integer i;
  logic [DATA_W-1:0] expected;

  // The cycle-by-cycle differential: the two backends must never disagree.
  //
  // The clocked block only REGISTERS a mismatch (non-blocking assignments,
  // rule BLOCKING_IN_SEQUENTIAL); the `initial` block reports it.  That
  // keeps the check sampling the same way on every cycle without mutating
  // a shared counter from a clocked process.
  logic              mismatch_q = 1'b0;
  logic [DATA_W-1:0] mismatch_asic_q = '0;
  logic [DATA_W-1:0] mismatch_fpga_q = '0;
  logic [ADDR_W-1:0] mismatch_addr_q = '0;
  logic              mismatch_we_q = 1'b0;

  always @(posedge clk) begin
    #1;
    if (en && (dout_asic !== dout_fpga) && !mismatch_q) begin
      mismatch_q      <= 1'b1;
      mismatch_asic_q <= dout_asic;
      mismatch_fpga_q <= dout_fpga;
      mismatch_addr_q <= addr;
      mismatch_we_q   <= we;
    end
  end

  // A write.  The expected result is the WRITE-THROUGH value.
  task automatic do_write(input logic [ADDR_W-1:0] a, input logic [DATA_W-1:0] d);
    begin
      @(negedge clk);
      en = 1'b1; we = 1'b1; addr = a; din = d;
      @(posedge clk); #1;
      expected = d;
      if (dout_asic !== expected) begin
        $display("FAIL write-through asic a=%0d got=%h exp=%h", a, dout_asic, expected);
        errors = errors + 1;
      end
      if (dout_fpga !== expected) begin
        $display("FAIL write-through fpga a=%0d got=%h exp=%h", a, dout_fpga, expected);
        errors = errors + 1;
      end
      @(negedge clk);
      we = 1'b0;
    end
  endtask

  // A read.  The expected result is the last value written to that
  // address.
  task automatic do_read(input logic [ADDR_W-1:0] a, input logic [DATA_W-1:0] exp);
    begin
      @(negedge clk);
      en = 1'b1; we = 1'b0; addr = a; din = '0;
      @(posedge clk); #1;
      if (dout_asic !== exp) begin
        $display("FAIL read asic a=%0d got=%h exp=%h", a, dout_asic, exp);
        errors = errors + 1;
      end
      if (dout_fpga !== exp) begin
        $display("FAIL read fpga a=%0d got=%h exp=%h", a, dout_fpga, exp);
        errors = errors + 1;
      end
    end
  endtask

  initial begin
    $display("sram differential geometry: DEPTH=%0d DATA_W=%0d ADDR_W=%0d",
             DEPTH, DATA_W, ADDR_W);
    repeat (3) @(posedge clk);

    // Write-through, then read back.
    do_write(13'd5, 32'hDEADBEEF);
    do_read(13'd5, 32'hDEADBEEF);
    do_write(13'd1023, 32'h00000001);
    do_read(13'd1023, 32'h00000001);
    do_write(13'd0, 32'hFFFFFFFF);
    do_read(13'd0, 32'hFFFFFFFF);

    // A write to an address and a read back of it.  Note that this is a
    // ONE-PORT memory: there is a single address, so "read-during-write of
    // a different address" is not a thing it can do.  The write-through
    // case the two backends must agree on is the single-address one, and it
    // is checked inside do_write (below) on every write: both backends must
    // drive the written value onto dout in the SAME cycle.
    do_write(13'd7, 32'h12345678);
    do_read(13'd7, 32'h12345678);

    // A burst of writes and reads over a spread of addresses, so the two
    // backends are compared on many words rather than three.
    for (i = 0; i < 64; i = i + 1) begin
      do_write(i*13 % DEPTH, 32'hA5000000 + i);
    end
    for (i = 0; i < 64; i = i + 1) begin
      do_read(i*13 % DEPTH, 32'hA5000000 + i);
    end

    // Idle: dout must HOLD its previous value.
    @(negedge clk);
    en = 1'b0;
    repeat (3) @(posedge clk); #1;
    if (dout_asic !== 32'hA500003F) begin
      $display("FAIL hold asic got=%h", dout_asic); errors = errors + 1;
    end
    if (dout_fpga !== 32'hA500003F) begin
      $display("FAIL hold fpga got=%h", dout_fpga); errors = errors + 1;
    end

    // The clocked differential flagged a divergence, if it ever did.
    if (mismatch_q) begin
      $display("FAIL diverge we=%0b addr=%0d asic=%h fpga=%h",
               mismatch_we_q, mismatch_addr_q, mismatch_asic_q, mismatch_fpga_q);
      errors = errors + 1;
    end

    if (errors == 0) begin
      $display("PASS: sram backends agree");
    end else begin
      $display("FAIL: %0d errors", errors);
    end
    $finish;
  end

endmodule

`default_nettype wire
