// PRYZM LPU — the block top: the tiled MAC array plus the two-backend SRAM
// wrapper, wired so that the block can be synthesised and simulated as one
// thing.
//
// This is the top level the three synthesis runs use:
//
//   V1  generic gates   — top = pryzm_lpu_block, SRAM BACKEND=1
//   V2  ASIC (shadows)  — top = pryzm_lpu_block, SRAM BACKEND=0
//   V3  FPGA (xc7)      — top = pryzm_lpu_block, SRAM BACKEND=1
//
// The MAC and the SRAM are separate blocks here on purpose: the IR scopes
// the MAC array and the SRAM wrapper, and does NOT specify the interconnect
// that would fetch the operands from the SRAM into the array (that belongs
// to the scheduler/register-map layer, unit f532af15).  The memory port is
// therefore exposed on the top, and this file makes no claim about how the
// operands are fetched.
//
// The SRAM's BACKEND is a parameter here so that one source tree serves all
// three builds and `hierarchy -chparam BACKEND 0|1` selects exactly one
// backend.

`default_nettype none

module pryzm_lpu_block #(
  parameter int TILES_M = 8,
  parameter int TILES_N = 8,
  parameter int TILE_K  = 8,
  parameter int PAR_K   = 1,
  // 0 = ASIC (IHP macro), 1 = FPGA (inferred block RAM).
  parameter int BACKEND = 0,
  parameter int DEPTH   = 8192,
  parameter int DATA_W  = 32,
  parameter int ADDR_W  = 13
) (
  input  logic                                       clk,
  input  logic                                       rst_n,
  input  logic                                       start,
  input  logic signed [TILES_M*TILE_K*8-1:0]         act,
  input  logic signed [TILES_N*TILE_K*8-1:0]         wgt,
  input  logic signed [TILES_M*TILES_N*32-1:0]       acc_in,
  output logic signed [TILES_M*TILES_N*32-1:0]       acc_out,
  output logic                                       done,

  // The SRAM's port, exposed on the top.
  input  logic                                       mem_en,
  input  logic                                       mem_we,
  input  logic [ADDR_W-1:0]                          mem_addr,
  input  logic [DATA_W-1:0]                          mem_din,
  output logic [DATA_W-1:0]                          mem_dout
);

  pryzm_lpu_mac #(
    .TILES_M(TILES_M),
    .TILES_N(TILES_N),
    .TILE_K (TILE_K),
    .PAR_K  (PAR_K)
  ) u_mac (
    .clk    (clk),
    .rst_n  (rst_n),
    .start  (start),
    .act    (act),
    .wgt    (wgt),
    .acc_in (acc_in),
    .acc_out(acc_out),
    .done   (done)
  );

  pryzm_lpu_sram #(
    .BACKEND(BACKEND),
    .DEPTH  (DEPTH),
    .DATA_W (DATA_W),
    .ADDR_W (ADDR_W)
  ) u_sram (
    .clk (clk),
    .en  (mem_en),
    .we  (mem_we),
    .addr(mem_addr),
    .din (mem_din),
    .dout(mem_dout)
  );

endmodule

`default_nettype wire
