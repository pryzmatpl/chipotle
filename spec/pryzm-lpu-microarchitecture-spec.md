# PRYZM LPU — microarchitecture specification and register map

**Status:** specification only. No RTL, no synthesis, no place-and-route, no
silicon. Every number below names its artefact, the tool that produced it, and
its evidence tier.

**Scope:** the neutral semantic specification (IR) of the PRYZM LPU block — an
SRAM-resident, deterministic INT8 tiled MAC accelerator — its tile geometry,
its weight/activation SRAM partitioning, its deterministic accumulate order,
and its AXI-Lite + BSCANE2 register map.

**Supersedes:** `runs/int8npu-class` (`photonip.int8npu-class.lp`, 64×64 INT8
systolic, RV64IM, behavioural only). See §9 for the delta table.

**Predecessor / sibling evidence this specification builds on:**

| artefact | what it supplies |
|---|---|
| `packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md` | the proven FPGA path on real silicon (AX7010 / `xc7z010clg400`) |
| `packages/photonip/docs/LPU-ASIC-PATH-2026-12-16.md` | the probed OpenLane 2 / IHP SG13G2 lane |
| `runs/lpu-fpga-probe/fpga-jtag/rtl/cordic_top_x.v` | the AXI-Lite + BSCANE2 register-file pattern to extend |
| `runs/lpu-fpga-probe/fpga-jtag/build/nextpnr.log` | the device utilisation report the budget is read from |
| `runs/lpu-fpga-probe/fpga-jtag/build/report.json` | the same utilisation, machine-readable, with fmax |
| `runs/int8npu-class/rtl/photonip_int8npu_npu_flat.sv` | the predecessor's systolic array and its accumulate discipline |
| `packages/photonip/src/devices/npu.ts` | the predecessor's behavioural GEMM and requantisation contract |
| `packages/photonip/src/chip-design/` | the design-verdict machinery this spec is shaped to feed |

**The machine-checkable half.** This document is the normative description.
Two modules beside it are the normative *data*, and a test holds them down:

| file | what it holds |
|---|---|
| `packages/photonip/src/devices/pryzm-lpu-spec.ts` | the arithmetic contract, the device budget, the tile geometry, the SRAM partition, the delta table, the claims table |
| `packages/photonip/src/devices/pryzm-lpu-registers.ts` | the register map, the error codes, the scan-frame address reach |
| `packages/photonip/tests/pryzm-lpu-spec.test.ts` | the guard over both |

A number in this document that the module does not compute is a number that
can rot. Where the two disagree, the module wins and this document is the
one that was wrong — which is exactly how **two** of this document's own
figures were found and corrected (§11.1).

---

## 0. How to read this document

The tier vocabulary is the repository's own four-value set, from
`packages/photonip/src/evidence/tiers.ts:161`
(`ENVELOPE_TIERS = ["measured", "modelled", "derived", "absent"]`):

| tier | meaning here |
|---|---|
| **measured** | the number was read out of a tool artefact that ran, and the artefact is named |
| **modelled** | the number is the output of a model or a simulator in this tree, not of silicon |
| **derived** | the number is arithmetic on a cited measured or modelled value |
| **absent** | the number does not exist yet; nothing produced it |

Two rules are absolute, and they come from the repo's own honesty discipline
(`packages/photonip/AGENTS.md` §0):

1. A quantity is never reported as **measured** when it was modelled.
2. A gate that did not run is never reported as passed.

**Every numeric claim in this document carries its artefact, its producing
tool and its tier.** A number without all three is a defect in the document,
not a shorthand.

### 0.1 The rule that catches the most defects here

A budget is only a budget if it is measured **against the thing that will
actually hold it**. Section 3.2 records a case where a number that reads as a
measured device capacity is in fact an **arithmetic identity applied to a
device-wide count that was never used by any design in this repository**. That
finding is load-bearing for the tile geometry in §4, so it is stated here
rather than buried in a footnote.

---

## 1. The block in one paragraph

The PRYZM LPU is a weight-stationary, output-stationary INT8 tiled MAC
accelerator. Weights for one output tile are **resident in SRAM** and are
re-loaded only when the tile changes; activations **stream** through the
array. Each tile's output is accumulated in a fixed, specified order, so the
same inputs produce bit-identical outputs on every run, on every tool, on
every target — which is the property that makes the block testable at all.

The block is specified twice against two targets, from **one** semantic
description:

| target | carrier | memory | compute |
|---|---|---|---|
| **FPGA** | ALINX AX7010, Zynq-7000 `xc7z010clg400-1` | 120 RAMB18E1 + 60 RAMB36E1 block RAM | 80 DSP48E1 |
| **ASIC** | IHP SG13G2 130 nm | IHP `RM_IHPSG13_1P_8192x32_c4` SRAM macros (32 KiB each) | stdcell + macro multiplier |

The register map (§6) is shared by both: the same 32-bit word at the same
offset means the same thing, whether it is reached over AXI-Lite from a
Zynq PS or over the BSCANE2 scan path from a host with no PS at all.

---

## 2. Arithmetic contract

This section is **normative**. It is stated independently of any target, and
the behavioural model, the RTL and the golden model must all agree with it.

### 2.1 Operand types

| quantity | type | notes |
|---|---|---|
| activation `a` | signed INT8, two's complement | range [-128, +127] |
| weight `w` | signed INT8, two's complement | range [-128, +127] |
| product `a·w` | signed INT16 | exact; INT8×INT8 never overflows INT16 |
| accumulator | signed INT32 | exact for any K ≤ 2^24 |
| output | signed INT8 | after requantisation |

All products are **exact**; only the accumulator width and the requantisation
introduce any rounding. There is no floating point anywhere in the block.

### 2.2 The dot product

For output element `(i, j)` of a GEMM `A[M×K] · B[K×N] → C[M×N]`:

```
acc(i,j) = Σ(k = 0 .. K-1)  a(i,k) · w(k,j)        # exact, INT32
```

### 2.3 Requantisation

Reusing the predecessor's contract verbatim so the two designs are
comparable (`packages/photonip/src/devices/npu.ts:74-78`, `requantise()`;
and the RTL twin at `runs/int8npu-class/rtl/photonip_int8npu_npu_flat.sv:428-435`):

```
requant(acc):
    shifted = acc >> 4          # arithmetic right shift, REQUANT_SHIFT = 4
    if shifted < 0:  return 0    # ReLU, applied after the shift
    if shifted > 127: return 127 # saturate to INT8 max
    return shifted
```

`REQUANT_SHIFT = 4` and the ReLU-then-saturate order are the predecessor's
choices (`packages/photonip/src/devices/npu.ts:53` — `const REQUANT_SHIFT = 4`).
The PRYZM LPU **inherits both**. Changing them is not a refactor; it changes
the arithmetic and invalidates every golden vector.

Note the ordering subtlety, because it is load-bearing and the predecessor is
explicit about it: the ReLU is applied **after** the shift, not before. A
negative accumulator therefore clamps to 0 rather than to a small negative
number.

### 2.4 Saturation of the accumulator

The accumulator is INT32 and is **not** saturated. The largest magnitude of a
single INT8 × INT8 product is 128 × 128 = 16384 = 2^14, so an accumulation
of `K` terms has magnitude at most `K · 2^14`. INT32's positive limit is
2^31 − 1, hence:

