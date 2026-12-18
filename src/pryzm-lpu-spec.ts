/**
 * The PRYZM LPU — the **specification** of the block, as code.
 *
 * ## What this is
 *
 * The PRYZM LPU is a weight-stationary, output-stationary INT8 tiled MAC
 * accelerator: weights for one output tile are resident in SRAM, activations
 * stream through the array, and every tile's output is accumulated in a
 * fixed, specified order so the same inputs produce bit-identical outputs
 * on every run, on every tool, on every target.
 *
 * This module is the **normative** half of that specification. The prose
 * document at `docs/design/pryzm-lpu-microarchitecture-spec.md` is the
 * human-readable half; this file is the one a test can read, so the
 * register map, the tile geometry and the budget arithmetic are **held
 * down** rather than merely described.
 *
 * ## Why a module and not only a document
 *
 * The repo's honesty rule (`packages/photonip/AGENTS.md` §0) is that a
 * number must never be reported as *measured* when it was modelled, and a
 * gate that did not run must never be reported as passed. A prose document
 * enforces that by convention. A module enforces it by **type**:
 *
 * - every budget and geometry claim carries an `EvidenceTier`, and the
 *   four tiers are the repository's own (`src/evidence/tiers.ts:161`),
 *   so a claim cannot silently change its own tier;
 * - the register map is a **table**, so "the spec says 16 words" and "the
 *   table has 16 entries" cannot drift apart;
 * - the arithmetic in §2, §3.2 and §5 is **computed here** from the
 *   primitive geometry, not restated as a literal, so a correction to the
 *   geometry propagates instead of leaving a stale number in prose.
 *
 * ## What this is not
 *
 * It is **not** an RTL implementation, a behavioural model, a golden-vector
 * generator, or a synthesis result. This module states the specification;
 * it does not produce the numbers the plan's later units measured. The tile
 * geometry is a **modelled** choice bounded by measured device counts; the
 * MACs/cycle figure is **derived**.
 *
 * The claims table below is the module's honesty surface, and it is
 * **kept current**: the plan's FPGA build, quantiser and ASIC units have
 * since measured artefacts that this table once had to call absent, and
 * those rows now name the artefact and the tool that produced them. What
 * is still absent is stated as absent — the ASIC area, power and fmax,
 * because the IHP lane stopped before GDS.
 *
 * The predecessor — `photonip.int8npu-class.lp`, a 64×64 INT8 systolic
 * array with an RV64IM hart and behavioural-only evidence — is superseded
 * in its **array and memory model** only. The hart, boot ROM and crossbar
 * remain reusable; the PRYZM LPU is a peripheral that attaches to them.
 */

import { ENVELOPE_TIERS, type EnvelopeTier } from "../evidence/tiers.js";

/**
 * The register map is split into its own file — it is the part a host
 * integrates against, and it stands on its own. It is re-exported here so
 * a consumer of the specification has one import.
 */
export {
  LPU_ERROR_CODES,
  LPU_REGISTER_COMPATIBILITY,
  LPU_REGISTER_WORDS,
  LPU_REGISTERS,
  LPU_SCAN_ADDRESS_REACH,
  LPU_SCAN_FRAME_ADDRESS_BITS,
} from "./pryzm-lpu-registers.js";
export type {
  LpuErrorCode,
  LpuRegister,
  LpuRegisterAccess,
  LpuRegisterCompatibility,
} from "./pryzm-lpu-registers.js";

/* ────────────────────────────── evidence ──────────────────────────────── */

/**
 * One claim's provenance: the artefact it came from, the tool that
 * produced it, and its tier.
 *
 * The tier vocabulary is the repository's own, imported rather than
 * re-declared, so a claim in this module and a claim in the viewer
 * envelope cannot use two different sets of words.
 */
export interface LpuClaim {
  /** What the claim is about. */
  readonly subject: string;
  /** The artefact the number was read from, or `null` when it does not exist. */
  readonly artefact: string | null;
  /** The tool that produced the artefact, or `null` when nothing produced it. */
  readonly tool: string | null;
  /** The evidence tier. */
  readonly tier: EnvelopeTier;
  /** A one-line statement of what the claim does and does not establish. */
  readonly note: string;
}

/**
 * The tier vocabulary, re-exported so a consumer of this module does not
 * have to import two files to check a claim.
 */
export const LPU_TIERS = ENVELOPE_TIERS;

/**
 * Assert that a claim's tier is one of the repository's four tiers.
 *
 * This is a runtime check rather than a type annotation alone because the
 * claim tables below are built from data, and a typo in a data file is a
 * data bug, not a compile-time one.
 */
export function isLpuTier(tier: string): tier is EnvelopeTier {
  return (ENVELOPE_TIERS as readonly string[]).includes(tier);
}

