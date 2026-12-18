# Chipotle — an INT8 inference chip, proven on silicon

**Status: the core computes a real model's layer BIT-EXACTLY on the FPGA, and the
ASIC lane is designed and floorplanned but its place-and-route was REFUSED by the
flow for exceeding this machine's memory budget.  See "What is NOT proven" for the
honest gaps.**

---

## 1. What this is

A small AI-inference accelerator, designed in the spirit of the array OpenAI put in
**Jalapeño** (the inference ASIC described at Hot Chips 2026), and carried all the way
to something that runs.

Jalapeño's matrix engine, per the SemiAnalysis write-up, *"uses MXFP numerical formats
and a weight-stationary systolic array"*.  That is the part worth copying, because it is
the part that makes inference cheap: the **weights stay resident in the processing
elements** while the activations stream through, so the weight file is read from memory
once per layer instead of once per token.

Chipotle is that idea, reduced to something that fits on an FPGA and can be proven
end-to-end:

```
   activations (INT8)  ──▶  ─────────────┐
                                       ▼
                        ┌──────────────────────────┐
                        │  weight-stationary        │
   weights (INT8)  ──▶  │  4 x 8 systolic array     │  ──▶ INT32 lane accumulators
                        │  PE(r,l) holds w[r][l]    │
                        └──────────────────────────┘
```

* **4 lanes** (output channels) x **8 rows** (reduction elements) of INT8 processing
  elements on the FPGA; the ASIC lane uses 64x64 (4096 MACs).
* Weights are **stationary**: `PE(r,l)` holds `w[r][l]` for the whole tile.
* The activation travels **right** along its row; the partial sum travels **down** each
  column.  The reduction is systolic, so the critical path is one 8x8 multiply and one
  32-bit add.
* The accumulator is **INT32 and exact**.  One term is at most `127*127 = 16129`, so a
  64-term dot product fits in 18 bits and INT32 leaves room for an entire layer.
  Because it is exact, the hardware result is compared **bit-exactly** against the
  reference implementation — there is no tolerance to argue about.

---

## 2. The proof: it runs a real model

The point of this project is not a toy multiplier.  It runs **TinyStories-1M**
(roneneldan/TinyStories-1M, a GPT-Neo model with 8 layers, `d_model=64`, 3.7 M
parameters), layer 0, and reproduces that layer's arithmetic exactly — **on the FPGA**.

### The pipeline

```
  pytorch_model.bin  ──▶  extract_weights.py  ──▶  INT8 weights + scales
                                                    (numpy only, no torch)
                              │
                              ▼
                        make_vectors.py  ──▶  the tiles, the activations
                              │                 and the EXPECTED accumulators
                              ▼
                   ┌────────────────────┐
                   │  chipotle_core_x    │  iverilog: TB PASS, 12 checks
                   │  (4x8 INT8 array)   │  0 errors, bit-exact
                   └────────────────────┘
                              │  yosys → nextpnr → frames → bit
                              ▼
                   ┌────────────────────┐
                   │  ALINX AX7010      │  JTAG: HW PASS, 0 errors
                   │  xc7z010-clg400    │  bit-exact on all 4 lanes
                   └────────────────────┘
```

### The numbers

