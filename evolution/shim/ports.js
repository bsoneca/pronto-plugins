// Loaded before a gate's own Deno scripts: "any free port" becomes a free one
// of the run's block, the only ports the sandbox allows. A script may lack every
// permission, so hostile-case.js writes the values in.
const [base, count, self] = JSON.parse('@VALUES@');
const pick = (open, options) => {
  const first = crypto.getRandomValues(new Uint32Array(1))[0];
  for (let i = 0; i < count; i++) {
    try { return open({ ...options, port: base + (first + i) % count }); } catch (error) {
      if (!(error instanceof Deno.errors.AddrInUse)) throw error;
    }
  }
  throw new Deno.errors.AddrInUse('Every port of the run is taken');
};
for (const name of ['serve', 'listen', 'listenTls']) {
  const real = Deno[name];
  Deno[name] = (options, ...rest) => options?.port === 0 ? pick(value => real.call(Deno, value, ...rest), options) : real.call(Deno, options, ...rest);
}
// A child started by this path loads this file too.
Deno.execPath = () => self;
