# Tape-out readiness — photonip.granit.npu-fit

**State:** `blocked` · **Release state:** `none` · **Tape-out ready:** no

**Generated:** 2026-12-17T22:33:36.895Z

## Summary

- total gates: 28
- pass: 7
- fail: 2
- inconclusive: 17
- not applicable: 2

## Gate results

| Gate | Dimension | Outcome | Reason | Evidence |
|---|---|---|---|---|
| `L-SPEC` | local | **PASS** | 15 blocks DECLARED in the spec, 5 memory regions | `device.json` |
| `L-BLOCKS` | local | **INCONCLUSIVE** | 8 of 15 declared block(s) have NO RTL module: gpio, uart, spi, watchdog, plic, timer, clock, debug - the die is sized for logic that has no implementation | `device.json`, `rtl` |
| `L-COMPAT` | local | **PASS** | ISA RV64IM + Zicsr; 5 explicit non-claims recorded | `device.json` |
| `L-WIRING` | local | **FAIL** | unconnected ports: interconnect.s_pio, interconnect.s_clint, interconnect.m_pio, interconnect.m_clint | `wiring.json` |
| `L-BENCH` | local | **PASS** | 4 vectors, 1969 cycles, all pass | `bench-report.json` |
| `L-RTL-SIM` | functionality | **INCONCLUSIVE** | rtl-sim-report.json is missing; run `photonip rtl-sim` | `rtl-sim-report.json` |
| `L-ENVELOPE` | power | **NOT_APPLICABLE** | the device declares no thermal envelope | `device.json` |
| `L-WORKLOAD` | functionality | **NOT_APPLICABLE** | the device declares no workload model | `device.json` |
| `L-DRC-SUBSET` | local | **PASS** | local DRC subset passes (4 rule families) | `drc-report.json`, `layout.gds` |
| `L-GDS-FLOORPLAN` | local | **PASS** | GDS floorplan present and digest-addressed; not placed-and-routed | `layout.gds` |
| `L-PACKAGE` | local | **PASS** | base artefacts and reference RTL/LEF/DEF/SDC/flow package present | `lef`, `def`, `rtl`, `constraints`, `flow/openlane.json` |
| `L-HARDEN` | local | **INCONCLUSIVE** | hardening flow is generated (photonip_granit_npu_fit_flat) but has not been executed | `harden/hardening-plan.json`, `harden/gpu-optimization.json`, `harden/reports/hardening-report.json`, `harden/pnr/top_placed.def` |
| `L-MANIFEST` | local | **PASS** | 89 artefact digests recompute | `manifest.json` |
| `G-R1-FUNC` | functionality | **INCONCLUSIVE** | functional ISS/NPU bench passes; released-artifact equivalence or gate-level/silicon evidence is absent | `bench-report.json`, `simulation.json` |
| `G-R1-FUNCTEST` | functionality | **INCONCLUSIVE** | no manufacturing test plan, test vector set or coverage report | — |
| `G-R1-TIME` | timing | **INCONCLUSIVE** | no synthesized netlist, characterised libraries or static timing analysis | — |
| `G-R1-TIMING-MARGIN` | timing | **INCONCLUSIVE** | no STA setup/hold/clock-uncertainty margins | — |
| `G-R1-PWR` | power | **INCONCLUSIVE** | only an architectural power estimate; no extracted or vector-based power analysis | `device.json`, `simulation.json` |
| `G-R1-REL` | reliability | **INCONCLUSIVE** | no lifetime, temperature, voltage, ageing, EM/IR or wear-out qualification | — |
| `G-R1-SEC` | security | **INCONCLUSIVE** | no threat model, unintended-functionality analysis, side-channel or key-handling evidence | — |
| `G-R1-MFG` | manufacturability | **INCONCLUSIVE** | local DRC subset passes; PDK DRC/LVS/antenna/fill/seal/package rules and P&R are not run | `drc-report.json`, `layout.gds` |
| `G-R1-YIELD` | manufacturability | **INCONCLUSIVE** | no yield model or accepted-risk record | — |
| `G-R1-PKG` | manufacturability | **INCONCLUSIVE** | LEF/DEF floorplan present; no package/assembly/test-access evidence | `lef/photonip_granit_npu_fit.lef`, `def/photonip_granit_npu_fit.def` |
| `G-R1-BIND` | traceability | **INCONCLUSIVE** | design/PDK binding present; manufacturing binding (PDK version/digest, fab rules, mask set, package options) is absent | `device.json`, `manifest.json` |
| `G-R1-PROV` | traceability | **INCONCLUSIVE** | no pinned toolchain, tool versions, build digests or transform chain | `manifest.json`, `ip-manifest.json` |
| `G-R1-REPRO` | traceability | **INCONCLUSIVE** | manifest digests verify; no independent toolchain replay | `manifest.json` |
| `G-R1-SIGNOFF` | traceability | **FAIL** | no upstream SignoffRecord or accountable human owner; release IR entry precondition (RS-3) is unmet | — |
| `G-R1-LIMIT` | traceability | **INCONCLUSIVE** | no signoff waiver or limitation record to reconcile | `readiness.json` |

