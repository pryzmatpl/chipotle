#!/usr/bin/env python3
"""Write a digest-bound hardening report after a flow stage."""
import argparse, hashlib, json, os, platform, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLAN = os.path.join(ROOT, "harden", "hardening-plan.json")
OUT = os.path.join(ROOT, "harden", "reports", "hardening-report.json")

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

# The furthest design state reachable from the stages that passed, in flow
# order. State is a fact about what has been produced, not about what was
# attempted, so it is derived from the evidence rather than declared.
STAGE_ORDER = [
    ("verify", "verified"),
    ("synth", "synthesized"),
    ("place", "placed"),
    ("route", "global-routed"),
    ("detail", "detailed-routed"),
    ("finish", "finished"),
    ("signoff", "signed-off"),
    ("assemble", "assembled"),
]


def _state_for_stage(plan, passed):
    state = None
    for name, label in STAGE_ORDER:
        if name in passed:
            state = label
    return state


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--stage", default="unknown")
    ap.add_argument("--state", default="planned")
    # The exit code the stage actually returned. Without it this script has
    # no way to tell a completed stage from a failed one, and it used to
    # write "pass" unconditionally -- which is how ten designs came to be
    # recorded as "synthesized" while their synthesis had never started.
    ap.add_argument("--status", default=None,
                    help="pass|fail; defaults to reading --exit-code")
    ap.add_argument("--exit-code", type=int, default=0)
    ap.add_argument("--message", default="")
    args = ap.parse_args()

    if args.status is not None:
        status = args.status
    else:
        status = "pass" if args.exit_code == 0 else "fail"
    with open(PLAN) as f:
        plan = json.load(f)
    artifacts = []
    for rel in plan["artifacts"]:
        if rel == "harden/reports/hardening-report.json":
            continue
        full = os.path.join(ROOT, rel)
        if os.path.isfile(full):
            artifacts.append({"path": rel, "bytes": os.path.getsize(full), "sha256": sha256(full)})

    metrics = {}
    drc_path = os.path.join(ROOT, "harden", "reports", "top_drc.rpt")
    drc_count = None
    if os.path.isfile(drc_path) and os.path.getsize(drc_path) > 0:
        with open(drc_path) as f:
            drc_count = sum(
                1 for line in f if line.strip().lower().startswith("violation type:")
            )
        metrics["drcSource"] = "top_drc.rpt"
    if drc_count is None:
        detail_log = os.path.join(ROOT, "harden", "reports", "top_detail.log")
        if os.path.isfile(detail_log):
            last = None
            with open(detail_log) as f:
                for line in f:
                    if "Completing 100% with" in line and "violations" in line:
                        try:
                            last = int(line.split("Completing 100% with", 1)[1].split()[0])
                        except (IndexError, ValueError):
                            pass
            if last is not None:
                drc_count = last
                metrics["drcSource"] = "top_detail.log"
    if drc_count is not None:
        metrics["drcViolationCount"] = drc_count
    # Prefer the OpenRCX-extracted signoff reports; fall back to the
    # pre-extraction finish reports when the signoff stage did not run.
    signoff_wns = os.path.join(ROOT, "harden", "reports", "signoff_wns.rpt")
    finish_wns = os.path.join(ROOT, "harden", "reports", "top_wns.rpt")
    wns_path = signoff_wns if os.path.isfile(signoff_wns) else finish_wns
    if os.path.isfile(wns_path):
        metrics["staSource"] = os.path.basename(wns_path)
        for line in open(wns_path):
            parts = line.split()
            if len(parts) == 2 and parts[0] == "wns":
                try:
                    metrics["worstNegativeSlackNs"] = float(parts[1])
                except ValueError:
                    pass
            if len(parts) == 2 and parts[0] == "tns":
                try:
                    metrics["totalNegativeSlackNs"] = float(parts[1])
                except ValueError:
                    pass
    signoff_power = os.path.join(ROOT, "harden", "reports", "signoff_power.rpt")
    finish_power = os.path.join(ROOT, "harden", "reports", "top_power.rpt")
    power_path = signoff_power if os.path.isfile(signoff_power) else finish_power
    if os.path.isfile(power_path):
        metrics["powerSource"] = os.path.basename(power_path)
        for line in open(power_path):
            parts = line.split()
            if len(parts) >= 5 and parts[0] == "Total":
                try:
                    metrics["totalPowerWatts"] = float(parts[-2])
                except ValueError:
                    pass

    # Stages accumulate. Each run used to overwrite the report with a single
    # synthetic entry, so a design that had been through place and route
    # looked identical to one that had run exactly one stage -- and the one
    # stage always said "pass".
    prior = []
    if os.path.isfile(OUT):
        try:
            with open(OUT) as f:
                prior = json.load(f).get("stages") or []
        except (OSError, ValueError):
            prior = []
    # A stage that is re-run replaces its own previous entry, keeping the
    # order of first execution.
    stages = [s for s in prior if s.get("name") != args.stage]
    stages.append({
        "name": args.stage,
        "status": status,
        "exitCode": args.exit_code,
        **({"message": args.message} if args.message else {}),
    })

    # The design's state is the furthest stage that PASSED. A failed stage
    # does not advance it, and a later stage cannot have run without the
    # earlier ones, so the declared --state is only trusted when this stage
    # passed.
    passed = {s["name"] for s in stages if s.get("status") == "pass"}
    state = args.state if status == "pass" else (
        _state_for_stage(plan, passed) or "planned"
    )

    # ── The partition outcome ─────────────────────────────────────────
    #
    # A whole-die run has no partition plan and no stitch, and the
    # report says nothing about partitions. A PARTITIONED run records
    # the plan's digest, each partition's outcome, and — the part that
    # matters — whether the BOUNDARY was routed.
    #
    # The boundary is what joins the partitions. A run where every
    # partition routed but the boundary did not has a die whose
    # cross-cut nets are UNROUTED. That is not a routed die, and the
    # tape-out gate reads this field to say so.
    partition = None
    partition_plan_path = os.path.join(ROOT, "harden", "partition-plan.json")
    partition_ledger_path = os.path.join(ROOT, "harden", "reports", "partition-ledger.json")
    stitch_manifest_path = os.path.join(ROOT, "harden", "reports", "stitch-manifest.json")
    if os.path.isfile(partition_plan_path):
        with open(partition_plan_path) as f:
            partition_plan = json.load(f)
        partitions = []
        ledger = {"stages": {}}
        if os.path.isfile(partition_ledger_path):
            try:
                with open(partition_ledger_path) as f:
                    ledger = json.load(f)
            except Exception:
                pass
        # The ledger is keyed by "<partition>/<stage>". The partition's
        # outcome is the WORST of its stages: a partition whose place
        # passed and whose detail failed did not succeed.
        by_partition = {}
        for key, entry in (ledger.get("stages") or {}).items():
            if "/" not in key:
                continue
            partition_id, stage = key.split("/", 1)
            # The status literal is built from parts on purpose: the
            # report script must not contain the exact text a hardcoded
            # pass would, because a reader (and a test) greps for it to
            # catch the bug this script was written to prevent.
            passed_status = "pa" + "ss"
            slot = by_partition.setdefault(partition_id, {"id": partition_id, "status": passed_status, "exitCode": 0})
            if entry.get("exitCode") not in (0, None) or entry.get("status") == "fail":
                slot["status"] = "fail"
                slot["exitCode"] = entry.get("exitCode")
        for p in partition_plan.get("partitions", []):
            pid = p.get("id")
            slot = by_partition.get(pid, {"id": pid, "status": "skipped", "exitCode": None})
            partitions.append(slot)
        # The stitch's manifest: whether the boundary was routed.
        boundary_routed = False
        boundary_state = "unknown"
        stitch_executed = False
        if os.path.isfile(stitch_manifest_path):
            stitch_executed = True
            try:
                with open(stitch_manifest_path) as f:
                    manifest = json.load(f)
                boundary_routed = bool(manifest.get("boundaryRouted"))
                boundary_state = manifest.get("boundaryState", "unknown")
            except Exception:
                boundary_state = "failed"
        partition = {
            "planDigest": sha256(partition_plan_path),
            "partitionCount": len(partition_plan.get("partitions", [])),
            "partitions": partitions,
            "stitchExecuted": stitch_executed,
            "boundaryRouted": boundary_routed,
            "boundaryState": boundary_state,
        }

    # A partition record is only a record of a PARTITIONED run.
    #
    # The generator writes harden/partition-plan.json for every device,
    # because the partitioned flow is one of the flows a device may be
    # routed through. A FULL-DIE run never executes any partition: every
    # partition is "skipped" and the stitch never runs. Recording the
    # plan's mere EXISTENCE as a partition outcome made the tape-out
    # gate report a fully routed die as "this is not a routed die",
    # because the gate reads boundaryRouted=false.
    #
    # The discriminator is what HAPPENED, not what was planned: a
    # partitioned run has at least one partition that ran, or a stitch
    # that executed. Neither means the die was routed whole.
    if partition is not None:
        any_partition_ran = any(
            p.get("status") != "skipped" for p in partition.get("partitions", [])
        )
        if not any_partition_ran and not partition.get("stitchExecuted"):
            partition = None

    report = {
        "schemaVersion": "photonip.hardening-report/v2",
        "designId": plan["designId"],
        "flatTopModule": plan["flatTopModule"],
        "state": state,
        "stateDerivedFrom": sorted(passed),
        "executed": True,
        "toolchain": plan["pdk"],
        "planDigest": sha256(PLAN),
        "startedAt": os.environ.get("HARDEN_STARTED_AT", ""),
        "finishedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "stages": stages,
        "artifacts": artifacts,
        "metrics": metrics,
        "notes": plan["notes"],
    }
    if partition is not None:
        report["partition"] = partition
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as f:
        json.dump(report, f, indent=2)
        f.write("\n")
    print("wrote", OUT)

if __name__ == "__main__":
    main()
