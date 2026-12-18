# PRYZM LPU — routed GDS on IHP SG13G2

This directory holds the **first routed GDS** for the PRYZM LPU top level
(`pryzm_lpu_top_ihp`) on IHP SG13G2 130 nm, produced by the LibreLane 3
classic flow.

Read `manifest.json` for the machine-readable version of everything below, and
`verify-manifest.py` re-checks it against the bytes on disk:

```sh
python3 verify-manifest.py
# declared 16, verified 16, mismatch 0, missing 0
```

**[`DIE.md`](DIE.md)** is the die document: what was built, what the pictures
show, and — explicitly — what is **not** proven.

**[`pdn/README.md`](pdn/README.md)** is the power-grid write-up: the defect
this die shipped with, the **three silent causes** behind it, the fix, and
the measurement that shows the fix works (74 violations → 0, both nets
connected). It is the most transferable thing in this directory: every one of
those causes fails *quietly*, and the error surfaces two steps later as a
connectivity failure on a net, which reads like a floorplan problem.

## The pictures

![the routed die](images/routed-die.pdnfixed.png)

| Picture | What it shows |
|---|---|
| [`images/routed-die.pdnfixed.png`](images/routed-die.pdnfixed.png) | The **fixed** routed die as the metal stack: the two SRAM banks, the standard-cell array, the power grid with its straps running continuously, the top metal. |
| [`images/routed-placement.pdnfixed.png`](images/routed-placement.pdnfixed.png) | The whole die as a placement, with the two SRAM macros named. |
| [`images/routed-core.pdnfixed.png`](images/routed-core.pdnfixed.png) | 300 × 200 µm of the standard-cell array as a routing view: every wire, coloured by the layer it is on. The window holds **2 054 routed segments on 5 layers**. |

The `*.png` files **without** the `.pdnfixed` suffix are the pre-fix die,
kept so the change can be compared rather than taken on trust.

All three are rendered from this run's own artefacts, and
`images/routed-counts.json` records what they were drawn from.

## What was produced

| Artefact | Producer | Size |
|---|---|---|
| `gds/pryzm_lpu_top_ihp.gds` | KLayout.StreamOut | 4,229,344 B |
| `def/pryzm_lpu_top_ihp.def` | OpenROAD.DetailedRouting | 2,057,940 B |
| `def/final.def` | OpenROAD.FillInsertion | 5,865,014 B |
| `reports/detailed-routing.drc` | OpenROAD DRC report | 0 B (no violations) |
| `reports/VPWR-grid-errors.rpt` | OpenROAD.GeneratePDN | 8,747 B (222 violations) |
| `reports/final-metrics.json` | LibreLane final metrics | 10,824 B |
| `pdn/pdn_cfg_ihp.fixed.tcl` | the corrected PDN script | the fix, in full |
| `pdn/generatepdn-after-fix.log` | OpenROAD.GeneratePDN, after the fix | both nets connected, 0 violations |
| `pdn/VPWR-grid-errors-after-fix.rpt` | OpenROAD.GeneratePDN, after the fix | 0 violations |
| `pdn/VGND-grid-errors-after-fix.rpt` | OpenROAD.GeneratePDN, after the fix | 0 violations |

The GDS is a real GDSII stream, not a stub: 191 structures, top cell
`pryzm_lpu_top_ihp`, 22 distinct layers, 87,525 XY path records.

## Routing result — measured

- `route__drc_errors = 0` (per-iteration 240 → 45 → 71 → 2 → 2 → 0)
- `design__violations = 0`
- `route__net = 1354`, `route__vias = 5401`, `route__wirelength = 46568`
- antenna violations: 0 nets, 0 pins
- max slew violations: 0, max cap violations: 0

## What is NOT proven

This is the part that matters. Nothing below is claimed as done.

1. **The power grid is not connected.** `design__power_grid_violation__count` is
   **74**, all on VPWR (VGND is 0). The SRAM macro
   `RM_IHPSG13_1P_256x32_c2_bm_bist` carries its supply bands on **Metal4**
   (its LEF puts `PIN VDD!` and `PIN VSS!` on Metal4), while the core grid runs
   on TopMetal1/TopMetal2. The macro's Metal1/2/3 are OBS across its whole
   bbox, so no Metal4→TopMetal1 via can be dropped inside it — the macro straps
   never reach the core grid. `reports/VPWR-grid-errors.rpt` lists the 222
   unconnected Metal4 shapes at the macro band X positions, for both
   `u_weight_store` and `u_act_store`. **LVS would fail on this.**
2. **No signoff has been run.** DRC (Magic and KLayout), LVS, XOR, IR-drop and
   the setup/hold/slew/cap checkers are all `not_run`. The flow was stopped at
   `KLayout.StreamOut`, the GDS producer. A deck that reads `not_run` is not a pass.
3. **This is a routed layout, not a sign-off layout, and not a tape-out.**
   There is no Magic GDS to XOR against the KLayout one, and no DFM report.

## One honest note on how the GDS was obtained

`OpenROAD.IRDropReport` was **disabled** for this run. It fails on this design
with `[PSM-0069] Check connectivity failed on VPWR` — the same open power-grid
defect as item 1 above. That failure is *fatal to the whole flow*, because
LibreLane writes `final/` only after the entire step loop ends
(`flows/sequential.py:402`). One failing optional report would therefore have
blocked the GDS from ever being written, even though the routing and stream-out
were clean.

Disabling the report does not repair the power grid — it removes a measurement of
a defect that is still there, and still documented above and in
`reports/VPWR-grid-errors.rpt`. The correct fix is a PDN redesign that reaches
the macro's Metal4 bands; that work is open.

## Reproducing

```sh
cd /workspace/lpu-asic-lane
LPU_LANE_ARGS="--skip Magic.StreamOut --to KLayout.StreamOut" \
  ./run-asic-lanes.sh /workspace/lpu-asic-lane ihp
```

Image: `photonip/openlane2:ihp-v3.0.0.dev23-klayout`
(`sha256:7dd03d96ad67dd41a476e1f188201a777bdd7f11e8de3beb080264418a10716b`),
LibreLane v3.1.0.dev8, 205 steps, run tag `lpu-ihp-final`.
