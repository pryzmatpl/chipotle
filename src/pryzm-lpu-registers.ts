/**
 * The PRYZM LPU — the **register map**.
 *
 * ## What this is
 *
 * The PRYZM LPU is a weight-stationary, output-stationary INT8 tiled MAC
 * accelerator: weights for one output tile are resident in SRAM,
 * activations stream through the array, and every tile's output is
 * accumulated in a fixed, specified order so the same inputs produce
 * bit-identical outputs on every run, on every tool, on every target.
 *
 * This file holds the register map that a host drives it through — the
 * AXI-Lite window and the BSCANE2 scan path — and it is split out of
 * `pryzm-lpu-spec.ts` because the map is the part a host integrates
 * against, and it deserves to be readable on its own.
 *
 * ## Why it is a table and not prose
 *
 * The map has exactly **16 words**, and that is not a style choice: the
 * BSCANE2 scan frame's address field is **4 bits** (measured, by
 * `tb/tb_scan_map.v`), so a host can name 16 registers and no more. A
 * seventeenth register would be unreachable.
 *
 * Keeping the CORDIC's shape is what makes the map usable at all. The
 * CORDIC's register file is a 4-bit word index over a 32-bit datapath
 * (`cordic_top_x.v:61` — `input wire [3:0] axi_wr_addr`; `:104-116` — a
 * 9-entry read mux), so the PRYZM LPU keeps it exactly:
 *
 * - the **scan frame layout is unchanged** and the host's frame encoder
 *   needs no change;
 * - the host's byte-offset → word-index conversion,
 *   `idx = (reg / 4) & 0xF` (`cordic_jtag.cpp:264`), is unchanged.
 *
 * The **contents** are new: the CORDIC's `OP`/`A`/`B` operand registers
 * have no counterpart here, because the PRYZM LPU has streaming data ports
 * rather than a single-shot operand pair. A host written for the CORDIC
 * will not drive the PRYZM LPU, and vice versa; the shared part is the
 * frame format and the `ID`/`VERSION`/`CTRL`/`STATUS` skeleton.
 *
 * ## What this is not
 *
 * It is not RTL, not a behavioural model, and not a golden-vector
 * generator. Nothing here has been synthesised, placed, routed or run on
 * silicon.
 */


/**
 * The register's access class.
 *
 * `WO` is a **write-only data port**: a write pushes one byte into the
 * block's stream; the register itself holds no value a host can read back.
 */
export type LpuRegisterAccess = "RO" | "RW" | "WO";

/**
 * One register in the PRYZM LPU's register file.
 */
export interface LpuRegister {
  /** The fabric's word index — 0..15, because the scan frame's address field is 4 bits. */
  readonly word: number;
  /** The host's byte offset — `word × 4`. */
  readonly offset: number;
  readonly name: string;
  readonly access: LpuRegisterAccess;
  readonly description: string;
  /** The register's reset value, as a 32-bit word. */
  readonly resetValue: number;
}

/**
 * The PRYZM LPU's register map — **16 words**, `0x00`..`0x3C`.
 *
 * **Measured (inherited) as to shape.** The CORDIC's register file is a
 * 4-bit word index over a 32-bit datapath (`cordic_top_x.v:61` —
 * `input wire [3:0] axi_wr_addr`; `:104-116` — a 9-entry read mux). The
 * PRYZM LPU keeps that shape exactly, so:
 *
 * - the **scan frame layout is unchanged** (§6.3 of the prose spec) and the
 *   host's frame encoder needs no change;
 * - the host's byte-offset → word-index conversion,
 *   `idx = (reg / 4) & 0xF` (`cordic_jtag.cpp:264`), is unchanged.
 *
 * The **contents** are new: the CORDIC's `OP`/`A`/`B` operand registers
 * have no counterpart here, because the PRYZM LPU has streaming data ports
 * rather than a single-shot operand pair.
 */
