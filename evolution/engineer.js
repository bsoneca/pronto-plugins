// One engineer attempt: Claude Code revises one starting tree under one
// instruction, and its patch and usage come back. The engineer is as hostile as
// the patches it writes. It runs through hostile.js as the patch account, in a copy
// with no history, and reaches only engineer-proxy.js. No live model is allowed yet.
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { proxy } from './engineer-proxy.js';
import { block, free, guarded, hand, hold, place, probe, profile, readable, revise, scrap, session } from './hostile.js';

const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const LIMIT = 1 << 20;
const DEVELOPER = '/Library/Developer/CommandLineTools';
// The git in /usr/bin asks xcode-select where the real one is, which the sandbox denies.
const GIT = `${DEVELOPER}/usr/bin/git`;

// The app's hooks, MCP servers and plugins belong to its real sessions. Its
// written rules (CLAUDE.md) still load.
const FLAGS = ['--print', '--output-format', 'json', '--no-session-persistence', '--strict-mcp-config', '--setting-sources', 'project',
  '--settings', '{"disableAllHooks":true}', '--tools', 'Bash,Edit,Glob,Grep,Read,Write', '--dangerously-skip-permissions'];
const claude = model => ['claude', ...FLAGS, '--model', model];
// Every role inside Claude Code uses the one model, and it asks for nothing else.
const settings = model => ({ ANTHROPIC_DEFAULT_HAIKU_MODEL: model, ANTHROPIC_DEFAULT_SONNET_MODEL: model, ANTHROPIC_DEFAULT_OPUS_MODEL: model,
  CLAUDE_CODE_SUBAGENT_MODEL: model, CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1', DISABLE_AUTOUPDATER: '1' });
const prompt = (request, instruction) => `Revise the change in this folder once, before its first review. Leave your edits in the files.\n\n# Request\n\n${request}\n\n# How to build\n\n${instruction}\n`;

// The sandbox opens a port on every address of the Mac, so nothing else may listen
// on the proxy's. A service that starts there later would be in reach, but the
// engineer cannot bring that about.
async function door(ports) {
  for (let i = 0; i < 20; i++) {
    const one = block(1);
    if ((one.base < ports.base || one.base >= ports.base + ports.count) && await free(one)) return one.base;
  }
  throw new Error('No free port for the proxy');
}

// What shapes an attempt besides its case, its instruction and its limits.
export const pin = ({ binary, model }) => sha(JSON.stringify({ binary: sha(Deno.readFileSync(binary)), command: claude(model), settings: settings(model), prompt: prompt('', ''),
  files: ['engineer.js', 'engineer-proxy.js', 'hostile.js', 'hostile.sb', 'hostile-launch.js', 'hostile-probe.js'].map(name => sha(Deno.readFileSync(new URL(`./${name}`, import.meta.url)))) }));

// `source` is the starting tree, checked by the caller, and `binary` one Claude
// Code program. `rules` and `tools` are the case's own, as in hostile.js. `command`
// replaces Claude Code, which only the fixtures do.
//   revised    `patch` holds the bytes, and passed the checks of any patch
//   unchanged  the engineer edited nothing
//   refused    the patch may not be used, and `reason` says why
//   stopped    the attempt did not finish, and `reason` says why
// `usage` has no tokens when any call's use is unknown. `pin` names what ran. An
// error carries both too, because calls may have been paid for by then.
export async function attempt({ source, request, instruction, binary, model, upstream, credential, maxTokens, deadlineMs, ports, path = '/usr/bin:/bin', tools = [], rules = [], setup, command = claude(model) }) {
  // First, because it clears away what a killed controller left under these names.
  await hold();
  const gate = proxy({ upstream, credential, model, maxTokens, port: await door(ports) });
  let staged;
  const started = performance.now();
  const spent = {};
  const report = () => ({ ...spent, usage: { ...gate.tokens() !== null && { tokens: gate.tokens() }, elapsedMs: Math.round(performance.now() - started) } });
  try {
    staged = Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile.engineer.' });
    if (spawnSync('/bin/cp', ['-c', Deno.realPathSync(binary), `${staged}/claude`]).status !== 0) throw new Error('Cannot copy Claude Code');
    spent.pin = pin({ binary: `${staged}/claude`, model });
    const own = [...rules, `(allow file-read* process-exec (subpath "${DEVELOPER}"))`, `(allow file-read-metadata (path-ancestors "${DEVELOPER}"))`];
    const result = await session({ tools: [staged, ...tools], path: `${staged}:${DEVELOPER}/usr/bin:${path}`, ports, rules: own }, async (control, base) => {
      const local = `${control}/attempt`, run = { ...base, setup };
      const { reason } = revise(source, local);
      if (reason) throw new Error(`The start cannot be copied: ${reason}`);
      // Files, because sudo logs a command's arguments and other accounts can read them.
      Deno.writeTextFileSync(`${local}/prompt`, prompt(request, instruction));
      Deno.writeTextFileSync(`${local}/token`, gate.token);
      const root = hand(run, local, 'attempt');
      const exposed = await probe(run, root, `${control}/probe`);
      if (exposed.length) return { outcome: 'stopped', reason: 'exposed' };
      const env = { ...settings(model), ANTHROPIC_BASE_URL: `http://127.0.0.1:${gate.port}`, CLAUDE_CODE_TMPDIR: `${root}/tmp` };
      const cmd = [...Object.entries(env).map(([name, value]) => `${name}=${value}`), '/bin/sh', '-c', 'CLAUDE_CODE_OAUTH_TOKEN=$(/bin/cat ../token) exec "$@" < ../prompt', 'engineer', ...command];
      const sb = profile({ tools: base.place.tools, ports, rules: [...own, `(allow network-outbound (remote tcp "localhost:${gate.port}"))`] });
      const { outcome } = await guarded({ ...run, sb, root, cmd, log: `${control}/engineer.log`, deadline: Date.now() + deadlineMs });
      if (gate.refused.includes('tokens')) return { outcome: 'stopped', reason: 'tokens' };
      if (outcome !== 'passed') return { outcome: 'stopped', reason: outcome };

      // The engineer may have changed its own repository, so git compares with a
      // fresh one, under a name the engineer could not know. It runs as the account:
      // this process never reads a tree the engineer wrote.
      const git = `${root}/${crypto.randomUUID()}`;
      // The engineer may have locked its own folder.
      try { place(`${local}/repo/.git`, git); } catch { return { outcome: 'refused', reason: 'export' }; }
      const taken = await guarded({ ...run, root, log: `${control}/patch`, deadline: Date.now() + 60000,
        cmd: ['GIT_CONFIG_NOSYSTEM=1', 'GIT_CONFIG_GLOBAL=/dev/null', 'GIT_ATTR_NOSYSTEM=1', `GIT_DIR=${git}`, `GIT_WORK_TREE=${root}/repo`, '/bin/sh', '-c',
          `exec 2>/dev/null; ${GIT} add -A . && ${GIT} diff --cached --no-color --no-ext-diff --no-textconv --no-renames HEAD`] });
      if (taken.outcome !== 'passed') return { outcome: 'refused', reason: 'export' };
      const patch = Deno.readFileSync(`${control}/patch`);
      if (!patch.length) return { outcome: 'unchanged' };
      // The output is cut at the limit, so a full one may be half a patch.
      const why = patch.length >= LIMIT ? 'size' : readable(patch) ?? revise(source, `${control}/applied`, patch).reason;
      return why ? { outcome: 'refused', reason: why } : { outcome: 'revised', patch };
    });
    // Without the patch account, nothing ran.
    return { ...result, ...report() };
  } catch (error) {
    throw Object.assign(error, report());
  } finally {
    // A failed cleanup must not replace the result.
    await gate.close().catch(error => console.error(`engineer: the proxy did not close: ${error.message}`));
    if (staged) scrap(staged);
  }
}
