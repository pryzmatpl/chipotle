# PRYZM LPU — an INT8 inference accelerator, open-sourced

**A weight-stationary INT8 systolic GEMM engine that computes a real neural
network's layer *bit-exactly* on real silicon.**

The FPGA lane is **measured**: it was programmed into an ALINX AX7010
(Zynq-7000 `xc7z010`) over JTAG and it reproduces TinyStories-1M layer 0's
64-term dot product exactly — every lane, every bit.

The ASIC lane is **designed and floorplanned**, and its place-and-route was
**refused by the flow** for exceeding this machine's memory budget. That is
stated, not hidden. Section 5 lists exactly what is and is not proven.

```
   activations (INT8)  ──▶  ─────────────┐
                                       ▼
                        ┌──────────────────────────┐
                        │  weight-stationary        │
   weights (INT8)  ──▶  │  4 x 8 systolic array     │  ──▶ INT32 lane accumulators
                        │  PE(r,l) holds w[r][l]    │
                        └──────────────────────────┘
```

---

## 1. What it is

The design follows the matrix engine of OpenAI's **Jalapeño** inference ASIC
(Hot Chips 2026), which per the SemiAnalysis write-up *"uses MXFP numerical
formats and a weight-stationary systolic array"*.

The weight-stationary part is the idea worth copying: the **weights stay
resident in the processing elements** while the activations stream through, so
the weight file is read from memory once per layer rather than once per token.

This project reduces that idea to something that fits on an FPGA, and then
carries it all the way to something that runs and can be checked against a
reference implementation bit-for-bit.

| property | value |
|---|---|
| array geometry (FPGA) | 4 lanes x 8 reduction elements = 32 INT8 multipliers |
| array geometry (ASIC) | 64 x 64 = 4096 INT8 MACs |
| data path | weight-stationary systolic |
| accumulator | **INT32, exact** — one term is at most `127*127 = 16129` |
| wave latency | `DEPTH + LANES` clock cycles per tile |
| I/O | a BSCANE2 scan path — **39-bit frames over JTAG**, no PS software needed |
| licence | Apache-2.0 |

**The accumulator is exact, so the hardware is compared bit-exactly against the
reference.** There is no tolerance to argue about: `607` is `607`, or the run
failed.

---

## 2. What is proven, and how

| claim | tier | evidence |
|---|---|---|
| the core is bit-exact vs the reference model, in simulation | **measured** | `evidence/tb-core.log` — TB PASS, 12 checks, 0 errors |
| the scan path's bit layout is correct | **measured** | `evidence/tb-core.log` — the scan TB: 3 checks, 0 errors |
| the core is bit-exact vs the reference model, **on silicon** | **measured** | `evidence/hw-run.log` — HW PASS, 0 errors, all 4 lanes |
| the bitstream builds and meets timing | **measured** | `evidence/nextpnr.log` — 150.58 MHz vs a 50 MHz constraint, PASS |
| the resources used | **measured** | `evidence/nextpnr-report.json` — 32 DSP48E1 (40%), 1914 FF (5%) |
| the JTAG transport | **measured** | `evidence/hw-run.log` — the ID register reads `0x43485054` |
| **the ASIC synthesises to the foundry's own standard cells** | **measured** | `evidence/asic-synthesis.log` — Yosys 0.46 → SG13G2, per-block netlists |
| the ASIC floorplan | **measured** (the floorplan) | `evidence/asic-floorplan.json` |
| the ASIC place & route | **NOT RUN** | the flow refused it — section 5 |
| the ASIC DRC / LVS / STA | **NOT RUN** | needs a die this machine can route |
| power, and throughput at chip scale | **absent** | would need a taped-out part |
| the model's attention, softmax, KV cache, residual stream | **absent** | this block is a GEMM engine; the host does the rest in software |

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

(The negative lane values are the INT32 accumulator's two's-complement
encoding.  That is what the hardware returns and what the reference compares
against.)

---

## 3. The repository layout

```
rtl/chipotle_core_x.v       the INT8 weight-stationary systolic array
rtl/chipotle_scan_x.v       the BSCANE2 scan path (39-bit frames)
rtl/chipotle_top_jtag_x.v   the bare-board top level (clock, reset, 2 LEDs)
tb/tb_chipotle_core.v       the testbench: real-model vectors, bit-exact checks
tb/tb_chipotle_scan.v       the scan path's testbench
tb/bscan_stub.v             the behavioural BSCANE2, for simulation
tb/bscan_tap.v              the shared TAP model
synth/synth.ys              the yosys script
synth/chipotle.xdc          the board's pins and the clock constraint
tools/extract_weights.py    a torch-checkpoint reader that needs no torch
tools/make_vectors.py       the real-model vectors and the expected results
tools/golden_model.py       the reference implementation of the layer
host/chipotle_jtag.cpp       the host driver: the transport and the test run
host/build_chipotle_jtag.sh build the driver against openFPGALoader
build.sh                    yosys -> nextpnr -> fasm2frames -> xc7frames2bit
sim.sh                      iverilog: build and run the testbenches
program.sh                  load the bitstream over JTAG
hw.sh                       program, then run the vectors on the silicon
asic.sh                     the IHP SG13G2 flow, stage by stage
docs/CHIP-DESIGN.md         the full design document, with the timing derivation
evidence/                   the logs and artefacts behind every claim above
```

