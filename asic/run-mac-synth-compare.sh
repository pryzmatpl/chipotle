#!/usr/bin/env bash
# ============================================================================
# PRYZM LPU — ASIC synthesis: the UNROLLED core vs the TIME-MULTIPLEXED core.
#
# WHAT IT MEASURES
# ----------------
# The cell count of BOTH cores, at the SAME tile geometry, in the SAME
# library, with the SAME tool. That is the only comparison that means
# anything, and it is the number the whole (a) decision rests on.
#
# The claim being tested:
#
#   The unrolled core's 3 967 789-cell die is 4096 gate-level 8x8
#   multipliers. The time-multiplexed core has ONE.
#
# THE TOOLCHAIN
# -------------
#   hpretl/iic-osic-tools:latest — yosys 0.71.
#     The image's entry point takes --skip as its FIRST parameter.
#
# THE LIBRARY
# -----------
# The IHP SG13G2 standard-cell liberty, when it is reachable from THIS
# side. It is COPIED into the container, for the same reason the block tree
# is: the daemon's path resolution is not ours.
#
# The liberty makes the two numbers comparable to the 3 967 789-cell die,
# because that die was mapped with exactly this library.
#
# WHY docker cp AND NOT A BIND MOUNT
# ----------------------------------
# The Docker daemon resolves bind-mount sources on the HOST's filesystem,
# and its view of the repository is a DIFFERENT tree from ours. Mounting
# the daemon's path for the repository yields a blocks/pryzm-lpu/ that is
# EMPTY. docker cp streams over the Docker API and sidesteps the daemon's
# path resolution entirely.
#
# THE FLOW
# --------
# The lean flow: proc; techmap; abc; opt_clean; stat.
#
# MEASURED on this host: the FULL flow (proc; opt; fsm; opt; memory; opt;
# techmap; opt; abc; opt_clean) does not finish on the unrolled 32x32x32
# core. It stalls in yosys's formal-equivalence stage with 4096
# multipliers in the design, for 15+ minutes with no result.
#
# The lean flow keeps the two steps that decide the CELL COUNT — the
# technology mapping and the abc gate mapping — and drops the equivalence
# checks. It is the SAME flow for both cores at the same geometry, so the
# RATIO between them is unaffected; the absolute count is an upper bound
# for both.
#
# USAGE
#   bash run-mac-synth-compare.sh
#   PRYZM_TM_GEOMS="8 8 8 1" bash run-mac-synth-compare.sh
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${PRYZM_TM_IMAGE:-hpretl/iic-osic-tools:latest}"

# The tile geometries the two cores are compared at. This is an ARRAY, not
# a string: a string would be word-split by the loop and each iteration
# would receive ONE number instead of four.
GEOMS=(${PRYZM_TM_GEOMS:-8 8 8 1 16 16 16 2})

CONTAINER="pryzm-tm-synth-$$"
cleanup() { docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker create --name "$CONTAINER" --entrypoint /bin/bash "$IMAGE" -lc 'sleep 7200' >/dev/null
docker start "$CONTAINER" >/dev/null
docker cp "$HERE/." "$CONTAINER:/src" >/dev/null

# The IHP standard-cell liberty, if it is reachable from THIS side.
LIBFILE=""
for cand in \
  /home/node/.jaisiu/workspace/IHP-Open-PDK/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib \
  /home/node/.jaisiu/workspace/.scratch-lpu-asic-ir/pdk-root/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib \
  /workspace/IHP-Open-PDK/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib
do
  if [ -d "$cand" ] && ls "$cand"/*typ*.lib >/dev/null 2>&1; then
    LIBFILE="$(ls "$cand"/*typ*.lib 2>/dev/null | head -1)"
    break
  fi
done

echo "=== PRYZM LPU — unrolled vs time-multiplexed, same tool, same geometry ==="
ABC="abc -g AND,OR,XOR,NAND,NOR,XNOR,MUX"
if [ -n "${LIBFILE:-}" ]; then
  LIBNAME="$(basename "$LIBFILE")"
  echo "library: IHP SG13G2 stdcell — $LIBNAME"
  docker cp "$LIBFILE" "$CONTAINER:/tmp/$LIBNAME" >/dev/null 2>&1 || {
    echo "FATAL: the liberty did not arrive in the container" >&2
    exit 2
  }
  ABC="dfflibmap -liberty /tmp/$LIBNAME
abc -liberty /tmp/$LIBNAME
dfflibmap -liberty /tmp/$LIBNAME"
else
  echo "library: GENERIC GATES (no IHP liberty reachable)"
  echo "         -> the numbers below are CELL COUNTS, not areas"
fi
echo

for ((i = 0; i < ${#GEOMS[@]}; i += 4)); do
  M="${GEOMS[$i]}"; N="${GEOMS[$((i+1))]}"; K="${GEOMS[$((i+2))]}"; P="${GEOMS[$((i+3))]}"
  echo "--- geometry TILE_M=$M TILE_N=$N TILE_K=$K PAR_K=$P ---"

  for CORE in unrolled tm; do
    if [ "$CORE" = "unrolled" ]; then
      SRC="/src/asic/rtl/pryzm_lpu_mac_asic.sv"
      TOP="pryzm_lpu_mac_asic"
    else
      SRC="/src/asic/rtl/pryzm_lpu_mac_tm.sv"
      TOP="pryzm_lpu_mac_tm"
    fi

    # The yosys script is written INSIDE the container and run there. It is
    # written with a quoted heredoc so the shell variables are expanded by
    # the outer shell (which knows M, N, K, P, SRC, TOP and ABC) and not
    # by the container's shell.
    docker exec "$CONTAINER" bash -lc "
      cat > /tmp/synth.ys <<'YS'
read_verilog -sv ${SRC}
hierarchy -check -top ${TOP} -chparam TILE_M ${M} -chparam TILE_N ${N} -chparam TILE_K ${K} -chparam PAR_K ${P}
proc
techmap
${ABC}
opt_clean -purge
stat
YS
      yosys -p 'script /tmp/synth.ys' > /tmp/yosys.out 2>&1
      awk '/Printing statistics/{f=1} f' /tmp/yosys.out | head -60
    " 2>&1 | grep -vE '^\[INFO\]' > "/tmp/synth-$CORE.out"

    CELLS="$(grep -E '^[[:space:]]+[0-9]+ cells$' "/tmp/synth-$CORE.out" | tail -1 | grep -oE '[0-9]+' | head -1)"
    WIRES="$(grep -E '^[[:space:]]+[0-9]+ wires$' "/tmp/synth-$CORE.out" | tail -1 | grep -oE '[0-9]+' | head -1)"
    echo "  $CORE: ${CELLS:-<failed>} cells, ${WIRES:-?} wires"
    grep -E '^[[:space:]]+[0-9]+ (cells|wires)$|Chip area' "/tmp/synth-$CORE.out" | sed 's/^/    /'
  done
  echo
done

echo "=== the comparison that matters ==="
echo "  the unrolled core instantiates TILE_M*TILE_N*PAR_K multipliers;"
echo "  the time-multiplexed core instantiates ONE."
