#!/bin/sh
# PRYZM LPU — the five verification runs (V1..V5), on the HOST.
#
#   V1 generic gates   — pryzm_lpu_generic.ys
#   V2 ASIC (shadows)  — pryzm_lpu_shadows.ys
#   V3 FPGA (xc7)      — pryzm_lpu_xc7.ys
#   V4 MAC bit-exactness (iverilog + vvp) against the golden vector set
#   V5 SRAM backend differential (iverilog + vvp) against the VENDOR model
#
# The toolchain lives on the host, not in the gateway container (the IR
# §2.1): the PDK path is the HOST's,
#
#   /home/piotro/IHP-Open-PDK/ihp-sg13g2/libs.ref/sg13g2_sram/verilog
#
# and not the container's /workspace path, which is empty.
#
# The two PROOFS are part of the run, not optional extras:
#
#   * `prove-guard.sh` injects a defect into a COPY of the MAC source and
#     shows the golden run reporting FAIL, then restores it.  Without that,
#     "the golden run passed" is compatible with "the golden run checks
#     nothing".
#   * the NEGATIVE CONTROL inside `host-verify-synth.sh` shows the memory
#     assertion failing on a design that DOES hold a memory.
#
# The logs land in ./logs and are committed as the evidence.
set -e
export PATH=/home/piotro/jtag-work/oss/oss-cad-suite/bin:$PATH
HERE=/home/piotro/.jaisiu/worktrees/wt-64b56206-d53dc866/packages/photonip/blocks/pryzm-lpu
P=/home/piotro/IHP-Open-PDK/ihp-sg13g2/libs.ref/sg13g2_sram/verilog
GOLDEN=$HERE/golden
cd "$HERE"
mkdir -p logs

echo "############ toolchain ############"
yosys -V
iverilog -V 2>/dev/null | head -1
echo

echo "############ V1: generic-gate synthesis ############"
set +e
yosys -p "script pryzm_lpu_generic.ys" > logs/v1-generic.log 2>&1
V1=$?
set -e
echo "V1 yosys_exit=$V1"
echo "V1 yosys-warning-lines=$(grep -c '^Warning' logs/v1-generic.log || true)"
echo "V1 lexer-warning-lines=$(grep -c 'Lexer warning' logs/v1-generic.log || true)"
echo "V1 abc-warning-lines=$(grep -c 'ABC: Warning' logs/v1-generic.log || true)"
echo "V1 check-assert-count=$(grep -c 'Found and reported 0 problems' logs/v1-generic.log || true)"
grep -E "Number of cells" logs/v1-generic.log | head -1
# The generic log is ~22 MB because ABC prints one "network is combinational"
# trace per chunk; the committed artefact is the gzipped log.
gzip -9 -f logs/v1-generic.log
echo

echo "############ V2 and V3: the backend builds, with the negative control ############"
sh host-verify-synth.sh
echo

echo "############ V4: RTL simulation, bit-exactness ############"
# The FULL vector set: every case file in the golden directory, with the
# count printed by the testbench and the count of case files present.
CASES=$(ls "$GOLDEN"/*.out.txt 2>/dev/null | sed 's|.*/||; s|\.out\.txt$||' | paste -sd, -)
NCASES=$(ls "$GOLDEN"/*.out.txt 2>/dev/null | wc -l)
echo "V4 golden cases present=$NCASES"
echo "V4 golden cases listed=$CASES"
iverilog -g2012 -o /tmp/pryzm-mac.vvp pryzm_lpu_mac_tb.sv pryzm_lpu_mac.sv > logs/v4-iverilog.log 2>&1
echo "V4 iverilog_exit=$?"
grep -iE "warning|error" logs/v4-iverilog.log | head -10 || true
vvp /tmp/pryzm-mac.vvp +golden="$GOLDEN" +cases="$CASES" > logs/v4-sim.log 2>&1
echo "V4 vvp_exit=$?"
cat logs/v4-sim.log
# The IR §4.5 requirement: the count of cases RUN must equal the count of
# case files PRESENT, and it must be non-zero.  A zero would be the
# signature of the substring defect the testbench now guards against.
V4RUN=$(grep -oE 'cases run: [0-9]+' logs/v4-sim.log | grep -oE '[0-9]+' | tail -1)
echo "V4 cases_run=$V4RUN cases_present=$NCASES"
if [ "$V4RUN" = "$NCASES" ] && [ "$V4RUN" -gt 0 ]; then
  echo "V4 COUNT CHECK: PASS (ran $V4RUN of $NCASES)"
else
  echo "V4 COUNT CHECK: FAIL (ran $V4RUN, present $NCASES)"
fi
echo "V4 fail-lines=$(grep -c '^FAIL' logs/v4-sim.log || true)"
echo

echo "############ V4b: the self-check path ############"
vvp /tmp/pryzm-mac.vvp > logs/v4-selfcheck.log 2>&1
echo "V4b vvp_exit=$?"
cat logs/v4-selfcheck.log
echo

echo "############ V5: SRAM backend differential (against the vendor model) ############"
iverilog -g2012 -o /tmp/pryzm-sram.vvp \
  pryzm_lpu_sram_diff_tb.sv pryzm_lpu_sram.sv \
  "$P/RM_IHPSG13_1P_8192x32_c4.v" "$P/RM_IHPSG13_1P_core_behavioral.v" \
  > logs/v5-iverilog.log 2>&1
echo "V5 iverilog_exit=$?"
grep -iE "warning|error" logs/v5-iverilog.log | head -10 || true
vvp /tmp/pryzm-sram.vvp > logs/v5-sim.log 2>&1
echo "V5 vvp_exit=$?"
cat logs/v5-sim.log
echo

echo "############ the PROOF: the golden run can fail ############"
sh prove-guard.sh
echo

echo "############ the logs ############"
ls -la logs/
echo "############ DONE ############"