/* ─────────────────────────── arithmetic contract ───────────────────────── */

/**
 * The PRYZM LPU's arithmetic contract — **normative**.
 *
 * It is inherited verbatim from the predecessor
 * (`src/devices/npu.ts:53`, `:74-78`) so the two designs are comparable and
 * every golden vector the predecessor produced remains meaningful.
 */
export const LPU_ARITHMETIC = {
  /** Signed INT8 activations and weights, two's complement. */
  activationBits: 8,
  weightBits: 8,
  /** The product of two INT8 values is exact in INT16. */
  productBits: 16,
  /** The accumulator is INT32 and is **not** saturated. */
  accumulatorBits: 32,
  /** The output is INT8, after requantisation. */
  outputBits: 8,
  /** `REQUANT_SHIFT = 4` — the predecessor's constant (`npu.ts:53`). */
  requantShift: 4,
  /**
   * The order is ReLU **after** the shift, then saturation
   * (`npu.ts:74-78`). A negative accumulator therefore clamps to 0, not to
   * a small negative number. Changing this changes the arithmetic and
   * invalidates every golden vector.
   */
  requantOrder: "shift-then-relu-then-saturate",
} as const;

/**
 * The largest reduction depth `DIM_K` the block accepts.
 *
 * **Derived.** The accumulator is INT32 and is not saturated. The largest
 * magnitude of a single INT8×INT8 product is 128 × 128 = 16384 = 2^14, so
 * an accumulation of `K` terms has magnitude at most `K · 2^14`. INT32's
 * positive limit is 2^31 − 1, hence:
 *
 * > K ≤ (2^31 − 1) / 2^14 = **131 071**
 *
 * The bound is 131 071, **not** 131 072: at K = 131 072 the worst-case
 * magnitude is exactly 2^31, which overflows INT32 by one. The block
 * therefore **requires K ≤ 131 071** and rejects anything larger (§6.4,
 * `DIM_K`, error code 3).
 *
 * This is arithmetic on the operand widths in `LPU_ARITHMETIC`; **no
 * artefact produced it**. A real implementation must enforce it.
 */
export const LPU_MAX_DIM_K = Math.floor((2 ** 31 - 1) / 2 ** 14);

/**
 * The predecessor's requantisation, reproduced here so the contract is
 * testable without importing the predecessor's module.
 *
 * **Measured (inherited).** `src/devices/npu.ts:74-78`:
 *
 * ```js
 * export function requantise(acc: number): number {
 *   const shifted = acc >> REQUANT_SHIFT;
 *   return clampInt8(shifted < 0 ? 0 : shifted);
 * }
 * ```
 *
 * `>>` is an arithmetic right shift on a signed 32-bit value in JavaScript,
 * which is what "arithmetic right shift" means here.
 */
export function lpuRequantise(acc: number): number {
  const shifted = acc >> LPU_ARITHMETIC.requantShift;
  if (shifted > 127) {
    return 127;
  }
  return shifted < 0 ? 0 : shifted;
}

/**
 * The deterministic accumulation order — **normative**.
 *
 * `i` ascending (outermost), `j` ascending, `k` ascending (innermost).
 *
 * **Measured (inherited).** This is the order the predecessor's golden
 * model uses (`src/devices/npu.ts:249-257`), which is the code that
 * generated the predecessor's golden vectors and passed its bench.
 *
 * The order is a **testability** requirement, not a numerical one: INT32
 * addition is associative and exact, so a reassociated `k` sum gives the
 * same bits — provided the requantisation is still applied exactly once,
 * at the end.
 */
export const LPU_ACCUMULATE_ORDER = ["i", "j", "k"] as const;

/* ─────────────────────────── the device budget ────────────────────────── */

/**
 * The Xilinx 7-series block-RAM primitive geometry.
 *
 * **Measured.** Read from the `yosys` primitive library on the host
 * (`oss-cad-suite/share/yosys/xilinx/cells_sim.v`, read 2026-12-16):
 *
 * | primitive | address width | data width | depth × width |
 * |---|---|---|---|
 * | `RAMB18E1` | `ADDRARDADDR[13:0]` | `DIADI[15:0]` | 16384 × 16 = 18 Kbit |
 * | `RAMB36E1` | `ADDRARDADDR[15:0]` | `DIADI[31:0]` | 32768 × 32 = 36 Kbit |
 *
 * The units are **Kbit**, not KB. This distinction is the whole reason the
 * "1080 KB" figure was wrong.
 */
export const LPU_BRAM_PRIMITIVES = {
  RAMB18E1: { addressBits: 14, dataBits: 16, parityBits: 2 },
  RAMB36E1: { addressBits: 16, dataBits: 32, parityBits: 4 },
} as const;

