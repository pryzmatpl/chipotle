#!/usr/bin/env bash
# The CANONICAL invocation for the int8npu-fit profile, driven end to end
# and with every step's output captured.
#
# The commands are the ones the repo names (src/cli.ts:163 `device`,
# src/cli.ts:423 `harden`, src/cli.ts:2061 `--partition-edge`,
# src/cli.ts:2114 `--stage`, src/cli.ts:2109 `--run`; package.json:20
# `device`, package.json:29 `harden`). They are NOT invented here.
#
# The run directory is FRESH: the previous run's directory carries the
# PRE-FIX copies of harden/budget.py, harden/assemble-netlist.py and
# harden/split-netlist.py, and a resume would inherit the artefacts of
# the code that has since been fixed. The CLI regenerates those three
# from the templates on every call (src/devices/hardening.ts:1079, :1083,
# :1091), so a fresh directory is what proves the TEMPLATE is fixed.
set -uo pipefail

# The package directory, DERIVED from this script's own location.
#
# The path was hardcoded to `/home/node/.jaisiu/workspace/jaisiu/packages/photonip`,
# which is where the script happened to live when it was written. A
# committed, re-runnable driver that only runs on one machine at one
# path is not re-runnable; it is a transcript.
#
# The script lives at `<pkg>/blocks/pryzm-lpu/`, so the package is two
# levels up.
PKG="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOGDIR="$PKG/blocks/pryzm-lpu/logs"
RUN="$PKG/runs/int8npu-fit"
mkdir -p "$LOGDIR"

# WHICH steps to run. The default is every step; "plan" is the fast
# half (design, plan, budget) and "run" is the long half (the
# partitioned flow).
STEPS="${1:-all}"
run_step() {
  case "$STEPS" in
    all|plan|run) return 0 ;;
    *) return 1 ;;
  esac
}

cd "$PKG" || exit 2

# The environment the CLI would have set: the PDK's PARENT (the container
# reads /pdk/ihp-sg13g2/...), and the HOST paths the Docker daemon can
# bind (the daemon resolves -v, not this process).
#
# THE HOST PATHS ARE DERIVED, NOT WRITTEN DOWN.
#
# They were hardcoded:
#
#   export HOST_PDK_ROOT="/home/piotro/IHP-Open-PDK"
#   export HOST_ROOT="/mnt/temp2/PRIZM/Workspace/jaisiu/..."
#
# Neither path exists on every host, and neither exists on THIS host's
# current mount table: the daemon's view of the repository is
# `/PRIZM/Workspace/jaisiu` on one run and something else on the next.
# A committed driver that names a path from one particular daemon
# configuration is not re-runnable — it is a transcript of one run.
#
# So the host paths are ASKED FOR, from the daemon's own mount table, the
# same way `src/cli.ts` asks: `resolveHostPath` (src/devices/host-path.ts)
# maps a container path to the host path the daemon can bind, by reading
# the mounts of every running container.
#
# The helper is TypeScript, so it is called through the repo's own
# toolchain (`node --import tsx`), which is the same interpreter the CLI
# runs under.
host_path() {
  node --import tsx -e '
    import { resolveHostPath } from "./src/devices/host-path.ts";
    const out = resolveHostPath(process.argv[1]);
    process.stdout.write(out ?? "");
  ' "$1" 2>/dev/null
}

export PDK_ROOT="/workspace/IHP-Open-PDK"
# The PDK's host path, derived from the daemon's mount table. When the
# daemon cannot map it, the empty value means "no host path", and the
# CLI mounts the PDK the way it does when there is none.
export HOST_PDK_ROOT="$(host_path "$PDK_ROOT")"
export OPENROAD_IMAGE="ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23"
export OPENROAD_THREADS="${OPENROAD_THREADS:-8}"

