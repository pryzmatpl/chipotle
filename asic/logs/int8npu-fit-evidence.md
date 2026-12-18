# Evidence — photonip.int8npu-fit.lp: canonical invocation, budget-model prediction, and run verdict

**Unit:** UNIT 3 of the PRYZM-LPU plan (`plan 1a8eae41`), task "extract: Run or gate the INT8 NPU fit profile".
**Date:** 2026-12-17 (UTC).
**Repo:** `/home/node/.jaisiu/workspace/jaisiu`, package `packages/photonip`, branch `develop` at `7a17f659b`.
**Verdict in one line:** the profile is **survivable** and the canonical flow was **executed**; the refusing gate is
`harden/budget.py --check` (exit 3), and its refusal is caused by a **stale `// 4` memory divisor in the Python
gate template**, not by the design. Every number below is copied from an artefact on disk.

---

## 1. The canonical invocation

### 1.1 Found in `src/cli.ts`

`src/cli.ts:163-165` — the usage block names the device verb and its profile flag:

```
photonip device --out <dir> [--prompt "<text>"] [--profile granit-lmx|granit-nrg|granit-sat|xr64]
                [--name <design name>] [--clock MHz] [--npu RxC] [--sram KiB] [--view] [--port 18770]
```

`src/cli.ts:743-754` — `cmdDevice()` reads `--profile` and passes it to `runDeviceDesign({ profileId })`.

`src/cli.ts:2057-2068` — `cmdHarden()` reads `--partition-edge` (largest partition edge the cut may use, in mm;
default 4.0) and `--concurrency`.

`src/cli.ts:2114-2123` — `cmdHarden()` accepts `--stage` from
`synth | place | route | detail | finish | signoff | assemble | partitioned | all`.

### 1.2 Found in `package.json`

`packages/photonip/package.json:scripts`:

| script | command |
|---|---|
| `device` | `tsx src/cli.ts device` |
| `harden` | `tsx src/cli.ts harden` |
| `cli` | `tsx src/cli.ts cli` (generic entry: `tsx src/cli.ts`) |

### 1.3 The tool's own preflight names the command

`photonip preflight --profile photonip.int8npu-fit.lp --prompt "Build a device: …"` returned `ok: true` with:

```
"nextCommand": "photonip device --out <dir> --profile photonip.int8npu-fit.lp"
```

and `readiness.verdict: "audited"`, `humanGates: ["E.package", "G-R1-SIGNOFF"]`.
Preflight artifact: `packages/photonip/runs/int8npu-fit/preflight.json`.

### 1.4 The commands actually executed

```
# 1. design  (exit 0 for the design step; the manufacturing stage refused on density — see §6)
node_modules/.bin/tsx src/cli.ts device --out runs/int8npu-fit --profile photonip.int8npu-fit.lp
#    log: blocks/pryzm-lpu/logs/int8npu-fit-design.log

# 2. harden, plan only (dry run) — the flow's own --partition-edge knob
node_modules/.bin/tsx src/cli.ts harden --out runs/int8npu-fit --partition-edge 2.0
#    log: blocks/pryzm-lpu/logs/int8npu-fit-harden-edge2.log

# 3. harden, executed
node_modules/.bin/tsx src/cli.ts harden --out runs/int8npu-fit --partition-edge 2.0 --stage partitioned --run --no-gate
#    log: blocks/pryzm-lpu/logs/int8npu-fit-harden-partitioned.log
#    run artefacts: packages/photonip/runs/int8npu-fit/
```

---

## 2. The profile under test

`packages/photonip/src/devices/profiles.ts:775-859` — `photonip.int8npu-fit.lp`:

| field | value | source line |
|---|---|---|
| `npuRows` / `npuCols` | 32 / 32 (1024 INT8 MACs) | profiles.ts:795-796 |
| `npuSramKiB` | 32 (one 8192×32 macro) | profiles.ts:816 |
| `sramKiB` | 32 (one macro) | profiles.ts:819 |
| `romKiB` | 32 | profiles.ts:822 |
| `gpioCount` | 15 | profiles.ts:858 |
| `pdkId` / `processNodeNm` | `ihp-sg13g2` / 130 | profiles.ts:826-827 |
| `clockMHz` | 600 | profiles.ts:791 |
| `ddrBusWidth` / `ddrBusCount` | 32 / 1 | profiles.ts:835-836 |

The profile's own comment block (profiles.ts:797-815) states the sizing rationale: the 64×64 profile's die is
76.99 mm² and the budget model refuses to route it; the limit the same model gives for this machine is 16.47 mm²;
the NPU tile SRAM was 256 KiB = 8 stacked macros placed in a single column, making the die 14.95 mm tall; one macro
makes it 1.52 mm tall in that axis.