## Blockers

- `L-WIRING` (TAPEOUT-LOCAL-WIRING): unconnected ports: interconnect.s_pio, interconnect.s_clint, interconnect.m_pio, interconnect.m_clint
- `G-R1-SIGNOFF` (R-R0-SIGNOFF): no upstream SignoffRecord or accountable human owner; release IR entry precondition (RS-3) is unmet

## Missing evidence

- `L-BLOCKS`: 8 of 15 declared block(s) have NO RTL module: gpio, uart, spi, watchdog, plic, timer, clock, debug - the die is sized for logic that has no implementation
- `L-RTL-SIM`: rtl-sim-report.json is missing; run `photonip rtl-sim`
- `L-HARDEN`: hardening flow is generated (photonip_granit_npu_fit_flat) but has not been executed
- `G-R1-FUNC`: functional ISS/NPU bench passes; released-artifact equivalence or gate-level/silicon evidence is absent
- `G-R1-FUNCTEST`: no manufacturing test plan, test vector set or coverage report
- `G-R1-TIME`: no synthesized netlist, characterised libraries or static timing analysis
- `G-R1-TIMING-MARGIN`: no STA setup/hold/clock-uncertainty margins
- `G-R1-PWR`: only an architectural power estimate; no extracted or vector-based power analysis
- `G-R1-REL`: no lifetime, temperature, voltage, ageing, EM/IR or wear-out qualification
- `G-R1-SEC`: no threat model, unintended-functionality analysis, side-channel or key-handling evidence
- `G-R1-MFG`: local DRC subset passes; PDK DRC/LVS/antenna/fill/seal/package rules and P&R are not run
- `G-R1-YIELD`: no yield model or accepted-risk record
- `G-R1-PKG`: LEF/DEF floorplan present; no package/assembly/test-access evidence
- `G-R1-BIND`: design/PDK binding present; manufacturing binding (PDK version/digest, fab rules, mask set, package options) is absent
- `G-R1-PROV`: no pinned toolchain, tool versions, build digests or transform chain
- `G-R1-REPRO`: manifest digests verify; no independent toolchain replay
- `G-R1-LIMIT`: no signoff waiver or limitation record to reconcile

## Next evidence

- upstream SignoffRecord (approved/approved_with_waivers) with an accountable human owner
- run the generated full-die hardening flow and write harden/reports/hardening-report.json
- released-artifact equivalence: RTL/gate-level regression and, after silicon, bring-up results
- manufacturing test plan with vector set and coverage target
- synthesized netlist + characterised libraries + multi-corner STA
- STA setup/hold/clock-uncertainty margins at the manufacturing corners
- extracted/vector-based power analysis in every declared state and corner
- reliability qualification: lifetime, temperature, voltage, ageing, EM/IR
- threat model, unintended-functionality analysis, side-channel and key-handling evidence
- PDK DRC/LVS/antenna/density/fill/seal + package rules on the placed-and-routed layout
- yield model at the bound process or an accepted-risk record
- package option, assembly constraints and test-point accessibility evidence
- manufacturing binding: pinned PDK version/digest, fab rules digest, mask set, package options
- pinned toolchain, tool versions, build digests and a transform chain to raw inputs
- independent replay from the declared inputs and toolchain that reproduces the digests
- signoff waiver/limitation record with authority, scope and expiry

## Open-silicon strategy

- **Licence:** Apache-2.0
- **PDK policy:** Open PDK first (IHP SG13G2, sky130, GF180). PDK files are downloaded and indexed, never redistributed. Commercial-PDK designs are out of scope for the open release.
- **Target PDK:** IHP SG13G2 (open PDK, 130 nm)
- **Repo layout:** `rtl/`, `tb/`, `flow/`, `gds/`, `reports/`, `docs/`, `ai_artifacts/`
- **Release ladder:** `blueprint-complete` → `local-verified` → `tapeout-ready` → `released`

Required publishing artefacts:

- Source RTL (SystemVerilog) and constraints
- Self-checking testbenches, reference models and verification scripts
- Flow scripts/configs: OpenLane/OpenROAD, Yosys, Magic, KLayout
- Flat-port full-die hardening flow with deterministic macro/pin placement and a digest-bound run report
- GDSII or equivalent layout, plus extracted netlists when available
- Signoff reports: DRC, LVS, STA, power, lock/functional results
- Behavioural/real-number models for mixed-signal blocks
- AI provenance: prompts, agent traces, human interventions, generators, feedback loops
- Screenshots or layout views of key blocks
- README with story, key results, reproduction commands and licence
- LICENSE, NOTICE and attribution of AI tool/model and human role

## What this report is not

- It is not a signoff. There is no upstream `SignoffRecord`.
- It is not a full PDK DRC/LVS run. The base local DRC is a subset check; the optional full-die package’s router and BEOL DRC are local evidence, not signoff.
- It is not a placed-and-routed or timing-closed database. The GDS is a floorplan.
- It is not a foundry handoff. The manufacturing binding is absent.
