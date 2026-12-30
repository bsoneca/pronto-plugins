// navigator.bridges: the page's side of an app's own native code (android.json's `bridges`, Bridges.kt). `ask` takes
// an operation, its arguments as JSON and an id, and the host answers by that id: any messages, then the answer or an error.
export function openBridges(ask) {
  const opened = new Map();
  let next = 1;
  const answer = (id, kind, data) => {
    const o = opened.get(id);
    if (!o) return; // closed by the page
    if (kind === "message") { o.onMessage?.(data); return; }
    o.end();
    if (kind === "answer") o.resolve(data);
    else o.reject(Object.assign(new Error(data.message), { name: data.name, permanent: data.permanent }));
  };
  const bridges = Object.freeze({
    // The promise is the bridge's answer, `onMessage` hears what it says on the way, and `signal` closes it, as leaving
    // the screen should. A refusal is an Error named BridgeDenied (`permanent` when only the system's settings can
    // allow it), BridgeUndeclared or BridgeError.
    open: (name, message, { onMessage, signal } = {}) => new Promise((resolve, reject) => {
      if (signal?.aborted) { reject(signal.reason); return; }
      const id = next++;
      const abort = () => { end(); ask("close", "{}", id); reject(signal.reason); };
      const end = () => { opened.delete(id); signal?.removeEventListener("abort", abort); };
      opened.set(id, { resolve, reject, onMessage, end });
      signal?.addEventListener("abort", abort);
      try { ask("open", JSON.stringify({ name, message: message ?? {} }), id); } catch (e) { end(); reject(e); }
    }),
    // The app's page in the system's settings, where a permission refused for good is allowed.
    settings: () => { ask("settings", "{}", 0); },
  });
  return { bridges, answer };
}
