// Writes what the page heard into #log, so a check reads the DOM's own answer to a native touch.
export default function mount(screen) {
  const at = (id) => screen.querySelector(`#${id}`);
  const say = (text) => { at("log").textContent = text; };
  // Set here, past the shell's own wiring: these are the marks a ticked hatch's controls carry.
  at("menu").setAttribute("data-on-contextmenu", "");
  at("hold").setAttribute("data-hatch-hold", "hold");
  const fields = ["name", "secret", "note", "colour"];
  const listeners = [
    ["note", "input", () => { at("note").value = at("note").value.toUpperCase().slice(0, 4); }],
    ...fields.map((id) => [id, "input", () => say(`${id}=${at(id).value}`)]),
    ["agree", "change", () => say(`agree=${at("agree").checked}`)],
    ["one", "change", () => say(`one=${at("one").checked}`)],
    ["clear", "click", () => { for (const id of fields.slice(0, 3)) at(id).value = ""; say("cleared"); }],
    ["terms", "click", (e) => { e.preventDefault(); say("terms"); }],
    ["menu", "contextmenu", () => say("menu")],
    ["hold", "pointerdown", () => say("down")],
    ["hold", "pointerup", () => say(`${at("log").textContent} up`)],
    ["full", "click", () => {
      document.documentElement.setAttribute("data-display", "fullscreen");
      // A fullscreen page is the screen: what would not fit on it goes.
      for (const el of [...screen.children]) if (el.id !== "log") el.remove();
      const dock = document.createElement("div");
      dock.id = "dock";
      dock.textContent = "Dock";
      screen.append(dock);
      say("full");
    }],
  ].map(([id, type, run]) => { at(id).addEventListener(type, run); return () => at(id)?.removeEventListener(type, run); });
  return () => { for (const off of listeners) off(); };
}
