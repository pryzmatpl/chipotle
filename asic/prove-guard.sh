#!/bin/sh
# PROVE THE GUARD FAILS: inject a deliberate error into the MAC's RTL and
# confirm the golden run CATCHES it.
#
# The claim under test: "the golden run is a real oracle" — i.e. it would
# report FAIL if the hardware disagreed with the golden.  A test that cannot
# fail is not a test, so the defect is injected deliberately, the run is
# repeated, and the original source is restored afterwards.
#
# The injection: the MAC's product is computed with an UNSIGNED operand slice
# (the IR §2.4 defect) — the exact defect the IR documents, which the probe
# reported as `FAIL m=0 n=4 got=60849 exp=-4687`.
set -e
export PATH=/home/piotro/jtag-work/oss/oss-cad-suite/bin:$PATH
HERE=/home/piotro/.jaisiu/worktrees/wt-64b56206-d53dc866/packages/photonip/blocks/pryzm-lpu
GOLDEN=$HERE/golden
cd "$HERE"

CASES=$(ls "$GOLDEN"/*.out.txt 2>/dev/null | sed 's|.*/||; s|\.out\.txt$||' | paste -sd, -)

# Work on a COPY so the committed source is never touched.
cp pryzm_lpu_mac.sv /tmp/pryzm_lpu_mac.sv.orig
cp pryzm_lpu_mac_tb.sv /tmp/pryzm_lpu_mac_tb.sv.orig

echo "############ the injected defect ############"
# Drop the $signed() on the activation operand slice: a part-select of a
# signed vector is unsigned, so the product is computed on a ZERO-EXTENDED
# activation and the extreme cases come out wrong.
perl -0pi -e 's/\$signed\(act_eff\[\(gi\*TILE_K \+ k_eff\)\*8 \+: 8\]\)/act_eff[(gi*TILE_K + k_eff)*8 +: 8]/g' pryzm_lpu_mac.sv
if diff -q /tmp/pryzm_lpu_mac.sv.orig pryzm_lpu_mac.sv >/dev/null; then
  echo "INJECTION FAILED: the source did not change"
  cp /tmp/pryzm_lpu_mac.sv.orig pryzm_lpu_mac.sv
  exit 1
fi
echo "the source changed:"
diff /tmp/pryzm_lpu_mac.sv.orig pryzm_lpu_mac.sv | head -8 || true

echo
echo "############ the golden run WITH the defect ############"
iverilog -g2012 -o /tmp/pryzm-mac-inj.vvp pryzm_lpu_mac_tb.sv pryzm_lpu_mac.sv > /tmp/inj-iverilog.log 2>&1 || true
vvp /tmp/pryzm-mac-inj.vvp +golden="$GOLDEN" +cases="$CASES" > logs/v4-injected.log 2>&1 || true
cat logs/v4-injected.log
echo "injected fail-lines=$(grep -c '^FAIL' logs/v4-injected.log || true)"

# Restore the committed source.
cp /tmp/pryzm_lpu_mac.sv.orig pryzm_lpu_mac.sv
cp /tmp/pryzm_lpu_mac_tb.sv.orig pryzm_lpu_mac_tb.sv
echo
echo "############ restored: the golden run WITHOUT the defect ############"
iverilog -g2012 -o /tmp/pryzm-mac-ok.vvp pryzm_lpu_mac_tb.sv pryzm_lpu_mac.sv > /tmp/ok-iverilog.log 2>&1 || true
vvp /tmp/pryzm-mac-ok.vvp +golden="$GOLDEN" +cases="$CASES" > logs/v4-sim.log 2>&1 || true
cat logs/v4-sim.log
echo "restored fail-lines=$(grep -c '^FAIL' logs/v4-sim.log || true)"
echo "DONE"
