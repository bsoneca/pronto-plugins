// A page's session, waited for: a guest's is minted as the page boots, so a step that reads it
// (a `{actor.id}` or `{actor.token}` in a step's text) asks again until the page holds it, as an
// http step does, or the time runs out with what the last read said. Never a fixed sleep: the first
// read that finds it ends the wait.
export async function whenSession<T>(
  what: string,
  seconds: number,
  read: () => Promise<T>,
  pause: (seconds: number) => Promise<void>,
  now: () => number = Date.now,
): Promise<T> {
  const end = now() + seconds * 1000;
  for (;;) {
    let seen: string;
    try { return await read(); } catch (e) { seen = (e as Error).message; }
    if (now() > end) throw new Error(`${what}: still ${JSON.stringify(seen)} after ${seconds}s`);
    await pause(0.25);
  }
}