| quantity | value | how it was established |
|---|---|---|
| tensors recovered from the checkpoint | 124 | `extract_weights.py` over the pickle opcode stream |
| parameters in the model | 3 745 984 | sum of the float32 tensor sizes |
| INT8 quantisation error vs the model's own fp32 | max abs 2.31e-3 on a 9.31e-2 signal | `make_vectors.py` |
| cosine similarity, INT8 path vs fp32 | **0.99980259** | `make_vectors.py` |
| iverilog core testbench | **TB PASS — 12 checks, 0 errors** | `tb/tb_chipotle_core.v` |
| the 64-term dot product in simulation | **bit-exact on all 4 lanes** | the TB, against `exp_full.hex` |
| **the 64-term dot product ON SILICON** | **bit-exact on all 4 lanes — HW PASS** | `host/chipotle_jtag.cpp run` |
| wave latency | 12 clock cycles per tile (DEPTH+LANES) | the TB's cycle counter |
| xc7z010 resources | 32 DSP48E1 (40%), 1914 FF (5%), 77 CARRY4 (1%) | `nextpnr` `build/report.json` |
| post-route timing | **150.58 MHz achieved against a 50 MHz constraint — PASS** | `nextpnr` |
| JTAG clock | 6.00 MHz | `openFPGALoader --detect` |
| the whole 8-wave run, over JTAG | 2.5 s wall (transport-bound, not compute-bound) | `hw.sh run` |

The expected accumulators for layer 0's MLP up-projection, produced by the reference
implementation and reproduced **bit-exactly by the hardware, on the board**:

```
  lane 0 = -7990    lane 1 = -7319    lane 2 =  4660    lane 3 =  1868
```

### The silicon run, verbatim

```
=== loading chipotle.bit over JTAG (SRAM) ===
Load SRAM: [==================================================] 100.00%
Done

=== the core's identity registers ===
0x43485054
(expect 0x43485054 = CHPT)

=== the real TinyStories-1M vectors on the silicon ===
[ok] ID = 0x43485054 (expect 0x43485054 'CHPT')
[ok] the board reports lanes=4 depth=8
[ok] 8 tiles of 8x4

=== the first tile, on silicon ===
  lane 0: got 607  expect 607  ok
  lane 1: got 3415  expect 3415  ok
  lane 2: got 1242  expect 1242  ok
  lane 3: got 4294961804  expect 4294961804  ok

=== the full 64-term dot product, on silicon ===
  lane 0: got 4294959306  expect 4294959306  ok
  lane 1: got 4294959977  expect 4294959977  ok
  lane 2: got 4660  expect 4660  ok
  lane 3: got 1868  expect 1868  ok

=== 0 errors ===
HW PASS
```

(The negative lane values are the INT32 accumulator's two's-complement encoding, which
is what the hardware returns and what the reference compares against.)

---

## 3. The hardware, for real

### The board

| fact | value | how it was established |
|---|---|---|
| FPGA | Xilinx Zynq-7000 `xc7z010`, package **CLG400** | JTAG IDCODE `0x03722093` read by `openFPGALoader --detect` |
| JTAG chain | index 0 = ARM Cortex-A9 (`0x4ba00477`), index 1 = `xc7z010` | same |
| Probe | Digilent JTAG-HS2, FT232H `0403:6014` | `lsusb` on the host |
| Link speed | 6 MHz, reliable | repeated `--detect` runs |
| Host | Arch Linux `prizm`, 110 GB RAM, 24 cores, docker daemon on the host | `ssh piotro@host.docker.internal` |

### The flow (no vendor tools)

```
  yosys          →  build/chipotle.json      the netlist
  nextpnr-xilinx →  build/chipotle.fasm     place & route  (+ build/report.json)
  fasm2frames    →  build/chipotle.frames   the configuration frames
  xc7frames2bit  →  build/chipotle.bit      the bitstream
```

The toolchain is the openXC7 distribution (a self-contained Nix bundle) plus the OSS CAD
Suite for yosys, both unpacked on the host.  Vivado is **not** installed on this host,
which is why the open flow is used.

### The transport

The core is reached over the **BSCANE2 scan path**, so no PS software is needed at all:
the host shifts 39-bit frames in and out over the board's JTAG chain.

The host driver (`host/chipotle_jtag.cpp`) links against **openFPGALoader's own `Jtag`
class**, so the MPSSE work is the code that already reads this board's chain.

Two traps in this chain, both found by measurement rather than by reading:

