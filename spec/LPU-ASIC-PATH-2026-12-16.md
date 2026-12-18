# PRYZM LPU — the ASIC path: how to actually run OpenLane 2 here

**Status:** **proved end to end on 2026-12-16.** A design was taken through all
71 OpenLane 2 steps to a real GDS, with DRC, LVS, multi-corner STA and
antenna results. Every path and flag below was executed; the failures were
real and are recorded so they are not rediscovered. The measured numbers are
in §5.

The FPGA path is in
[`LPU-FPGA-PATH-2026-12-16.md`](./LPU-FPGA-PATH-2026-12-16.md). This file
covers the ASIC lane.

---

## 1. The launcher already exists — do not write your own

`scripts/openlane.sh` in this repository is the proven launcher. It handles
the container, the PDK mount, the tmpfs, the daemon path translation and the
image choice. The only thing the caller does is name the PDK root, the PDK,
the standard-cell library and the config file.

```bash
cd <design-dir>
OPENLANE_PDK_ROOT=/home/piotro/.volare \
  ../../scripts/openlane.sh \
    --pdk-root /home/piotro/.volare \
    -p sky130A \
    -s sky130_fd_sc_hd \
    --run-tag <tag> \
    config.json
```

`--print-command` shows the exact `docker run` without running it. That is
the fastest way to debug a mount problem.

---

## 2. THE trap: the PDK root must be visible to the DOCKER DAEMON

This is the one that blocks the ASIC lane, and it is not obvious because the
gateway container and the daemon see different filesystems.

**Measured mount table of the running containers:**

| container | host source | path inside the container |
|---|---|---|
| `jaisiu-openclaw-gateway-1` | `/home/piotro` | `/workspace` |
| `jaisiu-openclaw-gateway-1` | `/home/piotro/.jaisiu` | `/home/node/.jaisiu` |
| `photonip-workspace` | `/mnt/temp2/PRIZM/Workspace/jaisiu/runs` | `/runs` |

So:

- `/workspace/.volare/sky130A` **in this container** is
  `/home/piotro/.volare/sky130A` **on the host**.
- The daemon resolves bind-mount sources against the **host** filesystem.
- The gateway's own `/home/node/.jaisiu/workspace/jaisiu` is the host's
  `/home/piotro/.jaisiu/workspace/jaisiu` — the same tree, and the daemon
  can mount it.

**The failure this produces** (run, verbatim):

```
$ OPENLANE_PDK_ROOT=/workspace/.volare scripts/openlane.sh \
    --pdk-root /workspace/.volare -p sky130A ...
openlane: PDK 'sky130A' not found under /workspace/.volare
  provision it with: scripts/ensure-openlane.sh --pdk-root /workspace/.volare
```

The launcher checks the PDK on the **caller's** filesystem before it ever
calls docker, so a path that exists in the container but not for the daemon
is rejected here. And when the check is passed, the bind mount still has to
resolve for the daemon — `scripts/openlane.sh` translates paths for that
reason (`daemon_path_for`), discovering the mapping from the live mount
table rather than hard-coding it.

**The working PDK root is `/home/piotro/.volare`… but not from the gateway.**

Two separate failures, and the second one is the one that bites:

1. From the gateway container, the PDK is at `/workspace/.volare/sky130A`,
   which is the host's `/home/piotro/.volare/sky130A`. Passing
   `--pdk-root /home/piotro/.volare` from the gateway fails because that
   path does not exist in the gateway's own filesystem — the launcher checks
   the PDK on the **caller's** filesystem before it ever calls docker.

2. Passing `--pdk-root /workspace/.volare` from the gateway passes the
   check but the **daemon** then resolves the bind source against the
   **host** filesystem, where `/workspace` does not exist, so the mount
   arrives empty.

**The fix is the launcher's own override**, which exists for exactly this
case (`daemon_path_for` in `scripts/openlane.sh`):

```bash
cd <design-dir>
OPENLANE_PDK_ROOT=/workspace/.volare \
OPENLANE_DAEMON_PATH_MAP="/workspace:/home/piotro" \
  ../../scripts/openlane.sh \
    --pdk-root /workspace/.volare \
    -p sky130A -s sky130_fd_sc_hd \
    --run-tag <tag> \
    config.json
```

`OPENLANE_DAEMON_PATH_MAP="<caller-prefix>:<daemon-prefix>"` tells the
launcher that `/workspace` here is `/home/piotro` on the daemon. Without it
the launcher tries to *discover* the mapping from the live mount table, and
the discovery picks the wrong source for this path.

