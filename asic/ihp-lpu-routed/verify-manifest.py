#!/usr/bin/env python3
"""Verify every digest in the manifest recomputes against the file on disk.
Prints only paths and verdicts — never a credential, never file content."""
import hashlib
import json
import os
import sys

root = os.path.dirname(os.path.abspath(__file__))
manifest_path = os.path.join(root, "manifest.json")
with open(manifest_path) as f:
    man = json.load(f)

declared = len(man["artefacts"])
verified = 0
bad = []
missing = []
for a in man["artefacts"]:
    p = os.path.join(root, a["path"])
    if not os.path.exists(p):
        missing.append(a["path"])
        continue
    data = open(p, "rb").read()
    if "sha256" in a:
        got = hashlib.sha256(data).hexdigest()
        if got != a["sha256"]:
            bad.append((a["path"], a["sha256"], got))
            continue
    if "bytes" in a and len(data) != a["bytes"]:
        bad.append((a["path"], f"bytes={a['bytes']}", f"bytes={len(data)}"))
        continue
    verified += 1

print(f"declared {declared}, verified {verified}, mismatch {len(bad)}, missing {len(missing)}")
for p, exp, got in bad:
    print("  MISMATCH", p, "expected", exp, "got", got)
for p in missing:
    print("  MISSING", p)
sys.exit(1 if (bad or missing) else 0)
