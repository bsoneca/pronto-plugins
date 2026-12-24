const { port1, port2 } = new MessageChannel();
const worker = new Worker(new URL('./academy-worker.js', import.meta.url), {
  type: 'module', deno: { permissions: { read: [new URL('./', import.meta.url).pathname], write: false } },
});
try {
  const states = await new Promise((resolve, reject) => {
    port1.onmessage = ({ data }) => resolve(data);
    worker.onerror = event => { event.preventDefault(); reject(new Error('Academy probe failed')); };
    worker.postMessage(port2, [port2]);
  });
  Deno.writeTextFileSync(`${Deno.args[0]}/states`, JSON.stringify(states) + '\n', { createNew: true });
} finally {
  worker.terminate();
  port1.close();
}
