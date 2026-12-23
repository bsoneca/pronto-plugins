import { Buffer } from 'node:buffer';
import { join } from 'node:path';
import { buildProntoWorkflowCommands } from '../substrate.js';

// Compare two controller-owned, quiescent exports. Never walk a live actor's
// writable filesystem or run a gate in its tree. Copy only the returned bytes.
export function prepareVerification(base, candidate, { targetConfig, target, editable, privateChecks }) {
  if (!target || !Array.isArray(privateChecks) || !privateChecks.length || privateChecks.some(id => typeof id !== 'string' || !id.trim())) {
    throw new Error('Missing target or private checks');
  }
  const { steps } = buildProntoWorkflowCommands('pronto', { targetConfig, targets: [target] });
  const gate = targetConfig.admittedTargets.find(t => t.admitted === true && t.path === target);
  if (!steps.length || !gate || gate.verbs.some(v => !v.trim())) throw new Error('Missing app gate');
  const edits = new Map();
  function visit(path) {
    const before = join(base, path), after = join(candidate, path);
    const a = Deno.lstatSync(before), b = Deno.lstatSync(after);
    if (a.isSymlink || b.isSymlink) throw new Error('Linked or non-file entry');
    if (a.mode !== b.mode) throw new Error('Changed file mode');
    if (a.isDirectory && b.isDirectory) {
      const names = new Set(Array.from(Deno.readDirSync(before), entry => entry.name));
      for (const { name } of Deno.readDirSync(after)) {
        if (!names.delete(name)) throw new Error('Added entry');
        visit(join(path, name));
      }
      if (names.size) throw new Error('Deleted entry');
      return;
    }
    if (!a.isFile || !b.isFile || a.nlink !== 1 || b.nlink !== 1) throw new Error('Linked or non-file entry');
    if (b.size > a.size + 1024 * 1024) throw new Error('Oversized edit');
    const bytes = Deno.readFileSync(after);
    if (a.size === b.size && Buffer.compare(Deno.readFileSync(before), bytes) === 0) return;
    if (!path.startsWith(`${target}/`) || !editable.includes(path)) throw new Error('Protected edit');
    edits.set(path, bytes);
  }
  visit('');
  if (!edits.size) throw new Error('Empty patch');
  return { steps, edits, privateChecks };
}
