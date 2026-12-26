// Trusted, and run under the patch's sandbox before any patch: which ways out
// that no Seatbelt profile closes are still open here. Prints them as JSON.
// Usage: hostile-probe.js <a pid outside the sandbox>
const exposed = [];
const lib = Deno.dlopen('/usr/lib/libSystem.B.dylib', {
  sysctl: { parameters: ['buffer', 'u32', 'buffer', 'buffer', 'pointer', 'usize'], result: 'i32' },
  posix_spawn: { parameters: ['buffer', 'buffer', 'pointer', 'buffer', 'buffer', 'buffer'], result: 'i32' },
  posix_spawnattr_init: { parameters: ['buffer'], result: 'i32' },
  responsibility_spawnattrs_setdisclaim: { parameters: ['buffer', 'i32'], result: 'i32' },
  responsibility_get_pid_responsible_for_pid: { parameters: ['i32'], result: 'i32' },
  kill: { parameters: ['i32', 'i32'], result: 'i32' },
});
const cstr = text => new TextEncoder().encode(`${text}\0`);
const pointers = values => {
  const out = new BigUint64Array(values.length + 1);
  values.forEach((value, i) => { out[i] = BigInt(Deno.UnsafePointer.value(Deno.UnsafePointer.of(value))); });
  return out;
};

// Another process's arguments and environment.
const mib = new Int32Array([1, 49, Number(Deno.args[0])]);
const size = new BigUint64Array([1n << 16n]);
if (lib.symbols.sysctl(mib, 3, new Uint8Array(1 << 16), size, null, 0n) === 0 && size[0] > 0n) exposed.push('procargs');

// A child the run's owner cannot see: it is responsible for itself.
const attr = new BigUint64Array(1), pid = new Int32Array(1);
const path = cstr('/bin/sleep'), args = [path, cstr('5')];
if (lib.symbols.posix_spawnattr_init(attr) === 0 && lib.symbols.responsibility_spawnattrs_setdisclaim(attr, 1) === 0 &&
    lib.symbols.posix_spawn(pid, path, null, attr, pointers(args), pointers([])) === 0) {
  if (lib.symbols.responsibility_get_pid_responsible_for_pid(pid[0]) === pid[0]) exposed.push('disclaim');
  lib.symbols.kill(pid[0], 9);
}

// launchd's jobs, in any domain.
for (const domain of [`gui/${Deno.uid()}`, `user/${Deno.uid()}`, 'system']) {
  const out = await new Deno.Command('/bin/launchctl', { args: ['print', domain], stdout: 'null', stderr: 'null' }).output();
  if (out.success) { exposed.push('launchd'); break; }
}
console.log(JSON.stringify(exposed));
