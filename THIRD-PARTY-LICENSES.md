# Third-party licences in `chipotle`

This repository is GPL-3.0. One sub-tree carries a different licence, and one
explicitly records what was *not* copied. Both are recorded here.

---

## 1. `fpga/` — Apache-2.0

The FPGA lane (`fpga/`, the `chipotle` bitstream project) is licensed under the
**Apache License, Version 2.0**.

| | |
|---|---|
| copyright | 2026 PRIZM Piotr Slupski |
| licence | Apache-2.0 |
| canonical copy | https://www.apache.org/licenses/LICENSE-2.0 |
| the licence itself | `fpga/LICENSE` |
| the attribution notice | `fpga/NOTICE` |

Apache-2.0 is compatible with the repository's GPL-3.0 when the work is
distributed as a whole under GPL-3.0, which is what this repository does. The
sub-tree keeps its own `LICENSE` and `NOTICE` so that the Apache-2.0 terms
and the required attribution travel with it.

### What the Apache-2.0 sub-tree contains

```
fpga/rtl/        the INT8 weight-stationary systolic array, the BSCANE2 scan path, the JTAG top
fpga/tb/         the testbenches
fpga/synth/      the yosys script and the board's constraint file
fpga/tools/      the checkpoint reader, the vector maker, the golden model
fpga/host/       the JTAG host driver (C++)
fpga/docs/       the chip design document
fpga/evidence/   the logs and artefacts behind every claim the README makes
```

The evidence directory is kept verbatim: a claim in the README points at a
file and a line in it, and the file is the evidence.

---

## 2. The rest of the repository — GPL-3.0

`asic/`, `spec/`, `src/`, `runs/` and `tools/` are covered by the
repository's own GPL-3.0 `LICENSE`.

`src/` and `tools/` are TypeScript from the PhotonIP device pipeline. They
are included here as the **machine-checkable half of the specification**: the
arithmetic contract, the register map, the tier vocabulary, and the budget
model. They carry no third-party code.

---

## 3. What was NOT copied into this repository

This section exists because an open release is only useful if its boundaries
are stated.

### Third-party toolchains are NOT vendored

The FPGA lane is built with **yosys**, **nextpnr-xilinx** and **openFPGALoader**,
and the ASIC lane with **yosys** and the **IHP SG13G2** open PDK. None of
them are vendored here. Each is fetched from its own upstream and carries its
own licence:

| component | licence | where |
|---|---|---|
| yosys | ISC | https://yosyshq.net/yosys/ |
| nextpnr | GPL-2.0-or-later | https://github.com/YosysHQ/nextpnr |
| openFPGALoader | GPL-2.0-or-later | https://github.com/trabucayre/openFPGALoader |
| IHP SG13G2 PDK | Apache-2.0 (open PDK) | https://github.com/IHP-GmbH/IHP-Open-PDK |

The PDK is a foundry's licensed data even when it is open: it is not shipped
here, it is resolved from a mounted tree or fetched by the operator.

### No other project's code, data or examples were ingested

Nothing from another open-source project — neither its source, its shaders,
its CSS, its example data nor its documentation — was copied into this
repository. Where an external design is *referenced* (for example the matrix
engine of OpenAI's Jalapeño inference ASIC, or the AMD DS190 datasheet), the
reference is a citation in prose with the tier marked, and no artefact from
that source is redistributed here.

### The TinyStories-1M vectors are inputs, not someone's dataset

The FPGA lane's silicon test runs a **real** neural-network layer's vectors.
The generator (`fpga/tools/make_vectors.py`) reads a checkpoint that the
operator supplies and derives the expected outputs from the reference model in
the same tree; the vectors are therefore reproducible from the code here plus
the operator's own checkpoint. No third-party dataset is redistributed.

---

## 4. The tier vocabulary is a licence-adjacent contract

`src/tiers.ts` defines the four-value vocabulary — `measured`, `modelled`,
`derived`, `absent` — that every claim in this repository uses. It is a copy
of the vocabulary PhotonIP uses, and it is included under this repository's
GPL-3.0.
