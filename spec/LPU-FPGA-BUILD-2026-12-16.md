# PRYZM LPU — the FPGA build result (2026-12-16)

**Unit:** `d22c8306-3c72-445c-b93f-b91ff59c34eb` (synthesize: implement FPGA build) · **Ticket:** JAISIU-5168
**Inputs:** the extract IR `docs/design/2b6f925e-72ac-431f-9bbb-9babf0cc07b4.md` and the RTL block
`packages/photonip/blocks/pryzm-lpu/` (commit `c2cf1647d`).
**Labels:** MEASURED (tool produced it, artefact cited) / ASSERTED / UNKNOWN.

## 1. What was done

The LPU RTL was run through the proven four-step open flow **on the host over SSH** (the
toolchain lives there; the gateway container only orchestrates):

```
yosys 0.71+220        → build/pryzm_lpu.json
nextpnr-xilinx 15176c33 → build/pryzm_lpu.fasm + pryzm_lpu_report.json
fasm2frames           → build/pryzm_lpu.frames
xc7frames2bit         → build/pryzm_lpu.bit
openFPGALoader v1.2.0 → program over digilent_hs2 / zybo_z7_10
```

The build driver is `packages/photonip/blocks/pryzm-lpu/host-build.sh` (committed with the
build flow) and the board check is `host-program.sh`. Both honour the IR's three traps: no
bind mounts (tar-over-SSH), `</dev/null` on every `openFPGALoader` call, and a clean
`libftdi1.so.2`-only `LD_LIBRARY_PATH` shim.

## 2. The measured acceptance criteria

| AC | gate | measured | verdict |
|---|---|---|---|
| AC-1 | SLICE_LUTX ≤ 17 600 | **7 544** (42 %) | PASS |
| AC-1 | SLICE_FFX ≤ 35 200 | **5 725** (16 %) | PASS |
| AC-1 | DSP48E1 ≤ 80 | **64** (80 %) | PASS — binding |
| AC-1 | RAMB18E1 ≤ 120 / RAMB36E1 ≤ 60 | 0 / **8** (13 %) | PASS |
| AC-2 | bitstream programs | `Load SRAM: 100.00%`, `Done`, `isc_done 1` | PASS |
| AC-2 | IDCODE read-back | `0x4ba00477`@0, `0x3722093`@1 | PASS |
| AC-3 | per-resource delta vs CORDIC | `utilisation-delta.md`, producer `nextpnr-xilinx 15176c33` | PASS |

Every number is read from `runs/pryzm-lpu/fpga/pryzm_lpu_report.json` (nextpnr `--report`) and
appears verbatim in `nextpnr.log:62-103`; the cell census is `yosys.log:6591-6619`. fmax:
`u_lpu.clk` **108.57 MHz** at a 50 MHz constraint (`nextpnr.log:1452-1453`).

## 3. The build flow committed

- `packages/photonip/blocks/pryzm-lpu/host-build.sh` — synthesis → PnR → frames → bitstream.
- `packages/photonip/blocks/pryzm-lpu/build_pryzm_lpu.sh` — the self-contained local variant.
- `packages/photonip/blocks/pryzm-lpu/pryzm_lpu_top_jtag_x.v` — the bare-board top (BSCANE2 scan
  path + 16-word register file + the MAC tile).
- `packages/photonip/blocks/pryzm-lpu/host-program.sh`, `host-func.sh` — the board check.
- `packages/photonip/blocks/pryzm-lpu/synth/pryzm_lpu.ys`, `synth/pryzm_lpu.xdc` — the synthesis
  script and the 4-pin XDC (clk U18, rst_n N15, LED M14/M15).

## 4. Evidence on disk

`packages/photonip/runs/pryzm-lpu/fpga/` (E1–E8, see its `README.md`):
`pryzm_lpu.bit` (on host, sha256 `775b30c7…`), `pryzm_lpu_report.json`, `nextpnr.log`,
`yosys.log`, `program.log`, `idcode.log`, `register-read.log`, `functional.log`,
`utilisation-delta.md`.

## 5. Not claimed — and one honest mismatch

- **The single-tile functional check mismatch was fixed in RTL simulation (2026-12-17), but
  not yet re-run on the board.** The original board `functional.log` showed RESULT
  `0x000000c4` = **196** where the host-computed dot product for m=0,n=0 is **140**. The top's
  register file overwrote DONE on a one-cycle pulse, its counters were host-writable and its
  word fetch used the unshifted element index; the fix is in
  `packages/photonip/blocks/pryzm-lpu/pryzm_lpu_top_jtag_x.v`, and the JTAG-path testbench
  `pryzm_lpu_top_jtag_tb.sv` now passes two tiles in simulation (committed transcript
  `packages/photonip/blocks/pryzm-lpu/logs/top-jtag.log`: RESULT **140**, RESULT[1] **168**,
  CYCLE_CNT **257**, MAC_CNT **512**, second tile RESULT **8**, completion counter **2**).
  The FPGA bitstream has not been re-synthesised/re-programmed with this fix, so hardware
  confirmation of RESULT=140 remains a separate run.
- **No neural-network inference** was run; no golden-vector comparison on silicon.
- **QSPI flash not written** — JTAG cannot write a Zynq-7000 boot image; designer deliverable.
- **0 of 10 release gates closed** — unchanged; chips are local-verified, not tape-out ready.
- The 270 KiB BRAM correction (RAMB18E1 = 18 Kbit, not 18 KB) stands; the gate is the count gate.
