#!/usr/bin/env bash
# ============================================================================
# PRYZM LPU — the TM TOP's cell count: a re-runnable, timeout-bounded harness.
#
# WHAT IT MEASURES
# ----------------
# The CELL COUNT of the TIME-MULTIPLEXED top level
# (`asic/rtl/pryzm_lpu_top_ihp_tm.sv` — the file the sibling unit committed)
# at the ASIC geometry and at smaller geometries, in ONE library, with ONE
# tool and ONE flow.
#
# It READS that RTL. It creates NO RTL of its own: no module, no wrapper, no
# stand-in, no parallel implementation of anything. The only files it writes
# are (a) the Yosys script it hands to the tool and (b) the logs it captures.
#
# WHAT A NUMBER HERE IS — AND IS NOT
# ----------------------------------
# A CELL COUNT. Not an area: an area needs a placement, and a placement needs
# a floorplan. The word "area" never appears next to a number this runner
# produces. If the IHP liberty is not reachable the numbers are generic-gate
# CELL COUNTS, and the summary's `library:` field says exactly that.
#
# THE TIMEOUT IS THE POINT
# ------------------------
# The ABC technology-mapping pass is superlinear in the design size, and the
# repo's own record says it stalls at the larger geometries
# (`packages/photonip/docs/design/pryzm-lpu-tile-scaling-law-2026-12-17.md`).
# A stall must therefore be a REPORTED VERDICT, not a hung run — so every
# Yosys invocation is wrapped in `timeout` and the exit code is the
# discriminator:
#
#     0    -> completed: the cell count IS reported
#     124  -> timed out: NO cell count is reported, and the summary says why
#     137  -> killed after the timeout's grace period: NO cell count
#     else -> the run failed: NO cell count is reported
#
# A killed process's partial `stat` is not a measurement.
#
# THE TOOLCHAIN
# -------------
#   hpretl/iic-osic-tools:latest — yosys 0.71, abc through yosys's `abc` pass.
#     The image's entry point takes `--skip` as its FIRST parameter, or the
#     command is refused with "Unexpected option" — so the container is
#     created with an EXPLICIT entry point.
#
# WHY `docker cp` AND NOT A BIND MOUNT
# ----------------------------------
# The Docker daemon resolves bind-mount sources on the HOST's filesystem, and
# on this host its view of the repository is a DIFFERENT tree from ours: a
# bind mount of the repository path yields a `blocks/pryzm-lpu/` that is
# EMPTY. `docker cp` streams over the Docker API and sidesteps the daemon's
# path resolution entirely. MEASURED — see the sibling runners.
#
# THE LIBRARY
# -----------
# The IHP SG13G2 standard-cell liberty, when it is reachable from THIS side.
# It is COPIED into the container for the same reason the block tree is.
# Without it the runner falls back to generic gates and labels the numbers.
#
# THE FLOW — identical at every geometry
# ---------------------------------------
#   read_verilog -sv -lib  the SRAM macro (as a BLACK BOX)
#   read_verilog -sv       the TM core, the scheduler, the top
#   hierarchy -check -top   with the geometry's -chparam
#   proc
#   select -assert-*       the black-box gate (see below)
#   techmap
#   dfflibmap / abc        the technology mapping that decides the count
#   opt_clean -purge
#   stat
#
# The flow does NOT change between geometries: only the timeout does. A
# flow change between rungs would make the counts incomparable.
#
# THE BLACK-BOX GATE
# ------------------
# The SRAM macro must stay a MACRO. Read behaviourally it would expand to
# tens of thousands of flip-flops and the cell count would be fiction. So the
# runner ASSERTS, inside the Yosys script:
#
#   select -assert-count 2 t:RM_IHPSG13_1P_256x32_c2_bm_bist
#   select -assert-none   t:$mem t:$mem_v2 t:$memrd t:$memwr_v2
#
# A gate that cannot fail proves nothing, so the runner also runs a NEGATIVE
# CONTROL for each assertion (a deliberately wrong count, and a design with
# a live memory) and requires each to FAIL. The negative control's memory
# module is written to the container's /tmp at run time: it is a gate probe,
# never committed, and never part of a measured design.
#
# THE FIDELITY CONTROL
# --------------------
# The `core` rung measures the TM CORE alone, at the geometry and with the
# parameters of the COMMITTED baseline (`logs/mac-synth-compare.log`), so the
# harness's own numbers can be checked against a number that was committed
# before this runner existed. A harness that reproduces the committed
# baseline is faithful; a harness that is merely self-consistent is not.
#
# USAGE
#   bash run-tm-top-synth.sh
#   PRYZM_TM_SYNTH_RUNGS="8x8x8-pk1:8:8:8:1:600:tm" bash run-tm-top-synth.sh
#   PRYZM_TM_SYNTH_RUNS=/path/to/rungs.txt bash run-tm-top-synth.sh
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${PRYZM_TM_IMAGE:-hpretl/iic-osic-tools:latest}"
LOGDIR="$HERE/logs"
mkdir -p "$LOGDIR"

