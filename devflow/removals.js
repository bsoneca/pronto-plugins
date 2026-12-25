// Which removal issues the released hook files (devflow/hook.ts fileRemovals). Pure, and in a file of its own beside flow.js: flow.js is
// baked into the factory controller image (factory/sandbox/controller/Dockerfile), so a change to it needs that image rebuilt and re-pinned,
// and this rule is the hook's alone.

/** Which of the removals due (`removalsDue`) are filed, and which are left out with the reason. A removal makes a feature
 * permanent, so a flag is left out when the owner holds it (`held`, the flow's flagsHeld), when it is no longer in the newest
 * flags.json (`present`, the names of its flags, or null when that history could not be read: already removed from the app),
 * when production could not be read (`live` null: nothing is filed for the app that run), when production's OFREP does not
 * know it (a server flag: flags.json can say on while it is off live, so the live store is checked by hand), and when production
 * answers off or anything but true (`live`, `{flag: value}`). `{file, left}`. */
export function removalsChecked(due, app, held, live, present) {
  const heldBy = new Map((held ?? []).filter((h) => h.app === app).map((h) => [h.flag, h.why]));
  const file = [];
  const left = [];
  for (const d of due ?? []) {
    const v = live?.[d.flag];
    let why = null;
    if (heldBy.has(d.flag)) why = `held in flagsHeld: ${heldBy.get(d.flag)}`;
    else if (present && !present.includes(d.flag)) why = "already removed from the app";
    else if (live == null) why = "production's flags could not be read";
    else if (v === false) why = "off in production";
    else if (v == null) why = "server flag: check the live store by hand";
    else if (v !== true) why = `production answers ${JSON.stringify(v)}, not on`;
    (why ? left.push({ flag: d.flag, why }) : file.push(d));
  }
  return { file, left };
}
