// PRYZM LPU — yosys-readable shadow of the IHP SG13G2 one-port SRAM macro.
//
// WHY THIS FILE EXISTS
//
// The PDK's own model (RM_IHPSG13_1P_8192x32_c4.v) carries a `specify`
// block whose 7-argument $setuphold(...) uses empty positional arguments:
//
//   $setuphold(posedge A_CLK &&& A_MEN, negedge A_WEN, 1.0 ,1.0, notifier,,,A_CLK_DELAY, A_WEN_DELAY);
//
// The yosys 0.71 Verilog frontend rejects it (IR §2.2):
//
//   ./RM_IHPSG13_1P_8192x32_c4.v:112: ERROR: syntax error, unexpected ','
//
// which is a FRONTEND rejection: the file does not elaborate at all, so the
// ASIC backend cannot be synthesised from the vendor model.
//
// This shadow keeps the PORT LIST and nothing else.  It is a synthesis black
// box: yosys keeps the instance and does not try to model the array, so
// (a) the ASIC build contains the macro and no behavioural memory, and
// (b) the macro can never leak a `$mem` into the build.
//
// The alternative remedy — stripping the `specify` block with sed — is
// deliberately NOT used: that keeps a behavioural SRAM_1P_behavioral inside
// the macro, which is the correct simulation model but is not what an ASIC
// netlist should contain, and it risks the "behavioural memory leaked into
// the ASIC build" failure the acceptance criteria name.
//
// PORT AGREEMENT WITH THE VENDOR MODEL
//
// The port list below is copied EXACTLY from the vendor model
// (RM_IHPSG13_1P_8192x32_c4.v:24-42): A_CLK, A_MEN, A_WEN, A_REN, A_ADDR
// [12:0], A_DIN [31:0], A_DLY, A_DOUT [31:0].  A width mismatch between the
// shadow and the vendor model is a COMPILE-TIME error, not a silent
// behavioural difference: iverilog reports it as
//
//   warning: Port 5 (A_ADDR) of module RM_IHPSG13_1P_8192x32_c4 expects 13 bit(s), given 10.
//
// and the committed simulation log must show that warning ABSENT.
//
// The vendor model — not this shadow — is what the simulation uses, so the
// simulation proves the vendor semantics and the shadow is used only for
// synthesis.

`default_nettype none

(* blackbox *)
module RM_IHPSG13_1P_8192x32_c4 (
    A_CLK,
    A_MEN,
    A_WEN,
    A_REN,
    A_ADDR,
    A_DIN,
    A_DLY,
    A_DOUT
);
    input        A_CLK;
    input        A_MEN;
    input        A_WEN;
    input        A_REN;
    input  [12:0] A_ADDR;
    input  [31:0] A_DIN;
    input        A_DLY;
    output [31:0] A_DOUT;

    // A black box has no body, so there is nothing here for synthesis to
    // elaborate — but the repository's static lint (rule
    // OUTPUT_NEVER_ASSIGNED) reads the SOURCE and would otherwise report
    // the output port as undriven.  The tie-off keeps the gate honest about
    // what this file is: a declaration of the macro's ports, whose OUTPUT is
    // produced by the macro.  yosys does not elaborate the body of a
    // `(* blackbox *)` module, so this assign contributes no cell.
    assign A_DOUT = 32'h0;
endmodule

`default_nettype wire