---

## 4. Building and running it

### The tools

| tool | version | why |
|---|---|---|
| yosys | 0.71+220 (OSS CAD Suite) | synthesis — **no vendor tools** |
| nextpnr-xilinx | 15176c33 (openXC7) | place & route |
| fasm2frames, xc7frames2bit | openXC7 / Project X-Ray | the bitstream |
| iverilog | 14.0 | the simulation |
| openFPGALoader | — | JTAG programming and the host's cable driver |
| OpenROAD + KLayout | — | the ASIC lane |

Vivado is **not** required and is not installed on the machine this was built on.

### The simulation

```bash
bash sim.sh
```

```
=== tb_chipotle_core: LANES=4 DEPTH=8 ===
  ok: loaded real-model vectors from build/vec/
  ok: ID = 0x43485054
  ok: CFG = 0x000c0804 (lanes=4 depth=8 wave=12 cycles)
  ok: weight checksum = 0x0000000a
    [wave] counter 0 -> 1 after 12 waits
  ok: lane 0 = 607
  ...
=== 12 checks, 0 errors ===
TB PASS
```

### The bitstream

```bash
bash build.sh
```

produces `build/chipotle.bit`.

### The silicon

```bash
# the host driver (needs the openFPGALoader image)
docker run --rm -v "$PWD/..:/work" -v /path/to/openFPGALoader:/ofl ofl:local \
    bash /work/pryzm-lpu/host/build_chipotle_jtag.sh

# program the board and run the real model on it
bash hw.sh all
```

`hw.sh` loads the bitstream over JTAG, reads the identity registers back, and
then runs the real-model vectors, comparing every lane against the committed
expectations.

### The ASIC lane

```bash
bash asic.sh budget     # the flow's own prediction for this die
bash asic.sh synth      # synthesis to SG13G2 standard cells
bash asic.sh place      # placement + CTS
...
```

The PDK is mounted, not redistributed:

```bash
docker run --rm -v "$RUN":/work -v /path/to/IHP-Open-PDK:/pdk -w /work \
    --entrypoint bash -e PDK_ROOT=/pdk \
    ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23 -lc "bash harden/synth.sh"
```

---

## 5. What is NOT proven

This is the part that matters. Nothing below is claimed as done.

### The ASIC lane refused to run, honestly

The ASIC design **does** synthesise: Yosys 0.46 mapped the whole device onto
IHP SG13G2's own standard cells, and the flow's per-block netlists came out
with the hierarchy intact — `u_cpu`, `u_npu`, `u_npu_sram`, `u_npu_tile_sram`,
`u_sram`, `u_rom`, `u_xbar`, `u_ddr` (see `evidence/asic-synthesis.log`).

What could not run is the **place and route**, and the flow refused it before
starting, and said why:

```
P&R budget for a 76.99 mm2 die with 1072826 cells:
  estimated wall time   2798.6 h
  estimated peak memory 2039108 MB of 112650 MB
  VERDICT               REFUSED - ... over this machine's budget
```

The machine has **110 GB of RAM and 24 cores**. The flow's own calibration —
from its own measured runs — puts the router's memory as quadratic in the die
area, so a 77 mm² die needs about 2 TB.

