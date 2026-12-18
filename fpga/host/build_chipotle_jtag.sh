# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env bash
# build_chipotle_jtag.sh -- build the Chipotle host driver.
#
# It links against openFPGALoader's own Jtag class, so the MPSSE work is
# exactly the code that already reads this board's chain: the Digilent
# JTAG-HS2 on an FT232H, with the ARM Cortex-A9 first in the chain and
# the xc7z010 PL second.
#
# The build happens inside openFPGALoader's own CMake project, which
# already knows how to compile all of its cable back-ends.  The object
# files it produces are reused, so the optional back-ends that are not
# installed here do not matter.
#
#   docker run --rm -v /home/piotro/.jaisiu/workspace:/work \
#              -v /home/piotro/tools/src/openFPGALoader:/ofl ofl:local \
#       bash /work/chipotle/host/build_chipotle_jtag.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OFL="${OFL_SRC:-/ofl}"
BUILD="${OFL_BUILD:-$OFL/build-cordic}"

if [ ! -f "$OFL/CMakeLists.txt" ]; then
    echo "openFPGALoader sources not found at $OFL" >&2
    exit 1
fi

# The tool is built against the objects the project already produces, so
# it gets the same flags and the same cable back-ends.
cat > "$OFL/CMakeLists.chipotle.cmake" <<EOF
add_executable(chipotle_jtag
    \${CMAKE_SOURCE_DIR}/src/../chipotle_tool/chipotle_jtag.cpp
)
target_link_libraries(chipotle_jtag PRIVATE \${OPENFPGALOADER_LIB})
target_include_directories(chipotle_jtag PRIVATE \${CMAKE_SOURCE_DIR}/src)
EOF

echo "building openFPGALoader in $BUILD"
mkdir -p "$BUILD"
cd "$BUILD"
cmake "$OFL" \
    -DCMAKE_BUILD_TYPE=Release \
    -DENABLE_CABLE_FTDI=ON \
    -DENABLE_CABLE_JLINK=OFF \
    -DENABLE_CABLE_CMSISDAP=OFF \
    -DENABLE_CABLE_XVC=OFF \
    -DENABLE_CABLE_USB_BLASTER=OFF \
    -DENABLE_CABLE_DIGILENT_ADEPT=OFF \
    -DENABLE_CABLE_LIBFTDI=ON \
    -DENABLE_SVF_JTAG=ON \
    -DENABLE_XVC_CLIENT=OFF \
    -DENABLE_XVC_SERVER=OFF \
    -DENABLE_FLASH=OFF \
    -DENABLE_SPI=OFF \
    -DENABLE_CABLE_ANLOGIC=OFF \
    -DENABLE_CABLE_GW=OFF \
    -DENABLE_CABLE_CH347=OFF \
    -DENABLE_CABLE_CH552=OFF \
    -DENABLE_CABLE_DIRTYJTAG=OFF \
    -DENABLE_CABLE_ESP=OFF \
    -DENABLE_CABLE_GWU2X=OFF \
    -DENABLE_CABLE_JETSONNANO=OFF \
    -DENABLE_CABLE_LIBGPIOD=OFF \
    -DENABLE_CABLE_REMOTEBITBANG=OFF \
    -DENABLE_CABLE_XPCU=OFF \
    > "$BUILD/cmake.log" 2>&1 || { tail -30 "$BUILD/cmake.log"; exit 1; }

make -j"$(nproc)" openFPGALoader > "$BUILD/make.log" 2>&1 || {
    tail -40 "$BUILD/make.log"
    exit 1
}
echo "openFPGALoader built"

# Now compile the tool against the project's object files.
OBJS=$(find "$BUILD" -name '*.o' ! -name 'main.cpp.o' | tr '\n' ' ')
g++ -O2 -std=c++17 -o "$HERE/chipotle_jtag" \
    "$HERE/chipotle_jtag.cpp" $OBJS \
    -I"$OFL/src" \
    $(pkg-config --cflags --libs libftdi1) -ludev -lhidapi-hidraw -lz \
    > "$BUILD/link.log" 2>&1 || { tail -30 "$BUILD/link.log"; exit 1; }

echo "built $HERE/chipotle_jtag"
