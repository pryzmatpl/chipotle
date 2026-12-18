// PRYZM LPU — SRAM wrapper with two parameter-selected backends.
//
// Contract (the IR: docs/design/94655e0b-266a-4baf-8ab1-35fbf4c0c93d.md
// §3.2):
//
//   BACKEND = 0  — ASIC: the IHP SG13G2 one-port macro
//                   RM_IHPSG13_1P_8192x32_c4 (8192 words x 32 bit = 32 KiB),
//                   the same macro the repository's own system SRAM uses
//                   (src/devices/hardening-memory.ts:50).
//   BACKEND = 1  — FPGA: an inferred array, which the xc7 flow maps to
//                   RAMB36E1 block RAM.
//
// CYCLE SEMANTICS — the contract both backends implement identically:
//
//   en=0            idle   : nothing happens, dout HOLDS its previous value
//   en=1, we=0      read   : dout <= mem[addr], valid at the next rising edge
//   en=1, we=1      write  : mem[addr] <= din, and dout <= din (WRITE-THROUGH)
//
// The write-through rule is the VENDOR MACRO's own behaviour, read from
// RM_IHPSG13_1P_core_behavioral.v (IR §2.7): on a write with A_REN asserted
// the macro drives A_DOUT <= A_DIN in the same cycle.  The inferred backend
// therefore reads `we ? din : mem[addr]` and not `mem[addr]`; getting that
// wrong is invisible to a write-then-read test and is caught only by the
// differential test (V5).
//
// A_DLY is tied to 1'b1 because the vendor model contains an `initial` block
// and an `always @(A_DLY)` block that $stop if it is ever not 1'b1 (the
// vendor model, lines 44-60).  The shadow's A_DLY port therefore exists and
// is driven by this wrapper.
//
// The two backends live in a `generate` on the parameter, so `hierarchy
// -chparam BACKEND 0|1` selects exactly one and the other leaves no trace
// in the elaborated design (IR §5.3, sub-check C3c).

`default_nettype none

module pryzm_lpu_sram #(
  // 0 = ASIC (IHP macro), 1 = FPGA (inferred block RAM).
  parameter int BACKEND = 0,
  // Words.
  parameter int DEPTH   = 8192,
  // Bits per word.
  parameter int DATA_W  = 32,
  // Address bits.
  parameter int ADDR_W  = 13
) (
  input  logic                clk,
  input  logic                en,
  input  logic                we,
  input  logic [ADDR_W-1:0]   addr,
  input  logic [DATA_W-1:0]   din,
  output logic [DATA_W-1:0]   dout
);

  generate
    if (BACKEND == 0) begin : g_asic
      // One output net per macro (rule PHOTONIP_ADDRESS_001's neighbourhood,
      // and the pattern src/devices/hardening-memory.ts:41-53 uses): two
      // macros sharing one A_DOUT net would fight over it.
      RM_IHPSG13_1P_8192x32_c4 u_mem (
        .A_CLK (clk),
        .A_MEN (en),
        .A_WEN (we),
        .A_REN (en),
        .A_ADDR(addr),
        .A_DIN (din),
        .A_DLY (1'b1),
        .A_DOUT(dout)
      );
    end else begin : g_fpga
      // The inferred array.  `dout` HOLDS while en is low, because it is a
      // register and the only assignment is inside the `if (en)` branch.
      //
      // THE `REGISTER_NO_RESET` FINDINGS ON THIS BLOCK ARE CORRECT AS
      // OBSERVATIONS AND WRONG AS DEFECTS, and the reason is the contract:
      //
      //   * `mem` is a MEMORY ARRAY.  Resetting a memory would mean writing
      //     DEPTH words on every reset, and — worse — it would turn the
      //     array into a structure the BRAM inference cannot map.  A memory
      //     has no reset; its contents are undefined until written.
      //   * `dout` is the READ DATA OUT.  The contract (IR §3.2) is that
      //     `dout` HOLDS its previous value while `en` is low.  Resetting it
      //     would not change that contract, but it is not what the vendor
      //     macro does either: `A_DOUT` on the IHP macro is a plain output
      //     net with no reset, and the wrapper must not invent one.
      //
      // The ASIC branch has the same property for the same reason: the
      // macro's `A_DOUT` is not resettable, so the two backends agree.
      //
      // The lint rule cannot know this — it is a lexical rule over source
      // text, and it reports "a register in a clocked block with no reset
      // path" without knowing whether the signal is a memory.  The repo's
      // own note on every finding applies: "A finding is a static
      // observation, not a proof of a functional defect."
      logic [DATA_W-1:0] mem [0:DEPTH-1];

      always_ff @(posedge clk) begin
        if (en) begin
          if (we) mem[addr] <= din;
          dout <= we ? din : mem[addr];
        end
      end
    end
  endgenerate

endmodule

`default_nettype wire
