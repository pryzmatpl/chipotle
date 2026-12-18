#!/usr/bin/env bash
# ============================================================================
# PRYZM LPU — the TIME-MULTIPLEXED MAC core's bit-exactness run.
#
# WHAT IT PROVES
# --------------
# That `pryzm_lpu_mac_tm` — one multiplier, reused — produces the SAME INT32
# values as the golden vector set: the same fixtures, the same expected
# numbers, the same tiles the UNROLLED block is held to.
#
# Both paths run on every case:
#
#   [golden]      the expected values are read from `golden/<case>.out.txt`
#   [self-check]  the expected values are computed HERE, in ascending k order,
#                 from the same operands — the oracle that does not depend on
#                 a file, and the one that catches an ordering defect
#
# The cycle count is reported, because TIME is the defining cost of the
# time-multiplexed block.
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
# resolves a path. The container is therefore created, the block tree is
# copied in, the run happens, and the container is removed.
#
# USAGE
#   bash run-mac-tm-verify.sh [case ...]
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${PRYZM_TM_IMAGE:-hpretl/iic-osic-tools:latest}"

# The cases. With no argument, every case in the golden directory runs.
if [ "$#" -gt 0 ]; then
  CASES="$*"
else
  CASES="$(cd "$HERE" && ls golden/*.out.txt 2>/dev/null | sed 's#.*/##; s#\.out\.txt$##' | tr '\n' ' ')"
fi

CONTAINER="pryzm-tm-verify-$$"
cleanup() { docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "image: $IMAGE"
echo "cases: $CASES"

# The container is created detached with the UI skipped, and the block tree
# is copied in over the Docker API.
docker create --name "$CONTAINER" --entrypoint /bin/bash "$IMAGE" -lc 'sleep 3600' >/dev/null
docker start "$CONTAINER" >/dev/null

# The block tree: the sources, the golden vectors and the testbench. This is
# the tree as IT IS on this side, copied verbatim.
docker cp "$HERE/." "$CONTAINER:/src" >/dev/null
docker exec "$CONTAINER" bash -lc 'ls /src/asic/rtl/pryzm_lpu_mac_tm.sv /src/pryzm_lpu_mac_tm_tb.sv /src/golden/all-neg128.out.txt' >/dev/null || {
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
      mkdir -p /tmp/tm /tmp/tm/work
      cp /src/golden/$CASE.act.txt /tmp/tm/work/act.txt
      cp /src/golden/$CASE.wgt.txt /tmp/tm/work/wgt.txt
      cp /src/golden/$CASE.out.txt /tmp/tm/work/out.txt
      cd /tmp/tm
      if ! iverilog -g2012 -o /tmp/tm/sim.vvp /src/pryzm_lpu_mac_tm_tb.sv /src/asic/rtl/pryzm_lpu_mac_tm.sv 2>&1; then
        echo 'COMPILE_FAILED'
        exit 1
      fi
      cd /tmp/tm/work
      echo '  [golden path]'
      vvp /tmp/tm/sim.vvp +golden=1 +goldendir=/tmp/tm/work 2>&1 | tail -8
      echo '  [self-check path]'
      vvp /tmp/tm/sim.vvp +goldendir=/tmp/tm/work 2>&1 | tail -8
    " 2>&1)"

  echo "$OUT" | sed 's/^/  /'

  if echo "$OUT" | grep -q "COMPILE_FAILED"; then
    FAILED=$((FAILED + 1))
    echo "  VERDICT $CASE: COMPILE FAILED"
    continue
  fi
  PASSES="$(echo "$OUT" | grep -c 'PASS: mac bit-exact' || true)"
  if [ "$PASSES" -ge 2 ]; then
    echo "  VERDICT $CASE: PASS (golden + self-check)"
  else
    FAILED=$((FAILED + 1))
    echo "  VERDICT $CASE: FAIL"
  fi
done

echo
echo "=== time-multiplexed MAC: $((TOTAL - FAILED))/$TOTAL cases passed ==="
[ "$FAILED" -eq 0 ] || exit 1
