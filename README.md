# chipotle — an open INT8 inference chip, from silicon to tape-out

**PRYZM · https://pryzm.at**

`chipotle` is the open release of PRIZM's INT8 inference work. Two lanes, one
architecture:

| lane | what it is | state |
|---|---|---|
| **`fpga/`** — *chipotle* | a weight-stationary INT8 systolic GEMM engine, **proven bit-exact on real silicon** on an ALINX AX7010 (Zynq-7000 `xc7z010`) over JTAG | **measured on hardware** |
| **`asic/`** — *PRYZM LPU* | the same engine as an ASIC in IHP SG13G2 130 nm, plus a time-multiplexed top and the deterministic INT8 NPU die | **placed and routed; GDS streamed with 0 routing DRC violations — not signed off** |
| **`runs/int8npu-fit-canonical/`** | the canonical overnight NPU run — 89 digest-verified artefacts, the partition ledger, the budget model | **executed; 0 of 10 release gates closed** |

Everything below is stated with its tier and its boundary. Nothing is claimed
that an artefact does not earn.

---

## 1. The architecture, in one paragraph

A **weight-stationary** systolic array. The weights stay resident in the
processing elements while the activations stream through, so the weight file
is read from memory once per layer rather than once per token. The design
follows the matrix engine of OpenAI's *Jalapeño* inference ASIC (Hot Chips
2026), whose SemiAnalysis write-up notes it "uses MXFP numerical formats and a
weight-stationary systolic array".

```
   activations (INT8)  ──▶  ─────────────┐
                                       ▼
                        ┌──────────────────────────┐
                        │  weight-stationary        │
   weights (INT8)  ──▶  │  4 × 8 systolic array     │  ──▶ INT32 lane accumulators
                        │  PE(r,l) holds w[r][l]    │
                        └──────────────────────────┘
```

The accumulator is **INT32 and exact** — one term is at most `127 × 127 =
16129`, so the hardware is compared **bit-exactly** against the reference
model. There is no tolerance to argue about: `607` is `607`, or the run
failed.

---

## 2. What is proven, and how

### The FPGA lane — on silicon

| claim | tier | evidence |
|---|---|---|
| the core is bit-exact vs the reference model, in simulation | **measured** | `fpga/evidence/tb-core.log` — TB PASS, 12 checks, 0 errors |
| the scan path's bit layout is correct | **measured** | `fpga/evidence/tb-core.log` — the scan TB: 3 checks, 0 errors |
| **the core is bit-exact vs the reference model, on silicon** | **measured** | `fpga/evidence/hw-run.log` — HW PASS, 0 errors, all 4 lanes |
| the bitstream builds and meets timing | **measured** | `fpga/evidence/nextpnr.log` — 150.58 MHz against a 50 MHz constraint, PASS |
| the resources used | **measured** | `fpga/evidence/nextpnr-report.json` — 32 DSP48E1 (40 %), 1914 FF (5 %) |
| the JTAG transport | **measured** | `fpga/evidence/hw-run.log` — the ID register reads `0x43485054` (`CHPT`) |
| the ASIC lane **synthesises to the foundry's own standard cells** | **measured** | `fpga/evidence/asic-synthesis.log` — Yosys 0.46 → SG13G2, per-block netlists |

The silicon run, verbatim:

```
=== loading chipotle.bit over JTAG (SRAM) ===
Load SRAM: [==================================================] 100.00%
Done

=== the core's identity registers ===
0x43485054
(expect 0x43485054 = CHPT)

=== the real TinyStories-1M vectors on the silicon ===
[ok] ID = 0x43485054 (expect 0x43485054 'CHPT')
[ok] the board reports lanes=4 depth=8
[ok] 8 tiles of 8x4

=== the first tile, on silicon ===
  lane 0: got 607  expect 607  ok
  lane 1: got 3415  expect 3415  ok
  lane 2: got 1242  expect 1242  ok
  lane 3: got 4294961804  expect 4294961804  ok

=== the full 64-term dot product, on silicon ===
  lane 0: got 4294959306  expect 4294959306  ok
  lane 1: got 4294959977  expect 4294959977  ok
  lane 2: got 4660  expect 4660  ok
  lane 3: got 1868  expect 1868  ok

=== 0 errors ===
HW PASS
```

(The negative lane values are the INT32 accumulator's two's-complement
encoding. That is what the hardware returns and what the reference compares
against.)

### The ASIC lane — the canonical INT8 NPU run

The overnight run is `runs/int8npu-fit-canonical/`. It was **executed**, not
described:

