// The engineer's one way out: model calls, for one model, counted here. It runs
// as the owner, outside the sandbox, and puts the credential on each call, so the
// engineer never holds it. Anything else is refused, and so is every call once
// the tokens are spent or a call's use is unknown.
import { Buffer } from 'node:buffer';
import { timingSafeEqual } from 'node:crypto';

const MAX_BODY = 8 << 20;
// Calls held at once. Claude Code sends one, and each may hold a whole body.
const MAX_OPEN = 4;
// What Claude Code asks for today. A new one may bill in a way nobody counts.
const BETAS = ['claude-code-20250219', 'context-management-2025-06-27', 'effort-2025-11-24', 'extended-cache-ttl-2025-04-11', 'interleaved-thinking-2025-05-14',
  'mid-conversation-tool-changes-2026-07-01', 'oauth-2025-04-20', 'thinking-token-count-2026-05-13'];
const PASS = ['anthropic-beta', 'anthropic-version', 'user-agent', 'x-app'];
// A server tool, a remote MCP server, a container, a file or a URL would make the
// model's host fetch or run something for the engineer. Another field could name
// another model.
const FIELDS = ['context_management', 'diagnostics', 'max_tokens', 'messages', 'metadata', 'model', 'output_config', 'stop_sequences', 'stream', 'system', 'temperature', 'thinking', 'tool_choice', 'tools'];
const EDITS = ['clear_thinking_20251015', 'clear_tool_uses_20250919'];
const BLOCKS = ['text', 'thinking', 'redacted_thinking', 'tool_use', 'tool_result', 'tool_reference', 'image', 'document'];
const blocks = content => typeof content === 'string' || (Array.isArray(content) && content.every(block => BLOCKS.includes(block?.type) &&
  (!['image', 'document'].includes(block.type) || ['base64', 'text'].includes(block.source?.type)) &&
  (block.type !== 'tool_result' || block.content === undefined || blocks(block.content))));

function problem(body, model) {
  if (body === null || typeof body !== 'object' || Array.isArray(body)) return 'body';
  if (body.model !== model) return 'model';
  if (Object.keys(body).some(name => !FIELDS.includes(name))) return 'field';
  if (body.stream !== true) return 'stream';
  if (!Array.isArray(body.messages) || !body.messages.every(message => blocks(message?.content)) || !blocks(body.system ?? '')) return 'content';
  // Other edits, such as compaction, run the model once more, outside the use it reports.
  const { edits = [], ...others } = body.context_management ?? {};
  if (Object.keys(others).length || !edits.every(edit => EDITS.includes(edit?.type))) return 'edit';
  if (!(body.tools ?? []).every(tool => [undefined, 'custom'].includes(tool?.type))) return 'tool';
  return null;
}

// The body, or null once it is too long. A chunked one names no length, and each
// chunk kept costs 64 KiB however short it is, so its bytes are copied out.
async function read(request) {
  let bytes = new Uint8Array(1 << 16), size = 0;
  for await (const chunk of request.body ?? []) {
    if (size + chunk.length > MAX_BODY) return null;
    if (size + chunk.length > bytes.length) {
      const more = new Uint8Array(Math.max(2 * bytes.length, size + chunk.length));
      more.set(bytes);
      bytes = more;
    }
    bytes.set(chunk, size);
    size += chunk.length;
  }
  return bytes.subarray(0, size);
}

const whole = value => Number.isSafeInteger(value) && value >= 0;

// The tokens of one streamed answer, or null when it ended early or did not say.
function reader() {
  const decoder = new TextDecoder();
  let rest = '', input = null, output = null, ended = false, extra = false;
  const line = text => {
    if (!text.startsWith('data:')) return;
    let event;
    try { event = JSON.parse(text.slice(5)); } catch { return; }
    // Extra passes of the model are listed here and left out of the totals.
    if ((event.message?.usage ?? event.usage)?.iterations?.some?.(pass => pass?.type !== 'message')) extra = true;
    if (event.type === 'message_start') {
      const { input_tokens, cache_creation_input_tokens, cache_read_input_tokens } = event.message?.usage ?? {};
      const parts = [input_tokens, cache_creation_input_tokens ?? 0, cache_read_input_tokens ?? 0];
      input = parts.every(whole) ? parts.reduce((sum, part) => sum + part) : null;
    } else if (event.type === 'message_delta') output = whole(event.usage?.output_tokens) ? event.usage.output_tokens : output;
    else if (event.type === 'message_stop') ended = true;
  };
  return {
    read(chunk) {
      const lines = (rest + decoder.decode(chunk, { stream: true })).split('\n');
      rest = lines.pop();
      lines.forEach(line);
    },
    tokens: () => ended && !extra && input !== null && output !== null ? input + output : null,
  };
}