> **K ≤ (2^31 − 1) / 2^14 = 131 071**

The bound is **131 071, not 131 072**: at K = 131 072 the worst-case
magnitude is exactly 2^31, which overflows INT32 by one. The block
therefore **requires K ≤ 131 071** and rejects anything larger (§6.4,
`DIM_K`, error code 3).

*(Tier: **derived** — the bound is arithmetic on the operand widths in §2.1;
no artefact produced it. It is checked mechanically by
`packages/photonip/tests/pryzm-lpu-spec.test.ts`.)*

---

## 3. The memory budget — measured, and what it actually constrains

### 3.1 The device numbers, as reported

Read directly from the place-and-route artefact of the CORDIC build on the
same device, `runs/lpu-fpga-probe/fpga-jtag/build/nextpnr.log:61-111`, and
from the machine-readable twin `runs/lpu-fpga-probe/fpga-jtag/build/report.json`
(`utilization`):

| resource | available | used by the CORDIC build | tier | artefact |
|---|---|---|---|---|
| SLICE_LUTX | 17 600 | 2 067 (11 %) | **measured** | `nextpnr.log:62`, `report.json` |
| SLICE_FFX | 35 200 | 577 (1 %) | **measured** | `nextpnr.log:63` |
| CARRY4 | 4 400 | 125 (2 %) | **measured** | `nextpnr.log:64` |
| RAMB18E1 | 120 | **0** | **measured** | `nextpnr.log:102` |
| RAMB36E1 | 60 | **0** | **measured** | `nextpnr.log:103` |
| DSP48E1 | 80 | 0 | **measured** | `nextpnr.log:66` |
| BUFGCTRL | 32 | 2 | **measured** | `nextpnr.log:87` |
| BSCAN | 4 | 1 | **measured** | `nextpnr.log:89` |
| MMCME2_ADV | 2 | 0 | **measured** | `nextpnr.log:98` |
| PAD | 100 | 4 | **measured** | `nextpnr.log:67` |

**Producing tool:** `nextpnr-xilinx` 15176c33, on device `xc7z010clg400-1`,
run against the `yosys` 0.71+220 netlist. The invocation is recorded in
`runs/lpu-fpga-probe/fpga-jtag/build.sh` (§2/4 of that script).

Also measured on the same build (`report.json` → `fmax`):

| clock | constraint | achieved | tier |
|---|---|---|---|
| `u_core.clk` | 50 MHz | **109.33 MHz** | **measured** |
| `u_scan.bscan_drck` | 50 MHz | **598.80 MHz** | **measured** |

### 3.2 The "1080 KB" figure is a 4× over-count, and this specification does not use it

The plan brief and the sibling path document
(`packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md:186-187, 192`) state the
block-RAM budget as:

> RAMB18E1 = 120 → "18 Kbit each = 360 KB total";
> RAMB36E1 = 60 → "36 Kbit each = 720 KB total";
> ⇒ "1.08 MB of block RAM on this device".

**That figure is wrong, and the error is load-bearing.** Three independent
findings, each measured:

**Finding 1 — the units are wrong.** A RAMB18E1 is **18 Kbit**, not 18 KB.
The device has 120 of them, so the RAMB18 population is 120 × 18 Kbit =
2160 Kbit = **270 KiB** (270 000 **bytes**). The sibling document's "360 KB"
for this line treats Kbit as KB.

**Finding 2 — the two lines are the same physical blocks.** A Zynq-7000 block
RAM is a single 36 Kbit dual-port RAM; the RAMB36E1 primitive is that block
with both halves exposed, and the RAMB18E1 primitive is **one half** of it.
The `yosys` primitive models confirm the geometry directly (see the table
above):

| primitive | address width | data width | initialisation parameters | total bits | artefact |
|---|---|---|---|---|---|
| `RAMB18E1` | `ADDRARDADDR[13:0]` | `DIADI[15:0]` | 64 × `INIT_` 256 b + 8 × `INITP_` 256 b | 16 384 data + 2 048 parity = **18 432 bit = 18 Kbit** | `cells_sim.v`, `module RAMB18E1` (read on host, 2026-12-16) |
| `RAMB36E1` | `ADDRARDADDR[15:0]` | `DIADI[31:0]` | 128 × `INIT_` 256 b + 16 × `INITP_` 256 b | 32 768 data + 4 096 parity = **36 864 bit = 36 Kbit** | `cells_sim.v`, `module RAMB36E1` (read on host, 2026-12-16) |

**A note on the derivation, because the obvious one is wrong.**
`addressBits × dataBits` is **not** the capacity: `2^14 × 16 = 262 144`
bits, which is 256 Kbit, not 18 Kbit. Two reasons:

1. the address port addresses **1024 words**, not 16 384 — the upper
   address bits select the `RAMB36`'s half, the byte lane and the parity
   mode, not distinct words;
2. the capacity includes the **parity bits**, which are real silicon but
   are not usable data.

The depth cross-check: `RAMB18E1` is 1024 words × 16 data bits
(= 16 384) with 2 parity bits per word (= 2 048); `RAMB36E1` is 1024
words × 32 data bits (= 32 768) with 4 parity bits per word (= 4 096).
The tool's own `INIT_A`/`INIT_B` widths agree: 18'h for `RAMB18E1`,
36'h for `RAMB36E1`.

A 36 Kbit RAMB36E1 is exactly **two** 18 Kbit RAMB18E1 halves. The device's
60 RAMB36E1 therefore *are* the device's 120 RAMB18E1 — the tool reports the
same 60 physical blocks under two primitive names, so a design may instantiate
either view of the same silicon. Adding 120 × 18 Kbit **and** 60 × 36 Kbit
counts every bit twice.

**Finding 3 — the vendor number agrees with the corrected figure.** AMD DS190
(v1.11.1), the Zynq-7000 overview datasheet, states that every Zynq-7000
device has **60 to 755 dual-port block RAMs, each storing 36 Kb**. For
`xc7z010` the count is 60. 60 × 36 Kbit = 2160 Kbit = **270 KiB**
(270 000 bytes).

**The corrected device block-RAM budget is therefore 270 KiB (2160 Kbit =
270 000 bytes), not 1080 KB.** Tier: **measured** for the 60/120 primitive
counts (`nextpnr.log:102-103`) and the per-primitive geometry
(`cells_sim.v` on the host); **derived** for the 270 KiB total
(60 × 36 Kbit, corroborated by DS190).

**The over-count decomposes exactly.** The sibling document's total is
reconstructible as an arithmetic expression:

> **1080 = 60 × 18** — the RAMB36 population's **count** times the RAMB18
> primitive's **Kbit** figure, with "KB" substituted for "Kbit".

Two independent factors produce the 4×:

1. **A unit error, 8× up.** "18 Kbit" written as "18 KB" is an eightfold
   inflation, because a byte is eight bits.
2. **The wrong primitive's figure, 2× down.** `RAMB18E1` is 18 Kbit, **half**
   of the `RAMB36E1`'s 36 Kbit, and the device's capacity is the RAMB36's:
   60 × 36 Kbit, not 60 × 18 Kbit.

