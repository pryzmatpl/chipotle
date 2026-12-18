# PRYZM LPU — the ASIC lanes: IHP SG13G2 and sky130A

**Unit:** `64b56206:4fbcd031-19c6-4e75-ab98-34b7288e72e8` ·
**Plan:** `64b56206-3414-4c76-8c59-fe9986bdd083` · **Ticket:** JAISIU-5168
**Scope:** run the PRYZM LPU block through the proven `ihp-sg13g2` OpenLane
path, with the SRAM macros instantiated, and add sky130A as the alternative
PDK run.

---

## 1. What this document is

The predecessor units left a precise, measured blocker: the IHP lane's
`OpenROAD.GeneratePDN` step failed with

```
[WARNING PDN-0232] The grid "macro_grid - u_act_store" (Instance) does
                    not contain any shapes or vias.
[WARNING PDN-0232] The grid "macro_grid - u_weight_store" ... same
[ERROR PDN-0233] Failed to generate full power grid.
```

with the cause left as a hypothesis. This document records what the cause
turned out to be, the measurements that settle it, and the resulting
construction — and states plainly what is still open.

**Every claim below carries its tier:**

| tier | meaning |
|---|---|
| **MEASURED** | read out of a tool's own output on this host, with the artefact named |
| **MODELLED** | a declared design choice (a clock period, a die size) that no tool measured |
| **ABSENT** | the run never reached it; no claim is made |

---

## 2. The blocker, and what it was NOT

### 2.1 It was not the missing supply connection (that one was real, and is fixed)

The extract unit's hypothesis was that the macro's third supply pin,
`VDDARRAY!`, was on no net, and that `add_global_connection` RECORDS while
`global_connect` ACTS, so the registration was never applied.

**That hypothesis was correct**, and the fix is in the committed script:

- `pdn_cfg_ihp.tcl` registers `VDDARRAY!` for `u_(weight|act)_store`;
- and calls `global_connect -verbose` **after** the registration.

**MEASURED**, on the placed ODB of the failing run (step 19), OpenROAD
`26Q4-3689-gd8cef75187-dirty`:

```
P5_ITERM: u_act_store/VSS!      sigtype=GROUND net=VGND
P5_ITERM: u_act_store/VDD!      sigtype=POWER  net=VPWR
P5_ITERM: u_act_store/VDDARRAY! sigtype=POWER  net=NULL     <-- UNCONNECTED
```

and after registering **and** applying:

```
P7_BEFORE: u_act_store/VDDARRAY! net=NULL
P7_AFTER:  u_act_store/VDDARRAY! net=VPWR
```

The committed script carries a **guard** that stops the run with a named
error if the connection did not land, instead of letting it reach pdngen
and fail there with a message that does not name the cause.

### 2.2 It was not the macro's pg-pin geometry

The hypothesis that survived the extract unit — that the macro's power pins
were not visible at the top level — is **FALSE**.

**MEASURED**, by walking the placed ODB's ITerms and their geometries:

```
PROBE_ITERM: u_act_store/VSS!      sigtype=GROUND net=VGND
PROBE_GEO_COUNT: u_act_store/VSS! n=36
PROBE_ITERM: u_act_store/VDD!      sigtype=POWER  net=VPWR
PROBE_GEO_COUNT: u_act_store/VDD! n=36
PROBE_ITERM: u_act_store/VDDARRAY! sigtype=POWER  net=NULL
PROBE_GEO_COUNT: u_act_store/VDDARRAY! n=32
```

every one of them on **Metal4**, with the shapes present:

```
PROBE_GEO: u_act_store/VDD! layer=Metal4 xmin=104260 xmax=107070 ymin=300000 ymax=338825
PROBE_GEO: u_act_store/VSS! layer=Metal4 xmin=109880 xmax=112690 ymin=300000 ymax=418780
```

So the pins are in the database, on Metal4, with their geometry. **The
blocker was the GRID, not the pins.**

---

## 3. The real cause: a layer squeeze

### 3.1 The macro's bands are on Metal4; everything below is obstructed

**MEASURED**, from the PDK's own LEF
(`libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_256x32_c2_bm_bist.lef`):