# ---------------------------------------------------------------------------
# The ladder.
#
# Each rung is 7 colon-separated fields:
#   LABEL  M  N  K  PAR_K  TIMEOUT_S  KIND
#
# KIND is one of:
#   tm        the time-multiplexed TOP — the headline measurement
#   unrolled  the sibling unrolled TOP — the comparison rung, same flow
#   core      the TM CORE alone — the fidelity control vs a committed baseline
#
# PAR_K is the geometry's parallelism. In the TIME-MULTIPLEXED design it is
# INERT (the core ignores it — `pryzm_lpu_mac_tm.sv` declares it and never
# reads it), and the runner MEASURES that inertness with the 8x8x8 pk1/pk4
# pair rather than asserting it.
# ---------------------------------------------------------------------------
DEFAULT_RUNS="32x32x32-pk4:32:32:32:4:1800:tm
16x16x16-pk1:16:16:16:1:600:tm
8x8x8-pk1:8:8:8:1:600:tm
8x8x8-pk4:8:8:8:4:600:tm
unrolled-8x8x8-pk1:8:8:8:1:600:unrolled
core-8x8x8-pk1:8:8:8:1:600:core
core-16x16x16-pk2:16:16:16:2:600:core"

if [ -n "${PRYZM_TM_SYNTH_RUNS:-}" ]; then
  RUNS="$(cat "$PRYZM_TM_SYNTH_RUNS")"
else
  RUNS="${PRYZM_TM_SYNTH_RUNGS:-$DEFAULT_RUNS}"
fi

CONTAINER="pryzm-tm-top-synth-$$"
cleanup() { docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; }
trap cleanup EXIT

# ---------------------------------------------------------------------------
# The liberty: IHP SG13G2 standard cells, when reachable from THIS side.
# ---------------------------------------------------------------------------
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

echo "=== PRYZM LPU — the TM TOP's cell count ==="
echo "image: $IMAGE"
echo "logs:  $LOGDIR"

ABC_MAP=""
if [ -n "${LIBFILE:-}" ]; then
  LIBNAME="$(basename "$LIBFILE")"
  LIBRARY_FIELD="IHP SG13G2 stdcell — $LIBNAME"
  echo "library: $LIBRARY_FIELD"
  ABC_MAP="dfflibmap -liberty /tmp/$LIBNAME
abc -liberty /tmp/$LIBNAME
dfflibmap -liberty /tmp/$LIBNAME"
else
  LIBRARY_FIELD="GENERIC GATES (no IHP liberty reachable)"
  echo "library: $LIBRARY_FIELD"
  echo "         -> the numbers below are CELL COUNTS, not areas"
  ABC_MAP="abc -g AND,OR,XOR,NAND,NOR,XNOR,MUX"
fi
echo