/**
 * The **usable data bits** in one block-RAM primitive.
 *
 * **Measured.** Read from the `yosys` primitive library on the host
 * (`oss-cad-suite/share/yosys/xilinx/cells_sim.v`, read 2026-12-16) by
 * counting the initialisation parameters and cross-checking against the
 * port widths:
 *
 * | primitive | data INIT_ | parity INITP_ | data bits | parity bits | total |
 * |---|---|---|---|---|---|
 * | `RAMB18E1` | 64 × 256 b | 8 × 256 b | 16 384 | 2 048 | **18 432 = 18 Kbit** |
 * | `RAMB36E1` | 128 × 256 b | 16 × 256 b | 32 768 | 4 096 | **36 864 = 36 Kbit** |
 *
 * The depth cross-check: `RAMB18E1` is 1024 words × 16 data bits
 * (= 16 384) with 2 parity bits per word (= 2 048); `RAMB36E1` is 1024
 * words × 32 data bits (= 32 768) with 4 parity bits per word (= 4 096).
 * A 36 Kbit `RAMB36E1` is exactly **two** 18 Kbit `RAMB18E1` halves.
 *
 * ### A note on the derivation, because the obvious one is wrong
 *
 * `addressBits × dataBits` is **not** the capacity: `2^14 × 16 = 262 144`
 * bits, which is 256 Kbit, not 18 Kbit. Two reasons:
 *
 * 1. the address port addresses **1024 words**, not 16 384 — the upper
 *    address bits select the RAMB36's half, the byte lane and the parity
 *    mode, not distinct words;
 * 2. the capacity includes the **parity bits**, which are real silicon
 *    but are not usable data.
 *
 * The capacity that the tool reports and that a design can use is the
 * **data** portion: 1024 words × 16 bits = 16 384 bits for `RAMB18E1`
 * (18 Kbit when the parity is counted), and 1024 × 32 = 32 768 bits for
 * `RAMB36E1` (36 Kbit with parity).
 */
export function lpuBramUsableBits(
  primitive: keyof typeof LPU_BRAM_PRIMITIVES,
): number {
  const { addressBits, dataBits } = LPU_BRAM_PRIMITIVES[primitive];
  // The address port addresses 1024 words; the upper bits select the
  // block's half, the byte lane and the parity mode.
  const words = 1024;
  void addressBits;
  return words * dataBits;
}

/**
 * The primitive's **total** bits, parity included.
 *
 * **Measured** — the initialisation-parameter counts above.
 */
export function lpuBramTotalBits(
  primitive: keyof typeof LPU_BRAM_PRIMITIVES,
): number {
  const { dataBits, parityBits } = LPU_BRAM_PRIMITIVES[primitive];
  const words = 1024;
  return words * (dataBits + parityBits);
}

/**
 * The device budget for the FPGA target, as reported by the place-and-
 * route tool on the **same device the CORDIC build used**.
 *
 * **Measured.** `runs/lpu-fpga-probe/fpga-jtag/build/nextpnr.log:61-111`,
 * produced by `nextpnr-xilinx` 15176c33 on device `xc7z010clg400-1`, and
 * the machine-readable twin `build/report.json` → `utilization`.
 *
 * The `used` column is the **CORDIC** build's usage. It is not a PRYZM LPU
 * resource report — no PRYZM LPU has been synthesised.
 */
export const LPU_FPGA_DEVICE_BUDGET = {
  device: "xc7z010clg400-1",
  tool: "nextpnr-xilinx 15176c33",
  artefact: "runs/lpu-fpga-probe/fpga-jtag/build/nextpnr.log:61-111",
  resources: {
    SLICE_LUTX: { available: 17_600, usedByCordic: 2_067 },
    SLICE_FFX: { available: 35_200, usedByCordic: 577 },
    CARRY4: { available: 4_400, usedByCordic: 125 },
    DSP48E1: { available: 80, usedByCordic: 0 },
    RAMB18E1: { available: 120, usedByCordic: 0 },
    RAMB36E1: { available: 60, usedByCordic: 0 },
    BUFGCTRL: { available: 32, usedByCordic: 2 },
    BSCAN: { available: 4, usedByCordic: 1 },
    MMCME2_ADV: { available: 2, usedByCordic: 0 },
    PAD: { available: 100, usedByCordic: 4 },
  },
} as const;