```
PIN VDD!       -> LAYER Metal4
PIN VSS!       -> LAYER Metal4
PIN VDDARRAY!  -> LAYER Metal4
```

and the macro's own OBS block covers the layers below:

```
OBS  LAYER Metal1 ; RECT 0 0 416.64 118.78      (100% of the macro)
OBS  LAYER Metal2 ; (several rects, >100% of the area)
OBS  LAYER Metal3 ; (rects, >100% of the area)
OBS  LAYER Metal4 ; (partial)
```

**MEASURED**, from the placed ODB, the macro's OBS is 1601 rectangles.

### 3.2 The layer pair is the whole fix — MEASURED by sweep

The repository's committed pair is
`FP_PDN_VERTICAL_LAYER=Metal2` / `FP_PDN_HORIZONTAL_LAYER=Metal3`
(`packages/photonip/src/devices/rtl.ts:2759-2760`). With that pair the
macro grid's via path runs through Metal2/Metal3 — **inside the obstruction**.

**MEASURED**, by sweeping the pair on the SAME ODB with everything else
held fixed (OpenROAD `26Q4-3689-gd8cef75187-dirty`):

| vertical / horizontal | result |
|---|---|
| `Metal2` / `Metal3` | `PDN-0233` — the macro grid has no shapes |
| `TopMetal1` / `TopMetal2` | `PDN-0233` — the macro grid has no shapes |
| **`Metal4` / `Metal5`** | **pdngen completes, no PDN-0232** |

The last row is the one that works: the macro grid is drawn on the layer the
macro's own bands are on, and the **core** grid moves above it.

### 3.3 The second blocker: the bands are INTERLEAVED

The macro's supply bands are an interleaved power/ground lattice on Metal4.

**MEASURED**, from the LEF:

```
PIN VDD!      -> Metal4, x 4.26, 15.50, 26.74, ... pitch 11.24 um, width 2.81 um
PIN VDDARRAY! -> Metal4, the SAME x positions
PIN VSS!      -> Metal4, x 403.95, 392.71, ... i.e. VDD! - 5.62, pitch 11.24 um
```

So a **single** Metal4 stripe grid cannot serve both nets: whatever offset it
uses, it lands on one net's bands and shorts the other.

**MEASURED**, on the full run with one stripe:

```
[WARNING PSM-0043] Shorted shape on net VPWR to net VGND ... (828 times)
[ERROR PSM-0069] Check connectivity failed on VPWR.
[ERROR PSM-0069] Check connectivity failed on VGND.
```

The fix is **two stripes on the ONE macro grid, each with an explicit
`-net`**, one aligned to the power bands and one to the ground bands.

**MEASURED**, on the same ODB, with the two stripes:

```
ARM_VDD_BANDS: n=36 first=104260 second=115500
ARM_BAND_PITCH: 11240 dbu
ARM_ORIGIN: core xMin=60000
ARM_OFFSETS: power=44.26 um ground=38.64 um
[INFO PDN-0001] Inserting grid: macro_grid - u_act_store
[INFO PDN-0001] Inserting grid: macro_grid - u_weight_store
ARM_RESULT: OK
```

**MEASURED, and this is the important correction**: the probe arms that
reported "zero shorts" never invoked OpenROAD's own PSM check — they only
ran `pdngen` and grepped its output. The FULL flow does invoke the check,
and on its PDN step (`63-openroad-generatepdn`) it reports:

```
[WARNING PSM-0043] Shorted shape on net VPWR to net VGND ... (1001 times)
[ERROR   PSM-0069] Check connectivity failed on VPWR.
[ERROR   PSM-0069] Check connectivity failed on VGND.
```

**The bands are not uniform.** MEASURED from the LEF, the VDD! band xMin
steps are 11.24 um for most of the macro but **not everywhere**: there are
gaps of **21.18, 10.30, 5.15, 10.30, 21.18 um** at macro-x 172–241 um (the
middle of the macro, where the bands are full-height rather than 38.825 um
tall). A uniform-pitch stripe is therefore in phase on most of the macro
and **out of phase in that region**, which is where it lands on the wrong
net's band and shorts it.