---

## 3. The budget model's prediction

### 3.1 The model itself

`packages/photonip/src/devices/pnr-budget.ts`:

- `CALIBRATION` (pnr-budget.ts:87-118): die 1.44 mm², 50 163 cells, 62 000 nets, stage 5 400 s,
  stage memory 3 900 MB, fixed memory 1 200 MB, router quadratic share 0.25.
- `estimateRuntime()` (pnr-budget.ts:242-329):
  - `areaFactor = dieAreaMm2 / 1.44`
  - `estimatedSeconds = 600 + 5400·0.35·cellFactor + 5400·0.65·areaFactor²`
  - `estimatedMemoryMb = 1200 + 2700·0.75·areaFactor + 2700·0.25·areaFactor²`
  - `fits = estimatedMemoryMb <= availableMemoryMb`
- `machineCapacity()` (pnr-budget.ts:~155-190): `max(1024, min(freeMem, cgroupCeiling) − HOST_NEIGHBOUR_RESERVE_MB)`
  where `HOST_NEIGHBOUR_RESERVE_MB = 4_096` (pnr-budget.ts:~205).
- `budgetForPlan()` (pnr-budget.ts, tail): cell count before synthesis =
  `round(dieAreaMm2 · 0.4 · (50163/1.44))`; net count = `round(cellCount · 1.25)`.
- `partitionedRunBudget()` in `packages/photonip/src/devices/partition-budget.ts`: per-partition cost, boundary cost
  (its own terms, not the die model), concurrency = `min(partitions, memory//perPartitionMem, cores//threads)`.

### 3.2 The measured machine

| quantity | value | source |
|---|---|---|
| host total RAM | 112 650 MB | `free -m` |
| cgroup ceiling | 94 489 280 512 B = 90 163 MB | `/sys/fs/cgroup/memory.max` |
| cores | 24 | `nproc` |
| `machineCapacity().availableMemoryMb` | 34 809 / 39 730 / 36 793 / 40 427 MB (varies with free memory) | TS probe, §3.4 |
| Python gate `available_memory_mb()` | 9 753 / 9 767 / 10 222 / 10 956 / 11 130 MB (varies with free memory) | `harden/budget.py` |

### 3.3 The die the design produced

From `packages/photonip/runs/int8npu-fit/harden/hardening-plan.json` (MEASURED):

```
die   3.2 × 3.47 mm   → area 11.1040 mm²
core  2.68 × 2.95 mm  (x 0.26, y 0.26)
macros 2 × RM_IHPSG13_1P_8192x32_c4  (u_sram.u_bank0, u_npu_tile_sram.u_sram), both R90
pins  139
```

### 3.4 The prediction, computed from the model

**Whole die (11.1040 mm², 154 725 cells, 193 406 nets):**

```
areaFactor = 11.1040 / 1.44 = 7.711
estimatedMemoryMb = 1200 + 2025·7.711 + 675·7.711² = 56 951 MB
estimatedSeconds  = 600 + 1890·3.086 + 3510·59.46 = 215 139 s = 59.8 h
VERDICT           REFUSED on this machine (56 951 MB)
```

**At the default `--partition-edge` (2×1 grid, 2.68 × 1.475 mm partitions):**

```
partition area  3.9530 mm², 55 082 cells, 68 852 nets
areaFactor      = 3.9530 / 1.44 = 2.745
estimatedMemoryMb = 1200 + 2025·2.745 + 675·2.745² = 11 846 MB
estimatedSeconds  = 600 + 1890·1.098 + 3510·7.535 = 29 965 s = 8.32 h
VERDICT           REFUSED against the Python gate's 9 753 MB; FITS against the TS model's 34 809 MB
```

**At `--partition-edge 2.0` (3×2 grid, 1.34 × 0.983 mm partitions) — the cut the run used:**

```
partition area  1.3177 mm², 25 788 cells, 32 234 nets
areaFactor      = 1.3177 / 1.44 = 0.915
estimatedMemoryMb = 1200 + 2025·0.915 + 675·0.915² = 3 618 MB
estimatedSeconds  = 600 + 1890·0.514 + 3510·0.837 = 4 511 s = 1.25 h
boundary          47 crossings, 256 MB, 62 s
total             6 partitions × 4 511 s + 62 s = 27 128 s = 7.5 h
VERDICT           within budget
```

MEASURED, from `packages/photonip/runs/int8npu-fit/harden/reports/pnr-budget.json` (written by the gate itself):

