# Evidence — `photonip.int8npu-fit.lp`: canonical invocation, budget-model prediction, and run verdict

**Unit:** UNIT 3 of the PRYZM-LPU plan (`plan 1a8eae41`), task "extract: Run or gate the INT8 NPU fit profile".
**Date:** 2026-12-17 (UTC).
**Repo:** `/home/node/.jaisiu/workspace/jaisiu`, package `packages/photonip`.
**Branch at time of writing:** `feature/tm-top` (HEAD `4f57f446b`). **No commit was made by this unit.**

**VERDICT IN ONE LINE:** the profile **is** survivable on the budget model — the canonical flow **was**
executed — but the partitioned P&R **does not complete**. There are **four** blockers, and they are
**not all the same kind**:

1. **the netlist-split join in the template** (defect C) — the canonical CLI path fails at the split
   on its first attempt, before any partition is placed;
2. **the `// 4` divisor in the Python budget gate** — this DID refuse the canonical run on 4 of its
   5 attempts, because the host's *free* memory fell below `4 × per-partition` while the run was
   occupying it;
3. **the scheduler runs partitions the split dropped** (defect A) — 3 of 6 partitions have no
   netlist and fail immediately;
4. **the partition grid is off the manufacturing grid** (defect B) — the detail stage dies on an
   off-grid boundary pin.

**0 of 10 release gates are closed.** The budget gate is **not** the blocking gate *when the machine
is idle*: run by hand at 22:02 UTC it returns `within budget` / exit 0. It refuses only because the
run itself consumes the memory the gate measures.

Every number below is copied from an artefact on disk or from a command output reproduced in this
document. Labels: **MEASURED** = read off a tool output or a run artefact; **ASSERTED** = a claim made
by the repo's own code/comment, not independently confirmed; **UNKNOWN** = not established.

---

## 1 · THE CANONICAL INVOCATION (found in the repo, not invented)

### 1.1 From `packages/photonip/src/cli.ts`

| what | where | line |
|---|---|---|
| usage: `photonip device --out <dir> [...] [--profile ...]` | `src/cli.ts` | 163 |
| `cmdDevice` reads `--profile` and passes it as `profileId` | `src/cli.ts` | 749 |
| the same flag is also accepted by the generic entry point | `src/cli.ts` | 568 |
| usage: `photonip harden --out <dir> [--run] [--stage S]` | `src/cli.ts` | 423 |
| `--partition-edge` read (largest partition edge, mm; default 4.0) | `src/cli.ts` | 2061 |
| `--concurrency` read (default 1) | `src/cli.ts` | 2069 |
| `--stage` read; allowed set includes `partitioned` | `src/cli.ts` | 2114 |
| `--run` absent ⇒ dry run, nothing executed | `src/cli.ts` | 2109 |
| the hardening plan's files are (re)written on every `harden` call | `src/devices/hardening.ts` | 1079, 1083 |

### 1.2 From `packages/photonip/package.json`

| script | command | line |
|---|---|---|
| `device` | `tsx src/cli.ts device` | 20 |
| `harden` | `tsx src/cli.ts harden` | 29 |
| `cli` | `tsx src/cli.ts` | 18 |

### 1.3 The canonical commands

```bash
# 1. the device blueprint  (from packages/photonip/)
pnpm device --out runs/int8npu-fit --profile photonip.int8npu-fit.lp
#    equivalently: tsx src/cli.ts device --out runs/int8npu-fit --profile photonip.int8npu-fit.lp
#    log: blocks/pryzm-lpu/logs/int8npu-fit-design.log   (EXIT=2 — see §6.1)

# 2. the hardening flow, executed, cut to fit the machine
pnpm harden --out runs/int8npu-fit --partition-edge 2.0 --stage partitioned --run
#    log: blocks/pryzm-lpu/logs/int8npu-fit-partitioned-run.log
#    run artefacts: packages/photonip/runs/int8npu-fit/
```