/**
 * The device's **usable** block-RAM capacity, in bytes.
 *
 * **Derived**, from the measured primitive counts and the measured
 * primitive geometry: 60 × 36 Kbit = 2160 Kbit = 270 000 **bytes** =
 * 270 **KiB**.
 *
 * (The unit is stated explicitly because it is the exact place the
 * predecessor's figure went wrong: 2160 Kbit is 270 000 bytes, which is
 * 270 KiB, and *not* 270 kB. Every consumer below uses **bytes**.)
 *
 * The widely-quoted "1080 KB" is a **4× over-count**, under the reading
 * under which that ratio is exact (KB read as KiB). The decomposition is
 * mechanically reconstructible:
 *
 * > **1080 = 60 × 18** — the RAMB36 population's **count** times the
 * > RAMB18 primitive's **Kbit** figure, with "KB" substituted for "Kbit".
 *
 * Two independent factors produce the 4×:
 *
 * 1. **A unit error, 8× up.** "18 Kbit" written as "18 KB" is an
 *    eightfold inflation, because a byte is eight bits.
 * 2. **The wrong primitive's figure, 2× down.** `RAMB18E1` is 18 Kbit,
 *    **half** of the `RAMB36E1`'s 36 Kbit, and the device's capacity is
 *    the RAMB36's: 60 × 36 Kbit, not 60 × 18 Kbit.
 *
 * 8 ÷ 2 = 4, and 4 × 270 000 bytes = 1 105 920 bytes = exactly 1080 KiB.
 *
 * A **second, independent** error is visible in the sibling document's
 * table and is worth naming because it is the one the primitive models
 * prove outright: adding both primitive populations counts every bit
 * twice, because the device's 60 `RAMB36E1` **are** the device's 120
 * `RAMB18E1` — the same 60 physical blocks under two names. That
 * double count is exactly **2×**.
 *
 * Two honest caveats, stated rather than hidden:
 *
 * - The sibling document's **component lines** ("120 × 18 Kbit = 360 KB"
 *   and "60 × 36 Kbit = 720 KB") imply **different** per-block figures —
 *   3 KB and 12 KB — neither of which is a unit conversion of the truth
 *   (18 Kbit = 2.25 KB; 36 Kbit = 4.5 KB). So the *per-line* arithmetic
 *   cannot be reconstructed from any consistent rule. This specification
 *   claims the **total's** decomposition, which is exact, and does not
 *   claim the per-line provenance.
 * - The document is **not self-consistent about the unit**: its table
 *   totals 1080 KB while its prose says "1.08 MB" (decimal). Read as
 *   decimal KB the ratio is 3.90625, not 4. The KiB reading is the one
 *   under which the 4× relationship is exact, and this specification
 *   uses it — and says so.
 *
 * Corroborated by AMD DS190 v1.11.1 (Zynq-7000 overview): every Zynq-7000
 * device has 60 to 755 dual-port block RAMs, **each storing 36 Kb**.
 */
export const LPU_FPGA_BRAM_BYTES = 60 * (36 * 1024) / 8;

/**
 * The peak INT8 multiply-accumulates per cycle the FPGA target can
 * sustain.
 *
 * **Derived.** Each `DSP48E1` is a 25×18 multiplier. The realistic
 * packing is **two** 8×8 signed multipliers per DSP (the standard
 * packing, using the 25-bit and 18-bit inputs as two 8-bit halves with a
 * shared, split 48-bit accumulator), so:
 *
 * > 80 DSP48E1 × 2 = **160 INT8 MACs/cycle**
 *
 * The arithmetic alone would admit seven 8×8 multipliers per DSP
 * (450 partial-product bits / 64), but a DSP48E1 has **one** 48-bit
 * output: eight independent 8×8 results cannot leave a single primitive.
 *
 * The predecessor's sibling document claimed 640 on the reasoning that a
 * DSP48E1 holds "8×8 INT8 multipliers each". That is wrong by 4× in the
 * other direction and is **not** used here.
 *
 * **This figure owes a measurement.** A real DSP48E1 packing must be
 * synthesised and counted by the inference pass; the two candidate
 * packings (2 vs 7 vs 8 per DSP) must be resolved by synthesis, not by
 * arithmetic on port widths.
 */
export const LPU_FPGA_INT8_MACS_PER_CYCLE = 160;

/* ─────────────────────────── tile geometry ────────────────────────────── */

/**
 * One target's tile geometry.
 *
 * **Modelled.** These are the specifier's choices, bounded by the measured
 * device budget above. No synthesis or place-and-route has consumed them.
 */
export interface LpuTileGeometry {
  readonly target: "fpga" | "asic";
  readonly tileM: number;
  readonly tileN: number;
  readonly tileK: number;
  readonly rationale: string;
}

/**
 * The tile geometry, per target.
 *
 * **Modelled.** The FPGA tile is small because the binding constraint is
 * **DSP48E1 throughput**, not block RAM: a larger tile would not increase
 * throughput, it would only increase the SRAM footprint. The ASIC tile is
 * larger because the ASIC's binding constraint is stdcell area for the
 * multipliers, which is **absent** — no synthesis has run.
 */
