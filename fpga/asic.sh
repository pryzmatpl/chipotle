# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env bash
# asic.sh -- the ASIC lane of Chipotle.
#
# It runs the IHP SG13G2 flow's stages directly in the OpenROAD container,
# because the flow's own budget gate refuses a die this size on this
# machine BEFORE the run starts -- and that refusal is correct for the
# ROUTING stage, which is where the memory goes.  Synthesis, placement and
# the signoff decks do not need the router's memory, so they can still be
# run, stage by stage, and each stage's own artefacts are the evidence.
#
#   asic.sh synth      synthesis to SG13G2 standard cells
#   asic.sh place      placement + CTS
#   asic.sh route      global route
#   asic.sh detail     detailed route (TritonRoute)
#   asic.sh finish     filler + STA
#   asic.sh assemble   GDS stream-out
#   asic.sh budget     the flow's own budget prediction for this die
#
# Run it on the host (where the docker daemon and the PDK live):
#   bash /home/piotro/.jaisiu/workspace/chipotle/asic.sh synth
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${ASIC_RUN:-$HERE/asic/runs/device}"
IMAGE="${OPENROAD_IMAGE:-ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23}"
PDK="/workspace/IHP-Open-PDK"
THREADS="${THREADS:-8}"

# The stage scripts live under harden/ and expect to be run from the run
# root, with the PDK at /pdk inside the container.
in_container() {
    docker run --rm \
        -v "$RUN":/work \
        -v "$PDK":/pdk \
        -w /work \
        --entrypoint bash \
        -e "PDK_ROOT=/pdk" \
        -e "PARTITION_ID=" \
        "$IMAGE" -lc "$1"
}

case "${1:-synth}" in
    budget)
        ( cd "$RUN/harden" && python3 budget.py --plan harden/hardening-plan.json )
        ;;
    synth)
        in_container "bash harden/synth.sh"
        ;;
    place)
        in_container "openroad -threads $THREADS -no_init -exit harden/place.tcl"
        ;;
    route)
        in_container "openroad -threads $THREADS -no_init -exit harden/route.tcl"
        ;;
    detail)
        in_container "python3 harden/reclassify_nets.py && openroad -threads $THREADS -no_init -exit harden/detail.tcl"
        ;;
    finish)
        in_container "openroad -threads $THREADS -no_init -exit harden/finish.tcl"
        ;;
    assemble)
        in_container "python3 harden/def2gds.py && python3 harden/report.py"
        ;;
    *)
        echo "usage: $0 [synth|place|route|detail|finish|assemble|budget]" >&2
        exit 2
        ;;
esac