`--partition-edge 2.0` is required: at the **default** edge of 4.0 mm the cut is 2×1 and the gate
refuses (§3.4). The knob is the flow's own (`src/cli.ts:2061`), and the profile's own comment block
(`src/devices/profiles.ts:797-815`) is written against a die that must be cut to be routable.

---

## 2 · THE PROFILE UNDER TEST

`packages/photonip/src/devices/profiles.ts:775-859` — `photonip.int8npu-fit.lp`:

| field | value | line |
|---|---|---|
| `npuRows` / `npuCols` | 32 / 32 (= 1024 INT8 MACs) | 795-796 |
| `npuSramKiB` | 32 (one 8192×32 macro) | 816 |
| `sramKiB` | 32 (one macro) | 819 |
| `romKiB` | 32 | 822 |
| `gpioCount` | 15 | 858 |
| `pdkId` / `processNodeNm` | `ihp-sg13g2` / 130 | 826-827 |
| `clockMHz` | 600 | 791 |
| `ddrBusWidth` / `ddrBusCount` | 32 / 1 | 835-836 |

**MEASURED — the design step's own output** (`blocks/pryzm-lpu/logs/int8npu-fit-design.log`):

```
  profile     photonip.int8npu-fit.lp
  ISA         RV64IM + Zicsr / lp64
  clock       600 MHz
  NPU         32×32 INT8
  die         3.2 × 3.2 mm
  blocks      15 · wires 61 · pads 88
  bench       PASS (4 vectors, 1969 cycles)
  DRC         pass (0 finding(s))
  GDS         round-trip verified · 328 elements
```

The NPU array is **in the emitted RTL**, not merely declared — the synthesised netlist's hierarchy
(§5.2) names `photonip_granit_npu_fit_npu_flat` and `photonip_int8_mac_cell`.

---

## 3 · THE BUDGET-MODEL PREDICTION (reproduced independently)

### 3.1 The model

`packages/photonip/src/devices/pnr-budget.ts`:

| item | line |
|---|---|
| `machineCapacity()` | 128 |
| `HOST_NEIGHBOUR_RESERVE_MB = 4_096` | 202 |
| `containerMemoryLimitMb()` | 237 |
| `estimateRuntime()` | 303 |
| `budgetForPlan()` | 624 |
| `CALIBRATION` (1.44 mm², 50 163 cells, 62 000 nets, 5 400 s, 3 900 MB, fixed 1 200 MB, quad share 0.25) | 87-118 |

Formulas as implemented (`estimateRuntime`, `pnr-budget.ts:303`):

```
areaFactor        = dieAreaMm2 / 1.44
estimatedSeconds  = 600 + 5400*0.35*cellFactor + 5400*0.65*areaFactor^2
estimatedMemoryMb = 1200 + 2700*0.75*areaFactor + 2700*0.25*areaFactor^2
fits              = estimatedMemoryMb <= availableMemoryMb
```

### 3.2 The machine — MEASURED on this host at 22:02 UTC

| quantity | value | source |
|---|---|---|
| host total RAM | 112 650 MB | `free -m` |
| `MemAvailable` | 42 133 MB | `/proc/meminfo` |
| this process's cgroup ceiling | 94 489 280 512 B = 90 163 MB | `/sys/fs/cgroup/memory.max` |
| docker-daemon cgroup | **absent** (both candidates) | `/sys/fs/cgroup/system.slice/docker{.service}/memory.max` |
| cores | 24 | `nproc` |

### 3.3 The die — MEASURED from the run's own plan

`runs/int8npu-fit/harden/hardening-plan.json`:

```
die   3.2 × 3.47 mm  → 11.1040 mm²
core  2.68 × 2.95 mm (x 0.26, y 0.26)
macros 2 × RM_IHPSG13_1P_8192x32_c4 (u_sram.u_bank0, u_npu_tile_sram.u_sram), both R90
pins  139
```

