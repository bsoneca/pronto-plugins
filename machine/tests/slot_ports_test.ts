// slotPorts (slot.ts, PRONTO-697): the host integrate's stack ports are the slot's own.
import { strict as assert } from "node:assert";
import { slotPorts } from "../slot.ts";

const script = [
  "  mut next_p = (15000 + (random int 0..199) * 200)",
  "  for suite in $suites {",
  "    let alloc = (probe $next_p)",
  "    $next_p = ($alloc._next | into int)",
  "  }",
].join("\n");

Deno.test("the three anchors are rewritten to the slot's range, indentation kept", () => {
  const out = slotPorts(script, 3, 33231, 33299);
  assert.ok(out.includes("  let first_p = 33231\n  let last_p = 33299\n  mut next_p = $first_p\n"));
  assert.ok(out.includes("    $next_p = $first_p\n    let alloc = ("));
  assert.ok(out.includes("    if ($alloc._next | into int) > ($last_p + 1) { error make {msg: 'the integrate stack needs more ports than slot 3 has (33231-33299)'} }\n    $next_p = ($alloc._next | into int)"));
  assert.ok(!out.includes("15000"));
});

Deno.test("a script without exactly one of each anchor fails, naming it", () => {
  assert.throws(() => slotPorts("echo hi", 3, 33231, 33299), /no `mut next_p/);
  assert.throws(() => slotPorts(script + "\n" + script, 3, 33231, 33299), /found other than once/);
});

Deno.test("a slot with no port left fails", () => {
  for (const [f, l] of [[33300, 33299], [0, 99]]) assert.throws(() => slotPorts(script, 3, f, l), /no port left/);
});
