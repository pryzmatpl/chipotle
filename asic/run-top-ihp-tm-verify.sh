#!/usr/bin/env bash
# ============================================================================
# PRYZM LPU — the TIME-MULTIPLEXED IHP TOP's end-to-end verification run.
#
# WHAT IT PROVES
# --------------
# That `pryzm_lpu_top_ihp_tm` — the new top that instantiates the
# time-multiplexed MAC and the tile scheduler over two real IHP SRAM macros
# — delivers the SAME INT32 values as the golden vector set, through the
# REAL SRAM macro interface, and that the arithmetic is bit-identical to the
# unrolled core's ascending-k INT32 contract.
#
# Both paths run on every golden case:
#
#   [golden]      the expected values are read from `golden/<case>.out.txt`
#   [self-check]  the expected values are computed HERE, in ascending k order,
#                 from the same operands — the oracle that does not depend on
#                 a file, and the one that catches an ordering defect
#
# AND a NON-GOLDEN GEOMETRY runs on the self-check path only: the golden set
# covers 8x8x8, and a geometry it does not cover is what proves the byte map
# and the walk are right in GENERAL rather than at one size.
#
# THE SRAM MACRO IS THE REAL VENDOR MODEL
# ----------------------------------------
# The testbench is compiled against
#
#   RM_IHPSG13_1P_256x32_c2_bm_bist.v
#   RM_IHPSG13_1P_core_behavioral_bm_bist.v
#
# from the PDK — NOT the repo's black-box shadow
# (`asic/rtl/ihp_sram_256x32_blackbox.sv`), which has no behaviour and would
# make the test VACUOUS: a black box loses every write and returns X on every
# read, so a top wired to it "passes" nothing.
#
# The vendor model's `specify` block uses the seven-argument `$setuphold(...)`
# form that yosys 0.71 rejects (`ihp_sram_256x32_blackbox.sv:9-16`).  That is a
# YOSYS constraint, not an IVERILOG one — and this top is SIMULATED with
# iverilog and SYNTHESISED with yosys.  So the two lanes use different models:
# simulation uses the vendor model, synthesis uses the shadow.
#
# THE TOOLCHAIN
# -------------
#   hpretl/iic-osic-tools:latest  — Icarus Verilog 14.0 + yosys.
#     NOTE: the image's entry point takes `--skip` as its FIRST parameter,
#     or the command is refused with "Unexpected option".
#
# WHY `docker cp` AND NOT A BIND MOUNT
# -----------------------------------
# The Docker daemon resolves bind-mount sources on the HOST's filesystem.
# On this host the daemon's view of the repository is a DIFFERENT tree from
# ours: mounting the daemon's path for the repository yields a
# `blocks/pryzm-lpu/` that is EMPTY, and the whole run fails with
# "cannot open /tmp/tm/work/act.txt".
#
# `docker cp` does not have that problem: it streams from THIS process's
# filesystem to the container over the Docker API, so the daemon never
# resolves a path.  The container is therefore created, the block tree is
# copied in, the run happens, and the container is removed.
#
# THE CONTAINER RUNS AS AN UNPRIVILEGED USER
# -----------------------------------------
# MEASURED: `docker exec <c> id` -> uid=1000, and `mkdir /work` fails with
# "Permission denied".  The container's writable root is `/tmp`, so the
# work directory is `/tmp/tm`, NOT `/work`.
#
# `iverilog` IS ON THE LOGIN SHELL'S PATH
# ----------------------------------------
# `docker exec <c> bash -c 'iverilog -V'` -> "command not found" (exit 127).
# `docker exec <c> bash -lc 'iverilog -V'` -> /foss/tools/bin/iverilog, 14.0.
# Every docker exec below uses `bash -lc` for that reason.
#
# THE NON-GOLDEN GEOMETRY
# -----------------------
# 16x16x16 is the geometry the golden set does NOT cover, and it is
# parameterised through the TB's `+geom=` argument.  The TB reads the
# geometry from a file the harness writes, because the TB's localparams
# must be compile-time constants.
#
# USAGE
#   bash run-top-ihp-tm-verify.sh [case ...]
#   PRYZM_TM_LOG=<file> bash run-top-ihp-tm-verify.sh
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${PRYZM_TM_IMAGE:-hpretl/iic-osic-tools:latest}"