export const LPU_TILE_GEOMETRY: readonly LpuTileGeometry[] = [
  {
    target: "fpga",
    tileM: 16,
    tileN: 16,
    tileK: 16,
    rationale:
      "Bounded by the 160 INT8 MACs/cycle the 80 measured DSP48E1 can sustain; a larger tile would raise the SRAM footprint without raising throughput.",
  },
  {
    target: "asic",
    tileM: 32,
    tileN: 32,
    tileK: 32,
    rationale:
      "Bounded by stdcell area for the multiplier datapath, which is absent — no ASIC synthesis has run to close this number.",
  },
] as const;

/**
 * The tile geometry for one target.
 *
 * Throws when the target is unknown, rather than returning a default that
 * would let a typo size a tile silently.
 */
export function lpuTileGeometry(target: "fpga" | "asic"): LpuTileGeometry {
  const found = LPU_TILE_GEOMETRY.find((geometry) => geometry.target === target);
  if (!found) {
    throw new Error(`Unknown PRYZM LPU target: ${target}`);
  }
  return found;
}

/**
 * The MACs resident in one tile.
 *
 * **Derived** from the modelled geometry.
 */
export function lpuTileMacs(geometry: LpuTileGeometry): number {
  return geometry.tileM * geometry.tileN;
}

/* ─────────────────────────── SRAM partitioning ────────────────────────── */

/**
 * The IHP SG13G2 SRAM macro the ASIC target uses.
 *
 * **Measured** from the repository's own macro wrapper,
 * `src/devices/hardening-memory.ts:50` (the instance name
 * `RM_IHPSG13_1P_8192x32_c4`) and `:19` / `:310`
 * (`const sizeKiB = banks * 32`).
 */
export const LPU_ASIC_SRAM_MACRO = {
  name: "RM_IHPSG13_1P_8192x32_c4",
  depthBits: 8192,
  widthBits: 32,
  /** 8192 × 32 bit = 32 KiB per instance. **Measured** (macro identity). */
  sizeKiB: 32,
  /**
   * The macro is **single-port** (one `A_CLK`, one `A_ADDR`).
   *
   * **Measured** — the wrapper's own port list at
   * `hardening-memory.ts:50` has a single address and a single data
   * port per instance. The FPGA's BRAM is genuinely dual-port, so the
   * ASIC's weight and activation stores each need **two macros per
   * 32-bit word** or a banking scheme. This is an implementation
   * constraint the ASIC unit must close.
   */
  ports: 1,
} as const;

/**
 * One consumer of the block's SRAM, with its byte cost.
 */
export interface LpuSramConsumer {
  readonly name: string;
  readonly bytes: number;
  readonly formula: string;
}

/**
 * The block's SRAM needs on the FPGA target, against the 270 KiB budget.
 *
 * **Derived** — the modelled geometry × the measured byte width.
 */
export const LPU_FPGA_SRAM_PARTITION: readonly LpuSramConsumer[] = [
  {
    name: "Weight store",
    bytes: 16 * 16,
    formula: "TILE_K × TILE_N × 1 B = 16 × 16",
  },
  {
    name: "Activation store",
    bytes: 16 * 16,
    formula: "TILE_M × TILE_K × 1 B = 16 × 16",
  },
  {
    name: "Activation FIFO",
    bytes: 4 * 16,
    formula: "4 entries × TILE_K B = 4 × 16",
  },
  {
    name: "Accumulator spill (double-buffered, INT32)",
    bytes: 16 * 16 * 4 * 2,
    formula: "TILE_M × TILE_N × 4 B × 2 = 16 × 16 × 4 × 2",
  },
  {
    name: "Register file + control",
    bytes: 512,
    formula: "16 words × 4 B, rounded to 512 B",
  },
] as const;

/**
 * The block's total SRAM need on the FPGA target, in bytes.
 *
 * **Derived** — the sum of `LPU_FPGA_SRAM_PARTITION`.
 */
export const LPU_FPGA_SRAM_BYTES = LPU_FPGA_SRAM_PARTITION.reduce(
  (total, consumer) => total + consumer.bytes,
  0,
);

/* ─────────────────────────── the delta table ──────────────────────────── */

/**
 * One row of the delta table against the predecessor.
 */
export interface LpuDeltaRow {
  readonly dimension: string;
  readonly predecessor: string;
  readonly lpu: string;
  readonly delta: string;
}

/**
 * The PRYZM LPU's delta against `photonip.int8npu-class.lp`.
 *
 * The predecessor is `runs/int8npu-class` — a 64×64 INT8 weight-stationary
 * systolic array with an RV64IM hart, **behavioural only**, whose
 * hardening flow was generated but never executed. Its own README states
 * its verdict: **blueprint-complete**.
 */