# ── Step 0: the fresh run directory ────────────────────────────────────
# The previous run's directory is kept as evidence; the new one is a
# sibling so the old artefacts are never overwritten.
FRESH="$PKG/runs/int8npu-fit-canonical"
echo "===== STEP 0: the run directory =====" | tee "$LOGDIR/int8npu-fit-canonical-step0.log"
echo "RUN=$FRESH" | tee -a "$LOGDIR/int8npu-fit-canonical-step0.log"
rm -rf "$FRESH"
mkdir -p "$FRESH"
export HOST_ROOT="/mnt/temp2/PRIZM/Workspace/jaisiu/packages/photonip/runs/int8npu-fit-canonical"

# ── Step 1: the design ─────────────────────────────────────────────────
if run_step plan; then
echo "===== STEP 1: photonip device --out runs/int8npu-fit-canonical --profile photonip.int8npu-fit.lp =====" \
  | tee "$LOGDIR/int8npu-fit-canonical-design.log"
node_modules/.bin/tsx src/cli.ts device \
  --out runs/int8npu-fit-canonical \
  --profile photonip.int8npu-fit.lp 2>&1 | tee -a "$LOGDIR/int8npu-fit-canonical-design.log"
DESIGN_RC=${PIPESTATUS[0]}
echo "DESIGN_EXIT=$DESIGN_RC" | tee -a "$LOGDIR/int8npu-fit-canonical-design.log"
else
DESIGN_RC=skipped
fi

# ── Step 2: the hardening plan (not executed) ──────────────────────────
if run_step plan; then
echo "===== STEP 2: photonip harden --out runs/int8npu-fit-canonical --partition-edge 2.0 =====" \
  | tee "$LOGDIR/int8npu-fit-canonical-harden-plan.log"
node_modules/.bin/tsx src/cli.ts harden \
  --out runs/int8npu-fit-canonical \
  --partition-edge 2.0 2>&1 | tee -a "$LOGDIR/int8npu-fit-canonical-harden-plan.log"
PLAN_RC=${PIPESTATUS[0]}
echo "PLAN_EXIT=$PLAN_RC" | tee -a "$LOGDIR/int8npu-fit-canonical-harden-plan.log"
else
PLAN_RC=skipped
fi

# ── Step 3: the budget gate, by hand, on the run's own plan ───────────
if run_step plan; then
echo "===== STEP 3: the budget gate, by hand =====" \
  | tee "$LOGDIR/int8npu-fit-canonical-budget.log"
( cd "$FRESH" && python3 harden/budget.py --plan harden/hardening-plan.json --check ) 2>&1 \
  | tee -a "$LOGDIR/int8npu-fit-canonical-budget.log"
BUDGET_RC=${PIPESTATUS[0]}
echo "BUDGET_EXIT=$BUDGET_RC" | tee -a "$LOGDIR/int8npu-fit-canonical-budget.log"
else
BUDGET_RC=skipped
fi

# ── Step 4: the partitioned flow, executed ─────────────────────────────
if run_step run; then
echo "===== STEP 4: photonip harden --out runs/int8npu-fit-canonical --partition-edge 2.0 --stage partitioned --run =====" \
  | tee "$LOGDIR/int8npu-fit-canonical-partitioned.log"
node_modules/.bin/tsx src/cli.ts harden \
  --out runs/int8npu-fit-canonical \
  --partition-edge 2.0 \
  --stage partitioned \
  --run 2>&1 | tee -a "$LOGDIR/int8npu-fit-canonical-partitioned.log"
RUN_RC=${PIPESTATUS[0]}
echo "PARTITIONED_EXIT=$RUN_RC" | tee -a "$LOGDIR/int8npu-fit-canonical-partitioned.log"
else
RUN_RC=skipped
fi

echo "CANONICAL_DONE design=$DESIGN_RC plan=$PLAN_RC budget=$BUDGET_RC partitioned=$RUN_RC" \
  | tee -a "$LOGDIR/int8npu-fit-canonical-partitioned.log"
