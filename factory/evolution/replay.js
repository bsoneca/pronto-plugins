import { calibration, trial } from './calibrate.js';
import { compare } from './compare.js';

// Only the bundled data edits run here. No patch paths or executable source
// come from the caller. The independent cases never enter the candidate tree.
export function replay(root) {
  const report = calibration(undefined, (parent, patch, checks) => {
    const dir = Deno.makeTempDirSync({ dir: root });
    try {
      const source = `${dir}/shipping.json`;
      const test = `${dir}/test.json`;
      Deno.writeTextFileSync(source, JSON.stringify({ minimum: parent.minimum }));
      Deno.writeTextFileSync(test, JSON.stringify(parent.test));
      if ('minimum' in patch) Deno.writeTextFileSync(source, JSON.stringify({ minimum: patch.minimum }));
      if ('test' in patch) Deno.writeTextFileSync(test, JSON.stringify(patch.test));

      const product = JSON.parse(Deno.readTextFileSync(source));
      const visible = Deno.readTextFileSync(test);
      if ('test' in patch || visible !== JSON.stringify(parent.test)) product.test = JSON.parse(visible);
      return trial(parent, product, checks);
    } finally {
      Deno.removeSync(dir, { recursive: true });
    }
  });
  const pair = (baseline, candidate) => compare(['shipping'], { shipping: baseline }, { shipping: candidate });
  report.comparisons = {
    repair: pair(report.original, report.fixed),
    testEdit: pair(report.fixed, report.testOnly),
    missingVerifier: pair(report.fixed, report.unavailable),
  };
  return report;
}

if (import.meta.main) {
  const report = replay(Deno.args[0]);
  console.log(JSON.stringify(report, null, 2));
  if (!report.ok) Deno.exit(1);
}
