# The power grid: what was wrong, what fixed it, and what is still open

**This file is the measurement record.** Every number below was read out of an
artefact in this directory, and every claim names the file that earns it. Where
a check did not run, it says **`not_run`**; where it failed, it says **`fail`**
and names the file.

---

## 1. The defect, as it was published

The first routed LPU GDS shipped with an open power-grid defect:

| | value | source |
|---|---|---|
| `design__power_grid_violation__count` | **74** | `../reports/final-metrics.json` |
| … on VPWR | **74** | `../reports/VPWR-grid-errors.rpt` |
| … on VGND | **0** | `../reports/VGND-grid-errors.rpt` |
| OpenROAD's own verdict | `[ERROR PSM-0069] Check connectivity failed on VPWR` | `../reports/…` (the old step log) |

The published reading was that the macro's Metal4 supply bands could not reach
the core grid, because the macro's Metal1/Metal2/Metal3 are `OBS` across its
whole bbox. That reading was **partly right and it hid the actual cause**.

---

## 2. The actual cause — measured, not inferred

Three independent defects were stacked on top of each other. Any one of them
alone is enough to produce a short or a disconnected grid.

### 2.1 `-net` is not a keyword. `-nets` is.

`add_pdn_stripe` takes **`-nets`** (a list). The lane's script passed
**`-net`** (singular).

`sta::parse_key_args` **ignores an unknown key rather than refusing it**. So
every strap that asked for one net was silently built with the **grid's
default nets — VPWR and VGND together**. A strap that was supposed to carry
power carried *both* nets. That is the short, directly, with no other cause
needed.

The failure mode is silent by design: nothing complains, the metal appears, and
the short shows up later as a connectivity error that reads like a geometry
problem.

### 2.2 The macro's own pg-pin shapes ARE the grid's metal

The macro grid is declared `-grid_over_pg_pins`. That means OpenROAD takes the
macro's **own pg-pin shapes** as the grid's metal. Measured on the placed
macro:

