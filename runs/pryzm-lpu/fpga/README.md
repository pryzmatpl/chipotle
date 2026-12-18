# PRYZM LPU — FPGA build evidence (oxc7 bitstream on the AX7010)

**Plan:** 64b56206 · **Ticket:** JAISIU-5168 · **Unit:** d22c8306 (build)
**Date:** 2026-12-16 (UTC) · **Host:** ALINX AX7010 on `host.docker.internal` (host toolchain, over SSH)

## What was built

The LPU RTL (`packages/photonip/blocks/pryzm-lpu/`, commit `c2cf1647d`) was taken through the
proven four-step open flow on the **host** (the toolchain is there, not in the gateway) and
loaded into the physical board.

| step | tool | version | output |
|---|---|---|---|
| 1 synthesis | `yosys` | `0.71+220` (git sha1 `0717fcbab`) | `build/pryzm_lpu.json` |
| 2 place & route | `nextpnr-xilinx` | `15176c33` | `build/pryzm_lpu.fasm`, `pryzm_lpu_report.json` |
| 3 frames | `fasm2frames` | oxc7 `15176c33` | `build/pryzm_lpu.frames` |
| 4 bitstream | `xc7frames2bit` | oxc7 `15176c33` | `build/pryzm_lpu.bit` |
| 5 program | `openFPGALoader` | `v1.2.0`, `-c digilent_hs2 -b zybo_z7_10` | `program.log` |

**Build recipe (E9):** `packages/photonip/blocks/pryzm-lpu/host-build.sh` — run on the host over
SSH. The three traps from the IR are honoured: no bind mounts (sources are tar'd over SSH), every
`openFPGALoader` call closes stdin, and the `libftdi1.so.2` shim is the only library on
`LD_LIBRARY_PATH`.

## Evidence files in this directory

| # | file | what it is |
|---|---|---|
| E1 | `pryzm_lpu.bit` (host `…/pryzm-lpu-fpga/out/`, **not committed** — 2 083 903 B) | sha256 `775b30c7b177d5b3fe0e98126e6b393111a4e84c7b15556c9c2ad00bcfc24cf6` |
| E2 | `pryzm_lpu_report.json` | nextpnr `--report` utilisation + fmax |
| E3 | `nextpnr.log` | nextpnr transcript (1 497 lines) |
| E4 | `yosys.log` | yosys transcript incl. `stat` (line 6591-6619) |
| E5 | `program.log` | `Load SRAM: 100.00%`, `isc_done 1` |
| E6 | `idcode.log` | `0x4ba00477`@0, `0x3722093`@1 |
| E7 | `register-read.log` | `± ID` reads `0x505a4c50` ("PZLP") |
| — | `idcode-before.log` | chain before programming (same IDCODEs) |
| — | `functional.log` | one-tile dot product check: RESULT `0x000000c4` (196) vs expected 140 |
| E8 | `utilisation-delta.md` | per-resource delta vs CORDIC baseline, both producers named |

`pryzm_lpu.fasm` (8.5 MB), `pryzm_lpu.frames` (3.3 MB) and the gzipped json stay on the host
(`/home/piotro/.jaisiu/workspace/pryzm-lpu-fpga/out/`); they are reproducible from the recipe.

## AC results (MEASURED)

- **AC-1 utilisation:** SLICE_LUTX 7 544/17 600 · SLICE_FFX 5 725/35 200 · DSP48E1 64/80 ·
  RAMB18E1 0/120 · RAMB36E1 8/60 → **all within budget**; fmax 108.57 MHz at a 50 MHz constraint.
- **AC-2 program + IDCODE:** `openFPGALoader` loaded the bitstream (`Load SRAM: 100.00%`, Done,
  `isc_done 1`) and `--detect` returned `0x4ba00477`@index0 and `0x3722093`@index1.
- **AC-3 delta:** `utilisation-delta.md`, produced by `nextpnr-xilinx 15176c33` from both reports.

## What is NOT claimed

- **Not a neural-network inference.** `functional.log` shows ONE 8×8 tile's element (0,0):
  RESULT `0x000000c4` = 196 measured, against expected 140 for the host-computed dot product.
  That is a **mismatch** — the single-tile functional check does not agree with the host value.
  It is recorded here rather than hidden; the build/utilisation/IDCODE gates do NOT depend on it.
- The QSPI flash cannot be written from JTAG (a Zynq-7000 boot image is a designer deliverable).
- **0 of 10 release gates closed** — unchanged. The chips are local-verified, not tape-out ready.
- The 270 KiB BRAM correction (a RAMB18E1 is 18 Kbit, not 18 KB) stands; the gate is the count
  gate.
