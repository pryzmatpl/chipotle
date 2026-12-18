# PRYZM LPU — the die, as built

**Design** `pryzm_lpu_top_ihp` · **Process** IHP SG13G2 (130 nm, open PDK) ·
**Standard cells** `sg13g2_stdcell` · **Top cell** `pryzm_lpu_top_ihp` ·
**Die** 1200 × 800 µm

> This document describes the **die that was actually built** — the routed
> GDSII in `gds/pryzm_lpu_top_ihp.pdnfixed.gds`, whose power grid is
> connected (0 violations, both nets reported connected by OpenROAD's own
> check) — and every number in it is read out of an artefact in this
> directory. Where a check did not run, it says **`not_run`**; where a check
> failed, it says **`fail`** and names the file. Nothing here is estimated.
>
> The earlier die, `gds/pryzm_lpu_top_ihp.gds`, is the **pre-fix** one that
> shipped with 74 open VPWR violations. It stays in this directory so the
> change is auditable: both measurements are here, side by side.

---

## 1. What this die is

The PRYZM LPU is a weight-stationary INT8 systolic GEMM engine, taken from
the FPGA lane (`../..`, the *chipotle* bit-exact Zynq build) into silicon.
This directory holds the **ASIC lane**: the same engine, its SRAM, and its
power grid, on an open 130 nm PDK.

| | value | source |
|---|---|---|
| Die size | 1200 × 800 µm | `reports/final-metrics.pdnfixed.json` |
| Placed instances | 47 881 (2 SRAM macros + 1 271 standard cells + 46 608 fill cells) | `reports/final-metrics.pdnfixed.json` |
| Nets | 1354 | `reports/final-metrics.pdnfixed.json` |
| Routed segments | 5 379 on 5 layers | `images/routed-counts.pdnfixed.json` |
| Vias | 5 284 | `images/routed-counts.pdnfixed.json` |
| Power-grid violations | **0** (was 74) | `reports/final-metrics.pdnfixed.json` |
| Routing DRC violations | **0** | `reports/final-metrics.pdnfixed.json` |
| Macros | 2 × `RM_IHPSG13_1P_256x32_c2_bm_bist` (256 × 32 bit SRAM, 416.64 × 118.78 µm each) | `manifest.json` |

The instance count is 47 881 rather than the 1 272 of the first die because
the fresh run **filled** the empty area: 46 608 of them are fill cells. The
real logic is the same 1 271 standard cells and 2 SRAM macros.

## 2. The pictures

All three are rendered **from this run's own artefacts** — the GDS the flow
wrote and the DEF the router wrote — not from a drawing of a die that was
never built. The counts in the caption are counted out of the DEF that is
about to be rendered, so a picture of another device cannot carry this one's
numbers.

| Image | What it shows |
|---|---|
| `images/routed-die.pdnfixed.png` | The **fixed routed die** as the metal stack, straight out of the flow's own GDS: the two SRAM banks (lower left), the standard-cell array, the power grid, the top metal. The power straps now run continuously across the die. |
| `images/routed-placement.pdnfixed.png` | The whole die as a **placement**: the two SRAM macros, named (`u_weight_store`, `u_act_store`), and the standard-cell rows around them. |
| `images/routed-core.pdnfixed.png` | 300 × 200 µm of the standard-cell array as a **routing view**: every wire, coloured by the layer it is on. The window holds **2 054 routed segments on 5 layers**. |

The `*.png` files without the `.pdnfixed` suffix are the **pre-fix** die,
kept so the two can be compared.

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

1. **The power grid was not connected — and it now is.** The first GDS
   carried the defect: `design__power_grid_violation__count` was **74**, all
   on VPWR (VGND 0), and OpenROAD's own check said
   `[ERROR PSM-0069] Check connectivity failed on VPWR`.
   **That defect is fixed and measured on a FULL fresh flow run** (322 steps,
   not a probe): the corrected PDN script (`pdn/pdn_cfg_ihp.fixed.tcl`) makes
   the flow's own `GeneratePDN` step report

   ```
   [INFO PSM-0040] All shapes on net VPWR are connected.
   [INFO PSM-0040] All shapes on net VGND are connected.
   ```

   with **0** violations, **0** of `PSM-0043` / `PSM-0069` / `PDN-0179` /
   `PDN-0232` / `PDN-0233` / `PDN-0110`, and
   `design__power_grid_violation__count = 0` in the run's final metrics.
   The evidence is `pdn/generatepdn-fresh-run.log`,
   `pdn/VPWR-grid-errors-fresh-run.rpt`,
   `pdn/VGND-grid-errors-fresh-run.rpt` and
   `reports/final-metrics.pdnfixed.json`. The root causes were three silent
   defects, written up with the evidence in
   **[`pdn/README.md`](pdn/README.md)** — the short one is that
   `add_pdn_stripe` takes `-nets` (a list) and the script passed `-net`, which
   the argument parser *ignores rather than refuses*, so every strap was built
   carrying both nets at once.
   **The new die is `gds/pryzm_lpu_top_ihp.pdnfixed.gds`**; the pre-fix one
   stays beside it so the change is auditable.
2. **No signoff has been run.** DRC (Magic and KLayout), LVS, XOR, IR-drop
   and the setup/hold/slew/cap checkers are all `not_run` — see the
   `notRun` list in `manifest.json`. A deck that reads `not_run` is not a pass.
3. **This is a routed layout, not a sign-off layout, and not a tape-out.**
   There is no Magic GDS to XOR against the KLayout one, and no DFM report.
4. `design__max_fanout_violation__count` is **1** — one net exceeds the
   configured fanout limit (10). Not repaired in this run.
5. **The `[ERROR GPL-0301] Utilization 100.796 %` is GONE.** It was not a
   design defect at all: it came from a *resumed* run whose placement step
   was handed a netlist with 47 878 movable instances where the design has
   1 272. A fresh, un-resumed run places 642 instances at **2.226 %
   utilization** and completes all 322 steps. The new die
   (`gds/pryzm_lpu_top_ihp.pdnfixed.gds`) is the output of that clean run.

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
run instead of skipped.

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
