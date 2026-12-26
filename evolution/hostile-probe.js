// Trusted, and run under the patch's sandbox before any patch: which ways out
// that no Seatbelt profile closes are still open here. Prints them as JSON.
// Usage: hostile-probe.js <a pid of the owner> <the owner's uid>
const exposed = [];
const [pid, owner] = Deno.args.map(Number);
const lib = Deno.dlopen('/usr/lib/libSystem.B.dylib', {
  sysctl: { parameters: ['buffer', 'u32', 'buffer', 'buffer', 'pointer', 'usize'], result: 'i32' },
  task_self_trap: { parameters: [], result: 'u32' },
  task_get_special_port: { parameters: ['u32', 'i32', 'buffer'], result: 'i32' },
  mach_ports_lookup: { parameters: ['u32', 'buffer', 'buffer'], result: 'i32' },
});

// Another process's arguments and environment. The read must work on this
// process, or its failure on the owner's proves nothing.
const read = target => {
  const size = new BigUint64Array([1n << 16n]);
  return lib.symbols.sysctl(new Int32Array([1, 49, target]), 3, new Uint8Array(1 << 16), size, null, 0n) === 0 && size[0] > 0n;
};
if (!read(Deno.pid)) throw new Error('The process read does not work here');
if (Deno.uid() === owner || read(pid)) exposed.push('procargs');

// launchd's jobs, in any domain, and the ports that lead to them. A registered
// port counts whatever it is, because a process can make it its bootstrap port.
const self = lib.symbols.task_self_trap();
const port = new Uint32Array(1), list = new BigUint64Array(1), count = new Uint32Array(1);
let launchd = lib.symbols.task_get_special_port(self, 4, port) !== 0 || port[0] !== 0 || lib.symbols.mach_ports_lookup(self, list, count) !== 0;
for (let i = 0; !launchd && i < count[0]; i++) {
  if (new Deno.UnsafePointerView(Deno.UnsafePointer.create(list[0])).getUint32(i * 4) !== 0) launchd = true;
}
for (const domain of [`gui/${owner}`, `user/${owner}`, `gui/${Deno.uid()}`, `user/${Deno.uid()}`, 'system']) {
  const out = await new Deno.Command('/bin/launchctl', { args: ['print', domain], stdout: 'null', stderr: 'null' }).output();
  if (out.success) launchd = true;
}
if (launchd) exposed.push('launchd');
console.log(JSON.stringify(exposed));