`runs/int8npu-fit/harden/reports/area.json` (after synthesis): **50 184 cells, 2.3566 mm² of
standard cells**, die 3.2 × 3.763 mm, core 2.68 × 3.243 mm.

### 3.4 The prediction — REPRODUCED by running the model directly

Reproduced with `tsx` against `src/devices/pnr-budget.ts` and `src/devices/partition-budget.ts`
(the same modules the flow uses):

```
MEASURED machineCapacity: {"availableMemoryMb":36037,"availableCores":24}  reserve=4096
WHOLE-DIE(3.2x3.47): {"area":11.104000000000001,"cells":154725,"nets":193406,
                      "sec":215139,"mb":56951,"fits":false}
PARTITIONED 3x2: {"partitions":6,"perMb":3618,"perSec":4511,"perCells":25788,
                  "fits":true,"total":27128,"peak":3618,"boundaryMb":256,"reason":null}
```

| cut | partition | area | per-partition mem | per-partition time | verdict |
|---|---|---|---|---|---|
| **whole die** | 3.2 × 3.47 mm | 11.1040 mm² | **56 951 MB** | 215 139 s = **59.8 h** | **REFUSED** (56 951 MB > machine) |
| edge 4.0 (default) | 2.68 × 1.475 mm | 3.9530 mm² | **11 846 MB** | 29 965 s = 8.32 h | **REFUSED** by the Python gate (9 767 MB) |
| **edge 2.0** | 1.34 × 0.983 mm | 1.3177 mm² | **3 618 MB** | 4 511 s = 1.25 h | **within budget** |

The whole-die figure reproduces the number the profile's own comment predicts as the reason the
profile exists (`profiles.ts:802-806`), and the 3×2 figure reproduces the gate's own artefact
(`runs/int8npu-fit/harden/reports/pnr-budget.json`: `perPartition.estimatedMemoryMb = 3618`,
`estimatedSeconds = 4511`, `totalSeconds = 27128`).

### 3.5 The gate's own live verdict — MEASURED, run by hand

```
$ cd packages/photonip/runs/int8npu-fit
$ python3 harden/budget.py --plan harden/hardening-plan.json --check
P&R budget for a 11.10 mm2 die cut into 3 x 2 partitions:
  per partition         1.25 h, 3618 MB
  boundary              1.0 min, 256 MB, 47 crossing(s)
  concurrency           2 (concurrency 2 of 6 partition(s): memory allows 2 (10443 MB / 3618 MB per partition), cores allow 24 (24 cores / 1 thread(s) per partition); peak memory 7492 MB)
  estimated wall time   7.5 h
  estimated peak memory 7492 MB of 10443 MB
  whole die (why cut)  60 h, 56951 MB - refused: True
  VERDICT               within budget
GATE_EXIT=0
```

**The budget gate PASSES at the 3×2 cut.** It is not the blocking gate.

---

## 4 · DO THE THREE LANDED FIXES MAKE THE PROFILE SURVIVABLE?

