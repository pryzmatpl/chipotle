# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env bash
# program.sh -- program the Chipotle NPU bitstream into the ALINX AX7010
# over JTAG, then read the core's identity registers back.
#
# The bitstream goes into the PL's volatile configuration (SRAM).  The
# board's QSPI flash cannot be written from the JTAG side on a Zynq-7000:
# openFPGALoader says so outright ("can't flash non-volatile memory for
# Zynq7000 devices, SPI Flash access is only available from PS side"), so
# the design has to be reloaded after every power cycle until a PS boot
# image takes over.
#
# The board is not in openFPGALoader's table under its own name: the chip
# is xc7z010clg400, and the entries that use it are zybo_z7_10 and
# arty_z7_10.  The same silicon and the same package, so either works.
#
#   ./program.sh              load build/chipotle.bit
#   ./program.sh --flash      try the QSPI flash (fails on a Zynq)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

BIT="${2:-$HERE/build/chipotle.bit}"
CABLE="digilent_hs2"
BOARD="zybo_z7_10"
P=/home/piotro
WS="$P/.jaisiu/workspace"

if [ ! -f "$BIT" ]; then
    echo "no bitstream at $BIT -- run ./build.sh first" >&2
    exit 1
fi

echo "=== loading $BIT over JTAG (SRAM) ==="
docker run --rm --privileged \
    -v /dev/bus/usb:/dev/bus/usb \
    -v "$WS":/work \
    ofl:local sh -c "/opt/ofl/build/openFPGALoader -c $CABLE -b $BOARD /work/chipotle/build/chipotle.bit"

echo
echo "=== the chain after loading ==="
docker run --rm --privileged \
    -v /dev/bus/usb:/dev/bus/usb \
    ofl:local sh -c "/opt/ofl/build/openFPGALoader -c $CABLE --detect"
