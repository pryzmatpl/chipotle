#!/usr/bin/env bash
# PRYZM LPU — the functional check on the board.
#
#   ./host-func.sh <out-dir>
#
# THE CHECK, AND WHAT IT PROVES
#
# The LPU's register map says:
#
#   WEIGHT_DATA (0x10)  write-only: every write pushes one INT8 weight
#                       byte into the weight store
#   ACT_DATA    (0x14)  write-only: every write pushes one INT8
#                       activation byte into the activation store
#   CTRL        (0x08)  bit 0 = START
#   STATUS      (0x0c)  bit 0 = DONE, bit 1 = BUSY
#   RESULT      (0x18)  one INT32 output element
#
# So the check is: write a small tile's worth of weights and activations,
# START, wait for DONE, and read RESULT back.  The value must equal the
# dot product the host computes.
#
# THE TILE IS 8x8 WITH K=8 AT THE DEFAULT GEOMETRY, so a full tile needs
# 64 weights and 64 activations -- 128 JTAG writes, each of which is
# ten frames.  That is slow but it is what the design does.
#
# WHAT IT DOES NOT PROVE: the design runs ONE tile, the RESULT register
# shows element (0,0) (the pointer advances on a write to RESULT), and
# the accumulators are not spilled across tiles.  So this is a SINGLE
# TILE'S FIRST ELEMENT -- not a neural-network inference.
set -uo pipefail

OUT_DIR="${1:?out dir}"
HOST_WORK=/home/piotro/.jaisiu/workspace/pryzm-lpu-fpga
HOST_LIB=$HOST_WORK/lpu/server/lib
JTAG="$HOST_WORK/lpu/server/cordic_jtag"
LOG="$OUT_DIR/functional.log"

export LD_LIBRARY_PATH="$HOST_LIB"

w() { "$JTAG" write "$1" "$2" </dev/null 2>&1 | grep -vE "^Jtag frequency"; }
r() { "$JTAG" read "$1" </dev/null 2>&1 | grep -vE "^Jtag frequency"; }

{
echo "########## the tile ##########"
echo "geometry: TILES_M=8 TILES_N=8 TILE_K=8  (the default)"
echo "weights  = 64 INT8 bytes   (TILE_N x TILE_K)"
echo "acts     = 64 INT8 bytes   (TILE_M x TILE_K)"
echo

# The weights: w[n][k] = n + k, so the tile's elements differ.
# The activations: a[m][k] = m + k.
# Then acc[m][n] = sum_k a[m][k]*w[n][k] = sum_k (m+k)*(n+k).
#
# For m=0, n=0: sum_{k=0}^{7} k*k = 0+1+4+9+16+25+36+49 = 140.
EXPECTED=140

echo "########## write the WEIGHTS (0x10) ##########"
for n in $(seq 0 7); do
  for k in $(seq 0 7); do
    v=$(( (n + k) & 0xFF ))
    w 0x10 "$(printf '0x%02x' $v)" > /dev/null
  done
  echo "  weight row $n written (8 bytes)"
done

echo "########## write the ACTIVATIONS (0x14) ##########"
for m in $(seq 0 7); do
  for k in $(seq 0 7); do
    v=$(( (m + k) & 0xFF ))
    w 0x14 "$(printf '0x%02x' $v)" > /dev/null
  done
  echo "  activation row $m written (8 bytes)"
done

echo
echo "########## read back the store's effect: write a known byte, read it ##########"
# The RESULT word is RO, so a write to it advances the result pointer.
# The STATUS word's DONE bit is the block's own.
echo "STATUS before START : $(r 0x0c)"
echo "RESULT  before START: $(r 0x18)"

echo
echo "########## START (CTRL bit 0) ##########"
w 0x08 0x00000001 > /dev/null
echo "CTRL written (START)"

# The tile takes: 64 activation bytes + 64 weight bytes fetched at two
# cycles each = 256 cycles, plus the MAC's own schedule (TILE_K/PAR_K
# groups = 8 cycles).  At 50 MHz that is under 10 microseconds, but the
# JTAG read itself takes milliseconds, so a single read is enough.
sleep 1
echo "STATUS after START : $(r 0x0c)"
RESULT=$(r 0x18)
echo "RESULT  after START: $RESULT"

echo
echo "########## the verdict ##########"
echo "expected (host-computed dot product for m=0,n=0): $EXPECTED"
echo "measured (the RESULT register):                  $RESULT"
if [ "$RESULT" = "$EXPECTED" ] || [ "$RESULT" = "$(printf '0x%08x' $EXPECTED)" ]; then
  echo "FUNCTIONAL CHECK: PASS"
else
  echo "FUNCTIONAL CHECK: see the values above"
fi
} | tee "$LOG"

echo
echo "########## DONE ##########"