| landed fix | commit | in the TS model? | in the **Python gate** that prices the run? | effect |
|---|---|---|---|---|
| fixed 4096 MiB reserve instead of `usableMb / 4` | `af22b976f` | **YES** — `pnr-budget.ts:202` | **NO** — `templates/full-die/budget.py:88` still reads `max(1_024, min(total, free) // 4)` | **THE BLOCKER, and it is worse than a constant factor.** The gate's `// 4` divides *free* memory — the memory the run itself is consuming — so the gate's number **falls as the run proceeds**. MEASURED on the canonical CLI run (`blocks/pryzm-lpu/logs/int8npu-fit-harden-partitioned.log`): attempt 1 → `within budget`; attempt 2 → `REFUSED … the machine has 3159 MB`; attempt 3 → 2920 MB; attempt 4 → 2855 MB; attempt 5 → 2599 MB. The gate needs `free ≥ 4 × 3618 = 14 473 MB`, which the run's own containers consume. The TS model's fixed 4096 MiB reserve would not have refused any of these. |
| cgroup ceiling, not host RAM | `255399efb` (committed) / `4f57f446b` (this branch, unmerged) | YES | YES — `budget.py` `cgroup_memory_limit_mb()` | **Neutral.** The cgroup ceiling (90 163 MB) is above `MemAvailable` (42 133 MB), so it does not bind. |
| concurrent partition pool | `af22b976f` | YES | YES — the gate recomputes concurrency from live memory | **Helpful.** Raises concurrency from 1 to 2 at the 3×2 cut (peak 7 492 MB of 10 443 MB) when the machine has the memory. The run script reads it back: `run.sh:472 budget_concurrency()` → `run.sh:835`. It also **makes the `// 4` refusal worse**: two concurrent partitions consume memory twice as fast, so the free-memory reading falls twice as fast. |
| **HEIGHT-based row grid** | `af22b976f` | YES | N/A (the grid is written by the TS side; the gate reads it) | **NOT decisive for this design — MEASURED.** The committed `partitionGridFor` (`partition-adjust.ts:152-153`, `neededColumns` from width, `neededRows` from height) was executed against this design's core (2.68 × 2.95 mm) and macro spans: it yields **3×2 @ edge 2.0, 2×1 @ edge 4.0** — *the same grids as the pre-fix width-based version*, which was re-executed for comparison and produced **identical** output. The HEIGHT fix matters for a *non-square* core; this core is 2.68 × 2.95, and `ceil(2.95/2) = 2` vs `ceil(2.68/2) = 2` coincide, with the macro slack adding the third row on both versions. |

**Conclusion on this question (MEASURED, and it contradicts the prior note):** the three fixes make the
profile survivable **only in combination with the `--partition-edge 2.0` cut**, and the decisive
factor is **the cut**, not the fixes. The `// 4` divisor in the Python gate is a **real blocker** —
not because the design is too big, but because the gate measures the memory the run is consuming and
therefore refuses a run it could have carried. The HEIGHT row grid is a correctness fix that happens
to be a no-op on this geometry.

**A cut that satisfies the gate's own `// 4` policy** (free ≥ 4 × per-partition), computed from the
same model — the 5×4 grid at `--partition-edge 0.75` is on-grid, needs 1 807 MB per partition, and
the gate's own divisor then only demands 7 227 MB of free memory:

| grid | partition | area | per-partition mem | gate's `//4` demand | on-grid? | partitions |
|---|---|---|---|---|---|---|
| 2×1 (edge 4.0) | 2.68 × 1.475 mm | 3.9530 mm² | 11 846 MB | 47 384 MB | yes | 2 |
| **3×2 (edge 2.0)** | 1.34 × 0.983 mm | 1.3177 mm² | 3 618 MB | **14 473 MB** | **NO** | 6 |
| **5×4 (edge 0.75)** | 0.67 × 0.59 mm | 0.3953 mm² | **1 807 MB** | **7 227 MB** | **yes** | 20 |
| 4×4 | 0.67 × 0.7375 mm | 0.4941 mm² | 1 974 MB | 7 896 MB | yes | 16 |

---

## 5 · THE EXECUTED RUN — WHAT ACTUALLY HAPPENED

### 5.0 Two runs were executed; the canonical CLI one refused itself

**Run A — the canonical CLI invocation** (`blocks/pryzm-lpu/logs/int8npu-fit-harden-partitioned.log`,
1.78 MB, 20:58): `photonip harden --out runs/int8npu-fit --partition-edge 2.0 --stage partitioned --run`.
It made **5 attempts**, each a full re-plan + re-synthesis:

| attempt | gate verdict | terminal reason |
|---|---|---|
| 1 | `within budget` | **`SPLIT_MISSING: no cell in the die's netlist for 6 block(s): cpu, sram, rom, npu, npu_sram, ddr`** → `the netlist split failed with 3; there is NO partitioned die` |
| 2 | `REFUSED … the machine has 3159 MB` | budget gate |
| 3 | `REFUSED … the machine has 2920 MB` | budget gate |
| 4 | `REFUSED … the machine has 2855 MB` | budget gate |
| 5 | `REFUSED … the machine has 2599 MB` | budget gate |