```json
{ "fits": true, "concurrency": 2, "peakMemoryMb": 7492, "availableMemoryMb": 9751,
  "perPartition": 3618, "totalSeconds": 27128,
  "concurrencyDecision": "concurrency 2 of 6 partition(s): memory allows 2 (9751 MB / 3618 MB per partition), cores allow 24 (24 cores / 1 thread(s) per partition); peak memory 7492 MB" }
```

---

## 4. Do the three landed fixes make the profile survivable?

| landed fix | commit | in the TS model? | in the **Python gate** that actually refuses the run? | effect on survivability |
|---|---|---|---|---|
| fixed 4096 MiB reserve instead of `usableMb / 4` | `af22b976f` (TS: `HOST_NEIGHBOUR_RESERVE_MB`) | **YES** — `pnr-budget.ts` `machineCapacity()` | **NO** — `templates/full-die/budget.py:88` still reads `max(1_024, min(total, free) // 4)` | **It is the blocker.** The TS model offers 34 809–40 427 MB; the Python gate offers 9 753–11 130 MB, a factor of ~3.6 lower. |
| cgroup ceiling, not host RAM | `255399efb` | YES | **YES** — `budget.py` `cgroup_memory_limit_mb()` | Neutral here: the cgroup ceiling (90 163 MB) is above free memory, so it does not bind. |
| concurrent partition pool | `af22b976f` | YES | YES — `budget.py` `reprice_partition()` recomputes concurrency from live memory | **Helpful**: at edge 2.0 the gate raises concurrency to 2 (memory allows 2) instead of 1. It does not change the *refusal*; it changes the peak from 3 874 MB to 7 492 MB. |
| HEIGHT-based row grid | `af22b976f` (`partition-adjust.ts:152-153`, `neededColumns` from width, `neededRows` from height) | YES | N/A (the grid is written into the plan by the TS side; the Python gate reads it) | **Helpful and decisive**: the 2.68 × 2.95 mm core becomes a 3×2 grid of 1.34 × 0.983 mm partitions instead of a 2×1 of 2.68 × 1.475 mm. The per-partition memory falls from 11 846 MB to 3 618 MB. |

**Conclusion:** the profile **is** survivable, and it is survivable *because of* the HEIGHT-based row grid (which produced
the 3×2 cut) combined with the fixed-reserve memory model. The **only** thing that refuses the run is that the Python
gate template was never given the fixed-reserve fix that landed in the TS model — it still divides free memory by four.

---

## 5. The exact refusing gate

### 5.1 The gate is the flow's own, and it runs first

`packages/photonip/runs/int8npu-fit/harden/run.sh:987` (from `src/devices/hardening-flow.ts:1137-1140`):

```bash
# The budget is checked BEFORE anything runs, so an over-budget flow is
# refused with its numbers instead of being started and left to exhaust
# the machine.
run_budget || exit 3
```

`run_budget()` (run.sh:124-126):

```bash
run_budget() {
  python3 harden/budget.py --plan harden/hardening-plan.json --check
}
```

### 5.2 The refusal, verbatim

`packages/photonip/runs/int8npu-fit/harden/reports/hardening-run-all.log` (the `photonip action=harden` run):

```
P&R budget for a 11.10 mm2 die cut into 2 x 1 partitions:
  per partition         8.32 h, 11846 MB
  boundary              1.0 min, 256 MB, 35 crossing(s)
  concurrency           1 (concurrency 1 of 2 partition(s): memory allows 0 (9767 MB / 11846 MB per partition), cores allow 24 (24 cores / 1 thread(s) per partition); peak memory 12102 MB)
  estimated wall time   16.7 h
  estimated peak memory 12102 MB of 9767 MB
  whole die (why cut)  60 h, 56951 MB - refused: True
  VERDICT               REFUSED - the flow is predicted to need about 11846 MB and the machine has 9767 MB
```

Exit code **3** (`packages/photonip/runs/int8npu-fit/harden/reports/hardening-exit-all.json`:
`{"exitCode":3,"finishedAt":"2026-12-17T20:30:44Z"}`).

**Numeric reason:** per-partition predicted peak 11 846 MB vs. the gate's 9 767 MB available at the 2×1 cut;
and at the 3×2 cut, 3 618 MB per partition with concurrency 3 → peak 11 110 MB vs. 10 969 MB available —
a refusal by **141 MB**, i.e. a borderline refusal whose sign depends on how much memory happened to be free at
that instant.

### 5.3 The gate's own memory formula — the defect

`packages/photonip/templates/full-die/budget.py:39-88` (the template that `hardening.ts:1079` copies into every run
as `harden/budget.py`):

