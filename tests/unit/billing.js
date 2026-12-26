// The billing suite's measures: a plan name vetted against the very `name:` line of
// billing/app/billing_plugin.cue (with billing/rules.cue as _billingRules), through the `cue` on the PATH,
// so the broker's parsePublished and the CUE spec are tried on the same inputs.
import { RULES } from '../../billing/rules.ts';
const root = new URL('../../billing/', import.meta.url).pathname;

/** `name` as a CUE string literal, every character but printable ASCII escaped, so a raw BOM or a line separator never reaches CUE's scanner. A lone surrogate stays one escape, which CUE refuses. */
function cueString(name) {
  const body = [...name].map((c) => {
    const cp = c.codePointAt(0);
    if (c === '"' || c === '\\') return `\\${c}`;
    if (cp >= 0x20 && cp < 0x7f) return c;
    return cp > 0xffff ? `\\U${cp.toString(16).padStart(8, '0')}` : `\\u${cp.toString(16).padStart(4, '0')}`;
  }).join('');
  return `"${body}"`;
}

/** Whether the app's CUE spec accepts `name` as a plan's name. */
export async function cueAccepts(name) {
  const plugin = await Deno.readTextFile(`${root}app/billing_plugin.cue`);
  const line = /^\s*name:\s+((?:=~|strings\.).*)$/m.exec(plugin);
  if (line === null) throw new Error('no plan name constraint in billing_plugin.cue');
  const dir = await Deno.makeTempDir({ prefix: 'billing-name-' });
  try {
    const rules = (await Deno.readTextFile(`${root}rules.cue`)).replace(/^package billing$/m, 'package billing\n\nimport "strings"\n');
    await Deno.writeTextFile(`${dir}/rules.cue`, `${rules}\n_billingRules: rules\n#Name: ${line[1]}\nname: #Name\nname: ${cueString(name)}\n`);
    const out = await new Deno.Command(Deno.env.get('CUE') ?? 'cue', { args: ['vet', `${dir}/rules.cue`], stdout: 'null', stderr: 'null' }).output();
    return out.success;
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

/** Whether the broker accepts `name` as a plan's name in a published document. */
export async function brokerAccepts(name) {
  const { parsePublished } = await import('../../billing/broker/core.ts');
  const r = parsePublished({ owner: 'o'.repeat(43), plans: { a: { name, interval: 'month', prices: { usd: 499 } } } });
  return r.ok;
}

/** Both accept (true), both refuse (false), or they disagree (throws). */
export async function accepted(name) {
  const [cue, broker] = [await cueAccepts(name), await brokerAccepts(name)];
  if (cue !== broker) throw new Error(`cue ${cue ? 'accepts' : 'refuses'} but the broker ${broker ? 'accepts' : 'refuses'} ${JSON.stringify(name)}`);
  return cue;
}

/** `accepted` of the name whose UTF-16 code units are `units`: how a case names a lone surrogate, which CUE cannot write. */
export function acceptedUnits(units) {
  return accepted(String.fromCharCode(...units));
}

/** A plan name as the broker keeps it. */
export async function kept(name) {
  const { parsePublished } = await import('../../billing/broker/core.ts');
  const r = parsePublished({ owner: 'o'.repeat(43), plans: { a: { name, interval: 'month', prices: { usd: 499 } } } });
  return r.ok ? r.published.plans.a.name : null;
}

/**
 * The SQL of the trial's two migrations in billing_plugin.cue as an app's generate writes them (the
 * state list filled in, the block's indent taken off): what the first hashes to, and whether the second's
 * ask writes billing.trial (PRONTO-2395: the first is production's, applied once, and never edited).
 */
export async function trialMigrations() {
  const plugin = await Deno.readTextFile(`${root}app/billing_plugin.cue`);
  const body = (name) => {
    const at = plugin.indexOf(`${name}: string`);
    const from = plugin.indexOf('"""', at) + 3;
    const sql = plugin.slice(from, plugin.indexOf('\n\t"""}]', from)).replace(/^\n/, '').replace(/^\t/gm, '');
    return sql.replace(/\\\(strings\.Join\(\[for.*?, ", "\)\)/, RULES.trialStates.map((s) => `'${s}'`).join(', '));
  };
  const trial = body('_billingTrialMigration'), ticket = body('_billingTrialTicketMigration');
  const hash = [...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(trial)))].map((b) => b.toString(16).padStart(2, '0')).join('');
  const ask = /CREATE OR REPLACE FUNCTION public\.billing_trial_ask[\s\S]*?END \$f\$;/.exec(ticket)[0];
  return { trialSha256: hash, askWritesTrial: /(?:INSERT INTO|UPDATE)\s+billing\.trial\b/.test(ask), takeKeepsTicket: /UPDATE billing\.trial_ticket k SET taken_at = now\(\)/.test(ticket) && !/DELETE FROM billing\.trial_ticket k\s+WHERE k\.account = billing_trial_take/.test(ticket), askSparesTaken: ask.includes('k.taken_at IS NULL AND k.made_at'), askWritesTicket: ask.includes('INSERT INTO billing.trial_ticket'), ticketCreates: ticket.includes('CREATE TABLE IF NOT EXISTS billing.trial_ticket'), trialCreatesTicket: trial.includes('trial_ticket') };
}