export const LPU_DELTA_VS_PREDECESSOR: readonly LpuDeltaRow[] = [
  {
    dimension: "array geometry",
    predecessor: "64×64 = 4096 INT8 MACs, weight-stationary systolic",
    lpu: "16×16 tile (FPGA) / 32×32 tile (ASIC)",
    delta: "smaller tile, tiled — the predecessor had one giant array; the PRYZM LPU has a tile reused across a larger problem",
  },
  {
    dimension: "MACs per cycle",
    predecessor: "4096 (a model's number, with no hardware behind it)",
    lpu: "160 on FPGA (derived); absent on ASIC",
    delta: "the predecessor's is a model's; the PRYZM LPU's is bounded by a measured DSP count",
  },
  {
    dimension: "memory model",
    predecessor: "128 KiB system SRAM + 256 KiB NPU tile buffer, via a DMA",
    lpu: "on-chip weight SRAM + activation SRAM, both inside the block",
    delta: "the PRYZM LPU is genuinely SRAM-resident; the predecessor streamed from system SRAM over a DMA",
  },
  {
    dimension: "weight residency",
    predecessor: "weights fetched per group from system memory",
    lpu: "weights resident in the tile for the tile's whole life",
    delta: "the Groq discipline the plan names; the predecessor does not have it",
  },
  {
    dimension: "accumulate order",
    predecessor: "ascending k, distributed down a systolic column",
    lpu: "ascending k",
    delta: "compatible — inherited deliberately",
  },
  {
    dimension: "requantisation",
    predecessor: "acc >> 4, ReLU, saturate",
    lpu: "identical",
    delta: "identical — inherited",
  },
  {
    dimension: "control plane",
    predecessor: "RV64IM + Zicsr hart, 600 MHz, boot ROM, DDR path",
    lpu: "none — a peripheral block with a 16-word register file",
    delta: "the predecessor is a SoC; the PRYZM LPU is a block. The hart is a separate concern.",
  },
  {
    dimension: "host interface",
    predecessor: "AXI4-Lite + AXI master, 64-bit",
    lpu: "AXI-Lite, 32-bit, 16 words, plus a BSCANE2 scan path",
    delta: "the PRYZM LPU keeps the bare-board path the predecessor lacked",
  },
  {
    dimension: "scan path",
    predecessor: "absent — no JTAG path at all",
    lpu: "BSCANE2, 40-bit frame, measured layout",
    delta: "new — the difference between a model and a thing you can reach on a board",
  },
  {
    dimension: "FPGA evidence",
    predecessor: "absent — never synthesised, never placed, never on a board",
    lpu: "the budget is measured on a real device and the path is proven on real silicon",
    delta: "the predecessor has zero silicon evidence",
  },
  {
    dimension: "ASIC evidence",
    predecessor: "absent — the hardening flow is generated but never executed",
    lpu: "still absent — but the lane is probed and working",
    delta: "the predecessor's ASIC lane was never opened",
  },
  {
    dimension: "register map",
    predecessor: "NPU_REG — 14 registers, 0x00..0x34",
    lpu: "16 registers, 0x00..0x3C, with streaming ports and an error code",
    delta: "the predecessor's map has no streaming data port; the PRYZM LPU's does",
  },
  {
    dimension: "error reporting",
    predecessor: "a lastError string in the behavioural model",
    lpu: "ERR_CODE with 6 defined codes",
    delta: "the predecessor's errors are prose; the PRYZM LPU's are codes a host can branch on",
  },
  {
    dimension: "verdict",
    predecessor: "blueprint-complete",
    lpu: "blueprint-complete — a specification, no RTL",
    delta: "neither is signoff-ready",
  },
] as const;

/**
 * What the PRYZM LPU does **not** supersede.
 *
 * The predecessor's RV64IM control hart, boot ROM and AXI crossbar are a
 * complete, reusable piece of work. The PRYZM LPU **attaches to** them; it
 * is a peripheral, not a replacement SoC.
 */
export const LPU_NOT_SUPERSEDING = [
  "the predecessor's RV64IM control hart",
  "the predecessor's boot ROM",
  "the predecessor's AXI crossbar",
] as const;

/* ─────────────────────────────── the claims ───────────────────────────── */

/**
 * Every claim this specification makes, with its artefact, its tool and
 * its tier.
 *
 * This is the module's honesty surface: a claim that has no artefact and
 * no tool is **absent**, and says so.
 */
