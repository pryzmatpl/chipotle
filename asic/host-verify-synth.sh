#!/bin/sh
# PRYZM LPU — the ASIC (V2) and FPGA (V3) synthesis runs, PLUS the proof
# that the memory assertions have teeth.
#
# WHY THE PROOF IS PART OF THE RUN
#
# The IR §5.3 criterion rests on `select -assert-none t:$mem`.  MEASURED:
# that assertion is VACUOUS after `synth` — `memory_map` has already
# converted every memory into `$memrd`/`$memwr_v2` and then into BRAMs or
# flip-flops, so a `t:$mem` selection matches ZERO objects on EVERY
# design, including one that holds an unpacked array.
#
# A gate that cannot fail proves nothing, so this script runs a NEGATIVE
# CONTROL: the same assertion against a design that DOES hold a memory.  If
# that control passes, the assertion is not asserting anything and the run
# is reported as a failure rather than as evidence.
set -e
export PATH=/home/piotro/jtag-work/oss/oss-cad-suite/bin:$PATH
HERE=/home/piotro/.jaisiu/worktrees/wt-64b56206-d53dc866/packages/photonip/blocks/pryzm-lpu
cd "$HERE"

echo "############ the NEGATIVE CONTROL: the assertion must FAIL on a live array ############"
cat > /tmp/mem_probe.sv <<'EOF'
`default_nettype none
module mem_probe (
  input  logic       clk,
  input  logic [3:0] we,
  input  logic [7:0] d,
  input  logic [3:0] a,
  output logic [7:0] q
);
  logic [7:0] mem [0:15];
  always_ff @(posedge clk) begin
    if (we) mem[a] <= d;
    q <= mem[a];
  end
endmodule
`default_nettype wire
EOF
cat > /tmp/mem_probe.ys <<'EOF'
read_verilog -sv /tmp/mem_probe.sv
hierarchy -check -top mem_probe
proc
opt_clean
select -assert-none t:$mem t:$mem_v2 t:$memrd t:$memwr_v2
EOF
set +e
yosys -p "script /tmp/mem_probe.ys" > logs/v-select-negative.log 2>&1
NEG=$?
set -e
echo "negative-control exit=$NEG"
grep -E "ERROR|Assert" logs/v-select-negative.log | head -3 || true
if [ "$NEG" -eq 0 ]; then
  echo "NEGATIVE CONTROL: FAIL — the assertion passed on a design WITH a memory; it asserts nothing."
  echo "The criterion's memory gate would be vacuous; NOT reported as a pass."
  exit 1
fi
echo "NEGATIVE CONTROL: PASS — the assertion FAILED on a design with a memory, so it has teeth."
echo

echo "############ V2: ASIC-backend synthesis (shadows) ############"
set +e
yosys -p "script pryzm_lpu_shadows.ys" > logs/v2-asic.log 2>&1
V2=$?
set -e
echo "V2 yosys_exit=$V2"
echo "V2 yosys-warning-lines=$(grep -c '^Warning' logs/v2-asic.log || true)"
echo "V2 lexer-warning-lines=$(grep -c 'Lexer warning' logs/v2-asic.log || true)"
echo "V2 abc-warning-lines=$(grep -c 'ABC: Warning' logs/v2-asic.log || true)"
echo "V2 check-assert-count=$(grep -c 'Found and reported 0 problems' logs/v2-asic.log || true)"
echo "V2 backend cells:"
grep -E '^\s+[0-9]+\s+(RM_IHPSG13_1P|RAMB)' logs/v2-asic.log | tail -4 || true
echo "V2 sequential cells (an array leak would be 262144 DFFs):"
grep -E '^\s+[0-9]+\s+\$_(S)?DFF' logs/v2-asic.log | tail -4 || true
gzip -9 -f logs/v2-asic.log
echo

echo "############ V3: FPGA-backend synthesis (xc7) ############"
set +e
yosys -p "script pryzm_lpu_xc7.ys" > logs/v3-fpga.log 2>&1
V3=$?
set -e
echo "V3 yosys_exit=$V3"
echo "V3 yosys-warning-lines=$(grep -c '^Warning' logs/v3-fpga.log || true)"
echo "V3 lexer-warning-lines=$(grep -c 'Lexer warning' logs/v3-fpga.log || true)"
echo "V3 abc-warning-lines=$(grep -c 'ABC: Warning' logs/v3-fpga.log || true)"
echo "V3 check-assert-count=$(grep -c 'Found and reported 0 problems' logs/v3-fpga.log || true)"
echo "V3 backend cells:"
grep -E '^\s+[0-9]+\s+\\\$paramod.*(RAMB18E1|RAMB36E1)' logs/v3-fpga.log | tail -4 || true
grep -E '^\s+[0-9]+\s+DSP48E1' logs/v3-fpga.log | tail -2 || true
gzip -9 -f logs/v3-fpga.log
echo
echo "############ DONE ############"