export const LPU_REGISTERS: readonly LpuRegister[] = [
  {
    word: 0,
    offset: 0x00,
    name: "ID",
    access: "RO",
    description:
      '0x505A_4C50 — "PZLP" (PRYZM LPU). Proves the core is alive and which build is loaded. Deliberately different from the CORDIC\'s 0x4352_4443 "CRDC", so a host can tell the two cores apart.',
    resetValue: 0x505a_4c50,
  },
  {
    word: 1,
    offset: 0x04,
    name: "VERSION",
    access: "RO",
    description: "0x0001_0000 — major.minor. The same shape as the CORDIC's.",
    resetValue: 0x0001_0000,
  },
  {
    word: 2,
    offset: 0x08,
    name: "CTRL",
    access: "RW",
    description:
      "bit 0 START (self-clearing), bit 1 RESET_LPU, bit 2 IRQ_EN, bit 3 SOFT_ABORT. The low two bits keep the CORDIC's meanings, so an existing host's start sequence works unchanged.",
    resetValue: 0,
  },
  {
    word: 3,
    offset: 0x0c,
    name: "STATUS",
    access: "RO",
    description:
      "bit 0 DONE, bit 1 BUSY, bit 2 ERROR, bit 3 WEIGHT_UNDERFLOW, bit 4 ACT_UNDERFLOW, bits 31:16 completion counter. The low two bits keep the CORDIC's meanings.",
    resetValue: 0,
  },
  {
    word: 4,
    offset: 0x10,
    name: "WEIGHT_DATA",
    access: "WO",
    description:
      "Write-only weight-stream data port. Every write pushes one INT8 weight byte into the weight SRAM at the current weight pointer.",
    resetValue: 0,
  },
  {
    word: 5,
    offset: 0x14,
    name: "ACT_DATA",
    access: "WO",
    description:
      "Write-only activation-stream data port. Every write pushes one INT8 activation byte into the activation SRAM at the current activation pointer.",
    resetValue: 0,
  },
  {
    word: 6,
    offset: 0x18,
    name: "RESULT",
    access: "RO",
    description: "Read one INT8 output element. Reads advance the result pointer.",
    resetValue: 0,
  },
  {
    word: 7,
    offset: 0x1c,
    name: "DIM_M",
    access: "RW",
    description: "Output rows per command. Range 1..TILE_M.",
    resetValue: 0,
  },
  {
    word: 8,
    offset: 0x20,
    name: "DIM_N",
    access: "RW",
    description: "Output cols per command. Range 1..TILE_N.",
    resetValue: 0,
  },
  {
    word: 9,
    offset: 0x24,
    name: "DIM_K",
    access: "RW",
    description: "Reduction depth. Range 1..131071; a larger value is rejected with ERR_CODE 3.",
    resetValue: 0,
  },
  {
    word: 10,
    offset: 0x28,
    name: "TILE_ADDR",
    access: "RW",
    description: "Base address of the weight tile in system memory.",
    resetValue: 0,
  },
  {
    word: 11,
    offset: 0x2c,
    name: "ACT_ADDR",
    access: "RW",
    description: "Base address of the activation block in system memory.",
    resetValue: 0,
  },
  {
    word: 12,
    offset: 0x30,
    name: "OUT_ADDR",
    access: "RW",
    description: "Base address of the output block in system memory.",
    resetValue: 0,
  },
  {
    word: 13,
    offset: 0x34,
    name: "CYCLE_CNT",
    access: "RO",
    description: "Cycles the last command took.",
    resetValue: 0,
  },
  {
    word: 14,
    offset: 0x38,
    name: "MAC_CNT",
    access: "RO",
    description: "MACs the last command executed.",
    resetValue: 0,
  },
  {
    word: 15,
    offset: 0x3c,
    name: "ERR_CODE",
    access: "RO",
    description: "0 = none. Non-zero = the command was rejected; see LPU_ERROR_CODES.",
    resetValue: 0,
  },
] as const;

/**
 * The register map's word count.
 *
 * Exactly 16, which is what the CORDIC's 4-bit word index
 * (`cordic_top_x.v:61`) can address.
 */
export const LPU_REGISTER_WORDS = 16;

/**
 * The scan frame's address field width, in bits.
 *
 * **Measured (inherited).** The frame is 40 bits: bit 0 is the write flag,
 * bits 1..4 the register address (word index), bits 5..36 the data, and
 * bits 37..39 reserved. The mapping *frame bit b → `scan_sr[39-b]`* was
 * **measured, not derived**, by `tb/tb_scan_map.v`.
 *
 * Four bits is 16 registers — which is why the register file is 16 words
 * and why the frame reaches no further.
 */
