/**
 * The PRYZM LPU INT8 quantiser — the **command-line entry point**.
 *
 * ## What it does
 *
 * ```
 * tsx packages/photonip/scripts/pryzm-lpu-quantize.ts \
 *   --checkpoint <path> \
 *   --images <path> --labels <path> \
 *   --out <dir> \
 *   [--target fpga|asic] [--samples N] [--check-determinism]
 * ```
 *
 * Without `--check-determinism` it runs the quantiser once and writes the
 * artefacts. With it, it runs the quantiser **twice** into two temporary
 * directories, compares the two payload regions byte-for-byte, writes the
 * determinism report, and exits non-zero if the payloads differ.
 *
 * ## Why the tool is a script and not a CLI subcommand
 *
 * The PRYZM LPU's own CLI (`src/cli.ts`) is the *device* flow — a prompt
 * becomes a device blueprint. This tool is a **host-side artefact generator**
 * for one design, and it is run by a human or by the units that consume its
 * output, not by the device flow. The photonip package's own `scripts/`
 * directory already holds this kind of tool (`scripts/build-solver-matrix.ts`,
 * `scripts/sin160-fem-report.ts`), so the convention is followed rather than
 * invented.
 *
 * ## The options
 *
 * | option | required | meaning |
 * |---|---|---|
 * | `--checkpoint` | yes | the committed network checkpoint (JSON) |
 * | `--images` | yes | the MNIST training image file (IDX, decompressed) |
 * | `--labels` | yes | the MNIST training label file (IDX, decompressed) |
 * | `--out` | yes | where the artefacts are written |
 * | `--target` | no | `fpga` (default) or `asic` — the tile geometry |
 * | `--samples` | no | the calibration set size (default 256) |
 * | `--check-determinism` | no | run twice and compare the payloads |
 *
 * The tool takes `--out` and never hard-codes a workspace path (IR C-3), and
 * it never touches the network (IR C-4).
 */

import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import { runQuantiser } from "../src/devices/pryzm-lpu-quant-emit.js";
import {
  comparePayloads,
  writeArtefacts,
  type DeterminismReport,
} from "../src/devices/pryzm-lpu-quant-write.js";
import {
  LPU_QUANT_DETERMINISM_SCHEMA,
} from "../src/devices/pryzm-lpu-quant-write.js";
import {
  LPU_QUANTIZER_NAME,
  LPU_QUANTIZER_VERSION,
  LPU_QUANTIZER_VERSION_SOURCE,
} from "../src/devices/pryzm-lpu-quantizer.js";

/**
 * The parsed command line.
 */
interface Args {
  readonly checkpoint: string;
  readonly images: string;
  readonly labels: string;
  readonly out: string;
  readonly target: "fpga" | "asic";
  readonly samples?: number;
  readonly checkDeterminism: boolean;
}

/**
 * Parse the command line. Throws on a missing or malformed option rather than
 * defaulting — a quantiser that silently used the wrong calibration set or
 * the wrong tile geometry would produce artefacts that look right and are not.
 */
export function parseArgs(argv: readonly string[]): Args {
  let checkpoint = "";
  let images = "";
  let labels = "";
  let out = "";
  let target: "fpga" | "asic" = "fpga";
  let samples: number | undefined;
  let checkDeterminism = false;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const next = (): string => {
      const value = argv[++i];
      if (value === undefined) {
        throw new Error(`${arg} needs a value`);
      }
      return value;
    };
    switch (arg) {
      case "--checkpoint":
        checkpoint = next();
        break;
      case "--images":
        images = next();
        break;
      case "--labels":
        labels = next();
        break;
      case "--out":
        out = next();
        break;
      case "--target": {
        const value = next();
        if (value !== "fpga" && value !== "asic") {
          throw new Error(`--target must be fpga or asic, got ${value}`);
        }
        target = value;
        break;
      }
      case "--samples": {
        const value = Number(next());
        if (!Number.isInteger(value) || value < 1) {
          throw new Error(`--samples must be a positive integer, got ${value}`);
        }
        samples = value;
        break;
      }
      case "--check-determinism":
        checkDeterminism = true;
        break;
      default:
        throw new Error(`unknown option: ${arg}`);
    }
  }

  for (const [name, value] of [
    ["--checkpoint", checkpoint],
    ["--images", images],
    ["--labels", labels],
    ["--out", out],
  ] as const) {
    if (!value) {
      throw new Error(`${name} is required`);
    }
  }

  return { checkpoint, images, labels, out, target, samples, checkDeterminism };
}