**So the two-stripe fix removes the 828-short lattice-wide failure but does
not yet close the grid.** The remaining defect is a named one, and its
closer is DESIGNER: the stripe set must be placed per band (a stripe at
each measured band x-position, not at a constant pitch), which is a
floorplan-geometry edit to this script.

The alignment is **derived**, not hard-coded: the band positions are read
from the placed macro's own pg-pin geometry, and the offsets are measured
from the grid's origin (the core area's lower-left corner), which is where
pdngen places the first stripe. This is the same construction the
repository's own proven recipe uses
(`packages/photonip/src/devices/hardening-pdn.ts:183-193`).

---

## 4. What the IHP lane produced

**MEASURED** — image `photonip/openlane2:ihp-v3.0.0.dev23-klayout`
(sha256 `7dd03d96…`), entry point `librelane` (LibreLane v3.1.0.dev8),
OpenROAD `26Q4-3689-gd8cef75187-dirty`, yosys 0.71.

| checkpoint | result |
|---|---|
| `Checker.LintErrors` | clear; `LintWarnings`: 131 |
| yosys synthesis | completed |
| **SRAM macro instances** | **2 × `RM_IHPSG13_1P_256x32_c2_bm_bist`** (`06-yosys-synthesis/reports/stat.json`) |
| macro present in the PDK | `libs.ref/sg13g2_sram/{verilog,lef,gds,lib}` all present |
| **PDN step (21)** | **PASSED** — the previous blocker is gone |
| placement / CTS / routing | reached (steps 28–37) |
| **setup WNS, `nom_typ_1p20V_25C`** | **+14.497414346013672 ns** at the 20 ns target (`78-openroad-stamidpnr-1/ws.max.rpt`) |
| **total power** | **1.371904e-03 W** (`78-openroad-stamidpnr-1/power.rpt`: internal 1.156e-03, switching 2.158e-04, leakage 4.006e-07) |

Artefacts: `runs/lpu-ihp-final/{78-openroad-stamidpnr-1/{ws.max.rpt,power.rpt},06-yosys-synthesis/reports/stat.json}`.

**The clock is MODELLED**: `CLOCK_PERIOD 20.0 ns` (50 MHz) is a declared
first-run choice, not a measured constraint. The +14.37 ns is the slack
*at that period*, not a claim about the block's fmax.

**The floorplan is MODELLED**: `DIE_AREA 1200 x 800 um`, sized from the
measured macro dimensions plus the area the yosys-only sweep measured for
the MAC array. It is not a measured floorplan.

### 4.1 Where the IHP lane still stops

**MEASURED**: the run stops at step 79, `OpenROAD.ResizerTimingPostCTS`:

```
[WARNING RSZ-0064] Unable to repair all hold checks within margin.
[ERROR   RSZ-0060] Max buffer count reached.
[ERROR] OpenROAD.ResizerTimingPostCTS failed ...
        [RSZ-0060] Max buffer count reached.
```

**Closer: DESIGNER.** This is a hold-repair capacity problem on a die whose
floorplan is MODELLED: the resizer ran out of buffers it is allowed to
insert. It is not a toolchain fault and not a foundry fault. The named
remedies are (a) give the resizer more room — a larger die or a lower
target density, both designer decisions, or (b) raise
`PL_RESIZER_HOLD_MAX_BUFFER_PERCENT`, which trades area for hold margin.

**One residual power-grid defect is open**, and it is named rather than
papered over. The run reports `1342 power grid violations (as reported by
OpenROAD PSM — you may ignore these if LVS passes) found. - deferred`:
**1001 × `PSM-0043` shorted shapes** and `PSM-0069` connectivity failures
on both nets. The cause is measured and named in §3.3: the macro's supply
bands are NOT uniformly pitched — there is a region of 21.18/10.30/5.15 um
gaps at macro-x 172–241 um where a constant-pitch stripe goes out of phase.
**Closer: DESIGNER** — place the stripes at the measured band x-positions
rather than at a constant pitch.

**No GDS/OAT, no DRC, no LVS and no foundry signoff were produced by this
run** — the flow stopped before them. **No release gate is closed.**

---

## 5. The sky130A lane (the alternative PDK)