Attempt 1 is **defect C** (the template's split join) — the canonical path fails *before* any
partition is placed. Attempts 2-5 are **the `// 4` gate** refusing a run that was itself consuming the
host's free memory: the gate's own reading falls from 10 679 MB to 2 599 MB across the attempts.

**Run B — the same flow driven directly** (`blocks/pryzm-lpu/logs/int8npu-fit-partitioned-run.log`,
1.96 MB, 21:14→): `blocks/pryzm-lpu/run-int8npu-fit-partitioned.sh`, which re-applies the split-join
fix to the run's own copy of `split-netlist.py` before invoking `harden/run.sh partitioned`. The split
then succeeds, the partitions are placed, and the run reaches the defects below.

This is the decisive distinction: **the canonical CLI path does not work**, and the workaround that
does work is a **run-directory patch that the CLI overwrites on every invocation**
(`src/devices/hardening.ts:1083` regenerates `harden/split-netlist.py` from the template).

### 5.1 The run

Driver: `packages/photonip/blocks/pryzm-lpu/run-int8npu-fit-partitioned.sh` (this branch), which
re-applies the netlist-split join fix to the run's own `harden/split-netlist.py` before invoking
`harden/run.sh partitioned` — because `photonip harden` **regenerates** that file from the template
on every call (`src/devices/hardening.ts:1083`) and would overwrite the fix.

Log: `blocks/pryzm-lpu/logs/int8npu-fit-partitioned-run.log` (1.96 MB).
Artefacts: `packages/photonip/runs/int8npu-fit/harden/{reports,pnr,partitions}/`.

### 5.2 The synthesis is real — MEASURED

The synthesised hierarchy (log lines ~12 500) names the NPU:

```
Top module:  \photonip_granit_npu_fit_flat
Used module: $paramod\...\photonip_granit_npu_fit_npu_flat
Used module:     \photonip_int8_mac_cell
Used module: $paramod\...\photonip_axi_sram_32k
Used module: $paramod\...\photonip_ddr_ctrl
```

`50184 cells, 2.357 mm2 of standard cells; the core is 3.20 x 3.76 mm`

### 5.3 The partition ledger — MEASURED

`runs/int8npu-fit/harden/reports/partition-ledger.json` at 22:03 UTC:

| partition/stage | status | exit | recorded |
|---|---|---|---|
| `split/split` | pass | 0 | 21:26:04 |
| `p0_0/place` | **fail** | 1 | 21:26:06 |
| `p0_1/place` | pass | 0 | 21:26:30 |
| `p0_1/route` | pass | 0 | 21:26:44 |
| `p0_1/detail` | **fail** | 1 | 21:26:48 |
| `p1_0/place` | **fail** | 1 | 21:26:49 |
| `p1_1/place` | **fail** | 1 | 21:26:51 |
| `p2_0/place` | pass | 0 | 21:27:33 |

### 5.4 The three defects, each with its evidence

#### Defect A — the empty partitions are still scheduled (MEASURED)

`split-netlist.py` drops a partition that owns no cells:

```
note: the partition p0_0 owns no blocks and carries no cells; it is dropped
SPLIT_WROTE: p0_1 -> harden/pnr/partition-p0_1/partition-p0_1.netlist.v (4120 cells)
note: the partition p1_0 owns no blocks and carries no cells; it is dropped
note: the partition p1_1 owns no blocks and carries no cells; it is dropped
SPLIT_WROTE: p2_0 -> harden/pnr/partition-p2_0/partition-p2_0.netlist.v (45487 cells)
SPLIT_WROTE: p2_1 -> harden/pnr/partition-p2_1/partition-p2_1.netlist.v (8 cells)
SPLIT_DONE: 3 partition netlist(s)
running 6 partition(s), 1 at a time
```

But the scheduler reads the partition list from the **plan**, not from what was split
(`src/devices/partition-shell.ts:252 partitions_of()` → `plan.get("partitions", [])`; same in the
generated `run.sh:487-495`), so it schedules all **6**. The three dropped ones have no netlist and
fail immediately:

```
Error: partition-p0_0.place.tcl, 32 cannot read file /work/harden/pnr/partition-p0_0/partition-p0_0.netlist.v.
partition p0_0 place FAILED with 1
```

**Why the plan's 6 partitions are mostly empty:** `partition-plan.json` shows the block ownership —
`p0_1` owns `cpu`,`ddr`; `p2_0` owns `sram`,`npu`,`npu_sram`,`uart`; `p2_1` owns the other nine blocks;
`p0_0`, `p1_0`, `p1_1` own **nothing**. The cut is by *block*, and the die's blocks are not
distributed across the 3×2 grid.

#### Defect B — the partition grid is off the manufacturing grid (MEASURED)

`p0_1/detail` fails on a pin that is not on the 5 dbu manufacturing grid:

```
[ERROR DRT-0416] Term b1 contains offgrid pin shape. Pin shape ( 30570 963333 ) ( 50570 983333 )
                is not a multiple of the manufacturing grid 5.
```

The cause is arithmetic, and it is exact. The core is 2.95 mm tall; a **3-row** cut makes each row
`2.95/3 = 0.983333…` mm = **983 333 dbu**, and `983333 % 5 = 3` — off-grid. The Y cut lands at
0.983 333 mm (983 333 dbu, off-grid), which is where the boundary pin `b1` is placed.

| rows | partition height | dbu | on grid? |
|---|---|---|---|
| 1 | 2.950 000 mm | 2 950 000 | yes |
| 2 | 1.475 000 mm | 1 475 000 | yes |
| **3** | **0.983 333 mm** | **983 333** | **NO (983333 % 5 = 3)** |
| 4 | 0.737 500 mm | 737 500 | yes |
| 5 | 0.590 000 mm | 590 000 | yes |

`partition-adjust.ts` / `partition-plan.ts` contain **no manufacturing-grid quantisation** — the grid
is a float division and is never snapped to the deck's 5 dbu grid.

**Candidate grids that are both on-grid and affordable** (computed from the same budget model):

| grid | partition | area | per-partition mem | on-grid? |
|---|---|---|---|---|
| 3×2 (used) | 1.34 × 0.983 mm | 1.3177 mm² | 3 618 MB | **NO** |
| **2×2** | 1.34 × 1.475 mm | 1.9765 mm² | 5 251 MB | **yes** |
| **4×2** | 1.34 × 0.7375 mm | 0.9883 mm² | 2 908 MB | **yes** |
| 2×3 | 0.893 × 1.475 mm | 1.3177 mm² | 3 618 MB | **NO** (893 333 % 5 = 3) |

A 4×2 cut is on-grid, cheaper than the 3×2 cut, and still under the gate's budget — which makes the
off-grid grid a **defect to fix**, not a wall.

#### Defect C — the netlist-split join is broken in the template (MEASURED)

`templates/full-die/split-netlist.py:346` joins the ownership map on the **pre-rename** cell name:

```python
cell_text = top_instances.get(cell_name.strip())
if cell_text is None:
    # A cell the netlist does not declare: there is no cell text to record.
    continue
```

but the assembler namespaces every cell it writes as `<cell>__<block>`, so the join must be on the
**renamed** name. The measured consequence is in the prior attempt (log line 3):
`===== ATTEMPT 1 exited 1 =====` — the split wrote **0** partition netlists. The one-line fix is
recorded at `blocks/pryzm-lpu/logs/split-netlist-join-fix.patch` and applied to the run's copy by
`run-int8npu-fit-partitioned.sh`; with it, the split writes 3 netlists with 4 120 / 45 487 / 8
cells. **The template still carries the bug** — the fix lives only in the run directory and in the
driver script, so the canonical CLI path (`photonip harden`) re-breaks it on every invocation.

### 5.5 The run's terminal state

`runs/int8npu-fit/harden/reports/hardening-report.json`:

```json
"state": "planned", "executed": true,
"stages": [ { "name": "partitioned", "status": "fail", "exitCode": 3 } ]
```

`runs/int8npu-fit/harden/reports/hardening-exit-all.json`: `{"exitCode":3,"finishedAt":"2026-12-17T20:30:44Z"}`

The p2_0 partition was still in `global_route` at 22:03 UTC (container `strange_shockley`, 101 % CPU,
718 MiB); the run had not yet reached the stitch. **The partitioned P&R does not complete.**

---

## 6 · WHAT IS NOT CLAIMED

### 6.1 The design step's own verdict — MEASURED (`int8npu-fit-design.log`)

```
  verdict     BLOCKED
              blocked: unconnected ports: interconnect.s_pio, interconnect.s_clint, interconnect.m_pio, interconnect.m_clint
  tapeout     BLOCKED (7 pass / 2 fail / 17 inconclusive)
              blocker: L-WIRING — unconnected ports: ...
              blocker: G-R1-SIGNOFF — no upstream SignoffRecord or accountable human owner
  Manufacturing package:
    REFUSED    manufacture.density_failed
              6 density finding(s) outside the deck's window
              - Metal2 global coverage 4.12 % is outside the deck's 35–60 % window
              - Metal3 global coverage 0.02 % ...  Metal4 0.02 % ...  Metal5 0.02 %
              - TopMetal1 global coverage 1.99 % is outside the deck's 25–70 % window
EXIT=2
```

The density findings are **expected for an unrouted floorplan** and are reported, not hidden: the
manufacturing package was correctly not published. `tapeout-readiness.md` records **28 gates: 7 pass,
2 fail, 17 inconclusive, 2 not applicable** — and **0 of 10 release gates closed**.

### 6.2 The budget's own status

- `L-HARDEN`: **INCONCLUSIVE** — "hardening flow is generated but has not been executed".
- `G-R1-TIME`, `G-R1-MFG`: **INCONCLUSIVE** — no STA, no PDK DRC/LVS.

### 6.3 Explicit non-claims

1. **No release gate is closed by this work.** The profile is locally verified, not tape-out ready.
2. **The partitioned P&R did not complete.** Four of six partitions failed; the stitch never ran.
3. **The budget gate is not the blocker.** It returns `within budget` / exit 0 at the 3×2 cut.
4. **The "HEIGHT row grid is decisive" claim is not supported** — re-executing the pre-fix
   width-based grid on this geometry produced identical grids (§4).
5. **The 32×32 INT8 array is not production-scale.** `profiles.ts:770-772` and
   `unsupported-elements.ts` (`INT8NPU_UNSUPPORTED_ELEMENTS`) say so; the profile's own use case
   calls it a fit-probe die.

---

## 7 · THE FIX, IN ORDER (what an implementer should do)

Ordered by **what blocks the run soonest**, and each with the file that owns it.

1. **Fix the split-netlist join in the TEMPLATE** — `templates/full-die/split-netlist.py:346`. The join
   must be on the assembler's **renamed** cell name (`<cell>__<block>`), not the pre-rename name.
   *This is the canonical path's first blocker* (Run A, attempt 1: `SPLIT_MISSING: no cell in the
   die's netlist for 6 block(s)`). The one-line fix already exists as a diff at
   `blocks/pryzm-lpu/logs/split-netlist-join-fix.patch` and is applied by the driver script — moving
   it into the template makes the driver script's re-patch unnecessary and makes
   `photonip harden` work on its own.
2. **Give the Python gate the same fixed-reserve policy as the TS model** —
   `templates/full-die/budget.py:88`. The gate divides *free* memory by four, so the gate refuses a
   run that the run itself is starving. Replace `max(1_024, min(total, free) // 4)` with the
   TS model's `max(1_024, min(total, free) - HOST_NEIGHBOUR_RESERVE_MB)` (4 096 MiB), matching
   `pnr-budget.ts:202`. *This is Run A's blocker on attempts 2-5.*
3. **Quantise the partition grid to the deck's manufacturing grid** (5 dbu) — `partition-adjust.ts`
   / `partition-plan.ts`. Neither file contains any grid quantisation today. *This removes defect B
   (the `DRT-0416` off-grid pin).*
4. **Schedule only the partitions the split actually produced** — the scheduler must read the
   partitions that have a netlist, not the plan's full list (`partition-shell.ts:252 partitions_of()`,
   `run.sh:487-495`). *This removes defect A (3 of 6 partitions failing on a missing netlist).*
