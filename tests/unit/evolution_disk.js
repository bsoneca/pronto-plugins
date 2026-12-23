import { replay, runTree } from '../../factory/evolution/replay.js';

const [root, input] = Deno.args;
const [patch, checks, probe] = JSON.parse(input);
if (probe) {
  // Substitute only the program, keeping the real worker options and cleanup.
  globalThis.Worker = class extends Worker {
    constructor(_url, options) {
      const [trial] = Deno.readDirSync(root);
      const test = JSON.stringify(`${root}/${trial.name}/test.json`);
      const program = probe === 'silent' ? 'self.onmessage = () => {}' : `
        self.onmessage = () => {
          const denied = fn => { try { fn(); return false; } catch (e) { return e instanceof Deno.errors.NotCapable; } };
          self.postMessage([denied(() => Deno.readTextFileSync(${test})),
            denied(() => Deno.writeTextFileSync(${JSON.stringify(root)} + '/later', 'leak'))]);
        };`;
      super(`data:text/javascript,${encodeURIComponent(program)}`, options);
    }
  };
}
try {
  console.log(JSON.stringify(patch ? await runTree(root, patch, checks) : await replay(root)));
} catch (error) {
  if (probe !== 'silent') throw error;
  console.log(JSON.stringify({ error: error.message }));
}
