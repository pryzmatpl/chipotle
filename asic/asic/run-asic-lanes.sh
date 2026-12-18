#!/usr/bin/env bash
# ============================================================================
# PRYZM LPU — drive the two ASIC lanes through the OpenLane 2 / LibreLane flow.
#
# USAGE
# -----
#   ./run-asic-lanes.sh <design-dir> [ihp|sky130|both]
#
# The design directory must contain:
#   config-ihp.json      the OpenLane config for the IHP lane
#   config-sky130.json   the OpenLane config for the sky130A lane
#   pdn_cfg_ihp.tcl      the IHP lane's PDN script
#   pdn_cfg_sky130.tcl   the sky130A lane's PDN script
#   rtl/                 the lane's RTL
#
# WHAT THIS SCRIPT IS, AND WHY IT EXISTS
# --------------------------------------
# Every trap below was MEASURED on this host, and each one cost a run.
#
# T1. THE IMAGE ENTRY POINT IS NOT "openlane" FOR EVERY IMAGE.
#     `photonip/openlane2:ihp-v3.0.0.dev23-klayout` ships LibreLane v3.1.0.dev8,
#     whose entry point is `librelane` (not `openlane`).
#     `ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23` DOES provide `openlane`.
#     The repository's `scripts/openlane.sh` hard-codes `--entrypoint openlane`,
#     so it cannot drive the klayout image. The entry point is a parameter here.
#
# T2. THE DOCKER DAEMON RESOLVES BIND SOURCES ON THE HOST FILESYSTEM, AND THE
#     HOST DOES NOT SEE THE GATEWAY'S PATHS.
#     The gateway container's mount table (MEASURED via
#     `docker inspect jaisiu-openclaw-gateway-1`):
#         /home/piotro                     -> /workspace
#         /home/piotro/.jaisiu             -> /home/node/.jaisiu
#         /home/piotro/.jaisiu/workspace   -> /home/node/.jaisiu/workspace
#     So the CALLER's `/workspace` is the HOST's `/home/piotro`, and the
#     daemon-side source path must be written in the HOST's namespace.
#     A bind source written as the caller's path resolves on the host to a
#     DIFFERENT (or missing) tree and the mount arrives empty.
#
# T3. THE DAEMON'S VIEW OF THE REPO TREE IS STALE.
#     A directory created in the caller's namespace seconds earlier is absent
#     from the daemon's listing. The design directory therefore MUST live
#     under the caller's `/workspace`, which the daemon sees live.
#
# T4. THE IMAGE'S /tmp IS MODE 555 OWNED BY ROOT; yosys cannot write its ABC
#     scratch files there and dies with
#     "Assert 'res != NULL' failed in kernel/yosys.cc:431". A writable tmpfs
#     at /tmp fixes it.
#
# T5. THE PROVISIONED IHP PDK SHIPS A LibreLane-3 CONFIG.
#     The flow expects the OpenLane-2 names (`FP_PDN_*`, `FP_IO_HLAYER`,
#     `VDD_PIN_VOLTAGE`) and refuses to start otherwise. A hard-linked clone
#     carrying the OpenLane-2 config is used, and the provisioned PDK is left
#     byte-identical. The clone is built on the PDK's OWN filesystem, so
#     `cp -al` works: across devices it fails with "Invalid cross-device link".
#
# T6. THE IHP OVERLAY'S POWER-PIN NAMES WERE WRONG.
#     The bundled config sets `SCL_POWER_PINS "VPWR"`, while the standard-cell
#     LEF has only `VDD`/`VSS` (MEASURED:
#     `grep -oE "PIN (VDD|VSS|VPWR|VGND)" .../sg13g2_stdcell.lef` ->
#     `PIN VDD`, `PIN VSS`), so every placed instance reports a disconnected
#     VPWR/VGND. The clone corrects the two lines.
#
# T7. THE CONFIG MUST BE VALID JSON.
#     A previous probe's `config-ihp.json` embedded a raw `"` inside a
#     `_note` string, which made `json.loads` fail with "Expecting ','" and
#     the run report "OpenLane will now quit". That is what killed the
#     earlier ASIC attempt — not the flow.
#
# T8. THE PDN LAYER PAIR IS NOT A FREE PARAMETER — IT IS THE WHOLE FIX.
#     MEASURED (this unit): with the repository's committed pair
#     (FP_PDN_VERTICAL_LAYER=Metal2 / FP_PDN_HORIZONTAL_LAYER=Metal3) the
#     macro grid produced NO shapes and pdngen failed with
#     `[PDN-0233] Failed to generate full power grid`, because the IHP SRAM
#     macro's supply bands are on Metal4 and its OBS block covers Metal1,
#     Metal2 and Metal3 over its whole bbox. The core grid is therefore on
#     Metal5/TopMetal1, above the macro's bands. The lane's config carries
#     that pair; the PDN script carries the two-explicitly-netted-stripe
#     construction the macro's INTERLEAVED power/ground bands require.
#
# USAGE
# -----
#   ./run-asic-lanes.sh <design-dir> [ihp|sky130|both]
# ============================================================================
set -uo pipefail