// `upstream` is the model's address, and only a stand-in on this Mac is allowed:
// a live one waits for the maintainer's approval of the pilot. `tokens()` is null
// when the use of any call is unknown. The cap is checked before each call, and
// calls run one at a time, so the last one may pass it.
export function proxy({ upstream, credential, model, maxTokens, port = 0 }) {
  const { protocol, hostname, origin } = new URL(upstream);
  if (protocol !== 'http:' || hostname !== '127.0.0.1') throw new Error('Live upstream refused');
  if (!credential) throw new Error('Missing credential');
  if (!whole(maxTokens) || !maxTokens) throw new Error('Invalid token cap');
  const token = crypto.randomUUID(), refused = [], stop = new AbortController();
  let spent = 0, known = true, open = 0, turn = Promise.resolve();
  const refuse = (reason, status = 403) => {
    refused.push(reason);
    return Response.json({ type: 'error', error: { type: 'permission_error', message: `Refused: ${reason}` } }, { status });
  };

  async function call(body, headers, gone, done) {
    if (gone.aborted) return done(new Response(null, { status: 499 }));
    if (!known) return done(refuse('usage'));
    if (spent >= maxTokens) return done(refuse('tokens'));
    let answer;
    // From here until the answer says otherwise, the use is unknown.
    known = false;
    try {
      answer = await fetch(`${origin}/v1/messages?beta=true`, { method: 'POST', redirect: 'manual', signal: stop.signal, body: JSON.stringify(body),
        headers: { ...headers, authorization: `Bearer ${credential}`, 'content-type': 'application/json', 'accept-encoding': 'identity' } });
    } catch { return done(refuse('upstream', 502)); }
    // Only what the engineer needs: other headers describe the owner's account.
    const pass = Object.fromEntries(['content-type', 'retry-after'].flatMap(name => answer.headers.has(name) ? [[name, answer.headers.get(name)]] : []));
    if (answer.status !== 200) {
      await answer.body?.cancel();
      known = answer.status >= 400;
      const status = answer.status >= 400 ? answer.status : 502;
      return done(Response.json({ type: 'error', error: { type: 'api_error', message: `Upstream answered ${answer.status}` } }, { status, headers: pass['retry-after'] ? { 'retry-after': pass['retry-after'] } : {} }));
    }
    const meter = reader();
    let settled = false;
    const settle = () => {
      if (settled) return;
      settled = true;
      const tokens = meter.tokens();
      if (tokens !== null) { spent += tokens; known = true; }
      done();
    };
    const source = answer.body.getReader();
    done(new Response(new ReadableStream({
      async pull(controller) {
        try {
          const { done: end, value } = await source.read();
          if (end) { settle(); controller.close(); return; }
          meter.read(value);
          controller.enqueue(value);
        } catch (error) { settle(); controller.error(error); }
      },
      async cancel() { settle(); await source.cancel().catch(() => {}); },
    }), { headers: pass }), true);
  }

  async function handle(request) {
    const { pathname, search } = new URL(request.url);
    const given = Buffer.from(request.headers.get('authorization') ?? ''), wanted = Buffer.from(`Bearer ${token}`);
    if (given.length !== wanted.length || !timingSafeEqual(given, wanted)) return refuse('token');
    if (request.method !== 'POST' || pathname !== '/v1/messages' || !['', '?beta=true'].includes(search)) return refuse('path');
    if (open >= MAX_OPEN) return refuse('busy', 429);
    open++;
    let queued = false;
    try {
      return await take(request, () => { queued = true; });
    } finally { if (!queued) open--; }
  }
  async function take(request, queue) {
    // Read now: it reports only a caller that leaves later.
    const gone = request.signal;
    let body;
    try {
      const bytes = await read(request);
      if (!bytes) return refuse('size');
      body = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    } catch { return refuse('body'); }
    const why = problem(body, model);
    if (why) return refuse(why);
    if (!(request.headers.get('anthropic-beta') ?? '').split(',').map(name => name.trim()).every(name => !name || BETAS.includes(name))) return refuse('beta');
    const headers = Object.fromEntries(PASS.flatMap(name => request.headers.has(name) ? [[name, request.headers.get(name)]] : []));
    queue();
    return await new Promise((resolve, reject) => {
      // The next call waits until this one's answer has been counted.
      turn = turn.then(() => new Promise(next => {
        let left = false;
        const release = () => { if (!left) { left = true; open--; next(); } };
        const done = (response, streaming = false) => { if (response) resolve(response); if (!streaming) release(); };
        call(body, headers, gone, done).catch(error => { reject(error); release(); });
      }));
    });
  }

  const server = Deno.serve({ hostname: '127.0.0.1', port, signal: stop.signal, onListen() {}, onError: () => refuse('proxy', 500) }, handle);
  return { port: server.addr.port, token, refused, tokens: () => known ? spent : null,
    async close() { stop.abort(); await server.finished; } };
}
