# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env bash
# hw.sh -- the board half of the Chipotle lane.
#
# It programs the bitstream into the ALINX AX7010 over JTAG and runs the
# real-model vectors on the silicon.
#
#   bash hw.sh program      load the bitstream and read the identity back
#   bash hw.sh run          run the vectors and compare to the reference
#   bash hw.sh all          program, then run
#
# Run it on the host (where the docker daemon and the USB device are):
#   bash /home/piotro/.jaisiu/workspace/chipotle/hw.sh all
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

P=/home/piotro
WS="$P/.jaisiu/workspace"
BIT="${CHIPOTLE_BIT:-$HERE/build/chipotle.bit}"
VEC="${CHIPOTLE_VEC:-$HERE/build/vec}"

CABLE="digilent_hs2"
BOARD="zybo_z7_10"

# The driver needs the USB device, and the openFPGALoader image has it, so
# everything that touches the cable runs in that container.
run_in_cable() {
    docker run --rm --privileged \
        -v /dev/bus/usb:/dev/bus/usb \
        -v "$WS":/work \
        ofl:local sh -c "$1"
}

do_program() {
    if [ ! -f "$BIT" ]; then
        echo "no bitstream at $BIT -- run ./build.sh first" >&2
        exit 1
    fi
    echo "=== loading $(basename "$BIT") over JTAG (SRAM) ==="
    run_in_cable "/opt/ofl/build/openFPGALoader -c $CABLE -b $BOARD /work/chipotle/build/$(basename "$BIT")" || {
        echo "PROGRAMMING FAILED" >&2
        exit 1
    }

    echo
    echo "=== the chain after loading ==="
    run_in_cable "/opt/ofl/build/openFPGALoader -c $CABLE --detect"

    echo
    echo "=== the core's identity registers ==="
    run_in_cable "cd /work/chipotle/host && ./chipotle_jtag read 0x0 && echo '(expect 0x43485054 = CHPT)'"
}

do_run() {
    echo "=== the real TinyStories-1M vectors on the silicon ==="
    run_in_cable "cd /work/chipotle/host && ./chipotle_jtag run /work/chipotle/build/vec"
}

case "${1:-all}" in
    program) do_program ;;
    run) do_run ;;
    all) do_program && do_run ;;
    *) echo "usage: $0 [program|run|all]" >&2; exit 2 ;;
esac
