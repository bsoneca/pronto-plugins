// Packaged audio stays in the APK. A blob is a byte range, including when a
// hatch slices several numbered clips out of the same recording.
export function installAudio(g, send) {
  const urls = new Map();
  const playing = new Map();
  let next = 0;
  class Clip {
    constructor(parts, { type = "" } = {}) {
      const [part] = parts;
      if (parts.length !== 1 || typeof part?.path !== "string" || !Number.isSafeInteger(part.offset) || !Number.isSafeInteger(part.size)) {
        throw new TypeError("Expected one packaged audio clip");
      }
      this.path = part.path;
      this.offset = part.offset;
      this.size = part.size;
      this.type = type;
    }
    slice(start = 0, end = this.size, type = "") {
      const bound = (n) => n < 0 ? Math.max(this.size + Math.trunc(n), 0) : Math.min(Math.trunc(n), this.size);
      const from = bound(start);
      return new Clip([{ path: this.path, offset: this.offset + from, size: Math.max(0, bound(end) - from) }], { type });
    }
  }
  g.Blob = Clip;
  g.URL.createObjectURL = (clip) => {
    const url = `blob:${g.location.origin}/${++next}`;
    urls.set(url, clip);
    return url;
  };
  g.URL.revokeObjectURL = (url) => urls.delete(url);
  g.Audio = class {
    constructor(src = "") { this.src = src; }
    removeAttribute(name) { if (name === "src") this.src = ""; }
    play() {
      this.pause();
      const clip = urls.get(this.src);
      const url = new g.URL(clip?.path ?? this.src, g.location.href);
      if (url.origin !== g.location.origin || !url.pathname.startsWith("/shell/") || !this.src) {
        return Promise.reject(new Error("Expected packaged audio"));
      }
      this.id = ++next;
      return new Promise((resolve, reject) => {
        playing.set(this.id, { audio: this, resolve, reject });
        send(this.id, url.pathname.slice(7), clip?.offset ?? 0, clip?.size ?? -1);
      });
    }
    pause() {
      const pending = playing.get(this.id);
      if (!pending) return;
      playing.delete(this.id);
      pending.reject(new Error("Playback interrupted"));
      send(this.id, "", 0, 0);
    }
  };
  g.__onAudio = (id, state) => {
    const p = playing.get(id);
    if (!p) return;
    if (state === "playing") return p.resolve();
    playing.delete(id);
    if (state === "ended") p.audio.onended?.();
    else {
      p.reject(new Error("Playback failed"));
      p.audio.onerror?.();
    }
  };
  return (path, size) => new Clip([{ path, offset: 0, size }], { type: "audio/mpeg" });
}
