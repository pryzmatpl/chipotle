#!/usr/bin/env python3
"""The P&R runtime budget — the flow's cost, predicted before it is spent.

The flow's cost is super-linear in the die's area: the global placer is
near-linear in the cell count, but the router is quadratic in the area
it has to cover, and the routed database's memory grows faster still.
A die ten times the area costs a hundred times the routing.

Nothing in the flow says so. The run starts, the container runs, and the
only sign that it is out of proportion is that it has not come back in
four hours. This script refuses such a run BEFORE it starts, and says
what the numbers are.

The prediction is a CALIBRATION from this flow's own measured runs, not
a vendor's figures. It reports which it is: calibrated inside the range
it was measured in, extrapolated outside it.
"""
import argparse
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLAN = os.path.join(ROOT, "harden", "hardening-plan.json")
OUT = os.path.join(ROOT, "harden", "reports", "pnr-budget.json")

# The calibration point: the flow's own measured behaviour on a small die.
CALIBRATION = {
    "dieAreaMm2": 1.44,
    "cellCount": 50163,
    "netCount": 62000,
    "stageSeconds": 5400,
    "stageMemoryMb": 3900,
    "fixedMemoryMb": 1200,
    "routerQuadraticShare": 0.25,
}


# The memory held back for the OTHER work on this machine: the gateway,
# the LLM broker, the API, the browser relay and the job supervisor. They
# all live on the same host and they are REAL, so the flow's budget holds
# this much back rather than a fraction of a number nobody measured.
#
# The same constant, with the same meaning, in the TypeScript budget:
# `HOST_NEIGHBOUR_RESERVE_MB` in `src/devices/pnr-budget.ts`.
HOST_NEIGHBOUR_RESERVE_MB = 4096

def available_memory_mb():
    """The memory THIS process is subject to, in megabytes.

    The plan records the machine that GENERATED it, but the plan is run
    on a different machine: the design is generated inside a container
    with a cgroup ceiling, and the flow runs on the host, where the EDA
    containers are launched from. A budget that trusted the recorded
    number refused a run the host could carry -- a 11 mm2 die was
    refused against the 3072 MB of the generating container while the
    host had 115 GB.

    So the machine is measured HERE, where the decision is made, and the
    recorded number is only a fallback.

    The ceiling is the cgroup limit if this process is inside one,
    because the EDA containers inherit it. The free memory is the
    ceiling on what can actually be promised.
    """
    recorded = None
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    recorded = int(line.split()[1]) // 1024
    except OSError:
        pass

    ceiling = container_memory_limit_mb()
    if ceiling is not None:
        # The daemon has a cgroup of its own: the containers inherit it.
        total = ceiling
    elif recorded is not None:
        total = recorded
    else:
        total = 8192

    free = None
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemAvailable:"):
                    free = int(line.split()[1]) // 1024
    except OSError:
        pass
    if free is None:
        free = total

    # THE BOUND IS THE CONTAINERS' BOUND, AND IT IS NOT DIVIDED BY FOUR.
    #
    # This used to be `min(total, free) // 4` — "a quarter of what is
    # free: the flow is not the only thing on the machine". The divisor
    # was a GUESS, and it cost the run:
    #
    #   MEASURED (2026-12-17, int8npu-fit): the gate refused at
    #   3159 / 2920 / 2855 / 2599 MB against partitions that needed far
    #   less, on a host with 37 GB free.
    #
    # Two things were wrong with it:
    #
    #   1. THE DIVISOR. What is held back for the other work on the
    #      machine is the SIZE of that work, not a fraction of the host.
    #      The reserve is a fixed 4096 MiB — the gateway, the broker,
    #      the browser relay and the job supervisor, which are real and
    #      are on the same host.
    #
    #   2. THE CEILING. `total` was this process's OWN cgroup ceiling,
    #      but the EDA containers are launched by `docker run` from here
    #      and are SIBLINGS of this process under the docker daemon —
    #      they do NOT inherit this cgroup. MEASURED: a container
    #      launched from here reports /sys/fs/cgroup/memory.max = "max"
    #      (unlimited) and sees the HOST's free memory. So this
    #      process's cgroup was never the containers' bound, and using
    #      it refused designs the containers could hold.
    #
    # So the number is: min(free memory, the containers' ceiling) minus
    # a fixed neighbour reserve. Nothing is divided by four for a
    # reason nobody measured.
    return max(1_024, min(total, free) - HOST_NEIGHBOUR_RESERVE_MB)


