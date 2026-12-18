// The M extension, one step at a time.
//
// A 64-bit multiply and divide computed combinationally is 64 subtract stages
// deep: at 130 nm that is a 390 ns path, and the die runs at 3 MHz. The
// arithmetic here takes the same 64 steps, but one per clock: the path
// through the unit is a single 64-bit add or subtract, so the clock is set by
// the adder and the operation takes 64 cycles.
//
// The behaviour is the architecture's, not the implementation's: the
// interpreter comparison (`photonip rtl-sim`) checks every register and the
// signature, so a divergence here is a defect in one of the two. Only the
// latency changes.
//
// The kinds:
//   0 MUL    1 MULH   2 MULHSU   3 MULHU
//   4 DIV    5 DIVU   6 REM       7 REMU
module photonip_rv64_m_unit #(
  parameter int XLEN = 64
) (
  input  logic clk,
  input  logic rst_n,
  input  logic start,
  input  logic [2:0] kind,
  input  logic [XLEN-1:0] a,
  input  logic [XLEN-1:0] b,
  output logic done,
  output logic [XLEN-1:0] result
);
  typedef enum logic [2:0] { U_IDLE, U_MUL, U_DIV, U_FINISH } ustate_t;
  ustate_t ustate;

  logic [2*XLEN-1:0] acc;          // the product
  logic [XLEN-1:0] mul_a, mul_b;    // the multiplicand and the multiplier
  logic [XLEN:0]   rem;           // the remainder: one bit wider, because the
                                   // shifted value can reach twice the divisor
  logic [XLEN-1:0] quo, div_a, div_b; // the divider's working set
  logic [XLEN-1:0] abs_a, abs_b;    // the magnitudes, for the signed division
  // The divider's shifted value. It is a COMBINATION of two registers —
  // `rem` and `div_a` — and it is read only inside the U_DIV state, so it
  // is a WIRE and not a register.
  //
  // It was a module-level `logic` written with a blocking assignment inside
  // an `always_ff`. That is a Verilog race (two processes would have to
  // agree about when it changes), and it is illegal SystemVerilog: the
  // LRM forbids a blocking assignment to a variable in an `always_ff`, and
  // Verilator rejects it outright. The lint rule BLOCKING_IN_SEQUENTIAL
  // caught it, and it was an ERROR that stopped the RTL simulation gate
  // before the gate could run.
  //
  // A wire is the same value by construction: at the clock edge `rem` and
  // `div_a` still hold the values the division step needs, and the
  // nonblocking updates to them happen afterwards — exactly as the blocking
  // assignment behaved.
  wire  [XLEN:0] shifted = {rem[XLEN-1:0], div_a[XLEN-1]};
  logic [5:0] counter;
  logic [2:0] kind_q;

  // The magnitudes: the negation of the most negative value is itself, which
  // is the magnitude 2^63 in an unsigned register — the same bit pattern the
  // unsigned division needs, and the one that makes the overflow case fall
  // out of the correction.
  assign abs_a = a[XLEN-1] ? (~a + 1'b1) : a;
  assign abs_b = b[XLEN-1] ? (~b + 1'b1) : b;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ustate  <= U_IDLE;
      counter <= '0;
      kind_q  <= '0;
      acc     <= '0;
      mul_a   <= '0;
      mul_b   <= '0;
      rem     <= '0;
      quo     <= '0;
      div_a   <= '0;
      div_b   <= '0;
      done    <= 1'b0;
      result  <= '0;
    end else begin
      done <= 1'b0;
      case (ustate)
        U_IDLE: begin
          if (start) begin
            kind_q  <= kind;
            counter <= '0;
            if (kind <= 3'd3) begin
              // The multiplies: the unsigned product, with the signed high
              // halves corrected at the end.
              acc   <= '0;
              mul_a <= a;
              mul_b <= b;
              ustate <= U_MUL;
            end else begin
              // The divisions: the signed ones divide the magnitudes and
              // correct the sign afterwards.
              rem   <= '0;
              quo   <= '0;
              div_a <= (kind == 3'd4 || kind == 3'd6) ? abs_a : a;
              div_b <= (kind == 3'd4 || kind == 3'd6) ? abs_b : b;
              ustate <= U_DIV;
            end
          end
        end

        U_MUL: begin
          // One shift and add per cycle. The 64th step's add is in the
          // registers a cycle later, which is why there is a finish state.
          if (mul_b[0]) acc <= acc + {{XLEN{1'b0}}, mul_a};
          mul_a <= mul_a << 1;
          mul_b <= mul_b >> 1;
          counter <= counter + 6'd1;
          if (counter == 6'd63) ustate <= U_FINISH;
        end

        U_DIV: begin
          // A restoring division: shift the remainder in, subtract the
          // divisor if it fits, and shift the quotient bit in.
          // `shifted` is a wire (see its declaration), so there is nothing
          // to assign here — the combination is the value.
          div_a <= {div_a[XLEN-2:0], 1'b0};
          if (shifted >= {1'b0, div_b}) begin
            rem <= shifted - {1'b0, div_b};
            quo <= {quo[XLEN-2:0], 1'b1};
          end else begin
            rem <= shifted;
            quo <= {quo[XLEN-2:0], 1'b0};
          end
          counter <= counter + 6'd1;
          if (counter == 6'd63) ustate <= U_FINISH;
        end

        U_FINISH: begin
          ustate <= U_IDLE;
          done    <= 1'b1;
          case (kind_q)
            3'd0: result <= acc[XLEN-1:0];
            3'd1: result <= acc[2*XLEN-1:XLEN] - (a[XLEN-1] ? b : {XLEN{1'b0}})
                                              - (b[XLEN-1] ? a : {XLEN{1'b0}});
            3'd2: result <= acc[2*XLEN-1:XLEN] - (a[XLEN-1] ? b : {XLEN{1'b0}});
            3'd3: result <= acc[2*XLEN-1:XLEN];
            3'd4, 3'd5: result <= (div_b == '0)
                            ? {XLEN{1'b1}}
                            : ((a[XLEN-1] != b[XLEN-1]) ? (~quo + 1'b1) : quo);
            3'd6: result <= (div_b == '0) ? a : (a[XLEN-1] ? (~rem[XLEN-1:0] + 1'b1) : rem[XLEN-1:0]);
            default: result <= (div_b == '0) ? a : rem[XLEN-1:0];
          endcase
        end

        default: ustate <= U_IDLE;
      endcase
    end
  end
endmodule
