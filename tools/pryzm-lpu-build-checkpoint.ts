/**
 * Build the committed MNIST checkpoint.
 *
 * ```
 * tsx packages/photonip/scripts/pryzm-lpu-build-checkpoint.ts \
 *   --images <path> --labels <path> \
 *   --out <path> [--train-count N]
 * ```
 *
 * The training procedure is `src/devices/pryzm-lpu-trainer.ts` and is fully
 * specified there; this script is only the I/O around it.
 *
 * The MNIST files are **not** committed — they are 9.9 MB and 29 KB of
 * third-party data, and the repository does not carry datasets. What IS
 * committed is the **checkpoint** and, in its provenance block, the SHA-256 of
 * the two files it was trained from. The tool then reads the checkpoint, not
 * the dataset, so the quantiser itself never needs the dataset at all — only
 * this builder does, and only once.
 *
 * The dataset's canonical home is the CVDF mirror the trainer's provenance
 * block names. The bytes are verified against the digests recorded in the
 * checkpoint, so a corrupted or substituted file cannot silently change the
 * network.
 */

import { writeFile } from "node:fs/promises";

import { buildFromMnist } from "../src/devices/pryzm-lpu-trainer.js";

/**
 * The parsed command line.
 */
interface Args {
  readonly images: string;
  readonly labels: string;
  readonly out: string;
  readonly trainCount: number;
}

/**
 * Parse the command line.
 */
export function parseArgs(argv: readonly string[]): Args {
  let images = "";
  let labels = "";
  let out = "";
  let trainCount = 20_000;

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
      case "--images":
        images = next();
        break;
      case "--labels":
        labels = next();
        break;
      case "--out":
        out = next();
        break;
      case "--train-count": {
        const value = Number(next());
        if (!Number.isInteger(value) || value < 1) {
          throw new Error(`--train-count must be a positive integer, got ${value}`);
        }
        trainCount = value;
        break;
      }
      default:
        throw new Error(`unknown option: ${arg}`);
    }
  }

  for (const [name, value] of [
    ["--images", images],
    ["--labels", labels],
    ["--out", out],
  ] as const) {
    if (!value) {
      throw new Error(`${name} is required`);
    }
  }
  return { images, labels, out, trainCount };
}

/**
 * Run the builder.
 */
export async function main(argv: readonly string[]): Promise<number> {
  const args = parseArgs(argv);
  const { checkpoint, accuracy } = await buildFromMnist({
    imagesPath: args.images,
    labelsPath: args.labels,
    trainCount: args.trainCount,
  });
  // The JSON is written with a **fixed key order** (the object's own literal
  // order), so the file's bytes are reproducible.
  await writeFile(args.out, `${JSON.stringify(checkpoint, null, 2)}\n`);
  process.stdout.write(
    `pryzm-lpu-mnist-mlp-trainer: wrote ${args.out} (training accuracy ${(accuracy * 100).toFixed(2)}%)\n`,
  );
  return 0;
}

/* ── the entry point ── */
const invokedDirectly =
  process.argv[1] !== undefined && process.argv[1].includes("pryzm-lpu-build-checkpoint");
if (invokedDirectly) {
  main(process.argv.slice(2)).then(
    (code) => {
      process.exitCode = code;
    },
    (error: unknown) => {
      process.stderr.write(`pryzm-lpu-mnist-mlp-trainer: ${String(error)}\n`);
      process.exitCode = 2;
    },
  );
}