8 ÷ 2 = 4, and 4 × 270 000 bytes = 1 105 920 bytes = exactly 1080 KiB.
The decomposition and the ratio are checked mechanically by
`packages/photonip/tests/pryzm-lpu-spec.test.ts`.

**A second, independent error**, visible in the sibling document's table
and provable outright from the primitive models above: adding **both**
primitive populations counts every bit twice, because the device's 60
`RAMB36E1` *are* the device's 120 `RAMB18E1` — the same 60 physical blocks
under two names. That double count is exactly **2×** (552 960 bytes against
the truth), and it is checked by the same test.

**Two honest caveats, stated rather than hidden.**

- The sibling document's **component lines** ("120 × 18 Kbit = 360 KB" and
  "60 × 36 Kbit = 720 KB") imply **different** per-block figures — 3 KB
  and 12 KB — neither of which is a unit conversion of the truth (18 Kbit =
  2.25 KB; 36 Kbit = 4.5 KB). So the *per-line* arithmetic cannot be
  reconstructed from any consistent rule. This section claims the
  **total's** decomposition, which is exact, and does not claim the
  per-line provenance.
- The document is **not self-consistent about its unit**: its table totals
  1080 KB while its prose says "1.08 MB" (decimal). Read as decimal KB the
  ratio is 3.90625, not 4. The **KiB** reading is the one under which the
  4× relationship is exact, and this specification uses it — and says so.

This is not a pedantic correction. The consequence is concrete:

> The PRYZM LPU's weight-and-activation SRAM on the FPGA target is **270 KiB**,
> and the tile geometry in §4 is sized against 270 KiB, not 1080 KB.

The sibling document's own sizing conclusion ("a tile of 16×16 INT8 weights
(256 B) plus a 16-deep activation pipeline fits … with room to spare") is
unaffected — it was always conservative. But any design that assumed 1.08 MB
would be **4× over-budget** and would fail place-and-route on this device.

### 3.3 The real limit is the DSP48E1 count, not the RAM

Measured from the same report: **80 DSP48E1** available (`nextpnr.log:66`).
Each DSP48E1 is a 25×18 multiplier, so it holds two 8×8 signed multipliers
(8×8 = 64 partial products, 25×18 = 450, so two 8×8 fit with room for the
adder; three would not).

> **80 DSP48E1 × 2 = 160 INT8 MACs per cycle** is the FPGA target's honest
> peak, if the multipliers are dedicated to INT8.

Tier: **derived** from the measured 80 DSP count and the 25×18 primitive
width.

The sibling document states the same ceiling as "**640 INT8 MACs per cycle**"
(`LPU-FPGA-PATH-2026-12-16.md:196-198`), on the reasoning that a DSP48E1
holds "8×8 INT8 multipliers each" — i.e. eight. That is wrong by a factor of
4 in the other direction. The arithmetic: an 8×8 signed multiplier needs 8×8 =
64 partial-product bits; a 25×18 multiplier has 450; 450 / 64 = 7.03, so
**seven** 8×8 multipliers fit *arithmetically* — but each needs its own adder
tree and output routing, and a DSP48E1 has **one** 48-bit output. Eight
independent 8×8 results cannot leave a single DSP48E1: they need eight
separate output paths that the primitive does not have. The realistic packing
is **two** 8×8 multipliers per DSP48E1 (the standard packing, using the
25-bit and 18-bit inputs as two 8-bit halves with a shared 48-bit accumulator
that is split).

This specification uses **160 INT8 MACs/cycle** (tier: **derived**) and
records the discrepancy explicitly rather than silently adopting either
figure. **The producer of this number owes a measurement:** a real DSP48E1
packing must be synthesised and counted, and the two candidate packings
(2 vs 7 vs 8 per DSP) must be resolved by the DSP inference pass, not by
arithmetic on the primitive's port widths.

### 3.4 What is NOT claimed

- The CORDIC build is **not** a PRYZM LPU build. Its utilisation is a
  **device capacity measurement**, not a PRYZM LPU resource report. The LPU's
  own LUT/FF/DSP/BRAM usage is **absent** — it has not been synthesised.
- No PRYZM LPU artefact has been produced by any tool. Every LPU-specific
  resource number in this document is **modelled** or **derived**.
- The BRAM budget is the **whole device's**. Any board-level or
  multi-IP allocation must subtract what else is resident.

---

## 4. Tile geometry

### 4.1 The two geometries

The block is specified as **one microarchitecture with two parameterisations**.
The tile geometry is a parameter set, not a fork.

#### FPGA parameterisation (target: `xc7z010clg400-1`)

| parameter | value | rationale |
|---|---|---|
| `TILE_M` (output rows per tile) | **16** | 16 rows × 16 cols = 256 INT8 MACs |
| `TILE_N` (output cols per tile) | **16** | |
| `TILE_K` (reduction depth per pass) | **16** | |
| MACs in flight | 256 | vs. the 160 INT8 MACs/cycle the 80 DSPs can sustain (§3.3) — the array is **over-provisioned by 1.6×** and must stall, which §4.4 prices |

#### ASIC parameterisation (target: IHP SG13G2, 130 nm)

| parameter | value | rationale |
|---|---|---|
| `TILE_M` | **32** | 32 × 32 = 1024 INT8 MACs |
| `TILE_N` | **32** | |
| `TILE_K` | **32** | |

*(Tier: **modelled** — these are the specifier's choices, bounded by §3 and
§5. No synthesis or P&R has consumed them.)*

### 4.2 Why 16×16 on the FPGA

The binding constraint on the FPGA target is **DSP48E1 count** (80, measured),
not BRAM. At 160 INT8 MACs/cycle (§3.3), a 16×16 tile needs 256 MACs, so the
array sustains **10 useful MACs per DSP** across the tile — no. More precisely:

- A 16×16 tile of INT8 MACs can be built from **8 DSP48E1** (2 INT8
  multipliers each, §3.3) if the whole tile is one cycle deep.
- 16×16×16 = 4096 MACs per tile-pass. At 160 MACs/cycle that is **25.6
  cycles** minimum, i.e. the array is MAC-bound, not DSP-bound.

The **binding** constraint is instead the **BRAM** (§3.2: 270 KiB) once the
accumulator, the activation stream buffer and the weight store are all counted
(§5). 270 KiB is ample for a 16×16 tile but is what makes the *whole-device*
budget close: see §5.3.

**The honest summary:** on this device the PRYZM LPU is limited by **DSP48E1
throughput (160 INT8 MACs/cycle)**, and its SRAM needs are are far from
binding. A larger FPGA tile would not increase throughput — it would only
increase the SRAM footprint and the register-file depth, for no gain. This is
why the FPGA tile is small (16×16) and the ASIC tile is large (32×32).

### 4.3 The tile dataflow

For one output tile of `TILE_M × TILE_N` with reduction depth `TILE_K`:

```
         ┌─────────────────────────────────────────────┐
         │  weight SRAM: TILE_K × TILE_N INT8          │   resident
         │  (W[k][j], k = 0..TILE_K-1, j = 0..TILE_N-1)│
         └─────────────────────────────────────────────┘
                          │  broadcast down each column
   ┌──────────┐           ▼           ┌──────────────┐
   │ activation│ ──────► ▓▓▓▓▓▓▓▓▓▓ ──────► │ accumulator  │
   │  stream   │         ▓ 16×16 ▓       │  INT32       │
   │  (FIFO)   │ ──────► ▓▓▓▓▓▓▓▓▓▓ ──────► │ TILE_M×      │
   └──────────┘           ▲           │ TILE_N       │
                          │           └──────────────┘
         ┌─────────────────────────────────────────────┐
         │  activation SRAM: TILE_M × TILE_K INT8      │   streamed
         └─────────────────────────────────────────────┘
```

The **weight** side is stationary: a tile's weights are loaded once and reused
for every activation row that tile covers. The **activation** side streams:
activations are consumed in `k` order and never re-read for the same tile.

This is the Groq/Jalapeño discipline the plan names, reduced to what the
measured FPGA budget supports.

### 4.4 The array does not sustain one MAC per cell per cycle

With 256 MACs in the tile and 160 INT8 MACs/cycle of real multiplier capacity,
the tile must be **multi-cycle**: the design issues 256 MACs' worth of work
over **⌈256 / 160⌉ = 2** cycles of multiplier occupancy, with the remaining
issue slots idle.

The cost of this is stated rather than hidden:

> **The 16×16 FPGA tile sustains 160/256 = 62.5 % multiplier utilisation.** The
> other 37.5 % is the price of a tile geometry that is a power of two in both
> dimensions and therefore maps cleanly onto the BRAM word width.

Tier: **derived** from the measured 80 DSP count (§3.3) and the modelled tile
geometry (§4.1). A real design would close this with a **16×10** or **32×5**
geometry, or by packing two tiles' worth of weight into the DSPs. That
trade-off is an implementation decision for the synthesis unit, not this
specification — but it must be closed by measurement, not by arithmetic.

---

## 5. SRAM partitioning

### 5.1 The two stores

| store | contents | organisation | lifetime |
|---|---|---|---|
| **Weight SRAM** | `W[k][j]`, INT8, `TILE_K × TILE_N` | column-major, one row per `k` | resident for the tile; reloaded on tile change |
| **Activation SRAM** | `A[i][k]`, INT8, `TILE_M × TILE_K` | row-major, one row per `i` | written once per `i`, read once per `k` |

Both are **dual-ported**: port A serves the read that feeds the multipliers,
port B serves the write that fills the store. The FPGA's BRAM is genuinely
dual-port (`RAMB18E1`: two independent 16-bit ports, `cells_sim.v`), and the
ASIC's `RM_IHPSG13_1P_8192x32_c4` macro is single-port — the ASIC port of this
store therefore needs **two macros per 32-bit word** or a banking scheme.
That is an implementation constraint the ASIC unit must close; it is recorded
here so it is not discovered late.

### 5.2 The partitioning against the measured budget

#### FPGA target — 270 KiB total (2160 Kbit), §3.2

| consumer | formula | bytes | tier |
|---|---|---|---|
| Weight store | `TILE_K × TILE_N × 1 B` = 16 × 16 | **256 B** | **derived** (modelled geometry × measured byte width) |
| Activation store | `TILE_M × TILE_K × 1 B` = 16 × 16 | **256 B** | **derived** |
| Activation FIFO | 4 entries × 16 B (a `TILE_K`-deep row buffer) | **64 B** | **derived** |
| Accumulator spill (double-buffered, INT32) | `TILE_M × TILE_N × 4 B` × 2 | **2 048 B** | **derived** |
| Register file + control | §6 | **512 B** | **derived** |
| **PRYZM LPU subtotal** | | **3 136 B** (≈ 3.06 KiB) | **derived** |
| **Device block RAM** | 60 × 36 Kbit | **270 000 B** (270 KiB) | **measured** (§3.2) |
| **Headroom** | | **273 344 B** (98.87 %) | **derived** |

> **The PRYZM LPU's SRAM needs are ~1.13 % of the device's block RAM.** The
> block RAM is emphatically **not** the FPGA target's binding constraint, and
> neither is the tile geometry. **DSP48E1 throughput is** (§3.3).

The subtotal and the headroom are **computed**, not restated: they are the
sum of the partition and the budget minus that sum, both checked by
`packages/photonip/tests/pryzm-lpu-spec.test.ts`.

This is the direct, checkable consequence of §3.2: the same table against the
(corrected) 270 KiB leaves 98.87 % headroom, and against the erroneous 1080 KB
would have left 99.71 %. The correction does not change the sizing outcome on
the FPGA. **It would change it decisively on any target where the LPU's SRAM
is a larger fraction of the budget** — which is why the ASIC target is sized
against its own macro budget, below.

#### ASIC target — IHP SG13G2 `RM_IHPSG13_1P_8192x32_c4` macros

The macro is **8192 × 32 bit = 32 KiB** per instance. This is **measured**
from the repo's own macro wrapper, `packages/photonip/src/devices/hardening-memory.ts:50`
(the instance name `RM_IHPSG13_1P_8192x32_c4`) and `:19` /
`:310` (`const sizeKiB = banks * 32`), and the capacity arithmetic is
**derived**.

| consumer | macros | bytes | tier |
|---|---|---|---|
| Weight store, 32×32 tile, INT8 | `RM_IHPSG13_1P_8192x32_c4` | 1 024 B | **derived** |
| Activation store, 32×32 tile, INT8 | same macro | 1 024 B | **derived** |
| Accumulator spill, INT32, 32×32, double-buffered | 2 × | 8 192 B | **derived** |
| **PRYZM LPU subtotal** | **1 macro** (32 KiB is ample) | **≤ 32 KiB** | **derived** |
| Device macro budget | not established for this die | **absent** | **absent** |

The ASIC tile's SRAM needs are also small. The binding ASIC constraint is
**stdcell area for the multipliers and the accumulator datapath**, and that
figure is **absent** — no synthesis has run. The tile geometry in §4.1
(`TILE_M = TILE_N = 32`) is therefore an **architectural choice bounded by
nothing measurable yet**, and the synthesis unit must either confirm it or
report the area that closes it.

### 5.3 The register-file width, and why it is not free

The CORDIC's register file is a 4-bit word index over a 32-bit datapath
(`cordic_top_x.v:61` — `input wire [3:0] axi_wr_addr`; `:104-116` — a 9-entry
read mux). The PRYZM LPU needs more registers than 16, because:

- the tile geometry (`TILE_M`, `TILE_N`, `TILE_K`) is programmable;
- the weight-stream pointer, the activation-stream pointer and the
  accumulator pointer are independent;
- the accumulators themselves are far too wide to be registers — they are
  SRAM.

**Decision:** the PRYZM LPU register file keeps the **same 4-bit word-index
shape** as the CORDIC's — so the scan frame layout and the host's frame
encoder are **unchanged** — and reaches the wider registers through a
**secondary, indirect path**: the tile-geometry registers and the three
stream pointers live in a small **descriptor SRAM** addressed by a 4-bit
index into a 16-entry window, with a separate 8-bit window-select register.

This preserves the measured scan-frame layout exactly (§6.3) and is the
single most important compatibility constraint on the register map.

---

## 6. Register map

### 6.1 The shape it inherits

From `runs/lpu-fpga-probe/fpga-jtag/rtl/cordic_top_x.v`:

- **Two write ports, one read mux.** The AXI write and the JTAG write arbitrate
  into the same register set (`:341-352` and `:322-336`), and **both** read the
  same mux (`:104-116`), so the two transports can never disagree about the
  block's state. This is the pattern to preserve verbatim.
- **The AXI write wins** on a same-cycle conflict (`:952-955`:
  `core_wr_en = axi_w_pending | scan_wr_en`,
  `core_wr_addr = axi_w_pending ? axi_waddr : scan_wr_addr`).
- **The AXI-Lite slave is a thin wrapper** around the core's
  `{axi_wr_en, axi_wr_addr, axi_wr_data}` write port and a
  `{rd_addr → rdata}` read port (`:877-978`). The core never sees AXI
  handshakes.
- **The read mux is combinational** (`:103-116` — `always @(*)`), so a read
  reflects the register state in the same cycle.
- **Byte offsets in the host's terms, word indices in the fabric's terms.**
  The host divides by 4 (`cordic_jtag.cpp`: `unsigned idx = (reg / 4) & 0xF;`)
  — this division is the single most common source of register bugs in this
  codebase and is called out again in §6.3.

### 6.2 The PRYZM LPU register map

Word indices are the fabric's. Byte offsets are the host's.

| word | byte offset | name | access | meaning |
|---|---|---|---|---|
| 0 | `0x00` | `ID` | RO | `0x505A_4C50` — "PZLP" (PRYZM LPU). Proves the core is alive and which build is loaded. **New constant**, replacing the CORDIC's `0x4352_4443` ("CRDC") at `cordic_top_x.v:54` / `:105`. |
| 1 | `0x04` | `VERSION` | RO | `0x0001_0000` — major.minor. Same shape as the CORDIC's (`cordic_top_x.v:106`). |
| 2 | `0x08` | `CTRL` | RW | **bit 0** = `START` (self-clearing), **bit 1** = `RESET_LPU`, **bit 2** = `IRQ_EN`, **bit 3** = `SOFT_ABORT`. The CORDIC's `CTRL` had bits 0 (`START`) and 1 (`RESET_ENGINE`); the low two bits keep their meaning so the existing host's start sequence works unchanged. |
| 3 | `0x0C` | `STATUS` | RO | **bit 0** = `DONE`, **bit 1** = `BUSY`, **bit 2** = `ERROR`, **bit 3** = `WEIGHT_UNDERFLOW`, **bit 4** = `ACT_UNDERFLOW`, **bits 31:16** = completion counter. The CORDIC's `STATUS` was bit 0 `VALID`, bit 1 `BUSY`, bits 31:16 a counter (`cordic_top_x.v:111`, `:290-292`); the low two bits keep their meaning. |
| 4 | `0x10` | `WEIGHT_DATA` | WO | **Write-only** weight-stream data port. Every write pushes one INT8 weight byte into the weight SRAM at the current weight pointer. |
| 5 | `0x14` | `ACT_DATA` | WO | **Write-only** activation-stream data port. Every write pushes one INT8 activation byte into the activation SRAM at the current activation pointer. |
| 6 | `0x18` | `RESULT` | RO | Read one INT8 output element. Reads advance the result pointer. |
| 7 | `0x1C` | `DIM_M` | RW | Output rows per command. Range 1..`TILE_M`. |
| 8 | `0x20` | `DIM_N` | RW | Output cols per command. Range 1..`TILE_N`. |
| 9 | `0x24` | `DIM_K` | RW | Reduction depth. Range 1..131 071 (§2.4). |
| 10 | `0x28` | `TILE_ADDR` | RW | Base address of the weight tile in system memory. |
| 11 | `0x2C` | `ACT_ADDR` | RW | Base address of the activation block in system memory. |
| 12 | `0x30` | `OUT_ADDR` | RW | Base address of the output block in system memory. |
| 13 | `0x34` | `CYCLE_CNT` | RO | Cycles the last command took. |
| 14 | `0x38` | `MAC_CNT` | RO | MACs the last command executed. |
| 15 | `0x3C` | `ERR_CODE` | RO | `0` = none. Non-zero = the command was rejected; §6.4 defines the codes. |

**16 words, exactly.** This fits the CORDIC's 4-bit word index
(`cordic_top_x.v:61`) with no widening, so the scan frame layout is unchanged
(§6.3).

### 6.3 The scan path — the frame layout is UNCHANGED

The BSCANE2 path is the one that works on a bare board with no PS, and it is
the path the silicon proof used. **The PRYZM LPU must not perturb it.**

The frame is **40 bits**, packed LSB-first, as sent by the host
(`cordic_jtag.cpp:183-249`, `static uint32_t frame(uint64_t cmd)`):

| frame bit | field | value in `scan_sr` |
|---|---|---|
| 0 | write flag (1 = write) | `scan_sr[39]` |
| 1..4 | register address (word index) | `scan_sr[38]`..`scan_sr[35]` |
| 5..36 | data (32 bits) | `scan_sr[34]`..`scan_sr[3]` |
| 37..39 | reserved | `scan_sr[2]`..`scan_sr[0]` |

**Tier: measured**, and this is the sharpest evidence in the whole
predecessor stack. The mapping *frame bit b → `scan_sr[39-b]`* was **measured,
not derived**, by a testbench that shifts in a frame with exactly one bit set
at a known position and reports where it lands:
`runs/lpu-fpga-probe/fpga-jtag/tb/tb_scan_map.v` (the testbench's own header
says so: *"It shifts in a frame with exactly ONE bit set, at a known position,
and reports where that bit ends up … Doing that for several frame positions
gives the layout outright"*). The capture layout and the TDO read-out order
were measured separately by `tb/tb_scan_map2.v`. The RTL records the
measurement inline at `cordic_top_x.v:519-535` and `:595-599`.

**Consequences the PRYZM LPU inherits verbatim:**

1. The capture loads the addressed register's value into the **same field the
   command used for its data** (`scan_sr[34:3]`), so the host reads the value
   from the field it wrote (`cordic_top_x.v:516-535`).
2. The frame's bits are decoded **bit by bit**, not with a `[hi:lo]` slice,
   because Verilog puts the low index in the LSB of the result and the frame's
   fields run the other way in the register (`cordic_top_x.v:587-593`). This
   is a bug the predecessor shipped and fixed; the PRYZM LPU must copy the
   **fixed** form.
3. The host's read is **three frame kinds**: eight address frames (the design
   latches the address out of *every* frame, so the address must be repeated),
   then a capture frame, then a read frame (`cordic_jtag.cpp:267-292`).
4. The host converts a **byte offset to a word index** with
   `idx = (reg / 4) & 0xF` (`cordic_jtag.cpp:264`). The PRYZM LPU's word
   indices in §6.2 are already word indices; the host's division is unchanged.

**The PRYZM LPU adds no new scan frame format.** The only change is the
register file's *contents*.

### 6.4 The command sequence and the error codes

**Weight load:**

```
for each of the tile's TILE_K*TILE_N weight bytes:
    write WEIGHT_DATA, byte          # §6.2 word 4
```

**Activation load:**

```
for each of the command's DIM_M*TILE_K activation bytes:
    write ACT_DATA, byte             # §6.2 word 5
```