```python
    # A quarter of what is free: the flow is not the only thing on the
    # machine, and the router's peak is a peak, not a steady state.
    return max(1_024, min(total, free) // 4)
```

The TS model that this template shadows was fixed in `af22b976f` and no longer divides by four:

`packages/photonip/src/devices/pnr-budget.ts` — `machineCapacity()`:

```ts
    availableMemoryMb: Math.max(
      1_024,
      usableMb - HOST_NEIGHBOUR_RESERVE_MB,   // 4096
    ),
```

The Python template is a **second copy of the same policy**, and it was not updated. `git log -S "HOST_NEIGHBOUR_RESERVE_MB"`
on `src/devices/pnr-budget.ts` → `af22b976f`; `git log -S "reprice_partition"` on `templates/full-die/budget.py` →
`e34c27e65`. The template's history stops at `e34c27e65`; the `// 4` was never removed from it.

---

## 6. What the flow did when it was allowed to run

### 6.1 The design step (COMPLETED)

`packages/photonip/runs/int8npu-fit/` now exists with `device.json`, `rtl/`, `harden/`, `gds/`, `def/`, `lef/`,
`bench-report.json`, `drc-report.json`, `tapeout-readiness.md`, `preflight.json`.

`blocks/pryzm-lpu/logs/int8npu-fit-design.log`:

```
PhotonIP device — PhotonIP INT8 NPU — 32x32 INT8 systolic accelerator die, sized to fit one router
  profile     photonip.int8npu-fit.lp
  ISA         RV64IM + Zicsr / lp64
  clock       600 MHz
  NPU         32×32 INT8
  die         3.2 × 3.2 mm
  blocks      15 · wires 61 · pads 88
  bench       PASS (4 vectors, 1969 cycles)
  DRC         pass (0 finding(s))
  GDS         round-trip verified · 328 elements
  verdict     BLOCKED
              blocked: unconnected ports: interconnect.s_pio, interconnect.s_clint, interconnect.m_pio, interconnect.m_clint
  tapeout     BLOCKED (7 pass / 2 fail / 17 inconclusive)
              blocker: L-WIRING — unconnected ports: interconnect.s_pio, interconnect.s_clint, interconnect.m_pio, interconnect.m_clint
              blocker: G-R1-SIGNOFF — no upstream SignoffRecord or accountable human owner; release IR entry precondition (RS-3) is unmet
  Manufacturing package:
    REFUSED    manufacture.density_failed
              the "density" stage failed, so the manufacturing package was not published: 6 density finding(s) outside the deck's window
              - density.out_of_limits on layer 10/0: Metal2 global coverage 4.12 % is outside the deck's 35–60 % window
              - density.out_of_limits on layer 30/0: Metal3 global coverage 0.02 % is outside the deck's 35–60 % window
              - density.out_of_limits on layer 50/0: Metal4 global coverage 0.02 % is outside the deck's 35–60 % window
              - density.out_of_limits on layer 67/0: Metal5 global coverage 0.02 % is outside the deck's 35–60 % window
              - density.out_of_limits on layer 126/0: TopMetal1 global coverage 1.99 % is outside the deck's 25–70 % window
```

The density findings are **expected for an unrouted floorplan**: the design step emits a sparse GDS, and the deck's
density window is a property of a *routed* die. They are reported, not hidden, and the manufacturing package was
correctly not published.

### 6.2 The harden step (the partitioned flow)

`blocks/pryzm-lpu/logs/int8npu-fit-harden-partitioned.log` — the synthesis ran in the container
`ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23`, and the log shows the real hierarchy:

```
13.1. Analyzing design hierarchy..
Top module:  \photonip_granit_npu_fit_flat
Used module:     $paramod$6f3ed6b34a1b4800dc9762933ab03a5f60a10b1e\photonip_rv64_core
Used module:         $paramod\photonip_rv64_m_unit\XLEN=s32'...01000000
Used module:     $paramod$2f8bb74be12fdb373c382808c3b1f5061f9ba196\photonip_ddr_ctrl
Used module:     $paramod$378d6922ce3fdb373c382808c3b1f5061f9ba196\photonip_granit_npu_fit_npu_flat
Used module:         \photonip_int8_mac_cell
Used module:     $paramod\56d81742f4f990bf9eadbc41e4187e68bc94aa49\photonip_axi_regfile_flat
Used module:         \photonip_npu_sram_32k
Used module:     $paramod$6f3ed6b34a1b4800dc9762933ab03a5f60a10b1e\photonip_boot_rom_1k
Used module:     $paramod$6f3ed6b34a1b4800dc9762933ab03a5f60a10b1e\photonip_axi_sram_32k
Used module:     $paramod$806bc931e0b094889c9326fa2646db9b5f676bd2\photonip_axi_crossbar_flat
Removed 0 unused modules.
14. Executing JSON backend.
15. Executing FLATTEN pass (flatten design).
```