export const LPU_SCAN_FRAME_ADDRESS_BITS = 4;

/**
 * How many registers the scan path can reach.
 *
 * **Derived** from the measured 4-bit address field.
 *
 * This is the constraint that decides the register map's size, and it is a
 * **real** constraint rather than a missing detail: a 16-bit weight
 * pointer cannot be written directly by the host, because the frame names
 * a word index in 4 bits and no more. The weight pointer must therefore
 * advance automatically, or live behind an indirect descriptor path.
 */
export const LPU_SCAN_ADDRESS_REACH = 1 << LPU_SCAN_FRAME_ADDRESS_BITS;

/**
 * One error code, with who closes it.
 */
export interface LpuErrorCode {
  readonly code: number;
  readonly meaning: string;
  readonly closedBy: string;
}

/**
 * The PRYZM LPU's error codes.
 *
 * **Modelled.** These are the codes the implementation must distinguish;
 * the predecessor's errors were prose (`lastError` in the behavioural
 * model), and a host could not branch on them.
 */
export const LPU_ERROR_CODES: readonly LpuErrorCode[] = [
  { code: 1, meaning: "a dimension is zero", closedBy: "host" },
  { code: 2, meaning: "DIM_M/DIM_N exceeds the tile geometry", closedBy: "host" },
  { code: 3, meaning: "DIM_K exceeds 131071", closedBy: "host" },
  { code: 4, meaning: "the weight stream underran", closedBy: "host" },
  { code: 5, meaning: "the activation stream underran", closedBy: "host" },
  { code: 6, meaning: "the result stream overflowed", closedBy: "host" },
] as const;

/**
 * The register map's compatibility with the predecessor's CORDIC core.
 */
export interface LpuRegisterCompatibility {
  readonly offset: number;
  readonly name: string;
  readonly predecessor: string;
  readonly lpu: string;
  readonly compatible: boolean;
  readonly note: string;
}

/**
 * The register-map compatibility table.
 *
 * **Measured (inherited)** as to the predecessor's values — the CORDIC's
 * `CORE_ID` is `32'h4352_4443` at `cordic_top_x.v:54` / `:105`, and its
 * `CTRL`/`STATUS` bit assignments are at `:290-292`.
 */
export const LPU_REGISTER_COMPATIBILITY: readonly LpuRegisterCompatibility[] = [
  {
    offset: 0x00,
    name: "ID",
    predecessor: '0x4352_4443 "CRDC"',
    lpu: '0x505A_4C50 "PZLP"',
    compatible: false,
    note: "intentionally different — the host must be able to tell the two cores apart",
  },
  {
    offset: 0x04,
    name: "VERSION",
    predecessor: "0x0001_0000",
    lpu: "0x0001_0000",
    compatible: true,
    note: "identical",
  },
  {
    offset: 0x08,
    name: "CTRL",
    predecessor: "START@0, RESET_ENGINE@1",
    lpu: "START@0, RESET_LPU@1, +2 bits",
    compatible: true,
    note: "low two bits identical",
  },
  {
    offset: 0x0c,
    name: "STATUS",
    predecessor: "VALID@0, BUSY@1, counter@31:16",
    lpu: "DONE@0, BUSY@1, +3 bits, counter@31:16",
    compatible: true,
    note: "low two bits identical",
  },
  {
    offset: 0x10,
    name: "WEIGHT_DATA",
    predecessor: "OP",
    lpu: "WEIGHT_DATA",
    compatible: false,
    note: "different — the CORDIC has no streaming ports",
  },
  {
    offset: 0x14,
    name: "ACT_DATA",
    predecessor: "A",
    lpu: "ACT_DATA",
    compatible: false,
    note: "different — the CORDIC has no streaming ports",
  },
  {
    offset: 0x18,
    name: "RESULT",
    predecessor: "B",
    lpu: "RESULT",
    compatible: false,
    note: "different — the CORDIC has no streaming ports",
  },
] as const;