# ---------------------------------------------------------------------------
# The container. Created with an EXPLICIT entry point (the image's own takes
# --skip as its first parameter), the block tree COPIED in over the Docker
# API, and the liberty copied in the same way.
# ---------------------------------------------------------------------------
docker create --name "$CONTAINER" --entrypoint /bin/bash "$IMAGE" -lc 'sleep 21600' >/dev/null || {
  echo "FATAL: the container could not be created" >&2; exit 2; }
docker start "$CONTAINER" >/dev/null

docker cp "$HERE/." "$CONTAINER:/src" >/dev/null || {
  echo "FATAL: the block tree did not arrive in the container" >&2; exit 2; }
docker exec "$CONTAINER" bash -lc \
  'ls /src/asic/rtl/pryzm_lpu_top_ihp_tm.sv /src/asic/rtl/pryzm_lpu_mac_tm.sv /src/asic/rtl/pryzm_lpu_sched.sv /src/asic/rtl/ihp_sram_256x32_blackbox.sv' >/dev/null || {
  echo "FATAL: the block tree did not arrive intact in the container" >&2; exit 2; }

if [ -n "${LIBFILE:-}" ]; then
  docker cp "$LIBFILE" "$CONTAINER:/tmp/$LIBNAME" >/dev/null 2>&1 || {
    echo "FATAL: the liberty did not arrive in the container" >&2; exit 2; }
fi

# ---------------------------------------------------------------------------
# write_script LABEL KIND M N K P
#
# Writes the Yosys script on THIS side (so the `.script.txt` artefact next to
# the log is byte-for-byte the script that ran), copies it into the container
# and echoes its local path.
# ---------------------------------------------------------------------------
write_script() {
  local label="$1" kind="$2" M="$3" N="$4" K="$5" P="$6"
  local out="$LOGDIR/tm-top-synth-$label.script.txt"
  local top src reads asserts

  case "$kind" in
    unrolled)
      top="pryzm_lpu_top_ihp"
      src="/src/asic/rtl/pryzm_lpu_top_ihp.sv"
      reads="read_verilog -sv -lib /src/asic/rtl/ihp_sram_256x32_blackbox.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_mac_asic.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_sched.sv
read_verilog -sv $src"
      asserts="select -clear
select -assert-count 2 t:RM_IHPSG13_1P_256x32_c2_bm_bist
select -clear
select -assert-none t:\$mem t:\$mem_v2 t:\$memrd t:\$memwr_v2
select -clear"
      ;;
    core)
      top="pryzm_lpu_mac_tm"
      src="/src/asic/rtl/pryzm_lpu_mac_tm.sv"
      reads="read_verilog -sv $src"
      asserts="select -clear
select -assert-none t:\$mem t:\$mem_v2 t:\$memrd t:\$memwr_v2
select -clear"
      ;;
    *)
      top="pryzm_lpu_top_ihp_tm"
      src="/src/asic/rtl/pryzm_lpu_top_ihp_tm.sv"
      reads="read_verilog -sv -lib /src/asic/rtl/ihp_sram_256x32_blackbox.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_mac_tm.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_sched.sv
read_verilog -sv $src"
      asserts="select -clear
select -assert-count 2 t:RM_IHPSG13_1P_256x32_c2_bm_bist
select -clear
select -assert-none t:\$mem t:\$mem_v2 t:\$memrd t:\$memwr_v2
select -clear"
      ;;
  esac

  cat > "$out" <<YS
# PRYZM LPU — cell count, rung: $label
# kind:     $kind
# top:      $top
# geometry: TILE_M=$M TILE_N=$N TILE_K=$K PAR_K=$P
# library:  $LIBRARY_FIELD
#
# The SRAM macro is read with -lib so it stays a BLACK BOX: read behaviourally
# it would expand to tens of thousands of flip-flops and the cell count below
# would be fiction. The select -assert lines are that gate, and they run
# AFTER proc so that a behavioural array would already have become a
# memory cell — which is what the assertion looks for.
#
# NOTE the 'select -clear' before each assertion: yosys's 'select' REPLACES
# the current selection, so without the clear the second assertion would be
# evaluated against the first one's (non-empty) selection and would be
# vacuously true.
#
# (This heredoc is UNQUOTED so that the geometry expands, which is why it
# carries no backticks and no bare dollar signs.)
$reads
hierarchy -check -top $top -chparam TILE_M $M -chparam TILE_N $N -chparam TILE_K $K -chparam PAR_K $P
proc
$asserts
techmap
$ABC_MAP
opt_clean -purge
stat
YS

  docker cp "$out" "$CONTAINER:/tmp/synth-$label.ys" >/dev/null
  echo "$out"
}

