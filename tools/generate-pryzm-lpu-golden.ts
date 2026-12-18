/**
 * PRYZM LPU — the MAC golden-vector generator.
 *
 * NOTE ON THE SHEBANG: this file has none, deliberately.  It is imported by
 * `tests/pryzm-lpu-golden.test.ts`, and vite's import-analysis (vite 5.4.21,
 * the version this package's suite resolves) fails to parse a module whose
 * first line is a shebang — it reports "Failed to parse source for import
 * analysis because the content contains invalid JS syntax".  The two other
 * scripts in this directory that carry a shebang
 * (`emit-density-rules.ts`, `vector-cavity-check.ts`) are never imported by a
 * test, so they never hit it.  Run this script as:
 *
 *   node --import tsx packages/photonip/scripts/generate-pryzm-lpu-golden.ts \
 *     --out packages/photonip/blocks/pryzm-lpu/golden
 *
 * ## What this is
 *
 * The MAC block's bit-exactness oracle.  The IR (§4.4) fixes the *format* of
 * the golden — three flat, headerless, one-value-per-line text files per
 * case — and the *arithmetic* (§4.4's last paragraph):
 *
 * ```
 * acc(m,n) = Σ(k = 0 .. TILE_K-1) sign8(act[m][k]) · sign8(wgt[k][n])
 * ```
 *
 * taken in ascending `k`, with **no requantisation** (IR §3.3 — the shift
 * belongs to the quantiser layer above the MAC).
 *
 * The IR's §4.4 names the producer of these files as the quantiser unit
 * (`ac7960ef`).  That unit has not delivered them, and the MAC block's
 * acceptance criterion ("bit-exact against the golden weight/activation
 * vectors for the **full vector set**") cannot be checked without them.  So
 * this generator produces them **here**, from the same arithmetic the repo's
 * own golden model uses (`src/devices/npu.ts:250-255`, `src/devices/bench.ts:67-77`)
 * — with the requantisation step removed, because that is the MAC's contract.
 *
 * ## Why the arithmetic is trustworthy, not merely asserted
 *
 * The repo's rule is that a claim cites its artefact and its tool.  Two
 * independent properties make this generator's output a valid oracle:
 *
 * 1. **The float64 path is exact.**  Every partial sum is an integer whose
 *    magnitude is at most `K · 128 · 128`; float64 represents every integer
 *    below 2^53 exactly, so no rounding occurs at any step.  The IR measured
 *    this over 100 000 random 16-deep tiles (max `|acc|` 96 939, and the
 *    worst case for the legal `K=128` is 2 097 152 — 4 295x below 2^53).
 *    So the golden may be produced by the integer path (this generator) or
 *    the float path, and the bytes are identical.
 *
 * 2. **The generator is checked against the repo's own model.**  The test
 *    `packages/photonip/tests/pryzm-lpu-golden.test.ts` recomputes the same
 *    tiles through `src/devices/npu.ts`'s sign convention and asserts the
 *    files agree value for value.
 *
 * ## The mandatory cases (IR §4.5)
 *
 * The IR requires the golden to include, at minimum:
 *
 *   - the **all-zero** case;
 *   - the **all-`0x80`** case — every operand is -128, so every product is
 *     +16384.  This is the case that catches a signedness bug: an unsigned
 *     accumulation of `0x8080` gives +32896 instead of +16384;
 *   - a **mixed-extremes** case — one operand +127 and the other -128;
 *   - at least one case that exercises **every** `(m,n)` pair with a non-zero
 *     result.
 *
 * Plus randomised cases, so the set is not only the four corner cases.
 *
 * ## Usage
 *
 *   node --import tsx packages/photonip/scripts/generate-pryzm-lpu-golden.ts \
 *     --out packages/photonip/blocks/pryzm-lpu/golden
 *
 * The committed copy lives at `packages/photonip/blocks/pryzm-lpu/golden/`.
 * The IR §4.4 proposes `packages/photonip/runs/pryzm-lpu/quant/mac-golden/`
 * for the same files, but `packages/photonip/runs/**` is gitignored
 * (`.gitignore:502`), so the committed set is the one under the block
 * directory and the run directory is the generated copy of it.
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

/** The reference geometry — the IR §3.2/§4.1 defaults. */
export const GOLDEN_TILES_M = 8;
export const GOLDEN_TILES_N = 8;
export const GOLDEN_TILE_K = 8;
export const GOLDEN_PAR_K = 1;

/** Two's-complement interpretation of a byte, exactly as `npu.ts` does it. */
function sign8(byte: number): number {
  return byte < 128 ? byte : byte - 256;
}

/**
 * The MAC's dot product for one tile, in ascending `k`, with no requantisation.
 *
 * `act` is row-major over `(m, k)`; `wgt` is row-major over `(n, k)` — the
 * MAC's port layout (`pryzm_lpu_mac.sv`: `act[(m*TILE_K+k)*8 +: 8]`,
 * `wgt[(n*TILE_K+k)*8 +: 8]`).  The IR §4.4 writes the weight term as
 * `wgt[k][n]`, which is the same bytes read with `k` outermost; this
 * generator uses the **MAC's own** layout so the two cannot be confused.
 *
 * The accumulation is in integer arithmetic, ascending `k`, one addend per
 * `+` — the order the RTL pins (IR §3.4).
 */
