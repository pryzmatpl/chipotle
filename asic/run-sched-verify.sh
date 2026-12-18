#!/usr/bin/env bash
# ============================================================================
# PRYZM LPU — the TILE SCHEDULER's verification run.
#
# WHAT IT PROVES
# --------------
# The scheduler is the block that turns the time-multiplexed core's area
# saving into a throughput number: it walks the tile grid, re-uses the
# resident weights across TILE_M activation rows, and accumulates each
# row's partial sums into the tile's running sum.
#
# It had NEVER BEEN SIMULATED. This is its first testbench and it found
# three defects in the block:
#
#   1. NO ERROR CODES. `err_q` was reset to 0 and never assigned: a
#      command whose M or N was not a multiple of the tile was ACCEPTED,
#      and then walked off the end of its own tile grid. A dimension that
#      is not a multiple of the tile has no defined edge behaviour.
#   2. `status[0]` WAS A LEVEL, NOT AN EDGE. The core holds its done high
#      while it holds the result. A scheduler that accumulates on every
#      cycle it is high counts the SAME ROW TWICE — the accumulator read
#      14 where the answer was 7.
#   3. The tiles_done counter and the accumulator were not observable
#      against a contract, because no contract existed.
#
# THE TOOLCHAIN
# -------------
#   hpretl/iic-osic-tools:latest  — Icarus Verilog 14.0.
#   The image's entry point takes `--skip` as its FIRST parameter, or the
#   command is refused with "Unexpected option".
#
# WHY `docker cp` AND NOT A BIND MOUNT
# -----------------------------------
# The Docker daemon resolves bind-mount sources on the HOST's filesystem,
# which is a different tree from this container's. `docker cp` streams
# over the Docker API so the daemon never resolves a path.
#
# USAGE
#   bash run-sched-verify.sh
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${PRYZM_TM_IMAGE:-hpretl/iic-osic-tools:latest}"
CONTAINER="pryzm-sched-verify-$$"
cleanup() { docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "image: $IMAGE"

docker create --name "$CONTAINER" --entrypoint /bin/bash "$IMAGE" -lc 'sleep 300' >/dev/null
docker start "$CONTAINER" >/dev/null

docker cp "$HERE/asic/rtl/pryzm_lpu_sched.sv" "$CONTAINER:/tmp/sched.sv" >/dev/null
docker cp "$HERE/pryzm_lpu_sched_tb.sv" "$CONTAINER:/tmp/sched_tb.sv" >/dev/null

OUT="$(docker exec "$CONTAINER" bash -lc '
  cd /tmp
  iverilog -g2012 -o s.vvp sched_tb.sv sched.sv 2>&1 | head -30 || { echo COMPILE_FAILED; exit 1; }
  vvp s.vvp 2>&1 | tail -20
' 2>&1)"

echo "$OUT" | sed 's/^/  /'

if echo "$OUT" | grep -q "COMPILE_FAILED"; then
  echo "VERDICT: COMPILE FAILED"
  exit 1
fi
if echo "$OUT" | grep -q "=== PASS: the tile scheduler"; then
  echo "VERDICT: PASS"
  exit 0
fi
echo "VERDICT: FAIL"
exit 1
