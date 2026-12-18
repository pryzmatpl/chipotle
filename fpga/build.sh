# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env bash
# build.sh -- build the Chipotle NPU bitstream for the ALINX AX7010
# (Zynq-7000 xc7z010-clg400).
#
#   ./build.sh [DEVICE] [FREQ_MHZ]
#
#   DEVICE   the full part name, default xc7z010clg400-1
#   FREQ_MHZ the target clock, default 50
#
# The flow is the open one (no Vivado):
#
#   yosys          -> build/chipotle.json   (the netlist)
#   nextpnr-xilinx -> build/chipotle.fasm  (place & route) + build/report.json
#   fasm2frames    -> build/chipotle.frames (the configuration frames)
#   xc7frames2bit  -> build/chipotle.bit   (the bitstream to load over JTAG)
#
# The nextpnr-xilinx invocation is the canonical one from the openXC7
# distribution README:
#
#   nextpnr-xilinx --device <part> -o xdc=<file> -o fasm=<file> \
#                   --json <netlist> --report <report>
#
# Note that the FASM and the XDC come out of -o, NOT from --write (which
# writes JSON) and not from --fasm (which does not exist).
#
# The toolchain is the openXC7 distribution package, unpacked on the host
# at $OPENXC7_HOME.  It is a self-contained Nix bundle, so it is run
# directly rather than in a container.  yosys comes from the OSS CAD
# Suite.
#
# Run it on the host:
#   bash /home/piotro/.jaisiu/workspace/chipotle/build.sh
set -euo pipefail

DEVICE="${1:-xc7z010clg400-1}"
FREQ="${2:-50}"
TOP="chipotle_top_jtag_x"

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

TOOLCHAIN="${OPENXC7_HOME:-/home/piotro/jtag-work/oxc7}"
DB_ROOT="$TOOLCHAIN/share/nextpnr/external/prjxray-db/zynq7"
PART_DIR="$DB_ROOT/$DEVICE"

mkdir -p build

# Some of the files in build/ may have been written by a container run and
# are owned by root, which the host-side tool cannot overwrite.  They are
# removed here so the build starts from a clean directory.
rm -f build/chipotle.json build/chipotle_synth.v build/chipotle.fasm \
      build/chipotle.frames build/chipotle.bit build/nextpnr.log \
      build/report.json build/yosys.log

echo "=== 1/4 synthesis ==="
export PATH="${OSS_HOME:-/home/piotro/jtag-work/oss/oss-cad-suite}/bin:$PATH"
export CELLS_LIB="${OSS_HOME:-/home/piotro/jtag-work/oss/oss-cad-suite}/share/yosys/xilinx/cells_xtra.v"
yosys -q -p "script synth/synth.ys" > build/yosys.log 2>&1 || {
    echo "SYNTHESIS FAILED -- see build/yosys.log" >&2
    tail -30 build/yosys.log >&2
    exit 1
}
tail -20 build/yosys.log

echo
echo "=== 2/4 place & route ==="
# nextpnr-xilinx finds the chipdb through a path relative to the
# executable, so it must be run from the toolchain's own prefix.
rm -f "$HERE/build/nextpnr.log"
( cd "$TOOLCHAIN" && ./bin/nextpnr-xilinx \
    --json "$HERE/build/chipotle.json" \
    --top "$TOP" \
    --device "$DEVICE" \
    -o "xdc=$HERE/synth/chipotle.xdc" \
    -o "fasm=$HERE/build/chipotle.fasm" \
    --report "$HERE/build/report.json" \
    --freq "$FREQ" \
    --threads "${NPNR_THREADS:-4}" \
    --placer heap \
    --router "${NPNR_ROUTER:-router2}" \
    > "$HERE/build/nextpnr.log" 2>&1 ) || {
        echo "PLACE & ROUTE FAILED -- see build/nextpnr.log" >&2
        tail -40 "$HERE/build/nextpnr.log" >&2
        exit 1
    }
tail -30 "$HERE/build/nextpnr.log"

echo
echo "=== 3/4 frames (fasm2frames) ==="
# fasm2frames writes the frames to stdout.
( cd "$TOOLCHAIN" && ./bin/fasm2frames \
    --part "$DEVICE" \
    --db-root "$DB_ROOT" \
    "$HERE/build/chipotle.fasm" > "$HERE/build/chipotle.frames" )

echo
echo "=== 4/4 bitstream (xc7frames2bit) ==="
( cd "$TOOLCHAIN" && ./bin/xc7frames2bit \
    --part_name "$DEVICE" \
    --part_file "$PART_DIR/part.yaml" \
    --frm_file "$HERE/build/chipotle.frames" \
    --output_file "$HERE/build/chipotle.bit" )

echo
echo "=== report ==="
ls -la "$HERE/build/"
echo
echo "bitstream: $HERE/build/chipotle.bit"