export function macTile(
  act: number[],
  wgt: number[],
  tilesM: number = GOLDEN_TILES_M,
  tilesN: number = GOLDEN_TILES_N,
  tileK: number = GOLDEN_TILE_K,
): number[] {
  const out = new Array<number>(tilesM * tilesN).fill(0);
  for (let m = 0; m < tilesM; m++) {
    for (let n = 0; n < tilesN; n++) {
      let acc = 0;
      for (let k = 0; k < tileK; k++) {
        acc += sign8(act[m * tileK + k]) * sign8(wgt[n * tileK + k]);
      }
      out[m * tilesN + n] = acc;
    }
  }
  return out;
}

/** A deterministic PRNG (mulberry32) so the golden set is reproducible. */
function mulberry32(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export type GoldenCase = {
  id: string;
  act: number[];
  wgt: number[];
  out: number[];
};

/**
 * Build the golden case set.
 *
 * The four mandatory cases come first (IR §4.5), then randomised ones.
 */
export function buildGoldenCases(): GoldenCase[] {
  const m = GOLDEN_TILES_M;
  const n = GOLDEN_TILES_N;
  const k = GOLDEN_TILE_K;
  const actLen = m * k;
  const wgtLen = n * k;
  const cases: GoldenCase[] = [];

  // 1. All-zero.
  cases.push({
    id: "zero",
    act: new Array<number>(actLen).fill(0),
    wgt: new Array<number>(wgtLen).fill(0),
    out: macTile(new Array<number>(actLen).fill(0), new Array<number>(wgtLen).fill(0)),
  });

  // 2. All -128 (0x80): every product is +16384.  The signedness canary.
  {
    const act = new Array<number>(actLen).fill(0x80);
    const wgt = new Array<number>(wgtLen).fill(0x80);
    cases.push({ id: "all-neg128", act, wgt, out: macTile(act, wgt) });
  }

  // 3. Mixed extremes: +127 against -128, so the products are -16256.
  {
    const act = new Array<number>(actLen).fill(0x7f);
    const wgt = new Array<number>(wgtLen).fill(0x80);
    cases.push({ id: "mixed-extremes", act, wgt, out: macTile(act, wgt) });
  }

  // 4. Every (m,n) pair non-zero: a distinct value per (m,k) and (n,k), so
  //    no pair can cancel to zero by accident.
  {
    const act: number[] = [];
    for (let m2 = 0; m2 < m; m2++) {
      for (let k2 = 0; k2 < k; k2++) {
        // A value that depends on both m and k, and never 0.
        act.push(sign8(((m2 + 1) * (k2 + 3) * 7) % 255 + 1));
      }
    }
    const wgt: number[] = [];
    for (let n2 = 0; n2 < n; n2++) {
      for (let k2 = 0; k2 < k; k2++) {
        wgt.push(sign8(((n2 + 2) * (k2 + 5) * 11) % 253 + 2));
      }
    }
    cases.push({ id: "all-pairs-nonzero", act, wgt, out: macTile(act, wgt) });
  }

  // 5+. Randomised cases, seeded so the set is reproducible.
  for (let seed = 1; seed <= 4; seed++) {
    const rnd = mulberry32(seed);
    const act: number[] = [];
    for (let i = 0; i < actLen; i++) act.push(Math.floor(rnd() * 256) & 0xff);
    const wgt: number[] = [];
    for (let i = 0; i < wgtLen; i++) wgt.push(Math.floor(rnd() * 256) & 0xff);
    cases.push({ id: `random-${seed}`, act, wgt, out: macTile(act, wgt) });
  }

  return cases;
}

/**
 * Write one case's three files in the IR §4.4 format.
 *
 * The header line is `# <case-id> <TILES_M> <TILES_N> <TILE_K> <PAR_K> <count>`
 * and the body is one signed decimal per line.
 */
export function writeCase(outDir: string, c: GoldenCase): void {
  const header = `# ${c.id} ${GOLDEN_TILES_M} ${GOLDEN_TILES_N} ${GOLDEN_TILE_K} ${GOLDEN_PAR_K}`;
  const write = (suffix: string, values: number[], count: number) => {
    const body = [header, ...values.map((v) => String(v))].join("\n") + "\n";
    if (values.length !== count) {
      throw new Error(`case ${c.id}: ${suffix} holds ${values.length} values, expected ${count}`);
    }
    fs.writeFileSync(path.join(outDir, `${c.id}.${suffix}.txt`), body, "utf8");
  };
  write("act", c.act, GOLDEN_TILES_M * GOLDEN_TILE_K);
  write("wgt", c.wgt, GOLDEN_TILES_N * GOLDEN_TILE_K);
  write("out", c.out, GOLDEN_TILES_M * GOLDEN_TILES_N);
}

/** Write the whole set, and return the case ids in the order written. */
export function writeGoldenSet(outDir: string): string[] {
  fs.mkdirSync(outDir, { recursive: true });
  const cases = buildGoldenCases();
  for (const c of cases) writeCase(outDir, c);
  return cases.map((c) => c.id);
}

// ─────────────────────────── CLI ───────────────────────────

function main(argv: string[]): void {
  const outIdx = argv.indexOf("--out");
  const outDir =
    outIdx >= 0 && argv[outIdx + 1]
      ? path.resolve(argv[outIdx + 1])
      : path.resolve("packages/photonip/runs/pryzm-lpu/quant/mac-golden");

  const ids = writeGoldenSet(outDir);
  const cases = buildGoldenCases();
  process.stdout.write(`golden set written to ${outDir}\n`);
  process.stdout.write(`cases: ${ids.length} (${ids.join(",")})\n`);
  for (const c of cases) {
    const min = Math.min(...c.out);
    const max = Math.max(...c.out);
    process.stdout.write(
      `  ${c.id.padEnd(20)} out[${c.out.length}] min=${min} max=${max}\n`,
    );
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url))) {
  main(process.argv.slice(2));
}
