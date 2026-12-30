// What a browser does for <details>, which linkedom leaves out: a click on its summary opens or closes it, opening
// one closes the others of its `name`, and each change fires toggle, once, after the page's own turn.
export function installDetails(document, HTMLElement, Event, MutationObserver) {
  // linkedom has no class for <details> or <dialog>, so `open` is lent to those two elements only.
  Object.defineProperty(HTMLElement.prototype, "open", {
    configurable: true,
    get() { return /^(details|dialog)$/.test(this.localName) ? this.hasAttribute("open") : undefined; },
    set(v) {
      if (/^(details|dialog)$/.test(this.localName)) this.toggleAttribute("open", !!v);
      else Object.defineProperty(this, "open", { configurable: true, writable: true, value: v });
    },
  });
  new MutationObserver((records) => {
    const was = new Map(); // a details changed twice in a turn is told of once, or not at all when it is back as it was
    for (const { target, oldValue } of records) if (target.localName === "details" && !was.has(target)) was.set(target, oldValue !== null);
    for (const [el, before] of was) {
      if (el.open === before) continue;
      const name = el.open && el.getAttribute("name");
      if (name) for (const other of document.querySelectorAll("details[open]")) if (other !== el && other.getAttribute("name") === name) other.open = false;
      const [oldState, newState] = before ? ["open", "closed"] : ["closed", "open"];
      el.dispatchEvent(Object.assign(new Event("toggle"), { oldState, newState }));
    }
    // linkedom tells of attributes below the document only to an observer of its children too.
  }).observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ["open"], attributeOldValue: true });
  document.addEventListener("click", (ev) => {
    // A link or a control inside the summary keeps its own action.
    const summary = ev.defaultPrevented ? null : ev.target?.closest?.("summary,a[href],button,input,select,textarea");
    const details = summary?.localName === "summary" ? summary.parentElement : null;
    if (details?.localName === "details" && [...details.children].find((c) => c.localName === "summary") === summary) details.open = !details.open;
  });
}
