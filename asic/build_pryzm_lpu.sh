#!/usr/bin/env bash
# Build the PRYZM LPU bitstream for the ALINX AX7010 (Zynq-7000
# xc7z010-clg400).
#
#   ./build_pryzm_lpu.sh [DEVICE] [FREQ_MHZ]
#
#   DEVICE   the full part name, default xc7z010clg400-1
#   FREQ_MHZ the target clock, default 50
#
# THE FLOW IS THE CORDIC'S, UNCHANGED — four steps:
#
#   yosys          -> build/pryzm_lpu.json   (the netlist)
#   nextpnr-xilinx -> build/pryzm_lpu.fasm   (place & route)
#                    + build/pryzm_lpu_report.json (utilisation + fmax)
#   fasm2frames    -> build/pryzm_lpu.frames (the configuration frames)
#   xc7frames2bit  -> build/pryzm_lpu.bit    (the bitstream to load over JTAG)
#
# THE OUTPUTS ARE NAMED DIFFERENTLY FROM THE CORDIC'S ON PURPOSE.
# `build/cordic.*` is the BASELINE the acceptance criteria measure the
# LPU against: if this script wrote over it, the delta would be
# unmeasurable.  The CORDIC's build/ files are never read, written or
# removed by this script.
#
# nextpnr-xilinx finds the prjxray chipdb through a path relative to its
# own executable, so it must be run from the toolchain's own prefix.
#
# THE ROUTER CHOICE IS NOT COSMETIC.  With all 24 of the host's cores
# nextpnr dies part way through the routing with no error message, and
# router1 died the same way further along.  Four threads with router2 and
# the heap placer routes the same design without trouble.
#
# Run it on the HOST:
#   ./build_pryzm_lpu.sh
set -euo pipefail

DEVICE="${1:-xc7z010clg400-1}"
FREQ="${2:-50}"
TOP="pryzm_lpu_top_jtag_x"

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

TOOLCHAIN="${OPENXC7_HOME:-/home/piotro/jtag-work/oxc7}"
OSS="${OSS_HOME:-/home/piotro/jtag-work/oss/oss-cad-suite}"
DB_ROOT="$TOOLCHAIN/share/nextpnr/external/prjxray-db/zynq7"
PART_DIR="$DB_ROOT/$DEVICE"

mkdir -p build

# Only the LPU's own outputs are removed.  The CORDIC's files are left
# alone: they are the baseline.
rm -f build/pryzm_lpu.json build/pryzm_lpu_synth.v build/pryzm_lpu.fasm \
      build/pryzm_lpu.frames build/pryzm_lpu.bit build/nextpnr_pryzm_lpu.log \
      build/pryzm_lpu_report.json build/yosys_pryzm_lpu.log

echo "=== 1/4 synthesis ==="
export PATH="$OSS/bin:$PATH"
yosys -p "script synth/pryzm_lpu.ys" > build/yosys_pryzm_lpu.log 2>&1
echo "yosys exit=$?"
echo "--- the pre-PnR cell census (yosys stat) ---"
grep -A 40 "Printing statistics" build/yosys_pryzm_lpu.log | tail -45

echo "=== 2/4 place and route (nextpnr-xilinx) ==="
rm -f "$HERE/build/nextpnr_pryzm_lpu.log"
( cd "$TOOLCHAIN" && ./bin/nextpnr-xilinx \
    --json "$HERE/build/pryzm_lpu.json" \
    --top "$TOP" \
    --device "$DEVICE" \
    -o "xdc=$HERE/synth/pryzm_lpu.xdc" \
    -o "fasm=$HERE/build/pryzm_lpu.fasm" \
    --report "$HERE/build/pryzm_lpu_report.json" \
    --freq "$FREQ" \
    --threads "${NPNR_THREADS:-4}" \
    --placer heap \
    --router "${NPNR_ROUTER:-router2}" \
    > "$HERE/build/nextpnr_pryzm_lpu.log" 2>&1 )
echo "nextpnr exit=$?"
echo "--- device utilisation (from the log) ---"
grep -E "Device utilisation:" -A 40 "$HERE/build/nextpnr_pryzm_lpu.log" | head -45
echo "--- fmax ---"
grep -iE "Max frequency|Max delay" "$HERE/build/nextpnr_pryzm_lpu.log" | head -10

echo "=== 3/4 frames (fasm2frames) ==="
# fasm2frames writes the frames to stdout.
( cd "$TOOLCHAIN" && ./bin/fasm2frames \
    --part "$DEVICE" \
    --db-root "$DB_ROOT" \
    "$HERE/build/pryzm_lpu.fasm" > "$HERE/build/pryzm_lpu.frames" )

echo "=== 4/4 bitstream (xc7frames2bit) ==="
( cd "$TOOLCHAIN" && ./bin/xc7frames2bit \
    --part_name "$DEVICE" \
    --part_file "$PART_DIR/part.yaml" \
    --frm_file "$HERE/build/pryzm_lpu.frames" \
    --output_file "$HERE/build/pryzm_lpu.bit" )

echo "=== report ==="
ls -la "$HERE/build/"
echo
echo "bitstream: $HERE/build/pryzm_lpu.bit"
echo "report:    $HERE/build/pryzm_lpu_report.json"