* **The chain order is `TDI -> [the PL] -> [the ARM DAP] -> TDO`** — the PL is
  nearest TDI.  The other host in this workspace (`fpga-jtag/server/jtag_master.c`)
  assumes the opposite and reads **all-ones** on this board.  `jtag->device_select(1)`
  gets it right, because that is the order openFPGALoader's own device detection finds.
* **The frame is 39 bits, not 40**, and the ARM's bypass bit goes *after* the frame.
  The CAPTURE at the start of a frame takes the place of the frame's first shift, so
  only 39 of the frame's bits reach the register.  The value comes back at bits 5..36
  of the shifted-out word.

---

## 4. The register map

| addr | name | access | meaning |
|---|---|---|---|
| `0x0` | ID | RO | `0x43485054` ("CHPT") — proves the core is alive and which build is loaded |
| `0x1` | VERSION | RO | `0x0001_0000` |
| `0x2` | CTRL | RW | bit0 START, bit1 ZERO_ACC, bit2 CLR_VALID |
| `0x3` | STATUS | RO | bit0 VALID, bit1 BUSY, bits[31:16] = done counter |
| `0x4` | CFG | RO | bits[7:0] LANES, [15:8] DEPTH, [23:16] wave cycles |
| `0x5` | WADDR | RW | weight write pointer; auto-advances by 4 on WDATA |
| `0x6` | WDATA | RW | 4 weight bytes; auto-advances the pointer |
| `0x7` | AADDR | RW | activation write pointer; auto-advances by 4 on ADATA |
| `0x8` | ADATA | RW | 4 activation bytes |
| `0x9` | OADDR | RW | accumulator read index |
| `0xA` | ODATA | RO | `acc[OADDR]` |
| `0xB` | AMIN | RO | `min(acc[.])` |
| `0xC` | AMAX | RO | `max(acc[.])` |
| `0xD` | WCHK | RO | checksum over the weight file — proves the tile landed |

**The completion signal is the counter in STATUS[31:16], not the VALID flag.**  VALID is
a LEVEL that stays high after a wave until the next one starts, and the host cannot
observe its clear-then-set window: a register read over JTAG costs about 1.75 ms,
while the wave finishes in a few hundred nanoseconds.  A counter cannot be missed — if
it changed, a wave completed.

---

## 5. The timing, worked out

The systolic array is not "obviously right"; the wavefront was derived and then checked.

Let the wave start at cycle 0.

* The activation `a[r]` enters column 0 of row r during cycle r.  It is registered, so it
  occupies `PE(r,0)` during cycle `r+1` and `PE(r,l)` during cycle `r+1+l`.
* `prod[r][l] = a[r] * w[r][l]` is therefore non-zero exactly during cycle `r+1+l`.
* The partial sum at `PE(r,l)` is `ps[r][l] <= ps[r-1][l] + prod[r][l]`, with
  `ps[-1][l] == 0`.  Row 0 **overwrites** (nothing above it to add); every other row
  accumulates.
* So the contribution of row `r'` reaches the bottom row at cycle `r'+l+2`, and
  `ps[DEPTH-1][l]` holds the **complete** sum during cycle `DEPTH+l+1`.
* Lane `l` therefore captures on the edge that ends cycle `DEPTH+l+1`.  The last lane
  (`LANES-1`) completes at cycle `DEPTH+LANES`, which is the last cycle of the wave.

For `DEPTH=8, LANES=4` that is **12 cycles per tile**.  The testbench measures exactly
that, and the 8-wave run produces the model's real 64-term dot product.

**Critical path:** one 8x8 multiply (register to register) and one 32-bit add.  The rows
are independent and every row's adder is registered, so the array is not a long
combinational chain — which is the entire point of a systolic layout.

---

## 6. What is NOT proven

This is the part that matters.  Nothing below is claimed as done.