# ---------------------------------------------------------------------------
# run_rung LABEL TMO
#
# Runs the script inside the container under `timeout`, captures the raw
# Yosys output as the log, and records the exit code and the elapsed seconds.
# ---------------------------------------------------------------------------
run_rung() {
  local label="$1" tmo="$2"
  local raw="$LOGDIR/tm-top-synth-$label.log"
  local exitf="$LOGDIR/tm-top-synth-$label.exit.txt"

  # The Yosys run is the only thing that is timed. `timeout --kill-after`
  # reaps the process group if Yosys does not die on SIGTERM.
  #
  # The exit code and the elapsed seconds are written to the container's
  # /tmp BEFORE the stray-process reaper runs, and the reaper's PATTERN
  # carries the bracket trick (`yosys[-]abc`): `pkill -f` matches against the
  # full command line, and the `bash -lc` process running this very script
  # has `yosys-abc` in its own command line — so a literal `pkill -f
  # yosys-abc` kills THIS shell and the exit code is lost. The bracket makes
  # the pattern match `yosys-abc` without matching the literal text
  # `yosys[-]abc` that is in the command line.
  # The container's login shell prints its PATH/PYTHONPATH banner on stdout,
  # so the raw `docker exec` output is NOT the record. The record is the
  # container's own /tmp/exit-<label>.txt, copied back here.
  docker exec "$CONTAINER" bash -lc "
    set -u
    T0=\$(date +%s)
    timeout --kill-after=15 ${tmo} yosys -p 'script /tmp/synth-${label}.ys' > /tmp/yosys-${label}.out 2>&1
    rc=\$?
    T1=\$(date +%s)
    echo \"yosys_exit: \$rc\" > /tmp/exit-${label}.txt
    echo \"elapsed_s: \$((T1-T0))\" >> /tmp/exit-${label}.txt
    pkill -9 -f 'yosys[-]abc' >/dev/null 2>&1 || true
    cat /tmp/exit-${label}.txt
  " >/dev/null 2>&1

  docker cp "$CONTAINER:/tmp/yosys-$label.out" "$raw" >/dev/null 2>&1 || {
    echo "yosys_exit: <no output captured>" > "$exitf"
    : > "$raw"
  }
  docker cp "$CONTAINER:/tmp/exit-$label.txt" "$exitf" >/dev/null 2>&1 || {
    echo "yosys_exit: <the exit record did not arrive>" > "$exitf"
  }

  YOSYS_EXIT="$(grep -oE 'yosys_exit: *[0-9]+' "$exitf" 2>/dev/null | grep -oE '[0-9]+' | head -1)"
  ELAPSED="$(grep -oE 'elapsed_s: *[0-9]+' "$exitf" 2>/dev/null | grep -oE '[0-9]+' | head -1)"
  YOSYS_EXIT="${YOSYS_EXIT:-<none>}"
  ELAPSED="${ELAPSED:-<not measured>}"
}

