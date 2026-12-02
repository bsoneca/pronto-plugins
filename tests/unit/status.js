// status' post (status/status.js) on a fake webhook: `answers` are the statuses the endpoint gives in turn (a 429 with its
// retry_after, then what follows); the result is the calls made (their payloads, never the URL), the waits asked for,
// and what came back or was thrown. The URL is a stand-in: nothing here is a real webhook.
import { post } from '../../status/status.js';

export async function posted({ answers, text = 'hello' }) {
  const calls = [], waits = [];
  let i = 0;
  const fake = (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) });
    const a = answers[Math.min(i++, answers.length - 1)];
    return Promise.resolve({ status: a.status, json: () => Promise.resolve(a.body ?? {}) });
  };
  try {
    const status = await post(fake, 'https://discord.example/fake-webhook', text, (ms) => { waits.push(ms); return Promise.resolve(); });
    return { status, calls: calls.map((c) => c.body), urls: [...new Set(calls.map((c) => c.url))], waits };
  } catch (e) {
    return { error: e.message, calls: calls.map((c) => c.body), waits };
  }
}
