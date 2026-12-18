# PRYZM LPU — the die, as built

**Design** `pryzm_lpu_top_ihp` · **Process** IHP SG13G2 (130 nm, open PDK) ·
**Standard cells** `sg13g2_stdcell` · **Top cell** `pryzm_lpu_top_ihp` ·
**Die** 1200 × 800 µm

> This document describes the **die that was actually built** — the routed
> GDSII in `gds/pryzm_lpu_top_ihp.gds` — and every number in it is read out
> of an artefact in this directory. Where a check did not run, it says
> **`not_run`**; where a check failed, it says **`fail`** and names the file.
> Nothing here is estimated.

---

## 1. What this die is

The PRYZM LPU is a weight-stationary INT8 systolic GEMM engine, taken from
the FPGA lane (`../..`, the *chipotle* bit-exact Zynq build) into silicon.
This directory holds the **ASIC lane**: the same engine, its SRAM, and its
power grid, on an open 130 nm PDK.

| | value | source |
|---|---|---|
| Die size | 1200 × 800 µm | `reports/final-metrics.json` |
| Placed instances | 1272 (2 SRAM macros + 1270 standard cells) | `images/routed-counts.json` |
| Nets | 1356 | `images/routed-counts.json` |
| Routed segments | 5480 on 5 layers | `images/routed-counts.json` |
| Vias | 5347 | `images/routed-counts.json` |
| Macros | 2 × `RM_IHPSG13_1P_256x32_c2_bm_bist` (256 × 32 bit SRAM, 416.64 × 118.78 µm each) | `manifest.json` |

## 2. The pictures

All three are rendered **from this run's own artefacts** — the GDS the flow
wrote and the DEF the router wrote — not from a drawing of a die that was
never built. The counts in the caption are counted out of the DEF that is
about to be rendered, so a picture of another device cannot carry this one's
numbers.

| Image | What it shows |
|---|---|
| `images/routed-die.png` | The **routed die** as the metal stack, straight out of the flow's own GDS: the two SRAM banks (left), the standard-cell array, the power grid, the top metal. |
| `images/routed-placement.png` | The whole die as a **placement**: the two SRAM macros, named (`u_weight_store`, `u_act_store`), and the standard-cell rows around them. |
| `images/routed-core.png` | 300 × 200 µm of the standard-cell array as a **routing view**: every wire, coloured by the layer it is on. |

`images/routed-counts.json` is the metadata sidecar: what each picture was
drawn from, what was counted out of that source, and how the capture was
made.

## 3. The routing result — measured

From the flow's own metrics (`reports/final-metrics.json`):

| metric | value |
|---|---|
| `route__drc_errors` | **0** (per iteration 240 → 45 → 71 → 2 → 2 → 0) |
| `design__violations` | 0 |
| `route__net` / `route__vias` / `route__wirelength` | 1354 / 5401 / 46568 |
| antenna violations (nets / pins) | 0 / 0 |
| max slew violations | 0 |
| max cap violations | 0 |
| `reports/detailed-routing.drc` | 0 bytes — no routing DRC violations |

## 4. What is NOT proven

This is the part that matters. Nothing below is claimed as done.

1. **The power grid was not connected — and it now is.** The GDS in `gds/`
   carries the defect: `design__power_grid_violation__count` was **74**, all
   on VPWR (VGND 0), and OpenROAD's own check said
   `[ERROR PSM-0069] Check connectivity failed on VPWR`.
   **That defect is now fixed and measured**: the corrected PDN script
   (`pdn/pdn_cfg_ihp.fixed.tcl`) makes the flow's own `GeneratePDN` step
   report

   ```
   [INFO PSM-0040] All shapes on net VPWR are connected.
   [INFO PSM-0040] All shapes on net VGND are connected.
   ```

   with **0** violations in `pdn/VPWR-grid-errors-after-fix.rpt` and
   `pdn/VGND-grid-errors-after-fix.rpt`. The root causes were three silent
   defects, and they are written up with the evidence in
   **[`pdn/README.md`](pdn/README.md)** — the short one is that
   `add_pdn_stripe` takes `-nets` (a list) and the script passed `-net`, which
   the argument parser *ignores rather than refuses*, so every strap was built
   carrying both nets at once.
   **The GDS shipped here is still the pre-fix die** — the flow does not
   complete past it (item 6) — so this directory carries *both* measurements
   and the change is auditable.
2. **No signoff has been run.** DRC (Magic and KLayout), LVS, XOR, IR-drop
   and the setup/hold/slew/cap checkers are all `not_run` — see the
   `notRun` list in `manifest.json`. A deck that reads `not_run` is not a pass.
3. **This is a routed layout, not a sign-off layout, and not a tape-out.**
   There is no Magic GDS to XOR against the KLayout one, and no DFM report.
4. `design__max_fanout_violation__count` is **1** — one net exceeds the
   configured fanout limit (10). Not repaired in this run.
5. **The flow does not complete.** It stops at
   `[ERROR GPL-0301] Utilization 100.796 % exceeds 100%`. This is
   **pre-existing** — the same message is in the run's original `error.log`,
   before any of the PDN work — and it is *why* this GDS is a routed layout
   rather than a sign-off layout. In the failing pass the placement carried
   47,878 movable instances where the design has 1,272 (642 in the original
   clean pass). Closing it is a floorplan or netlist decision, not a toolchain
   fix; it is recorded in `manifest.json` under `openBlockers`.

## 5. One honest note on how the GDS was obtained

`OpenROAD.IRDropReport` was **disabled** for this run. It fails on this
design with `[PSM-0069] Check connectivity failed on VPWR` — the same open
power-grid defect as item 1 above. That failure is *fatal to the whole
flow*, because LibreLane writes `final/` only after the entire step loop ends.
One failing optional report would therefore have blocked the GDS from ever
being written, even though the routing and the stream-out were clean.

Disabling the report did not repair the power grid — it removed a
*measurement* of a defect that was still there, documented above and in
`reports/VPWR-grid-errors.rpt`. **That repair is now done and measured** —
see item 1 and `pdn/README.md` — so the report can be re-enabled on the next
run instead of skipped. The `GPL-0301` blocker (item 5) is a separate,
pre-existing defect and is still open.

## 6. Reproducing

```sh
cd ../..
LPU_LANE_ARGS="--skip Magic.StreamOut --to KLayout.StreamOut" \
  ./run-asic-lanes.sh /workspace/lpu-asic-lane ihp
```

Image: `photonip/openlane2:ihp-v3.0.0.dev23-klayout`
(`sha256:7dd03d96ad67dd41a476e1f188201a777bdd7f11e8de3beb080264418a10716b`),
LibreLane v3.1.0.dev8, 205 steps, run tag `lpu-ihp-final`.

The pictures are regenerated with the repository's own renderer
(`scripts/photonip-shots/`):

```sh
python3 scripts/photonip-shots/routed-gds.py \
  asic/ihp-lpu-routed/gds/pryzm_lpu_top_ihp.gds routed-die.png --size 2400 --style flow
python3 scripts/photonip-shots/def2svg.py \
  asic/ihp-lpu-routed/def/pryzm_lpu_top_ihp.def placement.svg --no-routing --points \
  --counts-json counts.json
node scripts/photonip-shots/shoot.mjs fit file://$PWD/placement.svg routed-placement.png
```
