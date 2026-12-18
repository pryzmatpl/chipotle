// ============================================================================
// yosys/verilator-readable BLACK-BOX shadow of the sky130 SRAM macro
// sky130_sram_1kbyte_1rw1r_32x256_8.
//
// WHY THIS FILE EXISTS AND WHY IT IS ONLY A LINT-TIME DECLARATION
// ---------------------------------------------------------------------------
// The flow's FIRST step is Verilator's lint, and that step needs the macro
// MODULE to be visible. The flow reads the macro's PORTS from the LIBERTY
// view and yosys GENERATES its own blackbox stub
// (runs/<tag>/tmp/<hash>.bb.v), so this hand-written shadow is NOT handed
// to yosys. It is in `VERILOG_FILES` only.
//
// MEASURED (the IHP run, same flow, same image): when the shadow was also
// listed in `EXTRA_VERILOG_MODELS`, the linter's MODDUP check fired —
//
//     %Warning-MODDUP:
//       rtl/ihp_sram_256x32_blackbox.sv:61:8: Duplicate declaration of
//       module: 'RM_IHPSG13_1P_256x32_c2_bm_bist'
//
// because the macro was declared twice. The flow's own stub is generated
// later, during synthesis, so the two do not collide — the shadow is
// consumed by the LINT step only, and the stub by synthesis.
//
// THE MACRO NAME MUST EQUAL THE VENDOR'S, so that the synthesised netlist
// carries `sky130_sram_1kbyte_1rw1r_32x256_8` — the name that has to match
// the libs.ref/sky130_sram_macros/lef/sky130_sram_1kbyte_1rw1r_32x256_8.lef
// the placer reads.
//
// THE PORT LIST IS COPIED FROM THE VENDOR MODEL VERBATIM
// (libs.ref/sky130_sram_macros/verilog/sky130_sram_1kbyte_1rw1r_32x256_8.v):
//
//     module sky130_sram_1kbyte_1rw1r_32x256_8(
//       clk0, csb0, web0, wmask0, addr0, din0, dout0,
//       clk1, csb1, addr1, dout1, vccd1, vssd1);
//
// with NUM_WMASKS = 4, DATA_WIDTH = 32, ADDR_WIDTH = 8 (256 words of 32
// bit = 1 KiB). A mismatch between the shadow and the vendor is a
// compile-time error (port width), never a silent behavioural difference.
// ============================================================================

`timescale 1ns / 10ps
`default_nettype none

(* blackbox *)
module sky130_sram_1kbyte_1rw1r_32x256_8 (
    clk0,
    csb0,
    web0,
    wmask0,
    addr0,
    din0,
    dout0,
    clk1,
    csb1,
    addr1,
    dout1,
    vccd1,
    vssd1
);

    input       clk0;
    input       csb0;
    input       web0;
    input [3:0] wmask0;
    input [7:0] addr0;
    input [31:0] din0;
    output [31:0] dout0;

    input       clk1;
    input       csb1;
    input [7:0] addr1;
    output [31:0] dout1;

    input       vccd1;
    input       vssd1;

endmodule

`default_nettype wire
