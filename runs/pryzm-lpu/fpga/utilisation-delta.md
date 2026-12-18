# PRYZM LPU — FPGA utilisation delta vs the CORDIC baseline (E8)

**Device:** `xc7z010clg400-1` (ALINX AX7010)
**Producing tool (both columns):** `nextpnr-xilinx` version `15176c33`, `--report` JSON
**Baseline artefact:** `/home/piotro/.jaisiu/workspace/fpga-jtag/build/report.json` (CORDIC,
rebuilt 2026-12-16 18:04 UTC; identical to `…/pryzm-lpu-fpga/baseline/report.json`)
**LPU artefact:** `pryzm_lpu_report.json` (this directory), produced 2026-12-16 18:18 UTC
**Tier of every row: measured** (read from the two `--report` JSON files; the four gated
numbers also appear verbatim in `nextpnr.log:62-103`)

| resource | CORDIC used | LPU used | available | delta | gate | verdict |
|---|---:|---:|---:|---:|---:|---|
| SLICE_LUTX | 2 067 | **7 544** | 17 600 | +5 477 | ≤ 17 600 | **PASS** (42 %) |
| SLICE_FFX | 577 | **5 725** | 35 200 | +5 148 | ≤ 35 200 | **PASS** (16 %) |
| CARRY4 | 125 | 535 | 4 400 | +410 | — | PASS (12 %) |
| DSP48E1 | 0 | **64** | 80 | +64 | ≤ 80 | **PASS** (80 %, binding) |
| RAMB18E1 | 0 | **0** | 120 | 0 | ≤ 120 | **PASS** |
| RAMB36E1 | 0 | **8** | 60 | +8 | ≤ 60 | **PASS** (13 %) |
| BSCAN | 1 | 1 | 4 | 0 | — | PASS |
| BUFGCTRL | 2 | 2 | 32 | 0 | — | PASS |
| PAD | 4 | 4 | 100 | 0 | — | PASS |
| IOB33_INBUF_EN | 2 | 2 | 100 | 0 | — | PASS |
| IOB33_OUTBUF | 2 | 2 | 100 | 0 | — | PASS |

**fmax** (`nextpnr.log:1452-1453`): `u_lpu.clk` **108.57 MHz** (PASS at 50.00 MHz);
`u_scan.bscan_drck` **736.38 MHz** (PASS at 50.00 MHz).

**Pre-PnR cell census** (`yosys.log:6591-6619`, yosys `0.71+220`): `64 DSP48E1`, `8 RAMB36E1`,
`532 CARRY4`, `1 BSCANE2`, `2 BUFG`, `1585 FDCE`, `4140 FDRE`, 0 `RM_IHPSG13_1P_*`.

## The AC check

- AC-1 `SLICE_LUTX ≤ 17600`: 7 544 ✓
- AC-1 `SLICE_FFX ≤ 35200`: 5 725 ✓
- AC-1 `DSP48E1 ≤ 80`: **64** ✓ (80 % — the binding constraint, per the IR §6.3)
- AC-1 `RAMB18E1 ≤ 120` and `RAMB36E1 ≤ 60`: 0 and 8 ✓

## Provenance note (the baseline was rebuilt)

The CORDIC baseline was rebuilt on the host at 18:04 UTC from source to confirm the toolchain
still produces the Dec-9 baseline; it reproduced every number exactly (2 067 / 577 / 125 / 0 /
0 / 0, fmax 109.33 MHz). The LPU is the 18:18 UTC build. Both are `nextpnr-xilinx 15176c33`.
