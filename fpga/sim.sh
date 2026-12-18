# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env bash
# sim.sh -- build and run the Chipotle NPU testbenches.
#
# Run on the host (where the OSS CAD Suite lives):
#   bash /home/piotro/.jaisiu/workspace/chipotle/sim.sh
#
# The simulator is iverilog from the OSS CAD Suite.  Everything is written
# to a log file as well as to stdout, because a simulator that has to be
# killed loses whatever was still in its output buffer -- and a testbench
# that hangs is exactly the case where the output matters most.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

export PATH="/home/piotro/jtag-work/oss/oss-cad-suite/bin:${PATH}"

mkdir -p build build/log

echo "=== iverilog ==="
iverilog -V 2>&1 | head -2

echo
echo "=== 1/2 the core testbench ==="
# The core testbench needs the BSCANE2 stub only if it exercises the scan
# path; it drives the register file directly, so the core alone is enough.
#
# The OLD binary is removed first: a compile that fails must NOT leave a
# stale .vvp behind for the run step to execute.  That is how a testbench
# bug got reported as a passing run of the previous version.
rm -f build/tb_core.vvp
iverilog -g2012 -o build/tb_core.vvp \
    tb/tb_chipotle_core.v \
    rtl/chipotle_core_x.v \
    2>&1 | tee build/log/tb_core.compile.log
if [ ! -f build/tb_core.vvp ]; then
    echo "COMPILE FAILED -- see build/log/tb_core.compile.log"
    exit 1
fi

stdbuf -oL -eL timeout 300 vvp build/tb_core.vvp > build/log/tb_core.run.log 2>&1
rc=$?
echo "vvp exit: $rc"
cat build/log/tb_core.run.log

echo
echo "=== 2/2 the scan-path testbench ==="
iverilog -g2012 -o build/tb_scan.vvp \
    tb/tb_chipotle_scan.v \
    tb/bscan_stub.v \
    tb/bscan_tap.v \
    rtl/chipotle_scan_x.v \
    2>&1 | tee build/log/tb_scan.compile.log
if [ -f build/tb_scan.vvp ]; then
    stdbuf -oL -eL timeout 300 vvp build/tb_scan.vvp > build/log/tb_scan.run.log 2>&1
    echo "vvp exit: $?"
    cat build/log/tb_scan.run.log
else
    echo "COMPILE FAILED (no scan testbench yet)"
fi

echo
echo "=== logs ==="
ls -la build/log/
