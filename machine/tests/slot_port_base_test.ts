// STACK_PORT_BASE (slot.ts, PRONTO-2270): where slot 1's ports start.
import { strict as assert } from "node:assert";
import { doorOf, layout, portBase, slots } from "../slot.ts";

Deno.test("unset or empty keeps the default 33000 and 100 per slot", () => {
  assert.equal(portBase(undefined), 33000);
  assert.equal(portBase(""), 33000);
  assert.equal(doorOf(1, 33000), 33000);
  assert.equal(doorOf(3, 33000), 33200);
});

Deno.test("a custom base moves every slot's range and layout", () => {
  assert.equal(portBase("40000"), 40000);
  assert.equal(doorOf(1, 40000), 40000);
  assert.equal(doorOf(2, 40000), 40100);
  assert.equal(doorOf(slots, 49536) + 99, 65535);
  const compose = "a: ${DB_PORT:-5432}\nb: ${CADDY_DOOR_PORT:-8080}\n";
  const l = layout(compose, 1);
  assert.equal(l.door, doorOf(1));
  assert.equal(l.ports.DB_PORT, doorOf(1) + 1);
});

Deno.test("non-numeric, out of range and too-high bases are refused", () => {
  for (const v of ["abc", "33000.5", "-1", "1e4", "1023", "0", "65001", "49537", "65535", "0x9000"])
    assert.throws(() => portBase(v), /STACK_PORT_BASE/, v);
  assert.equal(portBase("1024"), 1024);
  assert.equal(portBase("49536"), 49536);
});
