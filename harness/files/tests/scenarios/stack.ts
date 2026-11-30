// What the runner does with a local stack before its first scenario, and how a sign-up is pressed: the decisions, apart from the browser, so the
// cases can ask them.

// The address a stack's test rows may be written to: this machine's door only (never a name, never production), and only when a stack's own
// command runs this (tests/slot.ts sets STACK_SLOT for the command it runs, and a local `sayt` run sets SAYT_PLATFORM=local). Anything else is
// no stack of ours: the hook is not called.
export const stackTarget = (url: string, env: { get(k: string): string | undefined }, onProduction: boolean): { url: string; host: string } | null => {
  if (onProduction) return null;
  let u: URL;
  try { u = new URL(url); } catch { return null; }
  if (!["localhost", "127.0.0.1", "[::1]"].includes(u.hostname)) return null;
  if (!env.get("STACK_SLOT") && env.get("SAYT_PLATFORM") !== "local") return null;
  return { url: u.origin, host: u.host };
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