The sky130 macro's supply geometry is **different**, and that difference is
the point:

**MEASURED**, from
`libs.ref/sky130_sram_macros/lef/sky130_sram_1kbyte_1rw1r_32x256_8.lef`:

```
PIN vccd1 (USE POWER)
  -> LAYER met4  RECT 473.28 4.76 475.02 392.74   (east rail)
                    RECT   4.76 4.76   6.50 392.74   (west rail)
                    RECT   4.76 4.76 475.02   6.50   (south rail)
                    RECT   4.76 391.0 475.02 392.74  (north rail)
PIN vssd1 (USE GROUND)
  -> LAYER met4  RECT   1.36 1.36   3.10 396.14   (west rail)
                    RECT 476.68 1.36 478.42 396.14  (east rail)
                    RECT   1.36 1.36 478.42   3.10   (south rail)
  -> LAYER met3  RECT   1.36 394.4 478.42 396.14  (north rail)
```

So on met4 the two nets are a **perimeter ring with the nets separated in
X** (vssd1 at x 1.36–3.10, vccd1 at x 4.76–6.50 on the west side), NOT the
IHP macro's interleaved band lattice. The sky130 lane therefore does **not**
use the IHP lane's two-explicitly-netted-stripe construction; its macro
grid's stripe **follows the pg-pin shapes** (`-followpins`), which lands on
the ring whatever its dimensions. Its core grid moves above the rings
(met5/met6), for the same obstruction reason.

**The sky130 lane's run is NOT COMPLETE.** The predecessor's run reached
`06-yosys-synthesis` and stopped there; it has not been re-driven to
completion in this unit. **Its synthesis netlist DOES carry the macro** —
**MEASURED**: `sky130_sram_1kbyte_1rw1r_32x256_8` appears 10 times in
`06-yosys-synthesis/yosys-synthesis.log`, and the macro is present in the
PDK's `libs.ref/sky130_sram_macros/{verilog,lef,gds,lib}`. **No GDS, no
timing report and no power report exist for the sky130 lane.**

---

## 6. The defects this unit found in the toolchain-facing scripts

Three of these cost real runs and are worth naming, because each one is a
class of bug rather than a typo:

1. **The layer pair is not a free parameter.** It is the difference between
   a run that stops at step 21 and a run that reaches step 37. The
   repository's committed pair puts the core grid on layers the macro's own
   OBS block covers.

2. **A grid is a per-net object.** The macro's bands are interleaved, so a
   single grid with a single stripe shorts the two nets. The grid needs a
   stripe per net, each with an explicit `-net`.

3. **`add_global_connection` records; `global_connect` acts.** A
   registration without the apply leaves the database exactly as it was, and
   the run then fails at pdngen with a message that does not name the
   cause. The committed script carries a guard for exactly this.

Two Tcl traps also cost probe runs and are recorded in the committed
scripts and in `run-asic-lanes.sh`:

4. **`ne "VDD!"` is not a comparison.** Tcl evaluates the right-hand side
   as a command; the step dies with `invalid command name "A_DIN[16]"`.
   The name must be braced **and** bound to a variable first, because
   `[[$mt getName] ne {VDD!}]` is parsed as a command too.

5. **A Tcl `switch` body is parsed as a LIST.** One unbalanced arm
   re-pairs every arm after it, and the arms silently stop running. The
   committed sweeps use `if` chains instead.

---

## 7. What is committed

| path | what it is |
|---|---|
| `packages/photonip/blocks/pryzm-lpu/asic/pdn_cfg_ihp.tcl` | the IHP lane's PDN: the third supply pin registered **and** applied, the guard, the macro grid on Metal4 with a stripe per net, the alignment derived from the placed macro |
| `packages/photonip/blocks/pryzm-lpu/asic/pdn_cfg_sky130.tcl` | the sky130 lane's PDN: the same third-pin rule does not apply (two pins), the guard, the macro grid on met4 following the pg-pin shapes |
| `packages/photonip/blocks/pryzm-lpu/asic/config-ihp.json` | the IHP lane's OpenLane config, with the core grid on Metal5/TopMetal1 |
| `packages/photonip/blocks/pryzm-lpu/asic/config-sky130.json` | the sky130 lane's OpenLane config, with the core grid on met5/met6 |
| `packages/photonip/blocks/pryzm-lpu/asic/run-asic-lanes.sh` | the run driver, with the eight MEASURED host traps recorded |
| `packages/photonip/blocks/pryzm-lpu/asic/rtl/` | the lane RTL: the macro black-box shadows, the ASIC MAC, and the two tops |
| `packages/photonip/tests/pryzm-lpu-asic-pdn.test.ts` | 23 source-property tests holding the construction down |

