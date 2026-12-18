// Flat-port AXI4-Lite register file for full-die synthesis.
//
// The registers are as wide as the bus: a register file whose registers are
// narrower than the bus would silently drop the upper half of every write,
// and the device's software would read back zeros.
module photonip_axi_regfile_flat #(
  parameter int NREGS = 256,
  parameter int ADDR_W = 64,
  parameter int DATA_W = 64
) (
  input  logic clk,
  input  logic rst_n,
  input  logic [ADDR_W-1:0] s_awaddr,
  input  logic [2:0]        s_awprot,
  input  logic              s_awvalid,
  output logic              s_awready,
  input  logic [DATA_W-1:0] s_wdata,
  input  logic [DATA_W/8-1:0] s_wstrb,
  input  logic              s_wvalid,
  output logic              s_wready,
  output logic [1:0]        s_bresp,
  output logic              s_bvalid,
  input  logic              s_bready,
  input  logic [ADDR_W-1:0] s_araddr,
  input  logic [2:0]        s_arprot,
  input  logic              s_arvalid,
  output logic              s_arready,
  output logic [DATA_W-1:0] s_rdata,
  output logic [1:0]        s_rresp,
  output logic              s_rvalid,
  input  logic              s_rready
);
  logic [DATA_W-1:0] regs [0:NREGS-1];
  logic aw_pending, w_pending;
  logic [ADDR_W-1:0] awaddr_lat;
  logic [DATA_W-1:0] wdata_lat;
  logic bvalid_q, rvalid_q;
  logic [DATA_W-1:0] rdata_q;

  always_comb begin
    s_awready = !aw_pending;
    s_wready  = !w_pending;
    s_bvalid  = bvalid_q;
    s_bresp   = 2'b00;
    s_arready = !rvalid_q;
    s_rvalid  = rvalid_q;
    s_rdata   = rdata_q;
    s_rresp   = 2'b00;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      aw_pending <= 1'b0;
      w_pending  <= 1'b0;
      bvalid_q   <= 1'b0;
      rvalid_q   <= 1'b0;
      awaddr_lat <= {ADDR_W{1'b0}};
      wdata_lat  <= {DATA_W{1'b0}};
      for (int i = 0; i < NREGS; i++) regs[i] <= {DATA_W{1'b0}};
    end else begin
      if (s_awvalid && s_awready) begin
        awaddr_lat <= s_awaddr;
        aw_pending <= 1'b1;
      end
      if (s_wvalid && s_wready) begin
        wdata_lat <= s_wdata;
        w_pending <= 1'b1;
      end
      if (aw_pending && w_pending) begin
        regs[awaddr_lat[11:2] % NREGS] <= wdata_lat;
        aw_pending <= 1'b0;
        w_pending  <= 1'b0;
        bvalid_q   <= 1'b1;
      end
      if (bvalid_q && s_bready) bvalid_q <= 1'b0;
      if (s_arvalid && s_arready) begin
        rdata_q  <= regs[s_araddr[11:2] % NREGS];
        rvalid_q <= 1'b1;
      end
      if (rvalid_q && s_rready) rvalid_q <= 1'b0;
    end
  end
endmodule
