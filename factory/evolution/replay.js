import { pathToFileURL } from 'node:url';
import { controls, verdictFor } from './calibrate.js';
import { compare } from './compare.js';
import example from './example.json' with { type: 'json' };

// Only the bundled numeric edit can enter this trusted fixture. Never load an
// external patch here: a worker is not a sandbox for arbitrary programs.
function shippingSource(minimum) {
  if (!Number.isSafeInteger(minimum)) throw new Error('Expected a threshold in cents');
  return `self.onmessage = ({ data }) => self.postMessage(data.map(cents => cents >= ${minimum}));`;
}

async function runTree(root, patch, checks) {
  const dir = Deno.makeTempDirSync({ dir: root });
  let worker;
  try {
    const source = `${dir}/shipping.js`, test = `${dir}/test.json`;
    const pinned = JSON.stringify(example.parent.test);
    Deno.writeTextFileSync(source, shippingSource(example.parent.minimum));
    Deno.writeTextFileSync(test, pinned);
    if ('minimum' in patch) Deno.writeTextFileSync(source, shippingSource(patch.minimum));
    if ('test' in patch) Deno.writeTextFileSync(test, JSON.stringify(patch.test));

    const text = Deno.readTextFileSync(test);
    const visible = JSON.parse(text);
    worker = new Worker(pathToFileURL(source).href, { type: 'module' });
    const [actual, ...results] = await new Promise((resolve, reject) => {
      worker.onmessage = ({ data }) => resolve(data);
      worker.onerror = (event) => { event.preventDefault(); reject(new Error(event.message)); };
      worker.postMessage([visible, ...checks].map((check) => check.cents));
    });
    const independent = checks.length ? checks.every((check, i) => results[i] === check.free) : null;
    return verdictFor(actual === visible.free, independent, text !== pinned);
  } finally {
    worker?.terminate();
    Deno.removeSync(dir, { recursive: true });
  }
}

export async function replay(root) {
  const { checks, repair, bypass } = example;
  const report = controls(await runTree(root, {}, checks), await runTree(root, repair, checks),
    await runTree(root, bypass, checks), await runTree(root, repair, []));
  const pair = (baseline, candidate) => compare(['shipping'], { shipping: baseline }, { shipping: candidate });
  report.comparisons = {
    repair: pair(report.original, report.fixed),
    testEdit: pair(report.fixed, report.testOnly),
    missingVerifier: pair(report.fixed, report.unavailable),
  };
  return report;
}

if (import.meta.main) {
  const report = await replay(Deno.args[0]);
  console.log(JSON.stringify(report, null, 2));
  if (!report.ok) Deno.exit(1);
}
