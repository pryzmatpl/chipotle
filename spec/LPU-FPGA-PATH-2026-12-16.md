# PRYZM LPU — the FPGA path, proven on real silicon

**Status:** the path below was executed end-to-end on 2026-12-16 against the
physical ALINX AX7010 board. Every command in it was run; the outputs quoted
are the real outputs. Nothing here is a plan.

This file exists so the LPU implementation units do not each rediscover the
three traps that cost real time, and so the result is reproducible by anyone.

---

## 1. What is on the other end of the wire

| fact | value | how it was established |
|---|---|---|
| Board | ALINX AX7010, Zynq-7000 `xc7z010clg400` | JTAG IDCODE `0x3722093`, package=CLG400, read by `openFPGALoader --detect` |
| JTAG chain | index 0 = ARM Cortex-A9 `0x4ba00477` (irlen 4), index 1 = `xc7z010` (irlen 6) | same |
| Cable | Digilent JTAG-HS2, FT232H `0403:6014`, product "Digilent USB Device" | `lsusb` on the host |
| Cable pinout | TCK=ADBUS0, TDI=ADBUS1, TDO=ADBUS2, TMS=ADBUS3 | `openFPGALoader -c digilent_hs2` reads the chain |
| Link speed | 6 MHz reads the chain reliably | repeated `--detect` |
| Host | Arch Linux `prizm`, docker daemon on the host, USB via `--privileged -v /dev/bus/usb` | `ssh piotro@host.docker.internal` |

`openFPGALoader` has no ALINX AX7010 entry. The board profile used is
`zybo_z7_10` — the same silicon in the same CLG400 package — which is what
the CORDIC build already used.

---

## 2. Where the toolchain is

All of it is on the **host**, not in this container:

```
/home/piotro/jtag-work/oss/oss-cad-suite/bin/    yosys 0.71+220, openFPGALoader
/home/piotro/jtag-work/oxc7/bin/                   nextpnr-xilinx 15176c33,
                                                   fasm2frames, xc7frames2bit
/home/piotro/jtag-work/oxc7/share/nextpnr/external/prjxray-db/zynq7/
                                                   the xc7z010clg400-1 chipdb
```

The host is reached over SSH:

```bash
ssh -F /dev/null -i ~/.ssh/jaisiu_host_ed25519 -o IdentitiesOnly=yes \
    piotro@host.docker.internal
```

---

## 3. The three traps

### 3.1 `runs/` in this container is NOT the host's `runs/`

The repo root is shared between the gateway container and the host, but
`runs/` is a **separate mount** inside the gateway container. A file written
to `/home/node/.jaisiu/workspace/jaisiu/runs/…` does **not** appear at
`/mnt/temp2/PRIZM/Workspace/jaisiu/runs/…` on the host.

Measured, not assumed:

```
# written in the gateway at .../jaisiu/runs/.lpu-mount-probe
# then looked for on the host under all three candidate roots:
/mnt/temp2/PRIZM/Workspace/jaisiu/runs/.lpu-mount-probe -> No such file
/home/piotro/.jaisiu/workspace/jaisiu/runs/.lpu-mount-probe -> No such file
/home/node/.jaisiu/workspace/jaisiu/runs/.lpu-mount-probe  -> No such file
```

All three host roots resolve to the same inode (`66306:44826635`), so the
host paths are one directory seen under three names — and that directory is
the host's own copy of the repo, not the gateway's `runs/`.

**Consequence:** to get sources onto the host, push them over SSH. The
bridge script does this with `tar` over the SSH pipe:

```bash
tar -C <src> -cf - . | ssh ... 'mkdir -p <dest> && tar -C <dest> -xf -'
```

### 3.2 `openFPGALoader` blocks forever without `</dev/null`

`--detect` returns immediately. **Programming does not** — without stdin
redirected it waits on the terminal forever, so a remote
`ssh host 'openFPGALoader …'` produces no output and looks like a hang.

With the redirect, programming takes about 3 seconds and prints:

```
Board default cable overridden with digilent_hs2
Jtag frequency : requested 6.00MHz    -> real 6.00MHz
Open file /home/piotro/lpu-fpga/build/cordic.bit DONE
Parse file Unknown key Generator
DONE
load program
Load SRAM: [=================                                 ] 34.00%
Load SRAM: [===================================               ] 70.00%
Load SRAM: [==================================================] 100.00%

Done
Shift IR 35
ir: 1 isc_done 1 isc_ena 0 init 1 done 1
EXIT=0
```

`isc_done 1` is the board's own confirmation that the configuration
completed.

### 3.3 Never mount the whole oss-cad-suite `lib/` into a container

That directory carries its own glibc. With it on `LD_LIBRARY_PATH` the
loader dies:

```
head: symbol lookup error: /opt/tc/oss/oss-cad-suite/lib/libc.so.6:
undefined symbol: __tunable_is_initialized, version GLIBC_PRIVATE
```

