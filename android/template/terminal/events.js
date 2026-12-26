// Linkedom's event path ends at document. Omnishell listens for links on window
// in capture, before the target. Other window listeners run after bubbling.
export function windowEvents(win) {
  const events = new Map();
  const captures = (options) => options === true || !!options?.capture;
  function on(type, fn, options) {
    if (!fn || options?.signal?.aborted) return;
    const listeners = events.get(type) ?? [];
    const capture = captures(options);
    if (listeners.some((l) => l.fn === fn && l.capture === capture)) return;
    const listener = { fn, capture, once: options?.once };
    listeners.push(listener);
    events.set(type, listeners);
    options?.signal?.addEventListener("abort", () => {
      if (listeners.includes(listener)) off(type, fn, capture);
    }, { once: true });
  }
  function off(type, fn, options) {
    const listeners = events.get(type);
    const i = listeners?.findIndex((l) => l.fn === fn && l.capture === captures(options));
    if (i >= 0) listeners.splice(i, 1);
  }
  function fire(type, event, capture, target) {
    const listeners = events.get(type);
    if (!listeners) return;
    event.target = target;
    event.currentTarget = win;
    event.eventPhase = target === win ? event.AT_TARGET : capture ? event.CAPTURING_PHASE : event.BUBBLING_PHASE;
    for (const l of [...listeners]) {
      if (l.capture !== capture || !listeners.includes(l)) continue;
      if (l.once) off(type, l.fn, capture);
      if (typeof l.fn === "function") l.fn.call(win, event);
      else l.fn.handleEvent(event);
      if (event._stopImmediatePropagationFlag) break;
    }
    event.currentTarget = null;
    event.eventPhase = event.NONE;
  }
  function fireWindow(type, event) {
    fire(type, event, true, win);
    if (!event._stopImmediatePropagationFlag) fire(type, event, false, win);
  }
  function dispatchGesture(el, event) {
    fire(event.type, event, true, el);
    if (!event.cancelBubble) el.dispatchEvent(event);
    if (event.bubbles && !event.cancelBubble) fire(event.type, event, false, el);
  }
  return { on, off, fireWindow, dispatchGesture };
}