def cgroup_memory_limit_mb():
    """The cgroup memory ceiling this process is subject to, or None."""
    for path in ("/sys/fs/cgroup/memory.max", "/sys/fs/cgroup/memory/memory.limit_in_bytes"):
        try:
            with open(path) as f:
                raw = f.read().strip()
        except OSError:
            continue
        if raw == "max":
            return None
        try:
            value = int(raw)
        except ValueError:
            continue
        # An enormous limit is the cgroup's way of saying "unlimited".
        if value <= 0 or value >= (1 << 60):
            return None
        return value // (1024 * 1024)
    return None

def container_memory_limit_mb():
    """The cgroup memory ceiling the EDA CONTAINERS are subject to, or None.

    The containers are launched with `docker run` from this process, so
    they are SIBLINGS of this process under the docker daemon — they do
    NOT inherit this process's cgroup. They are bounded by the DAEMON's
    cgroup, and the launch carries no `--memory` flag.

    MEASURED on this host: a container launched from here reports
    /sys/fs/cgroup/memory.max = "max" (unlimited) and sees the HOST's
    free memory — 37 407 MB — not this process's. So this process's
    cgroup was never the containers' bound, and using it refused
    designs the containers could hold.

    The daemon's own cgroup is read when it is visible. When the daemon
    has no limit (the common case on a bare host), the containers are
    unbounded and what bounds them is the memory the HOST has free —
    which is what `MemAvailable` reports.
    """
    for path in (
        "/sys/fs/cgroup/system.slice/docker.service/memory.max",
        "/sys/fs/cgroup/system.slice/docker/memory.max",
    ):
        try:
            with open(path) as f:
                raw = f.read().strip()
        except OSError:
            continue
        if raw == "max":
            continue
        try:
            value = int(raw)
        except ValueError:
            continue
        if value <= 0 or value >= (1 << 60):
            continue
        return value // (1024 * 1024)
    return None


