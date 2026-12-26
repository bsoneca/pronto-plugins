// Trusted, and run as the patch account outside the sandbox: becomes a step's
// command. It first drops the port to launchd that sudo leaves in place, so the
// step reads no launchd job and reaches no service. The task holds that port
// twice, as its bootstrap port and among its registered ports, and a child
// inherits both. Usage: hostile-launch.js <JSON: cwd, argv, env, launchd>
const { cwd, argv, env, launchd } = JSON.parse(Deno.args[0]);
const lib = Deno.dlopen('/usr/lib/libSystem.B.dylib', {
  task_self_trap: { parameters: [], result: 'u32' },
  task_set_special_port: { parameters: ['u32', 'i32', 'u32'], result: 'i32' },
  mach_ports_register: { parameters: ['u32', 'pointer', 'u32'], result: 'i32' },
  signal: { parameters: ['i32', 'usize'], result: 'usize' },
  sigprocmask: { parameters: ['i32', 'buffer', 'pointer'], result: 'i32' },
  execve: { parameters: ['buffer', 'buffer', 'buffer'], result: 'i32' },
});
const TASK_BOOTSTRAP_PORT = 4, SIG_SETMASK = 3;
const self = lib.symbols.task_self_trap();
if (!launchd && (lib.symbols.task_set_special_port(self, TASK_BOOTSTRAP_PORT, 0) !== 0 || lib.symbols.mach_ports_register(self, null, 0) !== 0)) {
  console.error('hostile: cannot drop the launchd port');
  Deno.exit(125);
}
const cstr = text => new TextEncoder().encode(`${text}\0`);
const strings = [argv, Object.entries(env).map(([name, value]) => `${name}=${value}`)].map(list => list.map(cstr));
const [args, vars] = strings.map(list => {
  const out = new BigUint64Array(list.length + 1);
  list.forEach((value, i) => { out[i] = BigInt(Deno.UnsafePointer.value(Deno.UnsafePointer.of(value))); });
  return out;
});
Deno.chdir(cwd);
// Deno ignores SIGPIPE, and an ignored signal stays ignored across an exec.
for (let sig = 1; sig < 32; sig++) lib.symbols.signal(sig, 0n);
lib.symbols.sigprocmask(SIG_SETMASK, new Uint32Array(1), null);
lib.symbols.execve(strings[0][0], args, vars);
console.error(`hostile: cannot start ${argv[0]}`);
Deno.exit(125);
