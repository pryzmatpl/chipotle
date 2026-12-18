#!/usr/bin/env bash
# Host-side build driver for the PRYZM LPU FPGA bitstream.
#
# This file exists so the build runs from ONE script on the host: the
# gateway sends the sources over SSH with tar, then runs this.  Nothing
# is bind-mounted, because the host's docker daemon resolves bind-mount
# sources in the HOST's namespace and creates a missing source as a
# root-owned empty directory (the IR §4.1 trap).
#
#   ./host-build.sh <lpu-dir> <out-dir>
#
# The lpu-dir holds the LPU's sources, synth/pryzm_lpu.ys and
# synth/pryzm_lpu.xdc.  The out-dir receives the bitstream, the report and
# the logs.
set -euo pipefail

LPU_DIR="${1:?lpu dir}"
OUT_DIR="${2:?out dir}"

OSS=/home/piotro/jtag-work/oss/oss-cad-suite
TOOLCHAIN=/home/piotro/jtag-work/oxc7
DEVICE="${DEVICE:-xc7z010clg400-1}"
FREQ="${FREQ:-50}"
TOP=pryzm_lpu_top_jtag_x

DB_ROOT="$TOOLCHAIN/share/nextpnr/external/prjxray-db/zynq7"
PART_DIR="$DB_ROOT/$DEVICE"

export PATH="$OSS/bin:$TOOLCHAIN/bin:$PATH"

mkdir -p "$OUT_DIR"
cd "$LPU_DIR"

echo "########## toolchain ##########"
echo "--- yosys ---"
yosys -V
echo "--- nextpnr-xilinx ---"
"$TOOLCHAIN/bin/nextpnr-xilinx" --version 2>&1 | head -2
echo "--- openFPGALoader ---"
openFPGALoader --version 2>&1 | head -2
echo

echo "########## 1/4 synthesis ##########"
mkdir -p build
rm -f build/pryzm_lpu.json build/pryzm_lpu_synth.v
yosys -p "script synth/pryzm_lpu.ys" > "$OUT_DIR/yosys_pryzm_lpu.log" 2>&1
echo "yosys exit=$?"
# The census is printed for the reader.  A grep that finds nothing must
# NOT abort the script: `set -e` plus a non-matching grep is a silent
# early exit, which is exactly what happened on the first run.
echo "--- the pre-PnR cell census ---"
sed -n '/Printing statistics/,$p' "$OUT_DIR/yosys_pryzm_lpu.log" | grep -E "^ *[0-9]+ +[A-Z]" || true
echo

echo "########## 2/4 place and route ##########"
rm -f "$OUT_DIR/nextpnr_pryzm_lpu.log"
( cd "$TOOLCHAIN" && ./bin/nextpnr-xilinx \
    --json "$LPU_DIR/build/pryzm_lpu.json" \
    --top "$TOP" \
    --device "$DEVICE" \
    -o "xdc=$LPU_DIR/synth/pryzm_lpu.xdc" \
    -o "fasm=$LPU_DIR/build/pryzm_lpu.fasm" \
    --report "$OUT_DIR/pryzm_lpu_report.json" \
    --freq "$FREQ" \
    --threads 4 \
    --placer heap \
    --router router2 \
    > "$OUT_DIR/nextpnr_pryzm_lpu.log" 2>&1 )
echo "nextpnr exit=$?"
echo "--- device utilisation ---"
sed -n '/Device utilisation:/,/^Info: Placed/p' "$OUT_DIR/nextpnr_pryzm_lpu.log" | head -45 || true
echo "--- fmax ---"
grep -iE "Max frequency for clock|Max delay" "$OUT_DIR/nextpnr_pryzm_lpu.log" | head -10 || true
echo

echo "########## 3/4 frames ##########"
( cd "$TOOLCHAIN" && ./bin/fasm2frames \
    --part "$DEVICE" \
    --db-root "$DB_ROOT" \
    "$LPU_DIR/build/pryzm_lpu.fasm" > "$LPU_DIR/build/pryzm_lpu.frames" )
echo "fasm2frames exit=$?"

echo "########## 4/4 bitstream ##########"
( cd "$TOOLCHAIN" && ./bin/xc7frames2bit \
    --part_name "$DEVICE" \
    --part_file "$PART_DIR/part.yaml" \
    --frm_file "$LPU_DIR/build/pryzm_lpu.frames" \
    --output_file "$LPU_DIR/build/pryzm_lpu.bit" )
echo "xc7frames2bit exit=$?"

cp "$LPU_DIR/build/pryzm_lpu.bit" "$OUT_DIR/pryzm_lpu.bit"
cp "$LPU_DIR/build/pryzm_lpu.fasm" "$OUT_DIR/pryzm_lpu.fasm"
cp "$LPU_DIR/build/pryzm_lpu.frames" "$OUT_DIR/pryzm_lpu.frames"

echo "########## artefacts ##########"
ls -la "$OUT_DIR"
sha256sum "$OUT_DIR/pryzm_lpu.bit" "$OUT_DIR/pryzm_lpu.fasm" "$OUT_DIR/pryzm_lpu.frames"
echo "########## DONE ##########"