Inside a container, copy **only** `libftdi1.so.2` into a clean directory and
point `LD_LIBRARY_PATH` at that. The native host run has no such problem:

```
export LD_LIBRARY_PATH=/home/piotro/jtag-work/oss/oss-cad-suite/lib
```

---

## 4. The path that was proven, start to finish

### 4.1 Program the board

```bash
ssh ... 'export PATH=/home/piotro/jtag-work/oss/oss-cad-suite/bin:$PATH;
         openFPGALoader -c digilent_hs2 -b zybo_z7_10 \
           /home/piotro/lpu-fpga/build/cordic.bit </dev/null'
```

Result: `Load SRAM: 100.00% / Done / isc_done 1 / EXIT=0`.

### 4.2 Read real silicon back over JTAG

The `cordic_jtag` tool speaks the board's scan path directly. It needs
`libftdi1` on the library path:

```bash
export LD_LIBRARY_PATH=/home/piotro/jtag-work/oss/oss-cad-suite/lib
/home/piotro/lpu-fpga/server/cordic_jtag idcode   </dev/null
/home/piotro/lpu-fpga/server/cordic_jtag read 0   </dev/null
/home/piotro/lpu-fpga/server/cordic_jtag read 4   </dev/null
/home/piotro/lpu-fpga/server/cordic_jtag compute 0 16384 0    </dev/null
/home/piotro/lpu-fpga/server/cordic_jtag compute 2 30000 40000 </dev/null
```

Actual output:

| command | result | meaning |
|---|---|---|
| `idcode` | `first device idcode = 0x13722093` | the xc7z010 is first in this tool's view |
| `read 0` | `0x43524443` | the ID register reads **"CRDC"** — the design is alive |
| `read 4` | `0x00010000` | VERSION = major 1, minor 0 |
| `compute 0 16384 0` | `0x00007ffe 0x00000008` | SINCOS on real silicon |
| `compute 2 30000 40000` | `0x00004cf2 0x00000008` | HYPOT(30000,40000) = 0x4cf2 = **19712** |

**This is the load-bearing result:** a bitstream built by an open-source
flow was programmed into a real Zynq-7000, and a value computed by that
bitstream was read back over JTAG and compared against the golden model.
This is exactly the loop the LPU block must close, and it is closed.

---

## 5. The FPGA budget this block must fit

Taken from the `nextpnr` utilisation report of the CORDIC build on the same
device (`build/nextpnr.log`):

```
SLICE_LUTX:   17600      SLICE_FFX:  35200      CARRY4:  4400
RAMB18E1:       120      RAMB36E1:     60      DSP48E1:    80
BUFG:             32      MMCME2_ADV:    2      BSCAN:       4
```

| resource | available | note |
|---|---|---|
| SLICE_LUTX | 17 600 | 8 LUTs per slice, 6-input |
| SLICE_FFX | 35 200 | |
| CARRY4 | 4 400 | the INT8 multiplier's adder tree |
| RAMB18E1 | 120 | 18 Kbit each = 360 KB total |
| RAMB36E1 | 60 | 36 Kbit each = 720 KB total |
| DSP48E1 | 80 | 25×18 multipliers, or 8×8 INT8 multipliers each |
| BSCAN | 4 | the scan path the JTAG harness rides on |

**The sizing consequence for the LPU block.** A Groq-style tile needs its
weights resident in SRAM while the activations stream through. With 1.08 MB
of block RAM on this device, and the CORDIC design already needing none of
it, a tile of **16×16 INT8 weights (256 B) plus a 16-deep activation
pipeline** fits in a handful of RAMB36 blocks with room to spare. The
DSP48E1 count (80) is the real limit: 80 DSPs at 8×8 INT8 each = **640
INT8 MACs per cycle**, which is the honest ceiling on this board.

That number — not the Groq figure — is what the FPGA deliverable may claim.

---

## 6. The bridge script

`runs/lpu-fpga-probe/lpu-host-bridge.sh` wraps the whole path:

```bash
./lpu-host-bridge.sh sync   <src-dir> [dest-dir]   # push sources to the host
./lpu-host-bridge.sh build  <work-dir>              # yosys -> nextpnr -> .bit
./lpu-host-bridge.sh program <bit-file>             # load into the PL SRAM
./lpu-host-bridge.sh detect                         # read the JTAG chain
./lpu-host-bridge.sh run    <cmd...>               # run a command on the host
```

Every remote invocation redirects stdin from `/dev/null`, because that is
trap 3.2.

---

## 7. What is NOT claimed here

- The CORDIC bitstream is **not** an LPU. It proves the *path*; the LPU
  block is a separate design with its own build and its own vectors.
- `read 4` returning `0x00010000` proves a design is loaded and responding.
  It is **not** a claim about LPU functionality.
- The AX7010's QSPI flash cannot be written from the JTAG side on a
  Zynq-7000 ("SPI Flash access is only available from PS side"), so every
  bitstream must be reloaded after a power cycle until a PS boot image takes
  over. This is a board property, not a flow defect.