**Run:**

```
write DIM_M, DIM_N, DIM_K
write TILE_ADDR, ACT_ADDR, OUT_ADDR
write CTRL, 1                       # START, self-clearing
poll STATUS until DONE or ERROR
for each output element:
    read RESULT                      # advances the result pointer
```

**Error codes (`ERR_CODE`, word 15):**

| code | meaning | who closes it |
|---|---|---|
| 1 | a dimension is zero | host |
| 2 | `DIM_M`/`DIM_N` exceeds the tile geometry | host |
| 3 | `DIM_K` exceeds 131 071 (§2.4) | host |
| 4 | the weight stream underran (fewer bytes than `TILE_K×TILE_N`) | host |
| 5 | the activation stream underran | host |
| 6 | the result stream overflowed | host |

### 6.5 Register-map compatibility with the predecessor

| predecessor register | predecessor value | PRYZM LPU | compatibility |
|---|---|---|---|
| `0x00 ID` | `0x4352_4443` "CRDC" | `0x505A_4C50` "PZLP" | **intentionally different** — the host must be able to tell the two cores apart |
| `0x04 VERSION` | `0x0001_0000` | `0x0001_0000` | identical |
| `0x08 CTRL` | `START`@0, `RESET_ENGINE`@1 | `START`@0, `RESET_LPU`@1, +3 bits | **low two bits identical** |
| `0x0C STATUS` | `VALID`@0, `BUSY`@1, counter@31:16 | `DONE`@0, `BUSY`@1, +4 bits, counter@31:16 | **low two bits identical** |
| `0x10..0x1C` | `OP`, `A`, `B` | `WEIGHT_DATA`, `ACT_DATA`, `RESULT` | **different** — the CORDIC has no streaming ports |

The CORDIC's `OP`/`A`/`B` registers have **no counterpart**: the PRYZM LPU
has no single-shot operand pair. A host written for the CORDIC will not drive
the PRYZM LPU; a host written for the PRYZM LPU will not drive the CORDIC.
The shared part is the **frame format** (§6.3) and the **ID/VERSION/CTRL/STATUS
skeleton**, not the operand registers.

---

## 7. Deterministic accumulate order

### 7.1 The requirement

The same inputs must produce **bit-identical** outputs, on the FPGA and on
the ASIC, in the golden model and in the RTL, run after run. This is not a
performance nicety: it is the property that lets a single set of golden
vectors validate four implementations.

### 7.2 The order

The PRYZM LPU's accumulation order is **fully specified and fixed**:

```
for i = 0 .. DIM_M-1:                       # output rows, ascending
  for j = 0 .. DIM_N-1:                     # output columns, ascending
    acc = 0                                 # INT32
    for k = 0 .. DIM_K-1:                   # reduction depth, ascending
      acc = acc + a(i,k) * w(k,j)           # INT8 × INT8 → INT16 → INT32
    c(i,j) = requant(acc)                   # §2.3
```

**The reduction is a strictly ascending `k` sequence.** The order is:

1. `i` ascending (outermost)
2. `j` ascending
3. `k` ascending (innermost)

### 7.3 Why this is the order, and what it costs

This is the order the **predecessor's golden model** already uses
(`packages/photonip/src/devices/npu.ts:249-257`):

```js
for (let i = 0; i < m; i++) {
  for (let j = 0; j < n; j++) {
    let acc = 0;
    for (let kk = 0; kk < k; kk++) {
      acc += int8(this.sram[inputOff + i * k + kk]) * int8(this.sram[weightOff + kk * n + j]);
    }
    out[i * n + j] = requantise(acc) & 0xff;
  }
}
```

**Tier: measured** — this is the code that generated the predecessor's golden
vectors and passed its bench (`runs/int8npu-class/bench-report.json`, verdict
PASS on 4 vectors, per `runs/int8npu-class/README.md`).

The predecessor's *RTL* accumulates in a **different but equivalent** order,
because a systolic array must: its weight-stationary, output-stationary array
sums **down a column**, so the partial sums for a given `(i, j)` are formed in
`k` order across the **groups** of `ROWS` rows
(`runs/int8npu-class/rtl/photonip_int8npu_npu_flat.sv:594-596` — *"The
accumulators carry across groups, which is what makes the sum output-stationary"*;
and `:679-682` — the result is `mac_psum[ROWS-1][j_idx]`, the bottom cell's
partial sum).

**Both orders are the same ascending-`k` order.** The systolic array's is
merely *distributed* along a column instead of *sequential* in a loop. The
PRYZM LPU keeps the same discipline.

### 7.4 The constraints that make it deterministic

1. **The accumulator is exact.** INT32 with no saturation and no wraparound
   (§2.4). No rounding error can accumulate.
2. **The multiplier is exact.** INT8 × INT8 → INT16 is exact. No truncation.
3. **One requantisation, at the end.** `requant` is applied once per output
   element, after the full `k` sum — never per-term, never per-tile. A
   tile-boundary requantisation would make the output depend on `TILE_K`, and
   the golden vectors would have to be tile-specific.
4. **The `k` order is ascending and never reordered by a memory or a
   scheduler.** The activation SRAM is read in `k` order; the weight SRAM is
   read in `k` order. No speculation, no reassociation.
5. **No floating point** anywhere (§2.1).

### 7.5 The floating-point trap, stated explicitly

A naive implementation of a tiled array accumulates a *partial tile sum* in
INT32 and adds it to a running total. That is **exact** and therefore
identical — INT32 addition is associative. The order only matters for:

- **requantisation**, which is non-linear: it must be applied once, at the end
  (§7.4.3);
- **saturation**, which is non-linear: there is none (§2.4);
- **anything that is not integer addition.**

So the ascending-`k` requirement is a **testability** requirement (a golden
vector can be written by hand), not a numerical-necessity requirement. This
is worth stating because it means a future optimisation that reassociates the
`k` sum is **safe** — provided it does not requantise early.

### 7.6 The golden-vector obligation

The implementation unit must produce a golden-vector file that:

- is generated by the **behavioural model** (the `packages/photonip/src/devices/npu.ts`
  pattern, extended for the tile geometry);
- is checked by the **RTL** on the FPGA, over JTAG, against the real silicon
  (the pattern of `packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md` §4,
  where `read 0` returned `0x43524443` and a `HYPOT(30000,40000)` returned
  `0x4cf2` = 19712 from real silicon);
- is **reused unchanged** by the ASIC unit.

*(Tier: **absent** — the golden vectors do not exist yet. This is the
implementation unit's deliverable, and the acceptance criterion is that the
**same file** validates both targets.)*

---

## 8. The two targets — what is fixed and what is open

### 8.1 FPGA (ALINX AX7010 / `xc7z010clg400-1`)