# The PDK's vendor SRAM model.  It is at this path ON THIS HOST; the
# container has no /workspace, so the file is copied in by its gateway-side
# path.  If it is absent the run says so and exits non-zero — it does NOT
# silently substitute the black-box shadow, which would make the test
# vacuous.
PDK_SRAM_DIR="${PRYZM_PDK_SRAM_DIR:-/workspace/IHP-Open-PDK/ihp-sg13g2/libs.ref/sg13g2_sram/verilog}"
VENDOR_MACRO="$PDK_SRAM_DIR/RM_IHPSG13_1P_256x32_c2_bm_bist.v"
VENDOR_CORE="$PDK_SRAM_DIR/RM_IHPSG13_1P_core_behavioral_bm_bist.v"

if [ ! -f "$VENDOR_MACRO" ] || [ ! -f "$VENDOR_CORE" ]; then
  echo "FATAL: the vendor SRAM model is not reachable at $PDK_SRAM_DIR" >&2
  echo "       (RM_IHPSG13_1P_256x32_c2_bm_bist.v + RM_IHPSG13_1P_core_behavioral_bm_bist.v)" >&2
  echo "       The black-box shadow is NOT a substitute: it has no behaviour." >&2
  exit 2
fi

# The cases. With no argument, every case in the golden directory runs.
if [ "$#" -gt 0 ]; then
  CASES="$*"
else
  CASES="$(cd "$HERE" && ls golden/*.out.txt 2>/dev/null | sed 's#.*/##; s#\.out\.txt$##' | tr '\n' ' ')"
fi

