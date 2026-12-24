// Capture a private reply channel before importing the app. Its stdout and
// ordinary worker messages are never inputs to the comparison.
self.onmessage = async ({ data: port }) => {
  const reply = port.postMessage.bind(port);
  // Deno internals expose raw resource operations, including message ports.
  delete globalThis.Deno;
  const { ACADEMY } = await import('./hatch-src/src/spec/academy.js');
  const { academyStates } = await import('./hatch-src/src/academyui.js');
  ACADEMY.stages = [{ id: 1, units: [{ n: 1, levels: [{}, {}] }, { n: 2 }] }];
  reply(academyStates([])[0].units.map((unit) => unit.state));
};