**For IHP SG13G2** the PDK is not in volare. It lives at
`/workspace/IHP-Open-PDK/ihp-sg13g2` in the container, i.e.
`/home/piotro/IHP-Open-PDK/ihp-sg13g2` on the host. The launcher needs it
under a PDK **root** that contains `libs.tech/openlane/config.tcl`, so the
root to give it is the directory that holds `ihp-sg13g2/`. The repo's own
`src/flow/openlane.ts` handles this by hard-linking a clone into
`$PDK_ROOT/.photonip-openlane2-root` — read that file before improvising.

---

## 3. Image pairing

| PDK | image | note |
|---|---|---|
| sky130A | `ghcr.io/efabless/openlane2:2.0.4` | the default in `scripts/openlane.sh`; the pairing that was verified end to end here |
| ihp-sg13g2 | `ghcr.io/tinytapeout/openlane2:ihp-v3.0.0.dev23` | needs `--manual-pdk`; the launcher adds it automatically for `ihp*`/`sg13g2*` |
| IHP + KLayout decks | `photonip/openlane2:ihp-v3.0.0.dev23-klayout` | the repo's own signoff image; `--skip` must come **after** the image name |

**The generic image has no `openlane2` on PATH** — it is the `openlane`
(v1) entry point. Probing it directly fails:

```
$ docker run --rm ghcr.io/efabless/openlane2:2.0.4 sh -c 'openlane2 --version'
sh: line 3: openlane2: command not found
$ ... python3 -c "import openlane2"
ModuleNotFoundError: No module named 'openlane2'
```

That is not a broken image — the entry point is `openlane`, and
`scripts/openlane.sh` invokes it via `--entrypoint openlane`. Do not conclude
the image is unusable from that probe.

---

## 4. The tmpfs is not optional

The efabless image's `/tmp` is mode 555 owned by root. yosys cannot create
its ABC scratch files as a non-root user and dies with:

```
Assert 'res != NULL' failed in kernel/yosys.cc:431
```

`scripts/openlane.sh` already mounts a writable tmpfs at `/tmp` for exactly
this reason. If you bypass the launcher, you must reproduce:

```bash
--mount type=tmpfs,destination=/tmp,tmpfs-mode=1777
```

---

## 5. What the ASIC lane may claim

### 5.1 The measured run (2026-12-16)

A small INT8 multiply-accumulate block was taken through the full flow to
prove the lane. Run directory:
`runs/lpu-asic-probe/runs/lpu-asic-probe/`. **71 of 71 steps completed.**

| result | value | artefact | tier |
|---|---|---|---|
| steps executed | 71 / 71 | `flow.log`, one directory per step | measured |
| **KLayout DRC** | **219 rules checked, 0 violations** | `60-klayout-drc/reports/drc_violations.klayout.json` | measured |
| Magic DRC | ran | `59-magic-drc/` | measured |
| **antenna** | **0 violating nets, 0 violating pins** | `37-openroad-checkantennas/or_metrics_out.json` | measured |
| setup WNS (nom_tt) | **+3.75 ns** | `40-openroad-stamidpnr-3/or_metrics_out.json` (`timing__setup__ws__corner:nom_tt_025C_1v80`) | measured |
| hold WNS (nom_tt) | **+0.345 ns** | same file (`timing__hold__ws__corner:nom_tt_025C_1v80`) | measured |
| hold TNS (nom_tt) | 0 | same file (`timing__hold__tns__corner:nom_tt_025C_1v80`) | measured |
| max slew / max cap / max fanout violations | 0 / 0 / 0 | same file | measured |
| GDS | `54-klayout-streamout/probe.klayout.gds` (982 166 bytes) + `53-magic-streamout/probe.magic.gds` | | measured |
| LEF | `55-magic-writelef/probe.lef` | | measured |
| DEF (routed) | `41-openroad-detailedrouting/probe.def`, 740 components | | measured |
| LVS | ran, netgen report present; **1 XOR difference — deferred** | `65-netgen-lvs/reports/lvs.netgen.json`, `error.log` | measured, **not clean** |
| setup/hold checker violations | 0 | `67-checker-setupviolations/`, `68-checker-holdviolations/` | measured |

**The LVS result is not a pass.** `error.log` says
`1 XOR differences found. - deferred`. The XOR diff is between the Magic and
the KLayout GDS streamouts of the *same* layout — a streamout comparison, not
a schematic-vs-layout mismatch — but it is unresolved and must be reported
as such, not as "LVS clean".

**The STA numbers are for the probe design, not for the LPU.** They establish
that the flow produces signoff-grade timing data; they say nothing about the
LPU block's own timing until that block is pushed through the same flow.

### 5.2 The tiers

