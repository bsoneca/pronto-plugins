import { reach } from '../../graph/select.js';

// Only the pinned build describes ownership. Never infer it from a suffix or
// read a path supplied by a candidate. Intermediate outputs are not edits.
export function sources(path, generated, editable) {
  const paths = reach({ __proto__: null, ...generated }, [path]);
  const leaves = paths.filter((p) => !Object.hasOwn(generated, p));
  return leaves.every((p) => editable.includes(p)) ? leaves : [];
}

if (import.meta.main) {
  const { output, inputs } = JSON.parse(Deno.args[0]);
  const generated = { [output]: inputs };
  const editable = ['generate.cue', 'policy.cue', 'behavior.js'];
  const lookup = (path) => sources(path, generated, editable);
  console.log(JSON.stringify({ [output]: lookup(output), 'behavior.js': lookup('behavior.js') }, null, 2));
}
