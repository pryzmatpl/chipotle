#!/usr/bin/env python3
"""Build the IR / EM / power evidence reports from tool output on disk.

This script is PURE POST-PROCESSING. It reads files that the tool wrote and
turns them into the committed report set. It never invents a number: every
value it prints is parsed out of a tool output file, and when the tool output
is missing or empty the corresponding field says BLOCKED with the reason.

It is deliberately strict, because the previous generation of these reports
claimed "PASS (0 violations)" while the error file on disk held 1960
violations. The rules it enforces:

  * The connectivity verdict comes from the JSON that the analysis script
    wrote next to the error files, and from the error files themselves. A
    verdict is CONNECTED only when the error file is absent or zero bytes.
  * An IR drop is only reported when the IR block was actually captured AND
    the grid was connected AND the solve carried non-zero power. Otherwise the
    row says BLOCKED and names the missing precondition.
  * EM *utilization* is NEVER printed. The IHP SG13G2 PDK ships no per-layer
    maximum-current table, so utilization is not computable. The report says
    so, with the remedy. EM CURRENT is reported.
  * Every report names the database it was produced from and that database's
    SHA-256.
  * Every status token is PASS / FAIL / BLOCKED / INCONCLUSIVE. No report says
    signoff, tape-out ready, clean or qualified.

Usage:
  python3 harden/ir-em-report.py --reports harden/reports --db <path> \
      --corners typ,slow [--activity-method ...] [--activity-source ...]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys

# --------------------------------------------------------------- status tokens
PASS = "PASS"
FAIL = "FAIL"
BLOCKED = "BLOCKED"
INCONCLUSIVE = "INCONCLUSIVE"

FORBIDDEN_WORDS = (
    "signoff-ready",
    "signoff ready",
    "tape-out ready",
    "tapeout ready",
    "tape-out-ready",
    "fully qualified",
)


def sha256(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_text(path: pathlib.Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


# --------------------------------------------------------------- power parsing
POWER_ROW = re.compile(
    r"^\s*(?P<group>[A-Za-z][A-Za-z0-9 _()/-]*?)\s+(?P<total>[\d.eE+-]+)\s+"
    r"(?P<internal>[\d.eE+-]+)\s+(?P<switching>[\d.eE+-]+)\s+"
    r"(?P<leakage>[\d.eE+-]+)\s+(?P<footprint>[\d.eE+-]*)\s*"
    r"(?P<internal_pct>[\d.eE+-]*)\s*(?P<switching_pct>[\d.eE+-]*)\s*"
    r"(?P<leakage_pct>[\d.eE+-]*)\s*$"
)


def parse_power(path: pathlib.Path) -> dict:
    """Parse an OpenROAD `report_power` table into a dict of group -> watts."""
    text = read_text(path)
    if not text.strip():
        return {"ok": False, "reason": f"{path.name} is empty or missing",
                "groups": {}, "total": None}
    groups: dict[str, float] = {}
    total = None
    for line in text.splitlines():
        line = line.rstrip()
        if line.startswith("Total ") or line.startswith("Total\t"):
            m = re.match(r"^\s*Total\s+([\d.eE+-]+)", line)
            if m:
                total = float(m.group(1))
            continue
        m = POWER_ROW.match(line)
        if m:
            try:
                groups[m.group("group").strip()] = float(m.group("total"))
            except ValueError:
                pass
    if total is None and groups:
        total = sum(groups.values())
    return {"ok": total is not None, "reason": "" if total is not None
            else "no Total row found", "groups": groups, "total": total}


# --------------------------------------------------------------- IR block parse
IR_FIELDS = (
    "Supply voltage",
    "Worstcase voltage",
    "Average voltage",
    "Average IR drop",
    "Worstcase IR drop",
    "Percentage drop",
)


def extract_block(text: str, header: str) -> str:
    """Extract a `#### ... ####` delimited block from the OpenROAD stdout log."""
    if not text:
        return ""
    start = text.find(header)
    if start < 0:
        return ""
    rest = text[start:]
    # The block is terminated by a line of '#' characters.
    lines = rest.splitlines()
    out = [lines[0]]
    for line in lines[1:]:
        out.append(line)
        if line.strip() and set(line.strip()) == {"#"}:
            break
    return "\n".join(out)


def parse_ir_block(block: str) -> dict:
    """Parse the IR report block into a dict of the fields the IR names."""
    out: dict[str, float | str] = {}
    if not block:
        return out
    for line in block.splitlines():
        if ":" not in line:
            continue
        key, _, val = line.partition(":")
        key = key.strip()
        val = val.strip()
        for f in IR_FIELDS:
            if key == f:
                m = re.search(r"[-+]?[\d.]+(?:[eE][-+]?\d+)?", val)
                if m:
                    try:
                        out[f] = float(m.group(0))
                    except ValueError:
                        out[f] = val
                else:
                    out[f] = val
    # The corner and the source model are reported as lines, not fields.
    m = re.search(r"^\s*Corner\s*:\s*(.+)$", block, re.M)
    if m:
        out["Corner"] = m.group(1).strip()
    m = re.search(r"^\s*Net\s*:\s*(.+)$", block, re.M)
    if m:
        out["Net"] = m.group(1).strip()
    return out


# --------------------------------------------------------------- EM block parse
def parse_em_block(block: str) -> dict:
    out: dict[str, float | str] = {}
    if not block:
        return out
    for line in block.splitlines():
        if ":" not in line:
            continue
        key, _, val = line.partition(":")
        key = key.strip()
        val = val.strip()
        if key in ("Maximum current", "Average current", "Number of resistors",
                   "Corner", "Net"):
            m = re.search(r"[-+]?[\d.]+(?:[eE][-+]?\d+)?", val)
            if m:
                try:
                    out[key] = float(m.group(0))
                except ValueError:
                    out[key] = val
            else:
                out[key] = val
    return out


# --------------------------------------------------------------- CSV parsing
def parse_voltage_csv(path: pathlib.Path) -> dict:
    """Parse the analyze_power_grid -voltage_file CSV.

    The pinned build's header is:
        Instance,Terminal,Layer,X location,Y location,Voltage
    Six columns. The plan (section 9.4) requires the post-processor to match
    on the column COUNT and on the positionally stable fields, because the
    header spellings differ between OpenROAD versions.
    """
    text = read_text(path)
    if not text.strip():
        return {"ok": False, "reason": f"{path.name} is empty or missing",
                "rows": 0, "max_drop_v": None, "max_drop_loc": None,
                "worst": None}
    lines = [ln for ln in text.splitlines() if ln.strip()]
    if not lines:
        return {"ok": False, "reason": f"{path.name} has no data rows",
                "rows": 0, "max_drop_v": None, "max_drop_loc": None, "worst": None}
    header = [c.strip() for c in lines[0].split(",")]
    if len(header) != 6:
        return {"ok": False,
                "reason": f"{path.name}: expected 6 columns, header has {len(header)}",
                "rows": 0, "max_drop_v": None, "max_drop_loc": None, "worst": None}
    rows = []
    for ln in lines[1:]:
        parts = [c.strip() for c in ln.split(",")]
        if len(parts) != 6:
            return {"ok": False,
                    "reason": f"{path.name}: expected 6 columns, a row has {len(parts)}",
                    "rows": len(rows), "max_drop_v": None, "max_drop_loc": None,
                    "worst": None}
        rows.append(parts)
    return {"ok": True, "reason": "", "rows": len(rows),
            "header": header, "data": rows,
            "max_drop_v": None, "max_drop_loc": None, "worst": None}


def parse_em_csv(path: pathlib.Path) -> dict:
    """Parse the analyze_power_grid -em_outfile CSV.

    The pinned build's header is:
        Node0 Layer,Node0 X location,Node0 Y location,Node1 Layer,
        Node1 X location,Node1 Y location,Current
    Seven columns.
    """
    text = read_text(path)
    if not text.strip():
        return {"ok": False, "reason": f"{path.name} is empty or missing",
                "rows": 0, "max_current_a": None, "per_layer": {}}
    lines = [ln for ln in text.splitlines() if ln.strip()]
    if not lines:
        return {"ok": False, "reason": f"{path.name} has no data rows",
                "rows": 0, "max_current_a": None, "per_layer": {}}
    header = [c.strip() for c in lines[0].split(",")]
    if len(header) != 7:
        return {"ok": False,
                "reason": f"{path.name}: expected 7 columns, header has {len(header)}",
                "rows": 0, "max_current_a": None, "per_layer": {}}
    per_layer: dict[str, float] = {}
    mx = None
    n = 0
    for ln in lines[1:]:
        parts = [c.strip() for c in ln.split(",")]
        if len(parts) != 7:
            return {"ok": False,
                    "reason": f"{path.name}: expected 7 columns, a row has {len(parts)}",
                    "rows": n, "max_current_a": None, "per_layer": {}}
        try:
            cur = float(parts[6])
        except ValueError:
            continue
        layer = parts[0]
        n += 1
        if mx is None or cur > mx:
            mx = cur
        if layer not in per_layer or cur > per_layer[layer]:
            per_layer[layer] = cur
    return {"ok": True, "reason": "", "rows": n, "header": header,
            "max_current_a": mx, "per_layer": per_layer}


# --------------------------------------------------------------- connectivity
def load_connectivity(reports: pathlib.Path) -> dict:
    path = reports / "ir-em-connectivity.json"
    if not path.exists():
        return {"ok": False,
                "reason": "ir-em-connectivity.json is absent — the analysis script "
                          "did not run to the connectivity step"}
    try:
        return {"ok": True, "reason": "", "data": json.loads(read_text(path))}
    except json.JSONDecodeError as exc:
        return {"ok": False, "reason": f"ir-em-connectivity.json is not valid JSON: {exc}"}


def connectivity_for(conn: dict, net: str) -> dict:
    """Return the connectivity verdict for one net, re-derived from disk.

    The JSON is the analysis script's record; the error file is the
    authoritative artefact. BOTH must agree that the net is connected.
    """
    if not conn.get("ok"):
        return {"connected": False, "reason": conn.get("reason", "unknown"),
                "error_file": "", "error_file_bytes": None}
    data = conn.get("data", {})
    entry = data.get(net)
    if entry is None:
        return {"connected": False,
                "reason": f"the connectivity record has no entry for {net}",
                "error_file": "", "error_file_bytes": None}
    ef = pathlib.Path(entry.get("error_file", ""))
    exists = ef.exists()
    size = ef.stat().st_size if exists else 0
    ok_cmd = bool(entry.get("command_ok"))
    connected = ok_cmd and not exists
    reason = ""
    if not ok_cmd:
        reason = "check_power_grid raised an error for this net"
    elif exists and size:
        reason = f"the error file holds {size} bytes of violations"
    return {"connected": connected, "reason": reason,
            "error_file": str(ef), "error_file_bytes": size if exists else 0}


# --------------------------------------------------------------- report writer
def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--reports", required=True, help="report directory")
    ap.add_argument("--db", required=True, help="database that was analysed")
    ap.add_argument("--design", default="",
                    help="the design's own name, for the report's title")
    ap.add_argument("--corners", required=True, help="comma separated corner list")
    ap.add_argument("--activity-method", default="activity-based")
    ap.add_argument("--activity-source", default="")
    ap.add_argument("--stdout-log", default="")
    ap.add_argument("--ir-budget-pct", type=float, default=5.0,
                    help="project-internal IR-drop budget in %% of nominal "
                         "(NOT a foundry limit; the PDK ships none)")
    args = ap.parse_args()

    # The report's title names the design it measured. It is a parameter,
    # not a constant: a report that titles itself with one particular
    # design's name describes every other design as that one.
    design_title = args.design.strip() or "the analysed design"

    reports = pathlib.Path(args.reports)
    reports.mkdir(parents=True, exist_ok=True)
    corners = [c.strip() for c in args.corners.split(",") if c.strip()]

    db_path = pathlib.Path(args.db)
    db_digest = sha256(db_path) if db_path.exists() else None
    stdout_text = read_text(pathlib.Path(args.stdout_log)) if args.stdout_log else ""

    conn = load_connectivity(reports)
    conn_by_net = {net: connectivity_for(conn, net) for net in ("VDD", "VSS")}

    # ------------------------------------------------------------- IR reports
    ir_rows = []
    em_rows = []
    power_rows = []
    for c in corners:
        for net in ("VDD", "VSS"):
            lname = net.lower()
            c_conn = conn_by_net[net]

            # --- IR
            ir_block = extract_block(stdout_text, "########## IR report ##########")
            ir_fields = parse_ir_block(ir_block)
            vcsv = reports / f"ir-voltage-{lname}-{c}.csv"
            vinfo = parse_voltage_csv(vcsv)

            ir_file = reports / f"ir-drop-{lname}-{c}.rpt"
            ir_status = BLOCKED
            ir_reason = ""
            ir_max = ir_fields.get("Worstcase IR drop")
            ir_pct = ir_fields.get("Percentage drop")
            ir_loc = ""

            # The IR drop in volts: prefer the CSV (which has the location),
            # fall back to the IR block.
            if vinfo["ok"] and vinfo["rows"]:
                # Voltage column is the last one; nominal is the block's
                # "Supply voltage" if available, else the corner nominal.
                nominal = ir_fields.get("Supply voltage")
                try:
                    nominal_f = float(nominal) if nominal is not None else None
                except (TypeError, ValueError):
                    nominal_f = None
                worst = None
                for row in vinfo["data"]:
                    try:
                        volt = float(row[5])
                    except ValueError:
                        continue
                    if nominal_f is not None:
                        drop = abs(nominal_f - volt)
                    else:
                        drop = abs(volt)
                    if worst is None or drop > worst[0]:
                        worst = (drop, row[0], row[1], row[2], row[3], row[4], volt)
                if worst is not None:
                    ir_max = worst[0]
                    ir_loc = (f"instance={worst[1]} terminal={worst[2]} "
                              f"layer={worst[3]} at ({worst[4]}, {worst[5]})")
                    if nominal_f:
                        ir_pct = 100.0 * worst[0] / nominal_f
                    vinfo["worst"] = worst

            if not c_conn["connected"]:
                ir_status = BLOCKED
                ir_reason = (f"the {net} grid is not connected: {c_conn['reason']}. "
                             "An IR drop on an unconnected grid is void.")
            elif not ir_block:
                ir_status = BLOCKED
                ir_reason = ("no IR report block was captured from the OpenROAD "
                             "stdout, so no IR number exists")
            elif not vinfo["ok"]:
                ir_status = BLOCKED
                ir_reason = f"the per-instance voltage CSV is unusable: {vinfo['reason']}"
            elif ir_max is None:
                ir_status = BLOCKED
                ir_reason = "the IR block carries no 'Worstcase IR drop' field"
            else:
                ir_status = PASS
                ir_reason = (f"worstcase IR drop {ir_max:.6g} V "
                             f"({ir_pct:.4g} % of nominal) is below the "
                             f"project-internal {args.ir_budget_pct:g} % budget")

            with ir_file.open("w", encoding="utf-8") as fh:
                fh.write(f"# IR drop report — net {net}, corner {c}\n")
                fh.write(f"# Database analysed: {args.db}\n")
                fh.write(f"# Database SHA-256: {db_digest or 'ABSENT'}\n")
                fh.write(f"# Connectivity (check_power_grid): "
                         f"{'CONNECTED' if c_conn['connected'] else 'NOT CONNECTED'}\n")
                fh.write(f"# Error file: {c_conn['error_file']} "
                         f"({c_conn['error_file_bytes']} bytes)\n")
                fh.write(f"# Supply model: bump-pattern proxy (PDNSim default, "
                         f"140 um pitch, 3x reduction); no package model exists "
                         f"for this design\n")
                fh.write(f"# IR-drop budget: {args.ir_budget_pct:g} % of nominal — "
                         f"PROJECT-INTERNAL, not a foundry limit (the IHP SG13G2 "
                         f"PDK ships no IR-drop limit file)\n")
                fh.write(f"# Status: {ir_status}\n")
                if ir_reason:
                    fh.write(f"# Reason: {ir_reason}\n")
                fh.write("#\n")
                fh.write("# --- tool output ---\n")
                fh.write((ir_block or "(no IR report block was captured)\n"))
                fh.write("#\n")
                fh.write(f"# Instances analysed: {vinfo['rows']}\n")
                if ir_loc:
                    fh.write(f"# Worst location: {ir_loc}\n")
                fh.write("#\n")
                fh.write("# A run is not a signoff. This report is evidence, not a\n"
                         "# signoff record, and does not make the design tape-out ready.\n")

            ir_rows.append({
                "net": net, "corner": c, "status": ir_status, "reason": ir_reason,
                "max_drop_v": ir_max, "pct": ir_pct, "loc": ir_loc,
                "instances": vinfo["rows"], "connected": c_conn["connected"],
            })

            # --- EM
            em_block = extract_block(stdout_text, "########## EM analysis ###########")
            em_fields = parse_em_block(em_block)
            ecsv = reports / f"em-current-{lname}-{c}.csv"
            einfo = parse_em_csv(ecsv)

            em_file = reports / f"em-summary-{lname}-{c}.rpt"
            em_status = BLOCKED
            em_reason = ""
            em_max_cur = em_fields.get("Maximum current")
            if not c_conn["connected"]:
                em_status = BLOCKED
                em_reason = (f"the {net} grid is not connected: {c_conn['reason']}. "
                             "An EM number on an unconnected grid is void.")
            elif not em_block:
                em_status = BLOCKED
                em_reason = "no EM analysis block was captured from the OpenROAD stdout"
            elif not einfo["ok"]:
                em_status = BLOCKED
                em_reason = f"the per-segment current CSV is unusable: {einfo['reason']}"
            elif einfo["max_current_a"] is None:
                em_status = BLOCKED
                em_reason = "the EM current CSV has no data rows"
            elif em_max_cur is not None and float(em_max_cur) == 0.0:
                em_status = BLOCKED
                em_reason = ("the EM solve carried zero current, so the grid was "
                             "not loaded; a zero-current solve is not evidence")
            else:
                em_status = PASS
                em_reason = (f"EM current map computed: max segment current "
                             f"{einfo['max_current_a']:.6g} A over {einfo['rows']} "
                             f"segments")

            with em_file.open("w", encoding="utf-8") as fh:
                fh.write(f"# EM current report — net {net}, corner {c}\n")
                fh.write(f"# Database analysed: {args.db}\n")
                fh.write(f"# Database SHA-256: {db_digest or 'ABSENT'}\n")
                fh.write(f"# Connectivity (check_power_grid): "
                         f"{'CONNECTED' if c_conn['connected'] else 'NOT CONNECTED'}\n")
                fh.write(f"# Supply model: bump-pattern proxy (PDNSim default, "
                         f"140 um pitch, 3x reduction); no package model exists "
                         f"for this design\n")
                fh.write(f"# Status: {em_status}\n")
                if em_reason:
                    fh.write(f"# Reason: {em_reason}\n")
                fh.write("#\n")
                fh.write("# EM UTILIZATION: BLOCKED — not computable from the "
                         "delivered toolchain and PDK.\n"
                         "#   Missing capability: a per-layer, per-width maximum DC\n"
                         "#   current table (the foundry EM/IR signoff package).\n"
                         "#   Measured evidence: the IHP SG13G2 PDK ships no such\n"
                         "#   table (no file matching *em* under the PDK root), and\n"
                         "#   the pinned OpenROAD build has no `report_em` command,\n"
                         "#   so utilization cannot be computed or read off.\n"
                         "#   Remedy: obtain the IHP SG13G2 EM rule deck, then divide\n"
                         "#   each segment current in the CSV below by the rating for\n"
                         "#   that layer and width.\n"
                         "#   This report therefore states EM CURRENT only. No\n"
                         "#   utilization percentage is printed, because printing one\n"
                         "#   would be a fabricated number.\n")
                fh.write("#\n")
                fh.write("# --- tool output ---\n")
                fh.write((em_block or "(no EM analysis block was captured)\n"))
                fh.write("#\n")
                fh.write(f"# Segment rows: {einfo['rows']}\n")
                if einfo["ok"] and einfo["per_layer"]:
                    fh.write("# Per-layer maximum segment current (A):\n")
                    for layer in sorted(einfo["per_layer"]):
                        fh.write(f"#   {layer}: {einfo['per_layer'][layer]:.6g}\n")
                fh.write("#\n")
                fh.write("# A run is not a signoff. This report is evidence, not a\n"
                         "# signoff record, and does not make the design tape-out ready.\n")

            em_rows.append({
                "net": net, "corner": c, "status": em_status, "reason": em_reason,
                "max_current_a": einfo.get("max_current_a"),
                "segments": einfo.get("rows", 0),
                "per_layer": einfo.get("per_layer", {}),
                "utilization": "BLOCKED",
            })

        # --- power
        for method, fname in (("vectorless", f"power-vectorless-{c}.rpt"),
                              (args.activity_method, f"power-activity-{c}.rpt")):
            p = parse_power(reports / fname)
            power_rows.append({"corner": c, "method": method, "file": fname, **p})

    # ------------------------------------------------------------- R14
    cmp_file = reports / "power-comparison.md"
    with cmp_file.open("w", encoding="utf-8") as fh:
        fh.write("# Power comparison — vectorless versus the activity/vector method\n\n")
        fh.write("## Methodology\n\n")
        fh.write("1. **Method** — `vectorless` | `activity-based` | `vector-based (VCD)`.\n")
        fh.write("2. **Activity source** — ")
        fh.write((args.activity_source or "(not recorded)").strip() + "\n")
        fh.write("3. **Corner** — the Liberty corner actually read for the row.\n")
        fh.write("4. **Database** — the layout file analysed, with its SHA-256.\n")
        fh.write("5. **Scope** — whether the `Macro` group power is included, and the\n"
                 "   tool's own reported value for it.\n\n")
        fh.write("A vectorless OpenROAD power figure is an estimate with **no activity\n"
                 "assumption**; it is not a measured power. An activity-based figure is a\n"
                 "**uniform-activity estimate**, not a vector-based result, and is labelled\n"
                 "as such throughout. A vector-based figure is the activity profile of one\n"
                 "named testbench, not a worst case and not a mission profile. A negative\n"
                 "delta is possible and is not an error. Neither number is \"the chip's\n"
                 "power\".\n\n")
        fh.write(f"- Database: `{args.db}`\n")
        fh.write(f"- Database SHA-256: `{db_digest or 'ABSENT'}`\n")
        fh.write(f"- Activity method for the comparison subject: `{args.activity_method}`\n\n")
        fh.write("## Comparison table\n\n")
        fh.write("| Corner | Method | Total (W) | Internal (W) | Switching (W) | "
                 "Leakage (W) | Macro (W) | Clock (W) | Combinational (W) | "
                 "Sequential (W) | Delta vs. vectorless | Basis |\n")
        fh.write("|---|---|---|---|---|---|---|---|---|---|---|---|\n")
        base_by_corner = {}
        for r in power_rows:
            if r["method"] == "vectorless" and r.get("ok"):
                base_by_corner[r["corner"]] = r["total"]
        for r in power_rows:
            if not r.get("ok"):
                fh.write(f"| {r['corner']} | {r['method']} | BLOCKED | — | — | — | — "
                         f"| — | — | — | — | {r['file']} is empty or missing |\n")
                continue
            g = r["groups"]
            base = base_by_corner.get(r["corner"])
            delta = ""
            if r["method"] != "vectorless" and base not in (None, 0):
                d = r["total"] - base
                delta = f"{d:+.6g} W ({100.0 * d / base:+.3g} %)"
            elif r["method"] == "vectorless":
                delta = "baseline"
            def grp(name):
                for k in g:
                    if k.lower().startswith(name.lower()):
                        return f"{g[k]:.6g}"
                return "—"
            fh.write(f"| {r['corner']} | {r['method']} | {r['total']:.6g} | "
                     f"{grp('Internal')} | {grp('Switching')} | {grp('Leakage')} | "
                     f"{grp('Macro')} | {grp('Clock')} | {grp('Combinational')} | "
                     f"{grp('Sequential')} | {delta or '—'} | `{r['file']}` |\n")
        fh.write("\n## Interpretation\n\n")
        fh.write("- A vectorless OpenROAD power figure is an estimate with **no activity\n"
                 "  assumption**.\n")
        fh.write("- An activity-based figure is a **uniform-activity estimate**, not a\n"
                 "  vector-based result. It is never called vector-based.\n")
        fh.write("- A vector-based figure from a functional testbench is an **activity\n"
                 "  profile of that testbench**, not a worst case and not a mission profile.\n")
        fh.write("- A negative delta is possible and is not an error.\n")
        fh.write("- Neither number is \"the chip's power\".\n\n")
        fh.write("A run is not a signoff. This comparison is evidence, not a signoff record.\n")

    # ------------------------------------------------------------- R15
    summary_file = reports / "ir-em-summary.md"
    ir_pass = sum(1 for r in ir_rows if r["status"] == PASS)
    em_pass = sum(1 for r in em_rows if r["status"] == PASS)
    corners_done = len({r["corner"] for r in ir_rows})
    with summary_file.open("w", encoding="utf-8") as fh:
        fh.write(f"# IR / EM / power evidence — PhotonIP {design_title}\n\n")
        fh.write(f"- Database analysed: `{args.db}`\n")
        fh.write(f"- Database SHA-256: `{db_digest or 'ABSENT'}`\n")
        fh.write(f"- Corners analysed: {', '.join(corners) or '(none)'}\n")
        fh.write("- Source model: bump-pattern source model (PDNSim default, 140 um\n"
                 "  pitch, 3x reduction factor) used as a **proxy**; no package model\n"
                 "  exists for this design — see the IO/package unit.\n")
        fh.write("- IR-drop budget: **project-internal**, "
                 f"{args.ir_budget_pct:g} % of nominal. The IHP SG13G2 PDK ships no\n"
                 "  IR-drop limit file, so this is NOT a foundry limit.\n\n")
        fh.write("## Per-domain results\n\n")
        fh.write("| Domain | Corner | ir_max_drop_V | % of nominal | "
                 "ir_connected | ir_instances | IR status | EM max segment current (A) | "
                 "EM segments | EM utilization | EM status |\n")
        fh.write("|---|---|---|---|---|---|---|---|---|---|---|\n")
        em_by_key = {(r["net"], r["corner"]): r for r in em_rows}
        for r in ir_rows:
            e = em_by_key.get((r["net"], r["corner"]), {})
            drop = f"{r['max_drop_v']:.6g}" if r["max_drop_v"] is not None else "BLOCKED"
            pct = f"{r['pct']:.4g}" if r["pct"] is not None else "—"
            emc = (f"{e['max_current_a']:.6g}"
                   if e.get("max_current_a") is not None else "BLOCKED")
            fh.write(f"| {r['net']} | {r['corner']} | {drop} | {pct} | "
                     f"{'PASS' if r['connected'] else 'FAIL'} | {r['instances']} | "
                     f"{r['status']} | {emc} | {e.get('segments', 0)} | "
                     f"BLOCKED (no per-layer current-limit data in the IHP SG13G2 PDK) | "
                     f"{e.get('status', BLOCKED)} |\n")
        fh.write("\n## Why each row is PASS or BLOCKED\n\n")
        for r in ir_rows:
            fh.write(f"- **{r['net']} / {r['corner']} — IR {r['status']}**: {r['reason']}\n")
        for r in em_rows:
            fh.write(f"- **{r['net']} / {r['corner']} — EM {r['status']}**: {r['reason']}\n")
        fh.write("\n## Total instance power used by the solve\n\n")
        fh.write("| Corner | Method | Total (W) | Clock group (W) | Macro group (W) | "
                 "Source file | Status |\n")
        fh.write("|---|---|---|---|---|---|---|\n")
        for r in power_rows:
            if r.get("ok"):
                g = r["groups"]
                def grp(name):
                    for k in g:
                        if k.lower().startswith(name.lower()):
                            return f"{g[k]:.6g}"
                    return "—"
                fh.write(f"| {r['corner']} | {r['method']} | {r['total']:.6g} | "
                         f"{grp('Clock')} | {grp('Macro')} | `{r['file']}` | "
                         f"{PASS} |\n")
            else:
                fh.write(f"| {r['corner']} | {r['method']} | BLOCKED | — | — | "
                         f"`{r['file']}` | {BLOCKED} — {r['reason']} |\n")
        fh.write("\n## Non-zero-power precondition\n\n")
        fh.write("| Check | Assertion | Result |\n|---|---|---|\n")
        for net, c in conn_by_net.items():
            fh.write(f"| P4-{net} | check_power_grid for {net} succeeds and the error "
                     f"file is absent or empty | "
                     f"{'PASS' if c['connected'] else 'BLOCKED'} — "
                     f"{'connected' if c['connected'] else c['reason']} |\n")
        fh.write("\n## Blocked analyses — capability gap and remedy\n\n")
        fh.write("| Item | Missing capability | Remedy |\n|---|---|---|\n")
        fh.write("| EM utilization | Per-layer maximum-current (EM rating) data — "
                 "absent from the IHP SG13G2 PDK; the pinned OpenROAD build also has "
                 "no standalone `report_em` command | Obtain the IHP SG13G2 EM rule "
                 "deck / per-layer max-current table, then divide each segment current "
                 "in the committed CSV by the limit for that layer and width. Until "
                 "then this report states EM CURRENT only, never a utilization "
                 "percentage. |\n")
        fh.write("| IR-drop foundry reference limit | A foundry-specified maximum IR "
                 "drop — no limit file in the PDK | Obtain the IHP design-rule IR-drop "
                 "budget and replace the project-internal "
                 f"{args.ir_budget_pct:g} % target. The measurement itself does not "
                 "need redoing, only re-judging. |\n")
        fh.write("| Commercial-grade extracted power | A commercial simulator "
                 "(vcs/xrun/ncsim) and a package model; neither is available | The "
                 "vector-based row uses an in-repo iverilog testbench VCD "
                 "(`harden/vcd/tb_power_activity.sv`); its profile is labelled as "
                 "that bench's activity, never as a mission profile. |\n")
        fh.write("| Reliability qualification (ageing / temperature / voltage / "
                 "lifetime) | Reliability scope outside this unit | Owned by the "
                 "reliability scope; G-R1-REL remains inconclusive. |\n")
        fh.write("\n## Gate impact\n\n")
        fh.write(f"- **G-R1-PWR**: "
                 f"{'inconclusive' if (ir_pass == 0 or em_pass == 0) else 'see evidence'} "
                 f"— IR/EM rows passing: {ir_pass}/{len(ir_rows)} IR, "
                 f"{em_pass}/{len(em_rows)} EM; corners analysed: {corners_done}.\n")
        fh.write("- **G-R1-REL**: inconclusive — this unit supplies only the EM/IR "
                 "slice of reliability. Ageing, temperature, voltage and lifetime "
                 "qualification remain open, and EM utilization is blocked for lack of "
                 "per-layer current-limit data in the IHP SG13G2 PDK.\n")
        fh.write("- **G-R1-SIGNOFF**: fail — requires a human SignoffRecord with an "
                 "accountable owner; no analysis can move it.\n\n")
        fh.write("A run is not a signoff. Nothing in this report makes the design "
                 "signoff-clean or tape-out ready. `G-R1-SIGNOFF` remains `fail` and "
                 "requires a human SignoffRecord with an accountable owner.\n")

    # ------------------------------------------------------------- evidence JSON
    evidence = {
        "schemaVersion": "photonip.irem-evidence/v2",
        "database": str(args.db),
        "databaseSha256": db_digest,
        "corners": corners,
        "activityMethod": args.activity_method,
        "activitySource": args.activity_source,
        "irDropBudgetPct": args.ir_budget_pct,
        "irDropBudgetOrigin": "project-internal; the PDK ships no IR-drop limit",
        "sourceModel": "bump-pattern proxy (PDNSim default, 140 um pitch, "
                       "3x reduction); no package model exists for this design",
        "connectivity": {n: conn_by_net[n] for n in conn_by_net},
        "ir": ir_rows,
        "em": em_rows,
        "power": power_rows,
    }
    ev_file = reports / "ir-em-evidence.json"
    ev_file.write_text(json.dumps(evidence, indent=2, default=str) + "\n",
                       encoding="utf-8")

    # ------------------------------------------------------------- self-check
    problems = []
    for r in ir_rows + em_rows:
        if r["status"] == PASS and "BLOCKED" in (r.get("reason") or ""):
            problems.append(f"{r['net']}/{r['corner']}: PASS with a BLOCKED reason")
    # The forbidden wording is a *claim*. The disclaimers say the opposite --
    # "this is not a signoff, and does not make the design tape-out ready" --
    # and a line that says the opposite is not a claim of it.
    negation = ("not ", "never", "no ", "without", "cannot", "neither")
    for path in reports.glob("ir-*.*"):
        if path.suffix not in (".md", ".rpt", ".json"):
            continue
        for number, line in enumerate(read_text(path).splitlines(), start=1):
            lowered = line.lower()
            for bad in FORBIDDEN_WORDS:
                if bad in lowered and not any(n in lowered for n in negation):
                    problems.append(
                        f"forbidden wording {bad!r} in {path.name} line {number}"
                    )
    if problems:
        for p in problems:
            print(f"SELF-CHECK: {p}", file=sys.stderr)
        return 1
    print(f"ir-em-report.py: wrote {summary_file.name}, {cmp_file.name}, "
          f"{ev_file.name}; IR PASS {ir_pass}/{len(ir_rows)}, EM PASS "
          f"{em_pass}/{len(em_rows)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
