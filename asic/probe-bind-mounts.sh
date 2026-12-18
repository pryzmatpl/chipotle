#!/usr/bin/env bash
# Probe which host path the Docker daemon can bind to the LIVE run directory.
#
# The job runner interpolates "$VAR" in the command string before the shell
# runs it, so the candidates are written out literally here instead.
set -u
LIVE_MARKER=harden/hardening-plan.json

probe() {
  local p="$1"
  echo "=== CANDIDATE: $p ==="
  if [ ! -e "$p" ]; then
    echo "  (path does not exist on this filesystem)"
  fi
  timeout 60 docker run --rm -v "$p:/x" alpine:3 sh -c "
    if [ -f /x/$LIVE_MARKER ]; then
      echo '  CARRIES LIVE PLAN'
      ls -A /x | head -8
    else
      echo '  NO LIVE PLAN (empty or stale mount)'
      ls -A /x 2>/dev/null | head -8
    fi"
}

probe /mnt/temp2/PRIZM/Workspace/jaisiu/packages/photonip/runs/int8npu-fit
probe /mnt/temp2/PRIZM/Workspace/packages/photonip/runs/int8npu-fit
probe /home/piotro/.jaisiu/workspace/jaisiu/packages/photonip/runs/int8npu-fit
probe /home/piotro/.jaisiu/workspace/packages/photonip/runs/int8npu-fit
probe /home/piotro/PRIZM/Workspace/jaisiu/packages/photonip/runs/int8npu-fit

echo "=== PDK candidate ==="
timeout 60 docker run --rm -v /home/piotro/IHP-Open-PDK:/pdk alpine:3 sh -c "
  if [ -f /pdk/ihp-sg13g2/libs.ref/sg13g2_stdcell/lef/sg13g2_stdcell.lef ]; then
    echo '  PDK CARRIES THE DECK'
  else
    echo '  PDK MISSING THE DECK'
    ls -A /pdk/ihp-sg13g2/libs.ref 2>/dev/null | head -5
  fi"