/**
 * Run the tool.
 */
export async function main(argv: readonly string[]): Promise<number> {
  const args = parseArgs(argv);

  if (!args.checkDeterminism) {
    const output = await runQuantiser({
      checkpointPath: args.checkpoint,
      outDir: args.out,
      mnistImagesPath: args.images,
      mnistLabelsPath: args.labels,
      target: args.target,
      calibrationSamples: args.samples,
      generatedAt: new Date().toISOString(),
    });
    const written = await writeArtefacts(args.out, output);
    process.stdout.write(
      `photonip-lpu-quantizer ${LPU_QUANTIZER_VERSION}: wrote ${written.files.length} file(s) to ${args.out}\n`,
    );
    return 0;
  }

  /* ── the determinism check ── */
  const scratch = await mkdtemp(path.join(tmpdir(), "lpu-quant-determinism-"));
  try {
    const dirA = path.join(scratch, "run-a");
    const dirB = path.join(scratch, "run-b");
    const timestampA = new Date().toISOString();
    const outputA = await runQuantiser({
      checkpointPath: args.checkpoint,
      outDir: dirA,
      mnistImagesPath: args.images,
      mnistLabelsPath: args.labels,
      target: args.target,
      calibrationSamples: args.samples,
      generatedAt: timestampA,
    });
    await writeArtefacts(dirA, outputA);
    const timestampB = new Date().toISOString();
    const outputB = await runQuantiser({
      checkpointPath: args.checkpoint,
      outDir: dirB,
      mnistImagesPath: args.images,
      mnistLabelsPath: args.labels,
      target: args.target,
      calibrationSamples: args.samples,
      generatedAt: timestampB,
    });
    await writeArtefacts(dirB, outputB);

    const comparison = await comparePayloads(dirA, dirB);

    // The single-run artefacts are written to the requested output FIRST, so
    // the output directory exists before the determinism report lands in it.
    await writeArtefacts(args.out, outputA);

    const report: DeterminismReport = {
      schema: LPU_QUANT_DETERMINISM_SCHEMA,
      tool: LPU_QUANTIZER_NAME,
      toolVersion: LPU_QUANTIZER_VERSION,
      toolVersionSource: LPU_QUANTIZER_VERSION_SOURCE,
      contract:
        "Two consecutive runs of the quantiser on the same inputs produce byte-identical weight images and byte-identical golden outputs.",
      files: comparison.files,
      identical: comparison.identical,
      differingFiles: comparison.differingFiles,
      runTimestamps: [timestampA, timestampB],
    };
    const reportPath = path.join(args.out, "determinism.json");
    await writeFile(reportPath, `${JSON.stringify(report, null, 2)}\n`);

    if (!comparison.identical) {
      process.stderr.write(
        `photonip-lpu-quantizer: PAYLOAD MISMATCH — ${comparison.differingFiles} file(s) differ between the two runs\n`,
      );
      return 1;
    }
    process.stdout.write(
      `photonip-lpu-quantizer ${LPU_QUANTIZER_VERSION}: ${comparison.files.length} payload file(s) byte-identical across two runs\n`,
    );
    return 0;
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}

/* ── the entry point ── */
const invokedDirectly =
  process.argv[1] !== undefined && process.argv[1].includes("pryzm-lpu-quantize");
if (invokedDirectly) {
  main(process.argv.slice(2)).then(
    (code) => {
      process.exitCode = code;
    },
    (error: unknown) => {
      process.stderr.write(`photonip-lpu-quantizer: ${String(error)}\n`);
      process.exitCode = 2;
    },
  );
}