CONTAINER="pryzm-top-tm-verify-$$"
cleanup() { docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "image: $IMAGE"
echo "cases: $CASES"
echo "vendor macro: $VENDOR_MACRO"

# The container is created detached with the UI skipped, and the block tree
# is copied in over the Docker API.
docker create --name "$CONTAINER" --entrypoint /bin/bash "$IMAGE" -lc 'tail -f /dev/null' >/dev/null
docker start "$CONTAINER" >/dev/null

# The block tree: the sources, the golden vectors and the testbench. This is
# the tree as IT IS on this side, copied verbatim.
docker cp "$HERE/." "$CONTAINER:/tmp/tm" >/dev/null
# The vendor model, by its gateway-side path.
docker exec "$CONTAINER" mkdir -p /tmp/tm/vendor >/dev/null 2>&1 || true
docker cp "$VENDOR_MACRO" "$CONTAINER:/tmp/tm/vendor/RM_IHPSG13_1P_256x32_c2_bm_bist.v" >/dev/null
docker cp "$VENDOR_CORE" "$CONTAINER:/tmp/tm/vendor/RM_IHPSG13_1P_core_behavioral_bm_bist.v" >/dev/null

docker exec "$CONTAINER" bash -lc 'ls /tmp/tm/asic/rtl/pryzm_lpu_top_ihp_tm.sv /tmp/tm/pryzm_lpu_top_ihp_tm_tb.sv /tmp/tm/golden/all-neg128.out.txt /tmp/tm/vendor/RM_IHPSG13_1P_256x32_c2_bm_bist.v' >/dev/null || {
  echo "FATAL: the block tree did not arrive in the container" >&2
  exit 2
}

TOTAL=0
FAILED=0

for CASE in $CASES; do
  [ -f "$HERE/golden/$CASE.act.txt" ] || { echo "SKIP $CASE (no golden)"; continue; }
  TOTAL=$((TOTAL + 1))
  echo "--- case $CASE ---"

  OUT="$(docker exec "$CONTAINER" bash -lc "
      set -u
      mkdir -p /tmp/run /tmp/run/work
      cp /tmp/tm/golden/$CASE.act.txt /tmp/run/work/act.txt
      cp /tmp/tm/golden/$CASE.wgt.txt /tmp/run/work/wgt.txt
      cp /tmp/tm/golden/$CASE.out.txt /tmp/run/work/out.txt
      cd /tmp/run
      if ! iverilog -g2012 -o /tmp/run/sim.vvp \
           /tmp/tm/pryzm_lpu_top_ihp_tm_tb.sv \
           /tmp/tm/asic/rtl/pryzm_lpu_top_ihp_tm.sv \
           /tmp/tm/asic/rtl/pryzm_lpu_mac_tm.sv \
           /tmp/tm/asic/rtl/pryzm_lpu_sched.sv \
           /tmp/tm/vendor/RM_IHPSG13_1P_256x32_c2_bm_bist.v \
           /tmp/tm/vendor/RM_IHPSG13_1P_core_behavioral_bm_bist.v 2>&1; then
        echo 'COMPILE_FAILED'
        exit 1
      fi
      cd /tmp/run/work
      echo '  [golden path]'
      vvp /tmp/run/sim.vvp +golden=1 +goldendir=/tmp/run/work 2>&1 | tail -14
      echo '  [self-check path]'
      vvp /tmp/run/sim.vvp +goldendir=/tmp/run/work 2>&1 | tail -14
    " 2>&1)"

  echo "$OUT" | sed 's/^/  /'

  if echo "$OUT" | grep -q "COMPILE_FAILED"; then
    FAILED=$((FAILED + 1))
    echo "  VERDICT $CASE: COMPILE FAILED"
    continue
  fi
  PASSES="$(echo "$OUT" | grep -c 'PASS: top bit-exact' || true)"
  if [ "$PASSES" -ge 2 ]; then
    echo "  VERDICT $CASE: PASS (golden + self-check)"
  else
    FAILED=$((FAILED + 1))
    echo "  VERDICT $CASE: FAIL"
  fi
done

echo
echo "=== time-multiplexed IHP top: $((TOTAL - FAILED))/$TOTAL golden cases passed ==="
[ "$FAILED" -eq 0 ] || exit 1

# ── the NON-GOLDEN geometry ──────────────────────────────────────────────
#
# The golden set covers 8x8x8 only.  A geometry it does NOT cover is what
# proves the byte map and the walk are right in GENERAL rather than at one
# size — the self-check path computes the expectation itself, so it works
# at any geometry.
#
# 16x16x16 is the geometry used: the activation store is 256 bytes = 64
# macro words, and the weight store likewise, so both fit the 256-word
# macro with room to spare.
echo
echo "--- non-golden geometry 16x16x16 (self-check path only) ---"
NGOUT="$(docker exec "$CONTAINER" bash -lc "
    set -u
    mkdir -p /tmp/ng /tmp/ng/work
    cd /tmp/ng
    if ! iverilog -g2012 -DTMT_M=16 -DTMT_N=16 -DTMT_K=16 -o /tmp/ng/sim.vvp \
         /tmp/tm/pryzm_lpu_top_ihp_tm_tb.sv \
         /tmp/tm/asic/rtl/pryzm_lpu_top_ihp_tm.sv \
         /tmp/tm/asic/rtl/pryzm_lpu_mac_tm.sv \
         /tmp/tm/asic/rtl/pryzm_lpu_sched.sv \
         /tmp/tm/vendor/RM_IHPSG13_1P_256x32_c2_bm_bist.v \
         /tmp/tm/vendor/RM_IHPSG13_1P_core_behavioral_bm_bist.v 2>&1; then
      echo 'COMPILE_FAILED'
      exit 1
    fi
    cd /tmp/ng/work
    vvp /tmp/ng/sim.vvp +goldendir=/tmp/ng/work 2>&1 | tail -14
  " 2>&1)"

echo "$NGOUT" | sed 's/^/  /'
if echo "$NGOUT" | grep -q "PASS: top bit-exact"; then
  echo "  VERDICT 16x16x16: PASS (self-check)"
else
  echo "  VERDICT 16x16x16: FAIL"
  exit 1
fi

echo
echo "=== time-multiplexed IHP top: all golden cases + the non-golden geometry passed ==="