# ---------------------------------------------------------------------------
# summarise LABEL KIND M N K P
#
# Every field is a MEASUREMENT greppable from the sibling .log, or the
# literal `<not measured>`. There is no field whose value is an estimate.
# ---------------------------------------------------------------------------
summarise() {
  local label="$1" kind="$2" M="$3" N="$4" K="$5" P="$6"
  local raw="$LOGDIR/tm-top-synth-$label.log"
  local sum="$LOGDIR/tm-top-synth-$label.summary.txt"
  local src top cells wires macros verdict

  case "$kind" in
    unrolled) src="/src/asic/rtl/pryzm_lpu_top_ihp.sv"; top="pryzm_lpu_top_ihp" ;;
    core)    src="/src/asic/rtl/pryzm_lpu_mac_tm.sv"; top="pryzm_lpu_mac_tm" ;;
    *)       src="/src/asic/rtl/pryzm_lpu_top_ihp_tm.sv"; top="pryzm_lpu_top_ihp_tm" ;;
  esac

  cells="$(grep -E '^[[:space:]]+[0-9]+ cells$' "$raw" 2>/dev/null | tail -1 | grep -oE '[0-9]+' | head -1)"
  wires="$(grep -E '^[[:space:]]+[0-9]+ wires$' "$raw" 2>/dev/null | tail -1 | grep -oE '[0-9]+' | head -1)"
  macros="$(grep -E '^[[:space:]]+[0-9]+[[:space:]]+RM_IHPSG13' "$raw" 2>/dev/null | tail -1 | grep -oE '[0-9]+' | head -1)"

  if [ "$YOSYS_EXIT" = "0" ]; then
    verdict="COMPLETED"
    [ -n "${cells:-}" ] || verdict="COMPLETED (no stat line found)"
  elif [ "$YOSYS_EXIT" = "124" ]; then
    verdict="TIMEOUT — the ABC technology-mapping pass did not finish in ${TMO_SECONDS:-?}s; NO cell count is reported"
    cells=""; wires=""; macros=""
  elif [ "$YOSYS_EXIT" = "137" ]; then
    verdict="KILLED after the timeout's grace period (exit 137); NO cell count is reported"
    cells=""; wires=""; macros=""
  else
    verdict="FAILED (exit $YOSYS_EXIT); NO cell count is reported"
    cells=""; wires=""; macros=""
  fi

  {
    echo "label:       tm-top-synth-$label"
    echo "kind:        $kind"
    echo "source:      $src"
    echo "top:         $top"
    echo "geometry:    TILE_M=$M TILE_N=$N TILE_K=$K PAR_K=$P"
    echo "library:     $LIBRARY_FIELD"
    echo "timeout_s:   ${TMO_SECONDS:-<not measured>}"
    echo "elapsed_s:   ${ELAPSED:-<not measured>}"
    echo "yosys_exit:  $YOSYS_EXIT"
    echo "verdict:     $verdict"
    echo "cells:       ${cells:-<not measured>}"
    echo "wires:       ${wires:-<not measured>}"
    echo "sram_macros: ${macros:-<not measured>}"
    echo "note:        a CELL COUNT — not an area; area needs a placement"
  } > "$sum"

  cat "$sum"
  echo
}

# ---------------------------------------------------------------------------
# The ladder.
# ---------------------------------------------------------------------------
echo "=== the ladder ==="
while IFS=: read -r label M N K P tmo kind; do
  [ -n "${label:-}" ] || continue
  case "$label" in \#*) continue ;; esac
  TMO_SECONDS="$tmo"

  echo "--- rung $label (TILE_M=$M TILE_N=$N TILE_K=$K PAR_K=$P, timeout ${tmo}s) ---"
  write_script "$label" "$kind" "$M" "$N" "$K" "$P" >/dev/null
  run_rung "$label" "$tmo"
  summarise "$label" "$kind" "$M" "$N" "$K" "$P"
done <<< "$RUNS"

# ---------------------------------------------------------------------------
# The NEGATIVE CONTROLS: a gate that cannot fail proves nothing.
#
# NC-A — the macro-count assertion with a deliberately WRONG count (3, when
#        the design holds 2). It MUST fail.
# NC-B — the memory assertion against a design that HOLDS a live memory. It
#        MUST fail. The memory module is written to the container's /tmp at
#        run time: it is a gate probe, never committed, and never part of a
#        measured design.
# ---------------------------------------------------------------------------
echo "=== negative controls — the assertions must FAIL ==="
NCDIR="$LOGDIR/tm-top-synth-negative-controls"
mkdir -p "$NCDIR"

