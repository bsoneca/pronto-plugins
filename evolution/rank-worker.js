const root = Deno.args[0];
const program = Deno.readTextFileSync(`${root}/rank.js`);
const inputs = JSON.parse(Deno.readTextFileSync(`${root}/inputs.json`));
const source = `${program}\nself.onmessage = ({data}) => self.postMessage(data.map(rank));`;
const worker = new Worker(`data:text/javascript,${encodeURIComponent(source)}`, {
  type: 'module', deno: { permissions: 'none' },
});
try {
  const rows = await new Promise((resolve, reject) => {
    worker.onmessage = ({ data }) => resolve(data);
    worker.onerror = (event) => { event.preventDefault(); reject(new Error(event.message)); };
    worker.postMessage(inputs);
  });
  console.log(JSON.stringify(rows));
} catch {
  // The candidate failed. Any other exit is the sandbox, not the candidate.
  console.log(JSON.stringify({ error: 'candidate' }));
} finally {
  worker.terminate();
}