| claim | tier | evidence |
|---|---|---|
| the profile survives the flow's own budget model | **measured** | `runs/int8npu-fit-canonical/harden/reports/pnr-budget.json` — `fits: true`, 6 partitions, peak 21 964 MB of 38 438 MB available |
| the split, place and route stages that ran, passed | **measured** | `runs/int8npu-fit-canonical/harden/reports/partition-ledger.json` — 8 stages, all `status: pass`, exit 0 |
| the whole die at the profile's default size does **not** fit | **measured** | the same file, `wholeDie.fits: false` — 56 951 MB predicted against 38 438 MB available |
| the run's 89 artefacts are digest-verifiable | **measured** | `runs/int8npu-fit-canonical/manifest.json` — every artefact carries its sha256 and byte count |
| the design step's tape-out verdict | **measured** | the run's own `tapeout-readiness.json` — **BLOCKED** (7 pass / 2 fail / 17 inconclusive) |
| the manufacturing package | **measured** | the same run — **REFUSED** on density |
| release gates closed | **measured** | the same run — **0 of 10** |
| partitioned place-and-route | **not_run** | the ledger records only the stages that finished; the assembly step never ran |

Two blockers are named in the run's own artefacts: `L-WIRING` (unconnected
ports `interconnect.s_pio`, `interconnect.s_clint`, `interconnect.m_pio`,
`interconnect.m_clint`) and `G-R1-SIGNOFF` (a gate that needs an accountable
human, not a tool).

---

## 3. What is NOT proven

This is the part that matters. Nothing below is claimed as done.

1. **The ASIC lane is routed, not signed off.** The LPU top level
   (`pryzm_lpu_top_ihp`) was placed, routed and streamed to GDSII on IHP
   SG13G2 with **0 routing DRC violations** and 0 antenna violations — see
   `asic/ihp-lpu-routed/`. What is missing is signoff.

   The **power grid was the open defect and it is now closed and measured**:
   74 VPWR violations → **0**, with OpenROAD's own check reporting
   `[INFO PSM-0040] All shapes on net VPWR/VGND are connected`. The cause
   was three *silent* defects, and the write-up with the evidence is in
   [`asic/ihp-lpu-routed/pdn/README.md`](asic/ihp-lpu-routed/pdn/README.md) —
   the short one is that `add_pdn_stripe` takes `-nets` (a list) and the
   script passed `-net`, which the argument parser *ignores rather than
   refuses*, so every strap was built carrying both nets at once.

   The **new die** is published beside it —
   `asic/ihp-lpu-routed/gds/pryzm_lpu_top_ihp.pdnfixed.gds` — from a fresh,
   un-resumed 322-step run whose final metrics read 0 power-grid violations,
   0 routing DRC violations, 0 antenna violations, 0 slew and 0 cap
   violations. One fanout violation is unrepaired.

   The `[ERROR GPL-0301] Utilization 100.796 %` that ended the earlier run
   **was not a design defect**: it came from a *resumed* run whose placement
   step was handed a netlist with 47,878 movable instances where the design
   has 1,272. A fresh run places 642 instances at 2.226 % utilization and
   completes.

   Still open: DRC (Magic, KLayout), LVS, XOR and IR-drop are all
   `not_run` on the new die — the flow stopped at KLayout.StreamOut, and a
   deck that reads `not_run` is not a pass. The INT8 NPU die in `runs/` is a
   different design and is still only floorplanned.
2. **0 of 10 release gates are closed.** The design's tape-out verdict is
   BLOCKED and the manufacturing package is REFUSED.
3. **The chips are locally verified, not tape-out ready.** Gates
   `E.package` and `G-R1-SIGNOFF` need an accountable human and cannot be
   closed by a tool.
4. **The FPGA array is 4 × 8, not 8 × 8.** The core is parameterised; the
   FPGA lane uses 4 lanes × 8 reduction elements and the ASIC lane uses 64 ×
   64. The reason is measured, not aesthetic — at 8 × 8, yosys mapped the
   multipliers onto **64 of the xc7z010's 80 DSP48E1 blocks** (80 % of the
   device) and every placer failed to legalise the result. At 4 × 8 the array
   uses 32 DSP48E1 blocks and the build finishes at **150.58 MHz**. The
   architecture is identical; only the geometry differs.
5. **The 32 × 32 INT8 array is not production-scale** — see the run's own
   `unsupported-elements` record.
6. **The six density findings are expected for an unrouted floorplan.**
7. **No DRC, LVS, STA or IR-EM signoff on the ASIC die.** Every deck in
   `runs/pryzm-lpu/decks.json` reads `not_run` with the reason attached — a
   deck that reads `not_run` is not a pass.
8. **No power or throughput figure at chip scale.** That would need a
   taped-out part.
