#!/usr/bin/env python3
"""Check that the tools the flow uses are the tools the plan pins.

A build that claims one toolchain and uses another cannot be replayed, so
this is a gate rather than a report: it exits non-zero on a mismatch, and it
writes what it measured to harden/reports/toolchain.json either way.

The flow is split, and the check follows it: the synthesis and the assembly
run on the host, the place, the route and the sign-off run in the container.
Each tool is measured where it actually runs.

Environment:
  OPENROAD_IMAGE  overrides the image (the plan's pin is the default)
"""
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
plan = json.load(open(os.path.join(ROOT, "harden", "hardening-plan.json")))
pdk = plan["pdk"]
image = os.environ.get("OPENROAD_IMAGE", pdk["container"])

COMMANDS = {
    "yosys": "yosys -V",
    "openroad": "openroad -version",
    "klayout": "klayout -v",
}


def run_on_host(command):
    result = subprocess.run(command, shell=True, capture_output=True, text=True)
    return (result.stdout + result.stderr).strip()


def run_in_image(command):
    result = subprocess.run(
        ["docker", "run", "--rm", "--entrypoint", "bash", image, "-lc", command],
        capture_output=True,
        text=True,
    )
    return (result.stdout + result.stderr).strip()


def image_digest():
    """The digest the tag resolves to right now."""
    result = subprocess.run(
        ["docker", "image", "inspect", image, "--format", "{{index .RepoDigests 0}}"],
        capture_output=True,
        text=True,
    )
    return result.stdout.strip() or None


def measure(tool, where, text):
    """The tool's identity, as the plan pins it."""
    if tool == "yosys":
        version = re.search(r"Yosys\s+([0-9][0-9.]*)", text)
        commit = re.search(r"git sha1\s+([0-9a-f]+)", text)
        if not version or not commit:
            return None, {"dirty": "-dirty" in text}
        return f"{version.group(1)}+{commit.group(1)}", {"dirty": "-dirty" in text}
    if tool == "openroad":
        commit = re.search(r"([0-9a-f]{40})", text)
        return (commit.group(1) if commit else None), {}
    version = re.search(r"KLayout\s+([0-9][0-9.]*)", text)
    return (version.group(1) if version else None), {}


checks = []
notes = []
for tool in ("yosys", "openroad", "klayout"):
    where = pdk["runs"][tool]
    text = run_on_host(COMMANDS[tool]) if where == "host" else run_in_image(COMMANDS[tool])
    actual, extra = measure(tool, where, text)
    expected = pdk[tool]
    checks.append(
        {
            "tool": tool,
            "runs": where,
            "expected": expected,
            "measured": actual,
            "match": actual == expected,
            **extra,
        }
    )
    if extra.get("dirty"):
        notes.append(
            f"{tool} runs from a modified source tree (the build is not reproducible "
            f"from the version alone)"
        )

digest = image_digest()
digest_sha = digest.split("@")[-1] if digest else None
if pdk.get("containerDigest"):
    checks.append(
        {
            "tool": "container",
            "runs": "image",
            "expected": pdk["containerDigest"],
            "measured": digest_sha,
            "match": digest_sha == pdk["containerDigest"],
        }
    )

report = {
    "schemaVersion": "photonip.toolchain/v1",
    "image": image,
    "imageDigest": digest_sha,
    "checks": checks,
    "notes": notes,
    "match": all(c["match"] for c in checks),
}
os.makedirs(os.path.join(ROOT, "harden", "reports"), exist_ok=True)
with open(os.path.join(ROOT, "harden", "reports", "toolchain.json"), "w") as handle:
    json.dump(report, handle, indent=2)

for check in checks:
    state = "ok" if check["match"] else "MISMATCH"
    print(
        f"  {check['tool']:<10} {check['runs']:<10} {check['measured']} "
        f"(pinned {check['expected']}) {state}"
    )
for note in notes:
    print(f"  note: {note}", file=sys.stderr)
if not report["match"]:
    print(
        "the tools the flow uses are not the tools the plan pins; "
        "a replay would not be comparable",
        file=sys.stderr,
    )
    sys.exit(1)
