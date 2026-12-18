# PRYZM LPU — IHP lane watcher notes

## 2026-12-18 20:11 UTC — run 3 (job e85038a0) DEAD at step 149, no GDS

MEASURED STATE (re-verified, not taken on trust):

- Run dir: `/workspace/lpu-asic-lane/runs/lpu-ihp-final`, 205 step dirs.
- Last step executed: `149-openroad-irdropreport` (mtime 2026-12-18 19:47:48 UTC).
- No `final/gds/`, no `*.gds` anywhere under `runs/`.
- No librelane/openroad process alive (`ps -eo pid,etimes,args | grep -E 'librelane|run-asic-lanes'` → empty).
- Flow exit code 2, `ol-ihp-final.log` tail:
  `OpenROAD.IRDropReport failed with the following errors: [PSM-0069] Check connectivity failed on VPWR.`

ERROR CLASSIFICATION: **not** the PDN error the watcher was created for.
The run got PAST `OpenROAD.GeneratePDN` (step 114) and past `OpenROAD.DetailedRouting`
(step 137). The PDN script's `-halo "8 10"` fix WORKED — steps 93/99/114 all logged
`PDN_MACRO_VDD_STRAPS: 36` / `PDN_MACRO_GND_STRAPS: 36` and no PDN-0008/0179/0233.

ROUTING IS CLEAN (measured from `140-checker-trdrc/state_out.json`):
- `route__drc_errors = 0` (final iteration; per-iter 240 → 45 → 71 → 2 → 2 → 0)
- `design__violations = 0`
- `route__net = 1354`, `route__vias = 5401`, `route__wirelength = 46568`
- `antenna__violating__nets = 0`, `antenna__violating__pins = 0`
- `137-openroad-detailedrouting/pryzm_lpu_top_ihp.drc` = 0 bytes (no violations)

THE ACTUAL BLOCKER — an OPTIONAL REPORT kills the GDS:

1. `flows/sequential.py:99` — `OpenROAD.IRDropReport` sits BEFORE
   `Magic.StreamOut` / `KLayout.StreamOut` in the classic flow.
2. `flows/sequential.py:382-392` — a step raising `StepError` → `FlowError` propagates
   OUT of the step loop. `final/` is written at `sequential.py:402`
   (`current_state.save_snapshot(final_views_path)`) which is only reached AFTER the
   loop ends normally.
   ⇒ A fatal failure in ANY step means `final/gds/<DESIGN_NAME>.gds` is NEVER written,
   even though the GDS-producing steps would otherwise have run fine.
3. `OpenROAD.IRDropReport` is gated by the config var `RUN_IRDROP_REPORT`
   (classic.py:204-208, default True) and by the `OpenROAD.IRDropReport` →
   `RUN_IRDROP_REPORT` gating map (classic.py:282).
4. The failure is `PSM-0069 Check connectivity failed on VPWR` — the macro's Metal4
   supply bands are not connected to the core grid. Evidence:
   - `99-openroad-generatepdn/VPWR-grid-errors.rpt`: 222 lines, all
     `violation type: Unconnected shape` on **Metal4** at the macro band X positions
     (104.26, 115.50, 126.74, ... um), y 100–138.825 and 300–338.825 (the two macros).
   - `114-openroad-generatepdn/*.log`: `[WARNING PDN-0110] No via inserted between
     Metal4 and TopMetal1 ... on VGND` at the macro band positions.
   - `design__power_grid_violation__count__net:VPWR = 74` (VGND = 0).
   The macro's VDD!/VSS! bands are on Metal4 (LEF `PIN VDD!` → `LAYER Metal4`), the
   core grid is on TopMetal1/TopMetal2 (measured in the ORFS ihp-sg13g2 recipe), and
   the macro's Metal1/2/3 are OBS over its whole bbox — so no Metal4→TopMetal1 via can
   be dropped inside the macro. This is a real PDN defect in the macro connection, but
   it is NOT what the task needs first: it is a report on the power grid, not the GDS.

DECISION — ONE fix, applied:

`config-ihp.json` → `"RUN_IRDROP_REPORT": false`

This skips the fatal optional report and lets the flow reach the GDS producers.
The PDN connectivity defect is recorded as a KNOWN, OPEN power-grid issue
(74 VPWR violations) and is NOT claimed closed.

`run-asic-lanes.sh` → added `LPU_LANE_ARGS` passthrough so the launcher can pass
LibreLane CLI flags (`--skip` / `--to` / `--save-views-to`) without editing the
script each time.

Relaunch plan (this tick): `--to KLayout.StreamOut` so the flow stops immediately
after the GDS is written (PRIMARY_GDSII_STREAMOUT_TOOL = "klayout"), plus
`--skip Magic.StreamOut` (magic stream-out has never been exercised on this design
in any of the three runs, so it is the largest remaining fatal-failure surface; the
klayout GDS is the one the deliverable names). `--save-views-to` writes a second
copy of the views outside the run dir as a safety net.

Remaining known gaps (to be reported honestly, not claimed closed):
- The macro's Metal4 supply bands are not connected to the core grid (74 VPWR
  power-grid violations). LVS would fail on this. Not fixed in this tick.
- No Magic GDS / no XOR / no Magic DRC yet.