9. **This block is a GEMM engine.** The model's attention, softmax, KV cache
   and residual stream live in software on the host.

---

## 4. The layout of this repository

```
fpga/                     the chipotle FPGA project (Apache-2.0)
  rtl/                    the INT8 weight-stationary systolic array, the scan path, the JTAG top
  tb/                     the testbenches: real-model vectors, bit-exact checks
  synth/                  the yosys script and the board's pins and clock constraint
  tools/                  the checkpoint reader, the vector maker, the golden model
  host/                   the JTAG host driver (C++) and its build script
  docs/CHIP-DESIGN.md     the full design document, with the timing derivation
  evidence/               the logs and artefacts behind every claim above

asic/                     the PRYZM LPU ASIC lane
  asic/rtl/               the LPU block: the MAC, the scheduler, the IHP and sky130 tops
  ihp-lpu-routed/         the routed GDS + its evidence: manifest, DEF, DRC, power-grid report
                         DIE.md is the die document; images/ holds the die shots
                         rendered from this run's own GDS and DEF
  golden/                 the golden vectors (activations, weights, expected outputs)
  synth/                  the yosys scripts
  logs/                   the overnight run's logs and the measured verdict

spec/                     the specification, in prose and in machine-checkable form
  pryzm-lpu-microarchitecture-spec.md
  LPU-FPGA-PATH-2026-12-16.md, LPU-ASIC-PATH-2026-12-16.md, LPU-FPGA-BUILD-2026-12-16.md

src/                      the machine-checkable half of the specification (TypeScript)
  pryzm-lpu-spec.ts       the arithmetic contract, the device budget, the tile geometry
  pryzm-lpu-registers.ts  the register map, the error codes, the scan-frame address reach
  tiers.ts                the four-value tier vocabulary every claim uses

runs/
  int8npu-fit-canonical/  the canonical overnight NPU run: 89 digest-verified artefacts
  pryzm-lpu/              the LPU evidence pack: FPGA logs, quantisation payload, decks, cost/quality

tools/                    the re-runnable drivers and the budget-model prediction
```

---

## 5. Building and running it

### The FPGA lane

```bash
cd fpga
./sim.sh        # iverilog: build and run the testbenches
./build.sh      # yosys -> nextpnr -> fasm2frames -> xc7frames2bit
./hw.sh         # program the bitstream over JTAG, then run the vectors on the silicon
```

The board is an ALINX AX7010 (Zynq-7000 `xc7z010clg400-1`), JTAG IDCODE
`0x3722093` (index 1). The host driver builds against `openFPGALoader`.

### The ASIC lane, stage by stage

```bash
cd asic
./asic.sh       # the IHP SG13G2 flow, stage by stage
```

Synthesis, placement and the signoff decks do not need the router's memory, so
each stage's own artefacts are the evidence. What cannot be run on a machine
with 110 GB of RAM and 24 cores is the routing of a die this size.

### The budget model

```bash
npx tsx tools/int8npu-fit-budget-prediction.ts
```

This is the model, executed — it predicts the flow's own memory and wall-time
cost for a die, so a run can be refused *before* it starts rather than after.

### Verifying the canonical run's artefacts

```bash
cd runs/int8npu-fit-canonical
node -e '
const fs=require("fs"),path=require("path"),crypto=require("crypto");
const m=JSON.parse(fs.readFileSync("manifest.json","utf8"));
let ok=0,bad=0;
for(const a of m.artefacts){
  const b=fs.readFileSync(a.path);
  const h=crypto.createHash("sha256").update(b).digest("hex");
  (h===a.sha256 && b.length===a.bytes) ? ok++ : bad++;
}
console.log({declared:m.artefacts.length, verified:ok, mismatch:bad});
'
```

---

## 6. The tier vocabulary

Every claim in this repository — and in the artefacts it ships — carries one
of four tiers. The vocabulary is `src/tiers.ts`, and it is used verbatim:

| tier | meaning |
|---|---|
| `measured` | a tool ran and produced the number. The artefact is the evidence. |
| `modelled` | a model produced the number. The model is the evidence. |
| `derived` | the number follows from other artefacts. The derivation is the evidence. |
| `absent` | there is no artefact. The reason and the command that would produce it are recorded instead. |

**An absence is never a pass.** A missing artefact is `absent` with the
command that would fill it, and a deck that reads `not_run` is not a pass.

---

## 7. Licence

The repository is GPL-3.0 (see `LICENSE`). The `fpga/` sub-tree is
Apache-2.0 and carries its own `LICENSE` and `NOTICE`; see `NOTICE` and
`THIRD-PARTY-LICENSES.md` for the boundary.

Copyright 2026 PRIZM Piotr Słupski.