export const LPU_CLAIMS: readonly LpuClaim[] = [
  {
    subject: "device LUT/FF/CARRY4/DSP/BRAM/BSCAN counts",
    artefact: LPU_FPGA_DEVICE_BUDGET.artefact,
    tool: LPU_FPGA_DEVICE_BUDGET.tool,
    tier: "measured",
    note: "The device's capacity, read from the CORDIC build's place-and-route report. The CORDIC build used 0 BRAM, so this is a capacity, not a usage.",
  },
  {
    subject: "the same counts, machine-readable, with fmax",
    artefact: "runs/lpu-fpga-probe/fpga-jtag/build/report.json",
    tool: LPU_FPGA_DEVICE_BUDGET.tool,
    tier: "measured",
    note: "109.33 MHz on u_core.clk, 598.80 MHz on u_scan.bscan_drck — the CORDIC's, not the PRYZM LPU's.",
  },
  {
    subject: "RAMB18E1 = 18 Kbit, RAMB36E1 = 36 Kbit",
    artefact: "oss-cad-suite/share/yosys/xilinx/cells_sim.v on the host",
    tool: "yosys 0.71+220 cell library",
    tier: "measured",
    note: "Read from the primitive models on 2026-12-16: ADDRARDADDR[13:0] x DIADI[15:0] and ADDRARDADDR[15:0] x DIADI[31:0].",
  },
  {
    subject: "the device's usable block RAM = 270 KiB",
    artefact: LPU_FPGA_DEVICE_BUDGET.artefact,
    tool: "arithmetic on the measured primitive counts and geometry",
    tier: "derived",
    note: "60 blocks x 36 Kbit = 2160 Kbit = 270 KiB (270 000 bytes). Corroborated by AMD DS190 v1.11.1. The '1080 KB' figure is a 4x over-count and is not used.",
  },
  {
    subject: "160 INT8 MACs per cycle",
    artefact: LPU_FPGA_DEVICE_BUDGET.artefact,
    tool: "arithmetic on the measured 80 DSP48E1 count and the 25x18 primitive width",
    tier: "derived",
    note: "Two 8x8 multipliers per DSP48E1. The packing must be measured by a synthesis count before this is a performance claim.",
  },
  {
    subject: "tile geometry, 16x16 FPGA / 32x32 ASIC",
    artefact: "packages/photonip/src/devices/pryzm-lpu-spec.ts — LPU_TILE_GEOMETRY",
    tool: null,
    tier: "modelled",
    note: "The specifier's choice, bounded by the measured device counts. No synthesis has consumed it.",
  },
  {
    subject: "the block's SRAM need on FPGA",
    artefact: LPU_FPGA_DEVICE_BUDGET.artefact,
    tool: "arithmetic on the modelled geometry and the measured byte width",
    tier: "derived",
    note: "About 3.1 KiB against a 270 KiB budget — the block RAM is not the binding constraint.",
  },
  {
    subject: "the IHP SRAM macro's identity and 32 KiB capacity",
    artefact: "packages/photonip/src/devices/hardening-memory.ts:19,50,310",
    tool: "the repository's own macro wrapper",
    tier: "measured",
    note: "RM_IHPSG13_1P_8192x32_c4, single-port. The ASIC's dual-port stores need two macros per word or a banking scheme.",
  },
  {
    subject: "the arithmetic contract (INT8 x INT8 -> INT32, requantise)",
    artefact: "packages/photonip/src/devices/npu.ts:53,74-78",
    tool: "the predecessor's behavioural model",
    tier: "measured",
    note: "Inherited verbatim: REQUANT_SHIFT = 4, ReLU after the shift, then saturate.",
  },
  {
    subject: "the accumulate order (ascending k)",
    artefact: "packages/photonip/src/devices/npu.ts:249-257",
    tool: "the predecessor's behavioural model",
    tier: "measured",
    note: "Inherited. The order is a testability requirement, not a numerical one: INT32 addition is associative and exact.",
  },
  {
    subject: "the scan frame layout",
    artefact: "runs/lpu-fpga-probe/fpga-jtag/tb/tb_scan_map.v",
    tool: "iverilog simulation",
    tier: "measured",
    note: "Frame bit b lands in scan_sr[39-b]. The layout is unchanged by the PRYZM LPU.",
  },
  {
    subject: "the FPGA path proven on real silicon",
    artefact: "packages/photonip/docs/LPU-FPGA-PATH-2026-12-16.md section 4",
    tool: "a real AX7010 over JTAG",
    tier: "measured",
    note: "The CORDIC's path, not the PRYZM LPU's. It establishes that the transport works.",
  },
  {
    subject: "the PRYZM LPU's own FPGA LUT/FF/DSP/BRAM usage and fmax",
    artefact: "packages/photonip/runs/pryzm-lpu/fpga/pryzm_lpu_report.json",
    tool: "nextpnr-xilinx 15176c33",
    tier: "measured",
    note: "The LPU's own build, not the CORDIC's: SLICE_LUTX 7544/17600, SLICE_FFX 5725/35200, DSP48E1 64/80, RAMB36E1 8/60, RAMB18E1 0/120, fmax u_lpu.clk 108.57 MHz at a 50 MHz constraint. The bitstream loaded and the IDCODE read back. The ASIC area, power and fmax are still absent — see the next claim.",
  },
  {
    subject: "the PRYZM LPU's ASIC area, fmax and power",
    artefact: null,
    tool: null,
    tier: "absent",
    note: "The IHP lane reached setup slack (+14.50 ns at a MODELLED 20 ns period) and power (1.37 mW), but stopped at step 79 (RSZ-0060) with 1342 deferred PSM violations. There is no GDS, so no area, no DRC and no LVS. The sky130A lane has no completed run.",
  },
  {
    subject: "the golden-vector file",
    artefact: "packages/photonip/blocks/pryzm-lpu/golden/",
    tool: "packages/photonip/scripts/generate-pryzm-lpu-golden.ts",
    tier: "measured",
    note: "Eight cases (weights, activations, expected outputs) are committed, and the RTL simulation is bit-exact against them. They were generated from this repository's own arithmetic, so they are a self-consistency oracle, not an independent one; the quantiser's own 400-tile set is the second corpus.",
  },
  {
    subject: "any signoff gate",
    artefact: "packages/photonip/runs/pryzm-lpu/decks.json",
    tool: "photonip.decks/v1",
    tier: "measured",
    note: "Every one of the five decks (drc, lvs, antenna, erc, density) is `not_run` with `evidence: null` and `gate: \"inconclusive\"`, because there is no LPU GDS to check. A deck that reads not_run is not a pass: 0 of 10 release gates are closed.",
  },
] as const;