| item | state | what would close it |
|---|---|---|
| iverilog simulation of the core | **PASS**, bit-exact vs the real model | — |
| bitstream build (yosys → nextpnr → frames → bit) | **built**, timing PASS | — |
| **the board running the model** | **PASS — HW PASS, 0 errors, bit-exact** | — |
| the scan path's bit layout on silicon | **proven** (the ID reads back correctly) | — |
| ASIC: synthesis + place & route in IHP SG13G2 | the design is generated; the hardening flow **refused the run** — see below | a die small enough for the machine, then `photonip harden run=true` |
| ASIC: DRC / LVS / STA | **not run** | `photonip signoff sub=density` and `sub=decks` |
| ASIC: tape-out | **not claimed** | needs `E.package` and `G-R1-SIGNOFF`, which require a human release |
| power / throughput at chip scale | not measured | would need a taped-out part or a cycle-accurate floorplan model |
| the model's *attention*, softmax, KV cache, residual stream | **not implemented** — the block is a GEMM engine | the host currently does these in software |
| the FPGA run's throughput as a *compute* number | the 2.5 s is JTAG-transport-bound | the PS would read the accumulators over AXI instead of JTAG |

### Why the FPGA array is 4x8 and not 8x8

The core is parameterised; the FPGA lane uses **4 lanes x 8 reduction elements** (32
INT8 multipliers) and the ASIC lane uses 64x64.

The reason is measured, not aesthetic.  At 8x8, yosys mapped the multipliers onto
**64 of the xc7z010's 80 DSP48E1 blocks** (80% of the device), and:

* the `heap` placer left **13 208 overused wires** after placement, and the router
  stalled on iteration 1;
* the `sa` placer converged the wirelength from 1 008 282 to 587 564 but then
  **failed to legalise a carry chain** ("failed to place chain starting at cell ...");
* the `heap` placer with `router1` met timing at **171.97 MHz** (against a 50 MHz
  constraint) but was still routing 33 947 of 38 302 arcs after two hours.

At 4x8 the array uses 32 DSP48E1 blocks, which leaves the fabric room to route: the
build finished with timing at **150.58 MHz**.  The architecture is identical — the same
systolic wavefront, the same exact INT32 accumulator, the same tile protocol — only the
geometry changes.

### The ASIC lane: synthesis ran, place-and-route was REFUSED

**Synthesis to IHP SG13G2's own standard cells SUCCEEDED.** Yosys 0.46 mapped the
whole device, and the flow's per-block netlists came out with the hierarchy
intact — the blocks are still separable after the flatten, which is what makes a
partitioned flow possible later:

| block | netlist |
|---|---|
| `u_cpu` (RV64IM) | 1.4 MB |
| `u_npu` (the 64x64 INT8 array) | 141 MB |
| `u_npu_sram` (256 KiB tile SRAM) | 298 KB |
| `u_npu_tile_sram` | 80 KB |
| `u_sram` (128 KiB system SRAM) | 109 KB |
| `u_rom` (boot ROM) | 2.5 KB |
| `u_xbar` (AXI crossbar) | 191 KB |
| `u_ddr` (DDR controller) | 103 KB |

The flow's own log is `evidence/asic-synthesis.log`.

**What could not run is the place-and-route**, and the flow refused it before
starting, and said why:

```
P&R budget for a 76.99 mm2 die with 1072826 cells:
  estimated wall time   2798.6 h
  estimated peak memory 2039108 MB of 112650 MB
  VERDICT               REFUSED - ... over this machine's budget
```

This machine has **110 GB of RAM and 24 cores**. The flow's own calibration (from
its own measured runs) puts the router's memory as quadratic in the die area, so a
77 mm² die needs about 2 TB. Smaller configurations were generated and measured:

