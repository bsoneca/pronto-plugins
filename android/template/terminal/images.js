// What a browser does for an <img>, which linkedom leaves out: the host loads the picture (`ask`, an id and an
// address) and answers with its size, or 0 by 0 when it cannot be loaded. The answer sets complete, naturalWidth
// and naturalHeight, and fires load or error.
export function installImages(Image, Event, ask) {
  const loads = new WeakMap(); // the latest load of each image
  const waiting = new Map();
  let next = 1;
  const start = (img) => {
    const src = img.getAttribute("src");
    const load = { src, done: src === null, width: 0, height: 0 };
    loads.set(img, load);
    if (load.done) return load;
    const id = next++;
    waiting.set(id, { img, load });
    let url = null;
    try { if (src) url = new URL(src, img.ownerDocument.baseURI).href; } catch { /* no address: an error, as in a browser */ }
    if (url) ask(id, url); else setTimeout(answer, 0, id, 0, 0);
    return load;
  };
  const answer = (id, width, height) => {
    const { img, load } = waiting.get(id) ?? {};
    waiting.delete(id);
    if (!img || loads.get(img) !== load) return; // the image has another source by now
    Object.assign(load, { done: true, width, height });
    img.dispatchEvent(new Event(width ? "load" : "error"));
  };
  // An image the page wrote as HTML starts here, when it is first drawn or asked about.
  const loadOf = (img) => {
    const load = loads.get(img);
    return load && load.src === img.getAttribute("src") ? load : start(img);
  };
  const { setAttribute } = Image.prototype;
  // Setting a source loads it, the same one too. linkedom's `src` property sets the attribute.
  Image.prototype.setAttribute = function (name, value) {
    setAttribute.call(this, name, value);
    if (String(name).toLowerCase() === "src") start(this);
  };
  const get = (name, read) => Object.defineProperty(Image.prototype, name, { configurable: true, get() { return read(loadOf(this)); } });
  get("complete", (l) => l.done);
  get("naturalWidth", (l) => l.width);
  get("naturalHeight", (l) => l.height);
  return { answer, loadOf };
}
