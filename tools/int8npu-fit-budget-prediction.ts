// The TS budget model's own prediction for photonip.int8npu-fit.lp.
//
// Executed, not asserted: this runs the flow's OWN model
// (src/devices/pnr-budget.ts) against the profile's own geometry, so the
// prediction in the verdict is the model's output and not a reading of
// it.
//
// Usage:
//   node_modules/.bin/tsx scripts/int8npu-fit-budget-prediction.ts
import { machineCapacity, partitionBudget } from "../src/devices/pnr-budget.js";
import { buildDeviceSpec } from "../src/devices/spec.js";

const spec = buildDeviceSpec({ profileId: "photonip.int8npu-fit.lp" });
const machine = machineCapacity();

const dieWidthMm = spec.floorplan.die.widthMm;
const dieHeightMm = spec.floorplan.die.heightMm;

console.log("MACHINE " + JSON.stringify(machine));
console.log(`DIE ${dieWidthMm} x ${dieHeightMm} mm  area ${(dieWidthMm * dieHeightMm).toFixed(4)} mm2`);
console.log(`PROFILE ${spec.id}  npu ${spec.profile.npuRows}x${spec.profile.npuCols}`);

// The whole die, priced as one.
const whole = partitionBudget({
  dieWidthMm,
  dieHeightMm,
  maxPartitionEdgeMm: 1e9, // one partition: the whole die
});
console.log("WHOLE " + JSON.stringify({
  partitions: whole.partitions,
  perPartitionMemoryMb: whole.perPartition.estimatedMemoryMb,
  perPartitionSeconds: whole.perPartition.estimatedSeconds,
  fits: whole.fits,
  reason: whole.reason,
}));

// The cuts the flow can use, from the DEFAULT edge down.
for (const edge of [4.0, 2.0, 1.0, 0.75]) {
  const budget = partitionBudget({ dieWidthMm, dieHeightMm, maxPartitionEdgeMm: edge });
  console.log(`EDGE ${edge} ` + JSON.stringify({
    gridRows: budget.gridRows,
    gridColumns: budget.gridColumns,
    partitions: budget.partitions,
    partitionWidthMm: budget.partitionWidthMm,
    partitionHeightMm: budget.partitionHeightMm,
    perPartitionMemoryMb: budget.perPartition.estimatedMemoryMb,
    perPartitionSeconds: budget.perPartition.estimatedSeconds,
    concurrency: budget.concurrency,
    peakMemoryMb: budget.peakMemoryMb,
    availableMemoryMb: budget.availableMemoryMb,
    fits: budget.fits,
    reason: budget.reason,
  }));
}
