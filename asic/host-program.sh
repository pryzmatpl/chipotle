#!/usr/bin/env bash
# PRYZM LPU — the FPGA board check: program the board and read the
# registers back.
#
#   ./host-program.sh <out-dir>
#
# THE OUT-DIR HOLDs `pryzm_lpu.bit` (the bitstream this build produced)
# and the logs this script writes.
#
# THIS SCRIPT RUNS ON THE HOST, not from the gateway.  The board, the
# cable and the toolchain are all on the host, and the host's own JTAG
# harness (`cordic_jtag`) is a native binary linked against the host's
# libftdi1.  Running it from the gateway would need the container and
# the library shim; running it on the host needs neither.
#
# (The first version of this script SSHed from the host to the host,
# which fails with "Could not resolve hostname host.docker.internal" --
# the gateway's name does not resolve inside the host's own namespace.
# That is recorded here so the next person does not repeat it.)
#
# TRAP 2 (the IR §5.2): `openFPGALoader` BLOCKS FOREVER on the programming
# step without `</dev/null` on stdin.  Every call here closes stdin.
set -uo pipefail

OUT_DIR="${1:?out dir}"
HOST_WORK=/home/piotro/.jaisiu/workspace/pryzm-lpu-fpga
HOST_LIB=$HOST_WORK/lpu/server/lib
OSS=/home/piotro/jtag-work/oss/oss-cad-suite
CABLE=digilent_hs2
BOARD=zybo_z7_10

export PATH="$OSS/bin:$PATH"

mkdir -p "$OUT_DIR"

echo "########## 1/4 the chain BEFORE programming ##########"
openFPGALoader -c "$CABLE" --detect </dev/null | tee "$OUT_DIR/idcode-before.log"

echo
echo "########## 2/4 program the board ##########"
openFPGALoader -c "$CABLE" -b "$BOARD" "$HOST_WORK/out/pryzm_lpu.bit" </dev/null \
  | tee "$OUT_DIR/program.log"

echo
echo "########## 3/4 the chain AFTER programming ##########"
openFPGALoader -c "$CABLE" --detect </dev/null | tee "$OUT_DIR/idcode.log"

echo
echo "########## 4/4 the LPU's registers ##########"
# The host's own JTAG harness reads the register file over the BSCANE2
# scan path.  It needs the libftdi shim on LD_LIBRARY_PATH.
#
# The read sequence is the harness's: `read <byte-offset>`, and the
# harness divides the offset by four to get the word index
# (`cordic_jtag.cpp:264`).
for reg in 0x00 0x04 0x08 0x0c 0x18; do
  echo "--- read $reg ---"
  LD_LIBRARY_PATH="$HOST_LIB" "$HOST_WORK/lpu/server/cordic_jtag" read "$reg" \
    2>&1 | tee -a "$OUT_DIR/register-read.log"
done

echo
echo "########## the artefacts ##########"
ls -la "$OUT_DIR"
echo "########## DONE ##########"