| item | value | tier |
|---|---|---|
| Board, JTAG IDCODE | `0x3722093`; chain: ARM Cortex-A9 `0x4ba00477`@0, `xc7z010`@1 | **measured** (`LPU-FPGA-PATH-2026-12-16.md` §1) |
| Cable | Digilent JTAG-HS2, FT232H `0403:6014`; TCK=ADBUS0, TDI=ADBUS1, TDO=ADBUS2, TMS=ADBUS3 | **measured** (same) |
| Board profile | `zybo_z7_10` (same silicon, same CLG400 package) | **measured** (same) |
| Toolchain | `yosys` 0.71+220, `nextpnr-xilinx` 15176c33, `fasm2frames`, `xc7frames2bit`, openFPGALoader — all on the **host** | **measured** (`LPU-FPGA-PATH-2026-12-16.md` §2) |
| Proven path | CORDIC: bitstream programmed, `ID` read, arithmetic computed and checked against the golden model | **measured** (same §4) |
| Device budget | §3.1 | **measured** |
| **LPU's own resource use** | — | **absent** — not synthesised |
| **LPU's fmax** | — | **absent** — not placed & routed |

### 8.2 ASIC (IHP SG13G2, 130 nm)

| item | value | tier |
|---|---|---|
| PDK | `/workspace/IHP-Open-PDK/ihp-sg13g2` in the container = `/home/piotro/IHP-Open-PDK/ihp-sg13g2` on the host. It is **not** in volare. | **measured** (`LPU-ASIC-PATH-2026-12-16.md` §2) |
| Launcher | `scripts/openlane.sh` — the proven launcher; do not write another | **measured** (same §1) |
| **The PDK-root trap** | the launcher checks the PDK on the **caller's** filesystem, then the **daemon** resolves the bind source against the **host** filesystem. From the gateway: `--pdk-root /workspace/.volare` + `OPENLANE_DAEMON_PATH_MAP="/workspace:/home/piotro"`. Without the map the launcher discovers the wrong source and the mount arrives empty. | **measured** (same §2, verbatim) |
| **IHP PDK root** | the directory that *holds* `ihp-sg13g2/`, i.e. `/workspace/IHP-Open-PDK` — the root must contain `libs.tech/openlane/config.tcl`. `src/flow/openlane.ts` handles this by hard-linking a clone into `$PDK_ROOT/.photonip-openlane2-root`. | **measured** (same §2) |
| sky130A image | `ghcr.io/efabless/openlane2:2.0.4` (default; the generic image has **no** `openlane2` on PATH) | **measured** (same §3) |
| IHP image | `ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23` (needs `--manual-pdk`) | **measured** (same §3) |
| SRAM macro | `RM_IHPSG13_1P_8192x32_c4`, 32 KiB each | **measured** (`packages/photonip/src/devices/hardening-memory.ts:50`) |
| Repo's own flow | `packages/photonip/src/flow/openlane.ts` — the proven path for `ihp-sg13g2` | **measured** (plan ground truth) |
| **LPU's area, fmax, power** | — | **absent** — nothing synthesised |
| **Signoff (DRC/LVS/STA)** | — | **absent** — not run |

### 8.3 The open items, and who closes them

| # | open item | closes by | why it matters |
|---|---|---|---|
| 1 | the DSP48E1 INT8 packing (2 vs 7 vs 8 per DSP) | **designer**, by synthesis + a count from the inference pass | sets the FPGA's real MAC/cycle (§3.3) |
| 2 | the FPGA LPU resource usage and fmax | **designer + toolchain**, by a nextpnr run | nothing may be claimed about the FPGA until this exists |
| 3 | the ASIC area, fmax, power | **designer + toolchain**, by an OpenLane 2 run | the tile geometry is unbounded without it (§5.2) |
| 4 | the golden-vector file | **designer** | validates both targets (§7.6) |
| 5 | the activation SRAM's dual-port requirement on a single-port ASIC macro | **designer** | §5.1 |
| 6 | the register file's `ID` constant change breaking any existing host | **designer + host owner** | §6.5 |

---

## 9. Delta table vs. the predecessor (`photonip.int8npu-class.lp`)

The predecessor: `runs/int8npu-class`, device id `photonip.int8npu`,
profile `photonip.int8npu-class.lp`. Its own README states the verdict:
**blueprint-complete**, with hardening never executed.

| dimension | predecessor `int8npu-class.lp` | PRYZM LPU | delta |
|---|---|---|---|
| **array geometry** | 64×64 = 4096 INT8 MACs, weight-stationary systolic (`runs/int8npu-class/rtl/photonip_int8npu_npu_flat.sv:209-222`) | 16×16 tile (FPGA) / 32×32 tile (ASIC) | **smaller tile, tiled** — the predecessor had one giant array; the PRYZM LPU has a *tile* that is reused across a larger problem |
| **MACs per cycle (claimed)** | 4096 (`runs/int8npu-class/simulation.json` → `npu.macsPerCycle: 4096`) | 160 (FPGA, derived §3.3); **absent** (ASIC) | the predecessor's 4096 is a **model's** number with no hardware behind it; the PRYZM LPU's 160 is bounded by a **measured** DSP count |
| **memory model** | system SRAM 128 KiB + NPU tile buffer 256 KiB, via a DMA (`packages/photonip/src/devices/npu.ts`) | on-chip weight SRAM + activation SRAM, **both inside the block** | the PRYZM LPU is genuinely SRAM-resident; the predecessor streamed from system SRAM over a DMA |
| **weight residency** | weights fetched per group from system memory (`npu_flat.sv:608-614`) | weights **resident** in the tile for the tile's whole life | this is the Groq discipline the plan names, and the predecessor does **not** have it |
| **accumulate order** | ascending `k`, distributed down a systolic column (`npu_flat.sv:594-596`, `:679-682`) | ascending `k`, §7.2 | **compatible** — inherited deliberately |
| **requantisation** | `acc >> 4`, ReLU, saturate (`npu.ts:74-78`) | identical, §2.3 | **identical** — inherited |
| **control plane** | RV64IM + Zicsr hart, 600 MHz, boot ROM, DDR path (`packages/photonip/src/devices/profiles.ts:787-800`) | **none** — a peripheral block with a 16-word register file | the predecessor is a **SoC**; the PRYZM LPU is a **block**. The hart is a separate concern. |
| **host interface** | AXI4-Lite + AXI master, 64-bit (`profiles.ts:791-795`) | AXI-Lite, 32-bit, 16 words, **plus** a BSCANE2 scan path | the PRYZM LPU keeps the **bare-board** path the predecessor lacked |
| **scan path** | **absent** — no JTAG path at all | BSCANE2, 40-bit frame, measured layout (§6.3) | **new** — this is the difference between a model and a thing you can reach on a board |
| **FPGA evidence** | **absent** — never synthesised, never placed, never on a board | the budget is measured on a **real device** (§3.1) and the **path is proven on real silicon** (`LPU-FPGA-PATH-2026-12-16.md` §4) | the predecessor has **zero** silicon evidence |
| **ASIC evidence** | **absent** — the hardening flow is *generated* under `harden/` but never executed (`runs/int8npu-class/readiness.json`) | still **absent** — but the lane is **probed and working** (`LPU-ASIC-PATH-2026-12-16.md`) | the predecessor's ASIC lane was never opened; the PRYZM LPU's has a known-working launcher, PDK root and image pairing |
| **register map** | `NPU_REG` — 14 registers, 0x00..0x34 (`packages/photonip/src/devices/npu.ts:30-45`) | 16 registers, 0x00..0x3C, with streaming ports and an error code (§6.2) | the predecessor's map has **no streaming data port**; the PRYZM LPU's does |
| **error reporting** | a `lastError` string in the behavioural model; `IRQ_STATUS` bit (`npu.ts:47-51`, `:145`) | `ERR_CODE` with 6 defined codes (§6.4) | the predecessor's errors are prose; the PRYZM LPU's are codes a host can branch on |
| **verdict** | `blueprint-complete` (`readiness.json`) | **blueprint-complete** — a specification, no RTL | neither is signoff-ready |