# NC-A: the same read set and geometry as the 8x8x8 rung, with the macro
# count asserted as 3 instead of 2.
cat > "$NCDIR/nc-a-wrong-macro-count.ys" <<'YS'
read_verilog -sv -lib /src/asic/rtl/ihp_sram_256x32_blackbox.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_mac_tm.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_sched.sv
read_verilog -sv /src/asic/rtl/pryzm_lpu_top_ihp_tm.sv
hierarchy -check -top pryzm_lpu_top_ihp_tm -chparam TILE_M 8 -chparam TILE_N 8 -chparam TILE_K 8 -chparam PAR_K 1
proc
select -clear
select -assert-count 3 t:RM_IHPSG13_1P_256x32_c2_bm_bist
select -clear
stat
YS

# NC-B: a design that HOLDS a live memory, against the memory assertion.
docker exec "$CONTAINER" bash -lc "cat > /tmp/nc-live-mem.sv <<'EOF'
module nc_live_mem (input wire clk, output wire [7:0] q);
  reg [7:0] mem [0:15];
  always @(posedge clk) q <= mem[0];
endmodule
EOF" >/dev/null

cat > "$NCDIR/nc-b-live-memory.ys" <<'YS'
read_verilog -sv /tmp/nc-live-mem.sv
hierarchy -check -top nc_live_mem
proc
select -clear
select -assert-none t:$mem t:$mem_v2 t:$memrd t:$memwr_v2
select -clear
stat
YS

for nc in a-wrong-macro-count b-live-memory; do
  docker cp "$NCDIR/nc-$nc.ys" "$CONTAINER:/tmp/nc-$nc.ys" >/dev/null
  docker exec "$CONTAINER" bash -lc "
    set -u
    timeout --kill-after=10 300 yosys -p 'script /tmp/nc-$nc.ys' > /tmp/nc-$nc.out 2>&1
    echo \"yosys_exit: \$?\" > /tmp/nc-$nc.exit.txt
  " >/dev/null 2>&1
  docker cp "$CONTAINER:/tmp/nc-$nc.out" "$NCDIR/nc-$nc.log" >/dev/null 2>&1 || true
  docker cp "$CONTAINER:/tmp/nc-$nc.exit.txt" "$NCDIR/nc-$nc.exit.txt" >/dev/null 2>&1 || true
  nrc="$(grep -oE 'yosys_exit: *[0-9]+' "$NCDIR/nc-$nc.exit.txt" 2>/dev/null | grep -oE '[0-9]+' | head -1)"
  if [ "${nrc:-0}" != "0" ]; then
    echo "  nc-$nc: exit $nrc — the assertion FIRED (correct: a gate that cannot fail proves nothing)"
  else
    echo "  nc-$nc: exit 0 — THE ASSERTION DID NOT FIRE. The gate is vacuous; treat the count as unproven."
  fi
done
echo

# ---------------------------------------------------------------------------
# The verdict table.
# ---------------------------------------------------------------------------
echo "=== the verdict ==="
printf '%-26s %-10s %-12s %-12s %s\n' "rung" "yosys_exit" "cells" "wires" "verdict"
for label in $(printf '%s\n' "$RUNS" | grep -v '^#' | grep -v '^$' | cut -d: -f1); do
  sum="$LOGDIR/tm-top-synth-$label.summary.txt"
  [ -f "$sum" ] || continue
  ex="$(grep -oE 'yosys_exit: *[0-9]+' "$sum" | grep -oE '[0-9]+' | head -1)"
  ce="$(grep -oE '^cells: *[0-9]+' "$sum" | grep -oE '[0-9]+' | head -1)"
  wi="$(grep -oE '^wires: *[0-9]+' "$sum" | grep -oE '[0-9]+' | head -1)"
  ve="$(grep '^verdict:' "$sum" | sed 's/^verdict: *//')"
  printf '%-26s %-10s %-12s %-12s %s\n' "$label" "${ex:-?}" "${ce:-<not measured>}" "${wi:-<not measured>}" "$ve"
done
echo
echo "every number above is greppable from the sibling .log in $LOGDIR"