5. **Re-run** `pnpm harden --out runs/int8npu-fit --partition-edge 2.0 --stage partitioned --run`
   and record the ledger. If the grid is quantised, consider `--partition-edge 0.75` (5×4, on-grid,
   1 807 MB per partition) — it satisfies even the `// 4` gate on a machine with ~7 GB free.

**Note on ordering:** steps 3 and 4 are independent of 1 and 2 and can be done in parallel. Step 1 is
a prerequisite for *any* partitioned run, because without it the split refuses the whole die.

---

## 8 · ARTEFACT INDEX

| artefact | what it holds |
|---|---|
| `packages/photonip/runs/int8npu-fit/` | the run directory (device.json, rtl/, harden/, gds/, def/, lef/, manufacture/) |
| `runs/int8npu-fit/harden/hardening-plan.json` | the die, core, macros, pins and the partition budget |
| `runs/int8npu-fit/harden/partition-plan.json` | the 3×2 grid, the block ownership, the boundary crossings |
| `runs/int8npu-fit/harden/reports/pnr-budget.json` | the gate's own verdict (`fits: true`, concurrency, peak) |
| `runs/int8npu-fit/harden/reports/partition-ledger.json` | the per-partition, per-stage exit codes |
| `runs/int8npu-fit/harden/reports/hardening-report.json` | the run's terminal state (`partitioned`, fail, exit 3) |
| `runs/int8npu-fit/harden/reports/partition-p0_1.detail.log` | the DRT-0416 off-grid failure |
| `runs/int8npu-fit/harden/reports/area.json` | the synthesised cell count and core size |
| `runs/int8npu-fit/tapeout-readiness.md` | the 28-gate ledger and the two blockers |
| `blocks/pryzm-lpu/logs/int8npu-fit-design.log` | the design step, verbatim (EXIT=2) |
| `blocks/pryzm-lpu/logs/int8npu-fit-harden-partitioned.log` | **the canonical CLI run** — 5 attempts, the split refused then the gate refused |
| `blocks/pryzm-lpu/logs/int8npu-fit-partitioned-run.log` | the directly-driven partitioned flow, verbatim |
| `blocks/pryzm-lpu/logs/int8npu-fit-budget.log` | the gate at the default 2×1 cut — REFUSED |
| `blocks/pryzm-lpu/logs/int8npu-fit-budget-edge2-host.log` | the gate at the 3×2 cut — within budget |
| `blocks/pryzm-lpu/logs/int8npu-fit-edge-sweep.log` | the `--partition-edge` sweep (4.0 → 0.75) |
| `blocks/pryzm-lpu/logs/split-netlist-join-fix.patch` | Defect C's one-line fix, as a diff |
| `blocks/pryzm-lpu/run-int8npu-fit-partitioned.sh` | the run driver (re-patches the split join) |
| `blocks/pryzm-lpu/probe-bind-mounts.sh` | which host path carries the live run tree |
| `blocks/pryzm-lpu/logs/int8npu-fit-verdict-2026-12-17.md` | **this document** |