| configuration | die area | cells | predicted memory | verdict |
|---|---|---|---|---|
| 64x64 NPU (the profile's default) | 76.99 mm² | 1 072 826 | 2 039 108 MB | refused |
| 32x32 NPU, 32 KiB system SRAM | 50.83 mm² | 708 274 | 913 724 MB | refused |

The die's **height** (14.95 mm) is set by the stack of 8192x32 SRAM macros, and
the profile's memory sizing is fixed, so shrinking the array alone does not
shrink the die enough. The flow's own budget model puts the limit at
**16.47 mm²** for this machine — which means the memory sizing has to change,
not just the array geometry.

**This is a real, unresolved blocker and it is not papered over.** The ASIC
lane is designed and floorplanned; it is not placed, routed or signed off.

Synthesis, placement and the signoff decks do not need the router's memory, so
they can be run stage by stage (`asic.sh`), and each stage's own artefacts are
the evidence. What cannot be run on this machine is the routing of a die this
size.

### The FPGA array is 4x8 and not 8x8

The core is parameterised; the FPGA lane uses 4 lanes x 8 reduction elements
and the ASIC lane uses 64x64. The reason is measured, not aesthetic. At 8x8,
yosys mapped the multipliers onto **64 of the xc7z010's 80 DSP48E1 blocks**
(80% of the device), and:

* the `heap` placer left **13 208 overused wires** after placement, and the
  router stalled on iteration 1;
* the `sa` placer converged the wirelength from 1 008 282 to 587 564 but then
  **failed to legalise a carry chain**;
* the `heap` placer with `router1` met timing at **171.97 MHz** but was still
  routing 33 947 of 38 302 arcs after two hours.

At 4x8 the array uses 32 DSP48E1 blocks and the build finishes with timing at
**150.58 MHz**. The architecture is identical — the same systolic wavefront, the
same exact INT32 accumulator, the same tile protocol — only the geometry
changes.

### The rest of the gaps

| item | state |
|---|---|
| the model's attention, softmax, KV cache, residual stream | **not implemented** — this is a GEMM engine; the host does the rest in software |
| the FPGA run's throughput as a *compute* number | the 2.5 s is JTAG-transport-bound; the PS would read the accumulators over AXI |
| power | not measured |
| tape-out | not claimed — it needs a human sign-off release |

---

## 6. The timing, worked out

The systolic array is not "obviously right"; the wavefront was derived and then
checked against the simulation's cycle counter.

Let the wave start at cycle 0.

* The activation `a[r]` enters column 0 of row r during cycle r. It is
  registered, so it occupies `PE(r,0)` during cycle `r+1` and `PE(r,l)` during
  cycle `r+1+l`.
* `prod[r][l] = a[r] * w[r][l]` is therefore non-zero exactly during cycle
  `r+1+l`.
* The partial sum at `PE(r,l)` is `ps[r][l] <= ps[r-1][l] + prod[r][l]`, with
  `ps[-1][l] == 0`. Row 0 **overwrites** (nothing above it to add); every other
  row accumulates.
* So the contribution of row `r'` reaches the bottom row at cycle `r'+l+2`, and
  `ps[DEPTH-1][l]` holds the **complete** sum during cycle `DEPTH+l+1`.
* Lane `l` therefore captures on the edge that ends cycle `DEPTH+l+1`. The last
  lane (`LANES-1`) completes at cycle `DEPTH+LANES`, the last cycle of the wave.

For `DEPTH=8, LANES=4` that is **12 cycles per tile**. The testbench measures
exactly that, and the 8-wave run produces the model's real 64-term dot product.

**Critical path:** one 8x8 multiply (register to register) and one 32-bit add.
The rows are independent and every row's adder is registered, so the array is
not a long combinational chain — which is the entire point of a systolic layout.

---

## 7. The register map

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

**The completion signal is the counter in STATUS[31:16], not the VALID flag.**
VALID is a level that stays high after a wave until the next one starts, and
the host cannot observe its clear-then-set window: a register read over JTAG
costs about 1.75 ms, while the wave finishes in a few hundred nanoseconds. A
counter cannot be missed — if it changed, a wave completed.

---

## 8. The scan protocol, and two traps

The core is reached over the **BSCANE2 scan path**, so no PS software is needed:
the host shifts 39-bit frames in and out over the board's JTAG chain.

The host driver (`host/chipotle_jtag.cpp`) links against **openFPGALoader's own
`Jtag` class**, so the MPSSE work is the code that already reads this board's
chain. Both traps below were found by measurement, not by reading:

* **The chain order is `TDI -> [the PL] -> [the ARM DAP] -> TDO`** — the PL is
  nearest TDI. Another host in the same project assumed the opposite and read
  **all-ones** on this board. `jtag->device_select(1)` gets it right, because
  that is the order openFPGALoader's own device detection finds.
* **The frame is 39 bits, not 40**, and the ARM's bypass bit goes *after* the
  frame. The CAPTURE at the start of a frame takes the place of the frame's
  first shift, so only 39 of the frame's bits reach the register. The value
  comes back at bits 5..36 of the shifted-out word.

The frame is packed LSB first:

```
  bit 0       the write flag (1 = write)
  bits 4:1    the register index
  bits 36:5   the data
```

A read is ten frames: eight address frames (the design latches the address out
of every frame it is sent, so they repeat it), then a capture frame, then the
frame that reads the value out.

---

## 9. Reproducing the model vectors

`tools/extract_weights.py` reads a torch checkpoint **without torch**, on
purpose: the build container has numpy but no torch. A torch archive is a ZIP
whose `data.pkl` is a pickle that references tensor storage by key. The tool
walks the pickle's **opcode stream** (`pickletools.genops`) with a small stack
machine — no object is ever instantiated, so no code from the checkpoint is
executed — and rebuilds each tensor as a numpy view over the storage bytes.

```bash
python3 tools/extract_weights.py pytorch_model.bin --out build/weights
python3 tools/make_vectors.py pytorch_model.bin --out build/vec
```

`make_vectors.py` writes the tiles, the activations, the expected accumulators
and the fp32 reference, and prints the quantisation error and the cosine
similarity against the model's own fp32 output.

The derived vectors are committed under `evidence/`, so the hardware test runs
**without the checkpoint** — the expected accumulators are the contract, and
the hardware is compared against them.

---

## 10. Licence

Apache-2.0. See `LICENSE` and `NOTICE` (which lists the third-party material
that is fetched at build time rather than shipped here).
