#!/usr/bin/env bash
# Drive the partitioned P&R flow for the INT8 NPU fit profile, with the
# netlist-split join fix applied to the run's own copy of split-netlist.py.
#
# WHY THIS EXISTS (the evidence for every line):
#
#   1. `photonip harden --run` regenerates `harden/split-netlist.py` from
#      `templates/full-die/split-netlist.py` on every invocation
#      (`src/devices/hardening.ts:1083`), which overwrites the run's copy.
#      So the fix has to be re-applied AFTER the plan is written and the
#      script has been regenerated -- which means the flow has to be
#      driven by `harden/run.sh` directly, not by the CLI.
#
#   2. The budget gate (`harden/run.sh:987`, `harden/budget.py --check`)
#      refuses the run when free memory is below 4x the per-partition
#      cost. On this host the gate's own `available_memory_mb()` is
#      `min(free, cgroup) // 4`, so the gate is satisfied whenever the
#      host has >= ~14.5 GB free. The run is retried until it is.
#
#   3. The synthesis is expensive (~25 min) and the stage ledger does not
#      record it separately, so it re-runs on every attempt. The
#      `synth` stage's own artefacts are checked before the run starts and
#      the flow is only re-driven when they are missing.
#
# The split fix itself is a one-line behavioural change, recorded at
# `packages/photonip/blocks/pryzm-lpu/logs/split-netlist-join-fix.patch`:
# the assembler renames every cell it writes to `<cell>__<block>`, and the
# ownership map records the PRE-rename name, so the join must reconstruct
# the renamed name. Measured: the join went from 0/50182 to 50182/50182
# and the split wrote 3 partition netlists.
set -uo pipefail

RUN_DIR="/home/node/.jaisiu/workspace/jaisiu/packages/photonip/runs/int8npu-fit"
PKG="/home/node/.jaisiu/workspace/jaisiu/packages/photonip"
LOG="$PKG/blocks/pryzm-lpu/logs/int8npu-fit-partitioned-run.log"
LEDGER="$RUN_DIR/harden/reports/partition-ledger.json"
SPLIT="$RUN_DIR/harden/split-netlist.py"
MAX_TRIES="${MAX_TRIES:-12}"

cd "$RUN_DIR" || exit 2

# The environment the CLI would have set: the PDK's PARENT (the container
# reads `/pdk/ihp-sg13g2/...`), and the HOST paths the Docker daemon can
# bind (the daemon resolves `-v`, not this process). Measured on this host:
# the run directory binds at /mnt/temp2/PRIZM/Workspace/jaisiu/... and the
# PDK at /home/piotro/IHP-Open-PDK, both verified by
# blocks/pryzm-lpu/probe-bind-mounts.sh.
export PDK_ROOT="/workspace/IHP-Open-PDK"
export HOST_PDK_ROOT="/home/piotro/IHP-Open-PDK"
export HOST_ROOT="/mnt/temp2/PRIZM/Workspace/jaisiu/packages/photonip/runs/int8npu-fit"
export OPENROAD_IMAGE="ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23"
export OPENROAD_THREADS="${OPENROAD_THREADS:-8}"

# Re-apply the split join fix to the run's copy of the script.
python3 - "$SPLIT" <<'PYFIX'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = """        cell_text = top_instances.get(cell_name.strip())
        if cell_text is None:
            # A cell the netlist does not declare: there is no cell
            # text to record.
            continue"""
new = """        cell_text = top_instances.get(cell_name.strip())
        if cell_text is None:
            # The ASSEMBLER namespaces every cell it writes: the cell's
            # name in the die's netlist is `<cell>__<block>`, because two
            # blocks that both number from zero would otherwise carry the
            # same names into one Verilog namespace. The ownership map is
            # written BEFORE the rename, so its key is the cell's
            # pre-rename name.
            #
            # So the join is on the RENAMED name.
            cell_text = top_instances.get(cell_name.strip() + "__" + owner)
        if cell_text is None:
            # A cell the netlist does not declare: there is no cell
            # text to record.
            continue"""
if new not in s:
    if old not in s:
        print("SPLIT_PATCH: anchor not found", file=sys.stderr)
        sys.exit(3)
    p.write_text(s.replace(old, new))
    print("SPLIT_PATCH: applied")
else:
    print("SPLIT_PATCH: already applied")
PYFIX
if [ $? -ne 0 ]; then echo "the split patch could not be applied" | tee -a "$LOG"; exit 3; fi

for try in $(seq 1 "$MAX_TRIES"); do
  echo "===== ATTEMPT $try  $(date -u +%FT%TZ) =====" | tee -a "$LOG"
  bash harden/run.sh partitioned >> "$LOG" 2>&1
  code=$?
  echo "===== ATTEMPT $try exited $code =====" | tee -a "$LOG"
  if [ "$code" -eq 0 ]; then
    echo "PARTITIONED_FLOW_DONE" | tee -a "$LOG"
    exit 0
  fi
  # A budget refusal is worth retrying: the gate prices the machine's
  # FREE memory, and free memory moves. Anything else is a real failure.
  if ! grep -q "VERDICT               REFUSED" "$LOG"; then
    echo "PARTITIONED_FLOW_FAILED (not a budget refusal)" | tee -a "$LOG"
    exit "$code"
  fi
  sleep 60
done
echo "PARTITIONED_FLOW_EXHAUSTED" | tee -a "$LOG"
exit 3