def reprice_partition(budget, memory_mb, cores):
    """Re-price a partitioned budget against the machine that is running it.

    The per-partition COST does not depend on the machine: the same die
    costs the same seconds and the same megabytes wherever it is routed.
    What depends on the machine is the AVAILABLE MEMORY, and the
    CONCURRENCY that memory allows.

    The recorded budget carries both, priced on the machine that
    GENERATED the plan. A plan generated inside a container with a 3 GB
    cgroup ceiling and run on a 115 GB host would be refused against the
    3 GB, and the refusal would be wrong: the host carries the run.

    So the memory is re-read here and the concurrency is recomputed from
    it, and the recorded values are kept as `recordedAvailableMemoryMb`
    so the difference is visible in the report rather than hidden.
    """
    per = budget.get("perPartition") or {}
    per_cost_mb = int(per.get("estimatedMemoryMb") or 0)
    boundary_cost_mb = int(budget.get("boundaryMemoryMb") or 0)

    # The concurrency the memory allows: how many partitions fit at once.
    by_memory = 0
    if per_cost_mb > 0:
        by_memory = memory_mb // per_cost_mb
    partitions = int(budget.get("partitions") or 1)
    by_cores = max(1, cores // max(1, int(budget.get("threadsPerPartition") or 1)))
    concurrency = max(1, min(partitions, by_memory, by_cores))

    # The peak: the partitions that run together, plus the boundary.
    peak_mb = concurrency * per_cost_mb + boundary_cost_mb
    fits = peak_mb <= memory_mb and per_cost_mb <= memory_mb

    reason = None
    if not fits:
        reason = (
            f"the flow is predicted to need about {per_cost_mb} MB and the machine has "
            f"{memory_mb} MB"
        )

    per = dict(per)
    per["availableMemoryMb"] = memory_mb
    per["availableCores"] = cores
    per["fits"] = per_cost_mb <= memory_mb
    if per_cost_mb > memory_mb:
        per["reason"] = reason

    boundary = dict(budget.get("boundary") or {})
    boundary["availableMemoryMb"] = memory_mb
    boundary["availableCores"] = cores
    boundary["fits"] = boundary_cost_mb <= memory_mb

    out = dict(budget)
    out["perPartition"] = per
    out["boundary"] = boundary
    out["recordedAvailableMemoryMb"] = budget.get("availableMemoryMb")
    out["availableMemoryMb"] = memory_mb
    out["availableCores"] = cores
    out["concurrency"] = concurrency
    out["peakMemoryMb"] = peak_mb
    out["fits"] = fits
    out["reason"] = reason
    out["concurrencyDecision"] = (
        f"concurrency {concurrency} of {partitions} partition(s): "
        f"memory allows {by_memory} ({memory_mb} MB / {per_cost_mb} MB per partition), "
        f"cores allow {by_cores} ({cores} cores / "
        f"{int(budget.get('threadsPerPartition') or 1)} thread(s) per partition); "
        f"peak memory {peak_mb} MB"
    )
    # The total: the partitions, plus the boundary route.
    out["totalSeconds"] = int(per.get("estimatedSeconds") or 0) * partitions + int(
        budget.get("boundarySeconds") or 0
    )
    return out


def available_cores():
    return os.cpu_count() or 8


def estimate(die_area_mm2, cell_count, net_count, memory_mb, cores):
    area_factor = die_area_mm2 / CALIBRATION["dieAreaMm2"]
    cell_factor = cell_count / CALIBRATION["cellCount"]

    fixed_seconds = 600
    placement_seconds = CALIBRATION["stageSeconds"] * 0.35 * cell_factor
    routing_seconds = CALIBRATION["stageSeconds"] * 0.65 * area_factor * area_factor
    estimated_seconds = int(round(fixed_seconds + placement_seconds + routing_seconds))
    peak_seconds = int(round(routing_seconds))
    router_memory = CALIBRATION["stageMemoryMb"] - CALIBRATION["fixedMemoryMb"]
    quadratic_share = CALIBRATION["routerQuadraticShare"]
    estimated_memory = int(round(
        CALIBRATION["fixedMemoryMb"]
        + router_memory * (1 - quadratic_share) * area_factor
        + router_memory * quadratic_share * area_factor * area_factor
    ))

    fits = estimated_memory <= memory_mb
    reason = None
    if not fits:
        reason = (
            f"the flow is predicted to need about {estimated_memory} MB and the machine has "
            f"{memory_mb} MB; a {die_area_mm2:.1f} mm2 die with {cell_count} cells is over "
            f"this machine's budget"
        )

    return {
        "dieAreaMm2": die_area_mm2,
        "cellCount": cell_count,
        "netCount": net_count,
        "estimatedSeconds": estimated_seconds,
        "estimatedPeakStageSeconds": peak_seconds,
        "estimatedMemoryMb": estimated_memory,
        "availableMemoryMb": memory_mb,
        "availableCores": cores,
        "fits": fits,
        "reason": reason,
        "basis": "calibrated" if area_factor <= 4 and cell_factor <= 4 else "extrapolated",
        "scaling": (
            f"area x{area_factor:.1f} (quadratic in the routing term), "
            f"cells x{cell_factor:.1f}, from a "
            f"{CALIBRATION['dieAreaMm2']} mm2 / {CALIBRATION['cellCount']}-cell calibration"
        ),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--plan", default=PLAN)
    ap.add_argument("--out", default=OUT)
    ap.add_argument("--check", action="store_true", help="refuse the run when it is over budget")
    ap.add_argument("--cell-count", type=int, default=None)
    args = ap.parse_args()

    with open(args.plan) as f:
        plan = json.load(f)

    die = plan.get("die", {})
    width = float(die.get("widthMm", 0) or 0)
    height = float(die.get("heightMm", 0) or 0)
    die_area = width * height
    if die_area <= 0:
        print("the plan has no die; the budget cannot be computed", file=sys.stderr)
        return 2

    # The cell count comes from the synthesis when it has run. Before
    # that it is estimated from the die's area at the deck's standard
    # cell density — deliberately conservative, because a budget that
    # under-predicts is worse than no budget.
    cell_count = args.cell_count
    basis_cells = "measured"
    if cell_count is None:
        cell_count = int(round(die_area * 0.4 * (CALIBRATION["cellCount"] / CALIBRATION["dieAreaMm2"])))
        basis_cells = "estimated from the die area at the deck's cell density"

    net_count = int(round(cell_count * 1.25))
    whole_die = estimate(die_area, cell_count, net_count, available_memory_mb(), available_cores())
    whole_die["cellCountBasis"] = basis_cells

    # The whole-die budget is a RECORD, not the gate, when the design
    # was cut.
    #
    # The whole-die budget refuses every die too big to route whole —
    # which is why the die was cut. Gating the partitioned run on it
    # would refuse the very run that exists because of that refusal.
    #
    # So both are computed and both are written down: the whole-die one
    # shows why the cut was necessary, and the partitioned one is what
    # the machine actually has to carry.
    partition = plan.get("partition")
    if partition:
        budget = dict(partition.get("budget") or {})
        budget["wholeDie"] = {
            "estimatedSeconds": whole_die["estimatedSeconds"],
            "estimatedMemoryMb": whole_die["estimatedMemoryMb"],
            "fits": whole_die["fits"],
            "reason": whole_die.get("reason"),
        }
        budget["cellCountBasis"] = basis_cells
        # The machine-dependent parts of the PARTITIONED budget are
        # recomputed here, where the decision is made.
        #
        # The recorded budget was priced on the machine that GENERATED
        # the plan — a container with a cgroup ceiling — and the flow
        # runs on the host. The per-partition COST does not depend on the
        # machine, so it is read from the plan; the AVAILABLE MEMORY and
        # the CONCURRENCY the memory allows do, so they are measured
        # here. Without this a partitioned run was refused against the
        # generating container's 3072 MB while the host had 115 GB.
        budget = reprice_partition(budget, available_memory_mb(), available_cores())
    else:
        budget = whole_die

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w") as f:
        json.dump(budget, f, indent=2, sort_keys=True)

    if partition:
        # The partitioned budget's shape is different from the whole
        # die's: it has the per-partition cost, the boundary's cost and
        # the concurrency, not one stage's cost.
        hours = budget["totalSeconds"] / 3600
        print(f"P&R budget for a {die_area:.2f} mm2 die cut into "
              f"{partition.get('gridRows')} x {partition.get('gridColumns')} partitions:")
        print(f"  per partition         {budget['perPartition']['estimatedSeconds'] / 3600:.2f} h, "
              f"{budget['perPartition']['estimatedMemoryMb']} MB")
        print(f"  boundary              {budget['boundarySeconds'] / 60:.1f} min, "
              f"{budget['boundaryMemoryMb']} MB, {budget['boundaryCrossings']} crossing(s)")
        print(f"  concurrency           {budget['concurrency']} "
              f"({budget['concurrencyDecision']})")
        print(f"  estimated wall time   {hours:.1f} h")
        print(f"  estimated peak memory {budget['peakMemoryMb']} MB of {budget['availableMemoryMb']} MB")
        whole = budget.get("wholeDie") or {}
        if whole:
            print(f"  whole die (why cut)  {whole['estimatedSeconds'] / 3600:.0f} h, "
                  f"{whole['estimatedMemoryMb']} MB - refused: {not whole.get('fits')}")
        if not budget.get("fits"):
            print(f"  VERDICT               REFUSED - {budget.get('reason')}")
            if args.check:
                return 3
            return 0
        print("  VERDICT               within budget")
        return 0

    hours = budget["estimatedSeconds"] / 3600
    peak_hours = budget["estimatedPeakStageSeconds"] / 3600
    print(f"P&R budget for a {die_area:.2f} mm2 die with {cell_count} cells:")
    print(f"  estimated wall time   {hours:.1f} h (the most expensive stage, {peak_hours:.1f} h)")
    print(f"  estimated peak memory {budget['estimatedMemoryMb']} MB of {budget['availableMemoryMb']} MB")
    print(f"  basis                 {budget['basis']} - {budget['scaling']}")
    print(f"  cell count            {basis_cells}")

    if not budget["fits"]:
        print(f"  VERDICT               REFUSED - {budget['reason']}")
        if args.check:
            return 3
        return 0

    print("  VERDICT               within budget")
    return 0


if __name__ == "__main__":
    sys.exit(main())
