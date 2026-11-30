// What the runner does with a local stack before its first scenario, and how a sign-up is pressed: the decisions, apart from the browser, so the
// cases can ask them.

// The address a stack's test rows may be written to, or why there is none: this machine's door only (never a name, never production), and only when a
// stack's own command runs this (tests/slot.ts sets STACK_SLOT for the command it runs; a local `sayt` run sets SAYT_PLATFORM to local or host). Under
// a slot the door's port must also be the slot's own: within its range of 100 from STACK_PORT_BASE (33000 unless set), or the door the slot named.
export const stackTarget = (url: string, env: { get(k: string): string | undefined }, onProduction: boolean): { target: { url: string; host: string } } | { why: string } => {
  if (onProduction) return { why: "this is production" };
  let u: URL;
  try { u = new URL(url); } catch { return { why: `${url} is no address` }; }
  if (!["localhost", "127.0.0.1", "[::1]"].includes(u.hostname)) return { why: `${u.hostname} is not this machine's loopback` };
  const slot = env.get("STACK_SLOT");
  if (!slot && !["local", "host"].includes(env.get("SAYT_PLATFORM") ?? "")) return { why: "no STACK_SLOT (tests/slot.ts) and SAYT_PLATFORM is not local or host: not a stack of ours" };
  if (slot) {
    const n = Number(slot), base = Number(env.get("STACK_PORT_BASE") ?? "33000"), port = Number(u.port);
    const lo = base + 100 * (n - 1);
    const named = ["CADDY_DOOR_PORT", "CADDY_TLS_HOST_PORT"].map((k) => env.get(k)).filter((v): v is string => !!v).map(Number);
    if (!Number.isInteger(n) || n < 1 || !(port >= lo && port < lo + 100) && !named.includes(port)) return { why: `port ${u.port || "default"} is not slot ${slot}'s (${lo}-${lo + 99})` };
  }
  return { target: { url: u.origin, host: u.host } };
};

// The presses a guest's sign-up is made of, by what the strip draws. Before omnishell 0.37 it holds a hidden register button; from 0.37 the chip
// opens a panel, its passkey way opens a name field, and its go button makes the account. A press is waited for where it is attached (the strip is
// hidden on a play screen), and the go button also until it is enabled; each is named so a failure says which press it was.
export const signUpPresses = (hasRegister: boolean): { name: string; selector: string }[] =>
  hasRegister
    ? [{ name: "the register button", selector: "body > nav .shell-register" }]
    : [
      { name: "the sign-in chip", selector: "body > nav .shell-signin" },
      { name: "the passkey way", selector: "body > nav .shell-passkey:not([hidden])" },
      { name: "the passkey step's go button", selector: "body > nav .shell-passkey-form .shell-passkey-go:not([disabled]):not([aria-disabled=\"true\"])" },
    ];
