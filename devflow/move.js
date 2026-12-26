// What the board verb `move` is asked (devflow/board.ts), a pure rule beside flow.js's. It is a file of its own because flow.js is baked into the
// factory's controller image (factory/sandbox/controller/Dockerfile), which never reads a `move` command line.
import { nameOf, roleOf } from "./flow.js";

/** What `move <repo> <KEY> <State> [--why <text>] [--if-claimed-by <session>]` is asked: the role of the state to set and its name in the repository, or `error`, one line (a usage error: nothing is
 * read or written). `want` is the argument after the key, a state's name or its role; `after` the arguments after it. Only the roles an agent moves an issue to are set (`MOVABLE`); the others are the
 * hooks' (a pull request, a release, a flip), and a word that is neither a state nor a role is no state, so each refusal says what `move` sets, by the repository's names. */
export function moveTarget(roles, want, after = []) {
  const sets = MOVABLE.map((r) => nameOf(roles, r));
  const list = `${sets.slice(0, -1).join(", ")} or ${sets[sets.length - 1]}`;
  if (!want || want.startsWith("--")) return { error: `needs a state after the key: move <repo> <KEY> <State> [--why <text>] (there is no --to); it sets ${list}` };
  const role = want in roles ? want : roleOf(roles, want);
  if (!role) return { error: `no state ${want}; it sets ${list}` };
  if (!MOVABLE.includes(role)) return { error: `${want} is the hooks' to set (a pull request, a release, a flip); an issue cancelled by mistake is put back by restore; it sets ${list}` };
  const only = "after the state only --why <text> and --if-claimed-by <session>";
  for (let i = 0; i < after.length; i++) {
    if (!after[i].startsWith("--")) return { error: `${after[i]} is no flag: ${only}` };
    if (!["--why", "--if-claimed-by"].includes(after[i])) return { error: `${after[i]} is no flag of move: ${only}` };
    if (after[i + 1] !== undefined && !after[i + 1].startsWith("--")) i++;
  }
  return { role, to: nameOf(roles, role) };
}

/** The roles `move` sets, in the order its refusals list them. */
export const MOVABLE = ["backlog", "refine", "ready", "cancelled"];