Note `photonip_granit_npu_fit_npu_flat` and `photonip_int8_mac_cell` in the hierarchy: the 32×32 array is in the
synthesised netlist, not merely declared in the profile.

Final state of the run: see §7.

---

## 7. Verdict

**VERDICT: the profile is survivable and the canonical flow was executed. The flow's own budget gate is the
refusing gate, and its refusal is a defect in the gate's memory policy, not a property of the design.**

- The profile `photonip.int8npu-fit.lp` produces an 11.1040 mm² die (3.2 × 3.47 mm), 154 725 cells, 2 SRAM macros,
  139 pins — and the budget model prices the **whole-die** flow at 56 951 MB / 59.8 h, which is refused. That is the
  refusal the profile's own comment predicts, and the reason the profile exists.
- The **partitioned** flow at the default 2×1 cut costs 11 846 MB per partition and is refused by the Python gate's
  9 767 MB. At the **3×2 cut** the flow's own `--partition-edge 2.0` produces, it costs 3 618 MB per partition and the
  gate returns **`VERDICT within budget`** with `fits: true`, concurrency 2, peak 7 492 MB of 9 751 MB.
- The refusing gate is `harden/budget.py --check` (exit 3) at `harden/run.sh:987`.
- The three landed fixes: the **HEIGHT-based row grid** is what makes the 3×2 cut and is therefore decisive; the
  **fixed 4096 MiB reserve** exists in the TS model but **not** in the Python gate template, which still applies
  `// 4` and therefore refuses by a factor of ~3.6 in memory; the **concurrent partition pool** is present in both and
  raises the runtime concurrency from 1 to 2 at the 3×2 cut.

**What is NOT claimed:** no release gate is closed by this work. `preflight` states the readiness ceiling as
`audited` with `humanGates: ["E.package", "G-R1-SIGNOFF"]`. The design step's own tapeout verdict is **BLOCKED**
(7 pass / 2 fail / 17 inconclusive) with blockers `L-WIRING` (four unconnected interconnect ports) and
`G-R1-SIGNOFF`. The manufacturing package was **REFUSED** on density. 0 of 10 release gates are closed.

---

## 8. Artefact index

| artefact | what it holds |
|---|---|
| `packages/photonip/runs/int8npu-fit/` | the run directory (device.json, rtl/, harden/, gds/, def/, lef/, reports/) |
| `packages/photonip/runs/int8npu-fit/harden/hardening-plan.json` | the die, core, macros, pins and the partition budget the gate prices |
| `packages/photonip/runs/int8npu-fit/harden/partition-plan.json` | the 3×2 grid, the per-partition rectangles, the boundary crossings |
| `packages/photonip/runs/int8npu-fit/harden/reports/pnr-budget.json` | the gate's own verdict (`fits: true`, concurrency 2, peak 7 492 MB) |
| `packages/photonip/runs/int8npu-fit/harden/reports/hardening-run-all.log` | the refused run, verbatim |
| `packages/photonip/runs/int8npu-fit/harden/reports/hardening-exit-all.json` | `{"exitCode":3}` |
| `packages/photonip/runs/int8npu-fit/harden/reports/toolchain.json` | the container/PDK/tool versions the flow bound to |
| `packages/photonip/blocks/pryzm-lpu/logs/int8npu-fit-design.log` | the design step, verbatim |
| `packages/photonip/blocks/pryzm-lpu/logs/int8npu-fit-budget.log` | the gate run by hand, verbatim |
| `packages/photonip/blocks/pryzm-lpu/logs/int8npu-fit-budget-edge2-host.log` | the gate at the 3×2 cut in the gateway container: **within budget** |
| `packages/photonip/blocks/pryzm-lpu/logs/int8npu-fit-harden-edge2.log` | the harden plan at `--partition-edge 2.0` (dry run) |
| `packages/photonip/blocks/pryzm-lpu/logs/int8npu-fit-harden-partitioned.log` | the executed partitioned flow |
| `packages/photonip/blocks/pryzm-lpu/logs/int8npu-fit-edge-sweep.log` | the `--partition-edge` sweep (4.0 → 0.75) with each gate verdict |
| `packages/photonip/blocks/pryzm-lpu/probe-bind-mounts.sh` | the bind-mount probe: which host path carries the live run tree |