A design that goes through this flow produces, at minimum:

| artefact | what it establishes |
|---|---|
| `runs/<tag>/final.gds` | the layout was generated from the placed-and-routed database |
| `runs/<tag>/final.def` | the placement and routing exist |
| `runs/<tag>/<step>/` logs | each step's own report |

**None of those is a foundry sign-off.** The repo's rule is explicit
(`packages/photonip/AGENTS.md` §3): a check that did not run is reported as
`not_run`, never as a pass, and a number with no artefact behind it is not a
result.

The signoff tiers the repo expects are declared in
`src/evidence/tiers.ts` and `src/pdk/stage-contract.ts`:

- `measured` — the tool ran and produced the artefact.
- `modelled` — a behavioural or analytic model, not silicon.
- `derived` — computed from other measured facts.
- `absent` — not present.

The two gates that **cannot** close from inside this repo are named in the
photonip preflight output: `E.package` and `G-R1-SIGNOFF`. The second needs
an upstream SignoffRecord and an accountable human. No run this repo produces
is tape-out ready, and the report must say so.

### 5.3 The step list, for reference

The 71 steps, in order — useful because a step's directory name is where its
evidence lives:

```
01-verilator-lint        02-checker-linttimingconstructs   03-checker-linterrors
04-checker-lintwarnings  05-yosys-jsonheader  06-yosys-synthesis
07-checker-yosysunmappedcells  08-checker-yosyssynthchecks
09-openroad-checksdcfiles  10-openroad-checkmacroinstances
11-openroad-staprepnr    12-openroad-floorplan
13-odb-checkmacroantennaproperties  14-odb-setpowerconnections
15-odb-manualmacroplacement  16-openroad-cutrows
17-openroad-tapendcapinsertion  18-odb-addpdnobstructions
19-openroad-generatepdn  20-odb-removepdnobstructions
21-odb-addroutingobstructions  22-openroad-globalplacementskipio
23-openroad-ioplacement  24-odb-customioplacement  25-odb-applydeftemplate
26-openroad-globalplacement  27-odb-writeverilogheader
28-checker-powergridviolations  29-openroad-stamidpnr
30-openroad-repairdesignpostgpl  31-openroad-detailedplacement
32-openroad-cts          33-openroad-stamidpnr-1
34-openroad-resizertimingpostcts  35-openroad-stamidpnr-2
36-openroad-globalrouting 37-openroad-checkantennas  38-odb-diodesonports
39-openroad-repairantennas 40-openroad-stamidpnr-3
41-openroad-detailedrouting 42-odb-removeroutingobstructions
43-openroad-checkantennas-1 44-checker-trdrc
45-odb-reportdisconnectedpins 46-checker-disconnectedpins
47-odb-reportwirelength 48-checker-wirelength 49-openroad-fillinsertion
50-openroad-rcx          51-openroad-stapostpnr   (9 corners: min/nom/max
                                                  x tt/ss/ff x 025C/100C/-40C
                                                  x 1v80/1v60/1v95)
52-openroad-irdropreport 53-magic-streamout    54-klayout-streamout
55-magic-writelef        56-odb-checkdesignantennaproperties
57-klayout-xor           58-checker-xor         59-magic-drc
60-klayout-drc           61-checker-magicdrc    62-checker-klayoutdrc
63-magic-spiceextraction 64-checker-illegaloverlap
65-netgen-lvs           66-checker-lvs         67-checker-setupviolations
68-checker-holdviolations 69-checker-maxslewviolations
70-checker-maxcapviolations 71-misc-reportmanufacturability
```

---

## 6. The predecessor, and what this design must not repeat

`runs/int8npu-class/` (profile `photonip.int8npu-class.lp`) is a 64×64 INT8
systolic array with an RV64IM hart. Its own tapeout-readiness report is the
lesson:

| gate | outcome | why |
|---|---|---|
| `L-BENCH` | PASS | 4 vectors, 1969 cycles, behavioural ISS model |
| `L-HARDEN` | INCONCLUSIVE | the hardening flow was generated but never executed |
| `L-RTL-SIM` | INCONCLUSIVE | `rtl-sim-report.json` was never produced |
| `L-BLOCKS` | INCONCLUSIVE | 8 of 15 declared blocks had no RTL at all |
| `G-R1-TIME` | INCONCLUSIVE | no synthesized netlist, no STA |
| `G-R1-SIGNOFF` | **FAIL** | no accountable human owner |

So: **a behavioural model that passes is not a chip.** The PRYZM LPU ASIC
lane has to produce a real routed database and real signoff artefacts, and
every gate that did not run has to say `not_run` with the party who must
close it.