/**
 * Whether a claim is **well formed** for its tier.
 *
 * The rule the repository's honesty discipline implies, made mechanical:
 *
 * | tier | artefact | tool |
 * |---|---|---|
 * | `measured` | required — a tool artefact produced it | required |
 * | `derived` | required — arithmetic on a cited value | required — the tool that produced the cited value |
 * | `modelled` | required — the model that produced it | optional — a modelled value has no producing tool |
 * | `absent` | must be **null** | must be **null** |
 *
 * A claim that breaks its tier's shape is a defect in the claim, not a
 * shorthand: it is either overstating what was measured, or understating
 * what a tool produced.
 */
export function lpuClaimIsWellFormed(claim: LpuClaim): boolean {
  if (!isLpuTier(claim.tier)) {
    return false;
  }
  switch (claim.tier) {
    case "measured":
    case "derived":
      return claim.artefact !== null && claim.tool !== null;
    case "modelled":
      return claim.artefact !== null;
    case "absent":
      return claim.artefact === null && claim.tool === null;
    default:
      return false;
  }
}

/**
 * The claims that are **absent** — the things that do not exist yet.
 *
 * Exposed as its own list so a reader (or a test) can ask the question
 * "what is missing?" without filtering the whole table.
 */
export const LPU_ABSENT_CLAIMS = LPU_CLAIMS.filter((claim) => claim.tier === "absent");

/**
 * The open items this specification does **not** close, and who closes them.
 */
export interface LpuOpenItem {
  readonly id: string;
  readonly item: string;
  readonly closedBy: string;
  readonly why: string;
}

/**
 * The six open items.
 *
 * **Modelled** — these are the specification's own gaps, stated so that
 * nobody mistakes a specified block for a finished one.
 */
export const LPU_OPEN_ITEMS: readonly LpuOpenItem[] = [
  {
    id: "8.3.1",
    item: "the DSP48E1 INT8 packing (2 vs 7 vs 8 per DSP)",
    closedBy: "designer, by synthesis and a count from the inference pass",
    why: "sets the FPGA's real MAC/cycle",
  },
  {
    id: "8.3.2",
    item: "the FPGA LPU resource usage and fmax",
    closedBy: "designer + toolchain, by a nextpnr run",
    why: "nothing may be claimed about the FPGA until this exists",
  },
  {
    id: "8.3.3",
    item: "the ASIC area, fmax and power",
    closedBy: "designer + toolchain, by an OpenLane 2 run",
    why: "the ASIC tile geometry is unbounded without it",
  },
  {
    id: "8.3.4",
    item: "the golden-vector file",
    closedBy: "designer",
    why: "the same file must validate both targets",
  },
  {
    id: "8.3.5",
    item: "the activation SRAM's dual-port requirement on a single-port ASIC macro",
    closedBy: "designer",
    why: "the ASIC's stores need two macros per word or a banking scheme",
  },
  {
    id: "8.3.6",
    item: "the register file's ID constant change breaking an existing host",
    closedBy: "designer + host owner",
    why: "the CORDIC's ID is 0x4352_4443 and the PRYZM LPU's is 0x505A_4C50",
  },
] as const;
