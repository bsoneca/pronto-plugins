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

// The strip shows a person, so a sign-up is made: omnishell 0.40's authPosture says "user" for one, "guest" for a guest that wrote, and "anonymous" for one that has
// not (renderSignin sets it before the guest is shown), and the page has no data-auth before it boots. A chip gone is not a sign-up: boot removes the served box, and
// a page with no nav has none.
export const personStrip = (strip: { auth?: string | null; hasPerson?: boolean }): boolean => strip.auth === "user" || strip.hasPerson === true;

// The passkey step's name field, and four base-36 characters for a name that is unlike another's.
export const NAME_FIELD = "body > nav .shell-passkey-form input";
const fourBase36 = () => Math.random().toString(36).slice(2, 6).padEnd(4, "0");

// What the sign-up's presses need of a page, so the flow below runs against a fake one in the unit cases.
export type SignUpDriver = {
  has(selector: string): Promise<boolean>;
  // Whether the press ran: false where the element went before it could be pressed.
  press(selector: string): Promise<boolean>;
  // Types a value into a field; false where the field went before it could be.
  fill(selector: string, value: string): Promise<boolean>;
  // The chip's panel is open (aria-expanded="true").
  expanded(): Promise<boolean>;
  // The strip says the sign-up is made (a person, see personStrip). Asked only once the chip was pressed.
  finished(): Promise<boolean>;
  sleep(ms: number): Promise<void>;
  now(): number;
};

// A guest's sign-up, pressed until `end` (a time on the driver's clock). Before 0.37 the register button, once. From 0.37 the chip, the passkey way and
// the go button, and a step can be lost between them: omnishell 0.40's commitGuest (shell.js:602) replaces the whole `.shell-me` when the first write after a
// gesture commits the guest, and an open panel or step goes with it (Bonk writes a presence lease on load, so under load the commit lands after the presses).
// So the go button is looked for, and when it is absent `stepMs` after the press that should have brought it, the chip (the panel closed) or the passkey way
// (the panel open, the step gone) is pressed again, until `end`. Each re-press is named in the error.
export const signUp = async (d: SignUpDriver, hasRegister: boolean, end: number, stepMs = 3000, pollMs = 250, actor = "actor", random = fourBase36): Promise<void> => {
  const [first, way, go] = signUpPresses(hasRegister);
  const t0 = d.now(), at = () => `+${((d.now() - t0) / 1000).toFixed(1)}s`;
  const log: string[] = [];
  if (hasRegister) {
    while (d.now() < end) {
      if (await d.has(first.selector)) {
        if (await d.press(first.selector)) return;
        throw new Error(`sign-up: ${first.name} (${first.selector}): the press did not run`);
      }
      await d.sleep(pollMs);
    }
    throw new Error(`sign-up: ${first.name} (${first.selector}): not attached before the deadline`);
  }
  let chipAt = -Infinity, wayAt = -Infinity, goSeen = false, name: string | undefined;
  while (d.now() < end) {
    // Made already (by a press whose answer came late): nothing is pressed again, for a chip pressed once the account is made would close its panel.
    if (chipAt !== -Infinity && await d.finished()) return;
    if (await d.has(go.selector)) {
      // A name of its own for every sign-up: left empty, omnishell names the account for the device ("Mac"), a handle is that name and the last 4 hex of the guest's id,
      // and the guest's id is kept, so one name in many accounts meets itself (a 409 "name taken" that no press again mends). Made once; a retry reuses it.
      name ??= `${actor}-${random()}`;
      goSeen = true;
      // Never the go button on an empty field: it would be named for the device again.
      if (!await d.fill(NAME_FIELD, name)) {
        log.push(`the name field was not filled at ${at()}`);
        await d.sleep(pollMs);
        continue;
      }
      if (await d.press(go.selector)) return;
      log.push(`${go.name} was present at ${at()}, but its press did not run`);
      await d.sleep(pollMs);
      continue;
    }
    if (await d.has(first.selector)) {
      const open = await d.expanded();
      if (!open && d.now() - chipAt >= stepMs) {
        log.push(`${chipAt === -Infinity ? "pressed" : "re-pressed"} ${first.name} ${at()}${chipAt === -Infinity ? "" : " (the panel was closed)"}`);
        await d.press(first.selector); chipAt = d.now(); wayAt = -Infinity;
      } else if (open && d.now() - wayAt >= stepMs && await d.has(way.selector)) {
        log.push(`${wayAt === -Infinity ? "pressed" : "re-pressed"} ${way.name} ${at()}${wayAt === -Infinity ? "" : " (the step was gone)"}`);
        await d.press(way.selector); wayAt = d.now();
      }
    }
    await d.sleep(pollMs);
  }
  const named = goSeen ? go : chipAt === -Infinity ? first : wayAt === -Infinity ? way : go;
  throw new Error(`sign-up: ${named.name} (${named.selector}): not present before the deadline; ${log.join("; ") || "nothing pressed"}`);
};
