"""Write the stitch manifest: what the stitched die IS.

The gate reads this. A stitch that did not route the cross-cut nets
writes "boundaryRouted": false, and the gate reports the routed-die
check as inconclusive -- the die is not a routed die, and it says so
rather than passing it.

The script exists because the manifest is JSON and the state is Tcl:
writing the JSON from Tcl means escaping quotes through two
languages, and what came out was a script that died on its own
manifest. Here the state comes in through the environment, and the
quoting is Python's problem.
"""
import json
import os
import sys


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: write-stitch-manifest.py OUT", file=sys.stderr)
        return 2
    out_path = argv[1]
    state = os.environ.get("STITCH_BOUNDARY_STATE", "unknown")
    try:
        partition_count = int(os.environ.get("STITCH_PARTITION_COUNT", "0"))
    except ValueError:
        partition_count = 0
    routed = 1 if state == "routed" else 0
    manifest = {
        "schemaVersion": "photonip.stitch-manifest/v1",
        "boundaryRouted": routed,
        "boundaryState": state,
        "partitionCount": partition_count,
        "routedDie": routed,
    }
    with open(out_path, "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, indent=2)
        handle.write("\n")
    print(f"MANIFEST: {out_path} ({state}, {partition_count} partitions)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