| configuration | die area | cells | predicted memory | verdict |
|---|---|---|---|---|
| 64x64 NPU (the profile's default) | 76.99 mm² | 1 072 826 | 2 039 108 MB | refused |
| 32x32 NPU, 32 KiB system SRAM | 50.83 mm² | 708 274 | 913 724 MB | refused |

The die's height (14.95 mm) is set by the stack of 8192x32 SRAM macros, and the
profile's SRAM sizes are fixed, so shrinking the array alone does not shrink the die
enough. Solving the flow's own budget model for the area that fits 110 GB gives
**16.47 mm²** — which means the profile's memory sizing has to change, not just the
array geometry.

**This is a real, unresolved blocker and it is not papered over.** The ASIC lane is
designed, floorplanned and synthesised; it is not placed, routed or signed off.

The `photonip` preflight for this project states the honest ceiling: the IHP SG13G2
PDK tree is present and the adapter declares every capability the flow needs, but
**gate E (package closure) cannot be closed by a tool** — it needs an upstream
SignoffRecord and an accountable human. No run this workspace produces is tape-out
ready.

#### A note on where the PDK lives

The IHP PDK is mounted into the container, not copied into it. The path that the
container sees (`/workspace/IHP-Open-PDK`) is the *host's* `/home/piotro` bind-mounted
at `/workspace` — the host's own `/workspace` is a **different, empty** tree, and
mounting that one gives a container with a PDK directory that exists but has no
`libs.ref` in it. The failure looks like a missing liberty file, and it is
actually a wrong mount.

The liberty files the flow needs are:

```
/pdk/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib
/pdk/ihp-sg13g2/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_8192x32_c4_typ_1p20V_25C.lib
```

---

## 7. The layout

```
chipotle/
  rtl/chipotle_core_x.v      the INT8 weight-stationary systolic array
  rtl/chipotle_scan_x.v      the BSCANE2 scan path (39-bit frames)
  rtl/chipotle_top_jtag_x.v  the bare-board top level (clk, rst, 2 LEDs)
  tb/tb_chipotle_core.v      the testbench: real-model vectors, bit-exact checks
  tb/tb_chipotle_scan.v      the scan path's testbench
  tb/bscan_stub.v            the behavioural BSCANE2 for simulation
  tb/bscan_tap.v             the shared TAP model
  synth/synth.ys             yosys script
  synth/chipotle.xdc         the board's pins and the clock constraint
  build.sh                   yosys → nextpnr → fasm2frames → xc7frames2bit
  sim.sh                     iverilog: build and run the testbenches
  program.sh                 load the bitstream over JTAG
  hw.sh                      program, then run the vectors on the silicon
  tools/extract_weights.py   a torch-checkpoint reader that needs no torch
  tools/make_vectors.py      the real-model vectors and the expected results
  tools/golden_model.py      the reference implementation of the layer
  host/chipotle_jtag.cpp      the host driver: the transport + the test run
  host/build_chipotle_jtag.sh  build the driver against openFPGALoader
  asic/                      the ASIC lane (PhotonIP design output)
```

---

## 8. Reproducing it

On the host (`ssh piotro@host.docker.internal`):

```bash
cd /home/piotro/.jaisiu/workspace/chipotle

# 1. the vectors (needs the model checkpoint and numpy)
python3 tools/make_vectors.py /path/to/pytorch_model.bin --out build/vec

# 2. the simulation -- TB PASS, 12 checks, 0 errors
bash sim.sh

# 3. the bitstream
bash build.sh

# 4. the host driver (needs the openFPGALoader image)
docker run --rm -v /home/piotro/.jaisiu/workspace:/work \
    -v /home/piotro/tools/src/openFPGALoader:/ofl ofl:local \
    bash /work/chipotle/host/build_chipotle_jtag.sh

# 5. program the board and run the real model on the silicon
bash hw.sh all
```

`extract_weights.py` reads the checkpoint without torch on purpose: the container has
numpy but no torch, and a torch archive is a ZIP whose `data.pkl` is a pickle that
references tensor storage by key.  The tool walks the pickle's **opcode stream**
(`pickletools.genops`) with a small stack machine — no object is ever instantiated, so
no code from the checkpoint is executed — and rebuilds each tensor as a numpy view over
the storage bytes.