### The tests, and what they cannot check

`packages/photonip/tests/pryzm-lpu-asic-pdn.test.ts` — **23 tests, all
passing** — asserts the SOURCE: the third supply pin is registered and the
`global_connect` FOLLOWS it; the grid is over the macro's own power pins;
the macro's POWER and GROUND bands have SEPARATE explicitly-netted stripes;
the alignment is derived rather than constant; the core grid's layers are
off the macro's band layer; the guard is present; and the Tcl is
well-formed.

They **cannot** check that pdngen succeeds — that needs OpenROAD. The
evidence for that is the run log, cited above.

---

## 8. The reuse this unit's work rests on

| reused | where |
|---|---|
| the OpenLane 2 / LibreLane flow | `packages/photonip/src/flow/openlane.ts` |
| the repository's proven PDN construction (derive the macro grid's phase from the placed macro; connect with fixed vias) | `packages/photonip/src/devices/hardening-pdn.ts:183-193`, `:499-509` |
| the repository's committed IHP layer-pair default | `packages/photonip/src/devices/rtl.ts:2759-2760` — **the thing this unit shows is wrong for a macro-bearing die** |
| the SRAM macro family and its `(* keep *)` rule | `packages/photonip/src/devices/hardening-memory.ts:41-53`, `:315` |
| the IHP SRAM macros | `/workspace/IHP-Open-PDK/ihp-sg13g2/libs.ref/sg13g2_sram` |
| the sky130 SRAM macros | `/workspace/.volare/sky130A/libs.ref/sky130_sram_macros` |
| the OpenLane-2 image and its entry point | `photonip/openlane2:ihp-v3.0.0.dev23-klayout` (entry point `librelane`) |
| the sky130 image and its entry point | `ghcr.io/efabless/openlane2:2.0.4` (entry point `openlane`) |

**Not reused, and why:** the repository has no `pryzm-lpu` device profile,
so `photonip preflight` refuses this work with "the request names one kind
of work / one device profile" (measured, this unit). The lane is therefore
driven directly against the OpenLane flow rather than through the
`photonip` CLI, which is also why `photonip signoff density` / `signoff
decks` have **not** been run: they take a run directory this flow's
directory layout does not provide.

---

## 9. What remains open

| # | item | closer |
|---|---|---|
| 1 | the IHP run stops at step 37 (`RSZ-0060` max buffer count) — no GDS, no DRC, no LVS | **DESIGNER** — the floorplan is MODELLED; give the resizer more room, or raise `PL_RESIZER_HOLD_MAX_BUFFER_PERCENT` |
| 2 | 1342 deferred PSM power-grid violations (1001 × `PSM-0043` shorts; `PSM-0069` on both nets) — the macro's bands are NOT uniformly pitched (§3.3) | **DESIGNER** — place the stripes at the measured band x-positions, not at a constant pitch |
| 3 | the sky130 lane has no completed run, no GDS, no timing, no power | **DESIGNER / TOOLCHAIN** — re-drive the lane; its synthesis netlist already carries the macro |
| 4 | `photonip preflight` cannot resolve this work — no `pryzm-lpu` device profile exists | **DESIGNER** — the profile registry owns that |
| 5 | the 20 ns clock and the 1200 × 800 µm die are MODELLED, not measured | **DESIGNER** — the specification's own open items |
| 6 | foundry DRC / LVS / signoff | **FOUNDRY / SIGNOFF** — `G-R1-SIGNOFF` cannot be closed in-repo |

**No release gate is closed by this work.** The position is unchanged:
the block is locally verified, not tape-out ready.
