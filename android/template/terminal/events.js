// The page's events, which go from the window down to their target and back up, as a browser's do. linkedom's path ends
// at document, it calls a node's listeners on the way up only, a capturing one among them, and it never drops one whose
// `signal` aborted. Omnishell follows a link from a capturing listener on window, and a page stops a form's own submit
// from one above the form.
const held = new WeakMap(); // node or window -> type -> its listeners, in order
const captures = (options) => options === true || !!options?.capture;

function on(type, fn, options) {
  if (!fn || options?.signal?.aborted) return;
  const types = held.get(this) ?? new Map();
  held.set(this, types);
  const listeners = types.get(type) ?? [];
  types.set(type, listeners);
  const capture = captures(options);
  if (listeners.some((l) => l.fn === fn && l.capture === capture)) return;
  const listener = { fn, capture, once: !!options?.once };
  listeners.push(listener);
  options?.signal?.addEventListener("abort", () => { if (listeners.includes(listener)) listeners.splice(listeners.indexOf(listener), 1); }, { once: true });
}

function off(type, fn, options) {
  const listeners = held.get(this)?.get(type);
  const i = listeners?.findIndex((l) => l.fn === fn && l.capture === captures(options));
  if (i >= 0) listeners.splice(i, 1);
}

function call(at, event, capture) {
  const listeners = held.get(at)?.get(event.type);
  if (!listeners || event.cancelBubble) return;
  event.currentTarget = at;
  event.eventPhase = at === event.target ? event.AT_TARGET : capture ? event.CAPTURING_PHASE : event.BUBBLING_PHASE;
  for (const l of [...listeners]) {
    if (l.capture !== capture || !listeners.includes(l)) continue;
    if (l.once) listeners.splice(listeners.indexOf(l), 1);
    try {
      if (typeof l.fn === "function") l.fn.call(at, event);
      else l.fn.handleEvent(event);
    } catch (e) {
      // Reported as a task of its own, so the listeners after it still hear the event.
      setTimeout(() => { throw e; }, 0);
    }
    if (event._stopImmediatePropagationFlag) return;
  }
}

function travel(path, event) {
  event.target = path[0];
  event._path = path.map((currentTarget) => ({ currentTarget, target: path[0] }));
  for (const at of [...path].reverse()) call(at, event, true);
  for (const at of event.bubbles ? path : path.slice(0, 1)) call(at, event, false);
  event._path = [];
  event.currentTarget = null;
  event.eventPhase = event.NONE;
  // A stop holds for one journey: the same event sent again is heard.
  event.cancelBubble = event._stopImmediatePropagationFlag = false;
  return !event.defaultPrevented;
}

/** Gives the nodes of `document` a browser's listeners and dispatch, and answers its window's. */
export function windowEvents(win, document) {
  let proto = document;
  while (!Object.hasOwn(proto, "dispatchEvent")) proto = Object.getPrototypeOf(proto);
  proto.addEventListener = on;
  proto.removeEventListener = off;
  proto.dispatchEvent = function (event) {
    const path = [];
    for (let n = this; n; n = n === document ? null : n._getParent?.()) path.push(n);
    // A picture's load stops at the document, so it is never taken for the page's.
    if (path.at(-1) === document && event.type !== "load") path.push(win);
    return travel(path, event);
  };
  const events = { addEventListener: on.bind(win), removeEventListener: off.bind(win), dispatchEvent: (event) => travel([win], event) };
  // linkedom makes defaultView an event target of its own when one of these is first read, and only then lets them be set.
  void document.defaultView.addEventListener;
  Object.assign(document.defaultView, events);
  return { on: events.addEventListener, off: events.removeEventListener, fireWindow: (_type, event) => { travel([win], event); } };
}
