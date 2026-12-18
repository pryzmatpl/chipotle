# packages/photonip/runs/pryzm-lpu — the PRYZM LPU run directory

**Status:** specification stage. No RTL, no synthesis, no place-and-route, no
silicon.

## The committed copy is the source of truth

The normative specification for this design is committed in the repository at:

> **`packages/photonip/docs/design/pryzm-lpu-microarchitecture-spec.md`**

This run directory **references** that document; it does not duplicate it.
The normative half that a test can read lives beside it:

> **`packages/photonip/src/devices/pryzm-lpu-spec.ts`** — the arithmetic
> contract, the device budget, the tile geometry, the SRAM partition, the
> delta table, the claims table
>
> **`packages/photonip/src/devices/pryzm-lpu-registers.ts`** — the register
> map, the error codes, the scan-frame address reach

and the guard that holds both down:

> **`packages/photonip/tests/pryzm-lpu-spec.test.ts`**

`packages/photonip/runs/**` is gitignored (`.gitignore:502`), so a file
placed here would not reach the tree; this README is force-added, because the
acceptance criterion is that the run directory **references** the committed
copy rather than silently diverging from it.

Read the committed specification for:

| section | content |
|---|---|
| §0 | how to read the document; the four-value tier vocabulary |
| §1 | the block in one paragraph; the two targets |
| §2 | the normative arithmetic contract (INT8 × INT8 → INT32, requantisation) |
| §3 | the memory budget — the measured device counts, and the 1080 KB → 270 KiB correction |
| §4 | tile geometry (16×16 FPGA / 32×32 ASIC) and the dataflow |
| §5 | SRAM partitioning against the measured budget |
| §6 | the register map, the scan-frame layout, the command sequence, the error codes |
| §7 | the deterministic accumulate order and the golden-vector obligation |
| §8 | what is fixed and what is open, per target, and who closes each open item |
| §9 | the delta table vs. the predecessor `photonip.int8npu-class.lp` |
| §10 | the open questions this specification does not close |
| §11 | the evidence index — every artefact, with its tier |
| §12 | "not claimed" |

## What the machine-checkable half holds down

The prose specification is the normative description; the module beside it is
the part a test can read. Between them, the following are **mechanically
enforced** rather than merely stated:

| property | how it is held down |
|---|---|
| the register map is 16 words, with no gaps or duplicates | `pryzm-lpu-spec.test.ts` |
| every offset is `word × 4`, and survives the host's `idx = (reg / 4) & 0xF` | same |
| the map fits the scan frame's **4-bit** address field | same |
| the block-RAM budget is **derived** from the primitive geometry, not a literal | same |
| the "1080 KB" over-count cannot come back | same — the 4× ratio and its 8×/2× decomposition are asserted |
| `addressBits × dataBits` is **not** the BRAM capacity | same — the naive derivation is asserted *not* to equal the truth |
| `DIM_K`'s bound is 131 071, and 131 072 would overflow INT32 by one | same |
| the requantisation matches the predecessor's, value for value | same |
| a reassociated `k` sum gives identical bits | same |
| every claim names an artefact and a tool, per its tier | `lpuClaimIsWellFormed` |

The guard earned its place: it found **two arithmetic errors in the
specification document itself** (§11.1) — a BRAM derivation that read
`16 384 × 16 = 262 144 bit = 18 Kbit` (the product is 256 Kbit, not 18),
and a `DIM_K` bound that contradicted its own derivation. Both are fixed in
the committed document.

## What this design supersedes

`runs/int8npu-class` (`photonip.int8npu-class.lp`) — a 64×64 INT8
weight-stationary systolic array with an RV64IM hart, behavioural only, whose
hardening flow was generated but never executed. Its verdict was
`blueprint-complete` (`runs/int8npu-class/readiness.json`).

The PRYZM LPU supersedes the predecessor's **accelerator array and its memory
model**. It does **not** supersede the predecessor's control hart, boot ROM
or AXI crossbar — the PRYZM LPU is a *peripheral* that attaches to them. See
§9.1 of the specification.

## Artefacts this run directory inherits

| artefact | what it supplies |
|---|---|
| `runs/lpu-fpga-probe/fpga-jtag/` | the proven FPGA path: RTL, the AXI-Lite + BSCANE2 register file, the host's JTAG master, the measured place-and-route report |
| `packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md` | the FPGA path on real silicon, and the device budget table |
| `packages/photonip/docs/LPU-ASIC-PATH-2026-12-16.md` | the probed OpenLane 2 / IHP SG13G2 lane |
| `packages/photonip/src/devices/npu.ts` | the predecessor's behavioural GEMM and the requantisation contract, inherited unchanged |
| `packages/photonip/src/evidence/tiers.ts:161` | the four-value tier vocabulary every claim is tagged with |

## The evidence pack — `photonip.lpu-evidence/v1`

The signoff evidence pack lives beside this index in four machine-readable
files. **Every number in them carries an artefact, its producing tool and a
tier** (`measured | modelled | derived | absent`, from
`packages/photonip/src/evidence/tiers.ts:161`).

| file | what it is |
|---|---|
| `evidence-pack.json` | the ledger: 32 claims, each with `value`, `tier`, `subject`, `artefact`, `tool`, `evaluatedBy`, `boundary` |
| `decks.json` | the five deck outcomes, `photonip.decks/v1` — every one `not_run` with its exact reason |
| `cost-quality.json` | the plan's per-unit cost/quality report from `src/gateway/auto-task-pipeline/research-run-report.ts:56` |
| `README.md` | this index |

**The `subject` field is load-bearing.** A `measured` tier says *a tool ran*;
it does not say *for the LPU*. The ledger therefore tags three designs:
`pryzm-lpu` (the block itself), `cordic-top` (the CORDIC FPGA probe), and
`lpu-asic-probe` (the 8-bit MAC lane probe). The CORDIC's utilisation and the
probe's timing are **not** LPU results and are marked with their own subject.

**The evidence document** is `docs/research/pryzm-lpu-silicon.md` — tracked,
not ignored — and the golden fixture
`src/gateway/auto-task-pipeline/__fixtures__/research-golden/pryzm-lpu-silicon.json`
pins it.

**The run artefacts in `quant/` and `fpga/` predate this pack** and are the
raw measurements the ledger cites. A number in the ledger whose artefact lives
under the gitignored `runs/` tree is cited by path and marked untracked
(`.gitignore:526`).

### What the pack says, in one line each

- **0 of 10 release gates closed.**
- The FPGA build ran on the board; the **single-tile functional check
  disagrees with the host** (RESULT 196 vs expected 140) and no inference is
  claimed.
- The IHP ASIC lane now reaches a **routed GDS** on the LPU top level
  (`asic/ihp-lpu-routed/`): 0 routing DRC violations, 0 antenna violations,
  205 flow steps. It still has **74 open VPWR power-grid violations** and no
  DRC/LVS/XOR/IR-drop signoff — those decks read `not_run`, which is not a pass.
- No signoff deck ran for the LPU; `not_run` is not a pass.

## Ticket

YouTrack **JAISIU-5168**. Status updates are comments on that issue; no new
ticket is created for this work.