### 9.1 What the predecessor is **not** superseded on

The predecessor's **RV64IM control hart, boot ROM and AXI crossbar** are a
complete, reusable piece of work that the PRYZM LPU **does not replace** — it
**attaches to** it. The PRYZM LPU is a peripheral. If a future design wants
the hart, `runs/int8npu-class`'s hart and crossbar RTL remain the source. The
supersession is of the **accelerator array and its memory model**, not of the
SoC around it.

---

## 10. Open questions this specification does not close

1. **Is the 16×16 FPGA tile the right geometry, or should it be 16×10 to match
   the 160 MACs/cycle?** §4.4 prices the 62.5 % utilisation penalty. Closing
   this needs the DSP packing (open item §8.3.1).
2. **Should the accumulator spill to system memory, or stay on-chip?** For
   the FPGA, 2 KB of accumulator fits in BRAM trivially (§5.2). For the ASIC,
   it is 8 KB of macro. The answer may differ per target, and the register
   map's `OUT_ADDR` (§6.2) assumes a spill path.
3. **Does the 40-bit scan frame have room for a 16-bit weight pointer?** It
   does not — the frame's address field is 4 bits (§6.3). The weight pointer
   therefore cannot be directly written by the host; it must advance
   automatically, or live behind the indirect descriptor path of §5.3. **This
   is an open design decision, and it is a real constraint**: the scan path's
   4-bit address field is the binding limit on the register map's reach.
4. **How does a multi-tile command signal "tile boundary" to the host?** The
   `STATUS` word has room for it (§6.2), but the semantics are unspecified.

---

## 11. Evidence index

Every artefact this specification cites, with what it establishes.

| artefact | establishes | tier of its content |
|---|---|---|
| `runs/lpu-fpga-probe/fpga-jtag/build/nextpnr.log:61-111` | the device resource counts (§3.1) | **measured** |
| `runs/lpu-fpga-probe/fpga-jtag/build/report.json` | the same counts, machine-readable, plus fmax | **measured** |
| `runs/lpu-fpga-probe/fpga-jtag/build.sh` | the exact toolchain invocation and versions | **measured** |
| `runs/lpu-fpga-probe/fpga-jtag/synth/synth.ys` | the synthesis script (`synth_xilinx -family xc7`) | **measured** |
| `runs/lpu-fpga-probe/fpga-jtag/rtl/cordic_top_x.v` | the register-file pattern (§6.1), the scan frame (§6.3) | **measured** (the code that shipped) |
| `runs/lpu-fpga-probe/fpga-jtag/tb/tb_scan_map.v` | the frame-bit mapping, by measurement | **measured** |
| `runs/lpu-fpga-probe/fpga-jtag/tb/tb_scan_map2.v` | the capture layout and TDO order, by measurement | **measured** |
| `runs/lpu-fpga-probe/fpga-jtag/cordic_jtag.cpp` | the host's frame encoder and the byte→word conversion | **measured** (the code that ran on the board) |
| `packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md` | the silicon proof; the budget table; the toolchain locations | **measured** (§1-§4), **asserted** (§5's budget arithmetic — see §3.2) |
| `packages/photonip/docs/LPU-ASIC-PATH-2026-12-16.md` | the OpenLane 2 lane, the PDK root, the image pairing | **measured** |
| `runs/int8npu-class/rtl/photonip_int8npu_npu_flat.sv` | the predecessor's systolic array and its accumulate discipline | **measured** (the code) |
| `packages/photonip/src/devices/npu.ts` | the predecessor's golden GEMM and the requantisation contract | **measured** (the code) |
| `packages/photonip/src/devices/profiles.ts:776-860` | the predecessor's profile fields | **measured** (the code) |
| `packages/photonip/src/devices/hardening-memory.ts:19,50,310` | the IHP macro identity and its 32 KiB capacity | **measured** (the code) |
| `packages/photonip/src/evidence/tiers.ts:161` | the four-value tier vocabulary | **measured** (the code) |
| `packages/photonip/src/chip-design/` | the design-verdict machinery this spec feeds | **measured** (the code) |
| `yosys` `xilinx/cells_sim.v` on the host | the RAMB18E1 / RAMB36E1 geometry (§3.2) | **measured** |
| AMD DS190 v1.11.1 (Zynq-7000 overview) | "60 to 755 dual-port block RAMs, each storing 36 Kb" (§3.2) | **measured** (vendor datasheet) |

### 11.1 The corrections this document makes to existing artefacts

**`packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md:186-187` and `:192`**
state the device's block RAM as **1080 KB**. §3.2 shows the correct figure is
**270 KiB** (2160 Kbit = 270 000 bytes): the Kbit/KB unit error, the
RAMB18/RAMB36 double-count, and DS190 all agree. **The sibling document has
not been edited by this unit** — the correction is recorded here, and the
sibling document's owner should apply it.

The sibling document's *other* derived figure — "640 INT8 MACs per cycle"
(`:196-198`) — is superseded by §3.3's **160 INT8 MACs/cycle**, for the
reasoning in that section.

**Two corrections this document makes to itself**, both found by the
machine-checkable half (`packages/photonip/src/devices/pryzm-lpu-spec.ts`)
and both now enforced by `packages/photonip/tests/pryzm-lpu-spec.test.ts`:

| # | the error | the correction |
|---|---|---|
| 1 | the BRAM derivation table read `16 384 × 16 = 262 144 bit = 18 Kbit` — the product is 256 Kbit, not 18 | the capacity is 1024 words × 16 data bits (+ 2 parity bits per word) = 18 432 bit = 18 Kbit; §3.2's table is rebuilt from the initialisation-parameter counts |
| 2 | §2.4's bound was self-contradictory ("`2^38 < 2^31 is false` — so the true bound is K ≤ 131 072") | the bound is **131 071**: at K = 131 072 the worst-case magnitude is exactly 2^31, which overflows INT32 by one |

Neither correction changes a sizing outcome: the block's SRAM need is ~1.1 %
of the budget either way, and 131 071 and 131 072 are both far beyond any
tile this design will run. They change the **specification's correctness**,
which is the point of having a machine-checkable half at all.

---

## 12. Not claimed

- **No PRYZM LPU RTL exists.** This document specifies one.
- **No PRYZM LPU has been synthesised, placed, routed, simulated against a
  golden model, or run on silicon.**
- **No ASIC area, fmax, power, DRC or LVS result exists.**
- **No gate is closed.** The design-verdict machinery in
  `packages/photonip/src/chip-design/` has no PRYZM LPU input to evaluate.
- **The tile geometry (§4.1) is a modelled choice**, bounded by measured
  device counts but not confirmed by a synthesis.
- **The 160 INT8 MACs/cycle figure is derived, not measured** (§3.3); the
  DSP packing must be measured to settle it.
- **The PRYZM LPU does not replace the predecessor's control hart** (§9.1).