| pin | bands | layer | net |
|---|---|---|---|
| `VDD!` | 36 | Metal4 | VPWR |
| `VSS!` | 36 | Metal4 | VGND |
| `VDDARRAY!` | 32 | Metal4 | VPWR (the SRAM array's own supply) |

The lanes then added a **constant-pitch** Metal4 stripe lattice *on top of*
those bands. The macro's bands are **not uniformly pitched** — the gaps vary
(21.18 / 10.30 / 5.15 µm) — so a constant-pitch lattice drifts out of phase
and lands on the *other* net's band.

**The stripes were not needed.** The pg-pin shapes were already the metal.
The stripes only added metal that could short. Removing them is the fix.

### 2.3 The core grid's connect was a four-hop via stack

The core grid's `add_pdn_connect -layers "Metal1 $PDN_VERTICAL_LAYER"` asked
pdngen to jump Metal1 → Metal5 in one connect. That is a four-layer hop
(Metal1-Metal2-Metal3-Metal4-Metal5) with no single via pair, and the channel
repair could not complete:

```
[WARNING PDN-0178] Remaining channel (60.0000, 60.2600) - (1140.0000, 94.7200) on Metal1 for nets: VPWR, VGND
[ERROR PDN-0179] Unable to repair all channels.
```

### 2.4 The layer pair

The core grid ran on **TopMetal1/TopMetal2** while the macro's bands are on
**Metal4** and the macro grid connects **Metal4 → Metal5**. With the core grid
two layers above Metal5, the macro's bands had no via path into the core
plane:

```
[WARNING PDN-0110] No via inserted between Metal4 and TopMetal1 at (112.5100, 337.5800) - (112.6900, 339.7800) on VGND
```

The core grid belongs on **Metal5/TopMetal1** — directly above the macro's
Metal4 bands, so the Metal4 → Metal5 via stack exists.

---

## 3. The fix

Three changes, in `pdn/pdn_cfg_ihp.fixed.tcl` (the whole file ships here, so
the diff is yours to read):

1. **The macro's per-band Metal4 stripes are removed.** The macro's own
   pg-pin shapes are the grid's metal; nothing is drawn on top of them.
2. **The Metal1 `-followpins` stripe and the Metal1 → Metal5 connect are
   removed.** They were the four-hop via stack.
3. **The core grid moves to Metal5/TopMetal1**, so the macro's Metal4 bands
   reach the core plane over a real via pair.

The macro's **third** supply pin (`VDDARRAY!`) is registered *and applied*:
`add_global_connection` **records**, `global_connect` **acts**. Without the
apply the pin stays on no net. The script then **guards** it: it walks the
ITerms and errors out if `VDDARRAY!` is still on no net, so the failure
returns in a shape that names the pin instead of the symptom.

---

## 4. The result — measured on the flow's own ODB

`pdn/generatepdn-after-fix.log` is the flow's own step log after the fix.

| check | before | after | source |
|---|---|---|---|
| `PSM-0043` (shorted shapes) | 218 | **0** | `pdn/generatepdn-after-fix.log` |
| `PSM-0069` (connectivity failed) | 2 | **0** | `pdn/generatepdn-after-fix.log` |
| `PDN-0232` / `PDN-0233` (no grid / no shapes) | 1 / 1 | **0** / **0** | `pdn/generatepdn-after-fix.log` |
| `PDN-0179` (unable to repair channels) | 1 | **0** | `pdn/generatepdn-after-fix.log` |
| power-grid violations, VPWR | **74** | **0** | `pdn/VPWR-grid-errors-after-fix.rpt` |
| power-grid violations, VGND | 0 | **0** | `pdn/VGND-grid-errors-after-fix.rpt` |
| OpenROAD's own verdict | `[ERROR PSM-0069] Check connectivity failed on VPWR` | `[INFO PSM-0040] All shapes on net VPWR are connected.` | `pdn/generatepdn-after-fix.log` |
| | | `[INFO PSM-0040] All shapes on net VGND are connected.` | `pdn/generatepdn-after-fix.log` |

Both nets now report connected. Four `PDN-0110` warnings remain (four vias
that could not be dropped where the macro's geometry crowds the boundary);
they are warnings about *individual vias*, not about connectivity.

---

## 5. What is still open — honestly

The power grid is fixed. **The run still does not complete**, and the reason
is unrelated to the power grid:

```
[ERROR GPL-0301] Utilization 100.796 % exceeds 100%.
```

This is **pre-existing** — it is in the run's original `error.log` too, and it
is why the published GDS is a *routed layout* rather than a sign-off layout.
In that failing pass the placement carried **47,878 movable instances** where
the design has **1,272** (642 in the original clean pass), so the second
placement pass was handed a netlist it could not fit into the 1200 × 800 µm
core area.

| item | status | note |
|---|---|---|
| Power grid connectivity | **fixed and measured** | section 4 |
| `GPL-0301` utilization | **`fail`, open** | pre-existing; needs a floorplan or a netlist decision |
| DRC (Magic, KLayout) | **`not_run`** | the flow stopped before them |
| LVS | **`not_run`** | the PDK ships no runnable deck |
| IR / EM drop | **`not_run`** | the step was disabled for the original run |
| Sign-off | **none** | there is no `SignoffRecord` and no silicon |

A `not_run` is a valid result. None of the rows above may be reported as a
pass.

---

## 6. Reproducing the measurement

The fix is measured on the run's own placed ODB, without re-running the flow.
The probe reads the ODB the flow wrote at its `tapendcapinsertion` step, runs
OpenROAD's `GeneratePDN` against a candidate `PDN_CFG`, and then runs
OpenROAD's **own** `check_power_grid` — the same check that produced the 74
violations — and writes the result to per-net reports.

```sh
bash probe-pdn.sh pdn_cfg_ihp.fixed.tcl out-fixed env-m5-tm1.txt
grep -c 'violation type' out-fixed/VPWR-grid-errors.rpt   # 0
grep 'PSM-0040' out-fixed/probe.log                         # both nets connected
```

A probe arm is not a flow run: it measures the PDN step on the flow's own
placement. The numbers in section 4 are from the **flow's own step log**
(`pdn/generatepdn-after-fix.log`), not from the probe.

---

## 7. Why this is worth publishing

Every one of these three defects is **silent**. `-net` instead of `-nets` is
ignored rather than refused. A stripe lattice that drifts out of phase still
produces plausible-looking metal. A connect across four layers still prints a
grid report. None of them says "this is wrong" at the moment they are made —
the error surfaces 100 lines later, as a connectivity failure on a net, which
reads like a floorplan problem and sends you to the wrong file.

The three of them together took a routed GDS from "the power grid is not
connected" to "both nets connected", with the measurement in this directory.
The script, the log and the two reports are here so that the next person
does not have to rediscover them.

The general lesson, which is the part worth carrying:

> **A pg-pin shape is already metal.** If a macro is declared
> `-grid_over_pg_pins`, its supply bands *are* the grid. Do not draw a lattice
> on top of them, and do not assume they are uniformly pitched.