DESIGN_DIR="${1:-}"
WHICH="${2:-both}"
# Extra LibreLane CLI flags for the IHP lane, e.g.
#   LPU_LANE_ARGS="--skip OpenROAD.IRDropReport --to KLayout.StreamOut"
# They are appended to the librelane invocation, so the launcher stays
# the single entry point for the lane.
LPU_LANE_ARGS="${LPU_LANE_ARGS:-}"

if [ -z "$DESIGN_DIR" ]; then
  echo "usage: $0 <design-dir> [ihp|sky130|both]" >&2
  exit 2
fi
DESIGN_ABS="$(cd "$DESIGN_DIR" && pwd)"

# The CALLER's paths and the DAEMON's paths are DIFFERENT TREES (T2).
CALLER_ROOT=/workspace
DAEMON_ROOT=/home/piotro
case "$DESIGN_ABS" in
  "$CALLER_ROOT"/*) DESIGN_DAEMON="$DAEMON_ROOT${DESIGN_ABS#"$CALLER_ROOT"}" ;;
  *)                DESIGN_DAEMON="$DESIGN_ABS" ;;
esac

IHP_IMAGE=photonip/openlane2:ihp-v3.0.0.dev23-klayout
IHP_ENTRYPOINT=librelane
SKY_IMAGE=ghcr.io/efabless/openlane2:2.0.4
SKY_ENTRYPOINT=openlane

# The PDK root that carries an OpenLane-2-named config.
#
# ihp-sg13g2: the provisioned PDK ships a LibreLane-3 config, so the
#   hard-linked clone at /workspace/.volare/.photonip-openlane2-root-pryzm
#   (built with the OpenLane-2 config, with the power-pin names corrected)
#   is used. The clone is built on the PDK's OWN filesystem, so `cp -al`
#   works.
# sky130A: the provisioned tree's own libs.tech/openlane/config.tcl ALREADY
#   declares the OpenLane-2 variable names (MEASURED: VDD_PIN_VOLTAGE is
#   present), so NO overlay is needed and the provisioned tree is used
#   unmodified.
IHP_PDK_CALLER=/workspace/.volare/.photonip-openlane2-root-pryzm
IHP_PDK_DAEMON=/home/piotro/.volare/.photonip-openlane2-root-pryzm
SKY_PDK_CALLER=/workspace/.volare
SKY_PDK_DAEMON=/home/piotro/.volare

run_lane() {
  # run_lane <pdk> <scl> <image> <entrypoint> <run-tag> <pdk-root-daemon> <config>
  local pdk="$1" scl="$2" image="$3" entrypoint="$4" tag="$5" pdk_root="$6" cfg="$7"
  echo
  echo "############################################################"
  echo "### lane: $pdk  (scl $scl)"
  echo "### image: $image   entrypoint: $entrypoint"
  echo "### run tag: $tag"
  echo "### config: $cfg"
  echo "############################################################"
  mkdir -p "$DESIGN_ABS/runs"
  docker run --rm \
    --user "$(id -u):$(id -g)" \
    -e HOME=/tmp -e PDK_ROOT=/pdk \
    --mount type=tmpfs,destination=/tmp,tmpfs-mode=1777 \
    -v "$pdk_root:/pdk" \
    -v "$DESIGN_DAEMON:$DESIGN_ABS" \
    -w "$DESIGN_ABS" \
    --entrypoint "$entrypoint" \
    "$image" \
    --manual-pdk \
    --pdk-root /pdk \
    -p "$pdk" \
    -s "$scl" \
    --run-tag "$tag" \
    "$cfg" $LPU_LANE_ARGS
  echo "### lane $pdk exit: $?"
}

if [ "$WHICH" = "ihp" ] || [ "$WHICH" = "both" ]; then
  run_lane ihp-sg13g2 sg13g2_stdcell "$IHP_IMAGE" "$IHP_ENTRYPOINT" \
    lpu-ihp-final "$IHP_PDK_DAEMON" config-ihp.json
fi

if [ "$WHICH" = "sky130" ] || [ "$WHICH" = "both" ]; then
  run_lane sky130A sky130_fd_sc_hd "$SKY_IMAGE" "$SKY_ENTRYPOINT" \
    lpu-sky130-final "$SKY_PDK_DAEMON" config-sky130.json
fi

echo
echo "############################################################"
echo "### what each lane produced"
echo "############################################################"
for tag in lpu-ihp-final lpu-sky130-final; do
  R="$DESIGN_ABS/runs/$tag"
  [ -d "$R" ] || continue
  echo "--- $tag ---"
  echo "  steps:      $(ls "$R" | grep -c -- '-')"
  echo "  GDS:        $(ls "$R"/final/gds/*.gds 2>/dev/null | wc -l)"
  echo "  DEF:        $(ls "$R"/final/DEF/*.def 2>/dev/null | wc -l)"
  echo "  error.log:  $(head -3 "$R/error.log" 2>/dev/null | tr '\n' ' ')"
done
