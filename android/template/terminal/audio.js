// Packaged audio stays in the APK: a clip is a blob that names a byte range there (blobs.js), including when a
// hatch slices several numbered clips out of the same recording. `urls` holds the blobs by address.
export function installAudio(g, send, urls) {
  const playing = new Map();
  let next = 0;
  g.Audio = class {
    constructor(src = "") { this.src = src; }
    removeAttribute(name) { if (name === "src") this.src = ""; }
    play() {
      this.pause();
      const clip = urls.get(this.src);
      if (clip && !clip.path) return Promise.reject(new Error("Expected packaged audio"));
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
  return (path, size) => new g.Blob([{ path, offset: 0, size }], { type: "audio/mpeg" });
}
