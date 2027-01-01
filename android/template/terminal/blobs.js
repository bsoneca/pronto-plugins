// Blob and its addresses. A blob holds the bytes the page gave it, or names a byte range of a clip packaged in
// the APK, whose bytes stay there (audio.js).

/** The bytes of a blob that is a PDF, whatever parameters follow its type, else null. */
export const pdfOf = (blob) => blob?.bytes && blob.type.split(";")[0].trim() === "application/pdf" ? blob.bytes : null;

export function installBlobs(g) {
  const urls = new Map();
  let next = 0;
  const bytes = (part) => {
    if (part instanceof Blob) {
      if (!part.bytes) throw new TypeError("The bytes of a packaged clip are not the page's to read");
      return part.bytes;
    }
    if (ArrayBuffer.isView(part)) return new Uint8Array(part.buffer, part.byteOffset, part.byteLength);
    return part instanceof ArrayBuffer ? new Uint8Array(part) : new g.TextEncoder().encode(String(part));
  };
  class Blob {
    constructor(parts = [], { type = "" } = {}) {
      this.type = String(type).toLowerCase();
      const [part] = parts;
      if (parts.length === 1 && typeof part?.path === "string") {
        if (!Number.isSafeInteger(part.offset) || !Number.isSafeInteger(part.size)) throw new TypeError("Expected a packaged clip's range");
        this.path = part.path;
        this.offset = part.offset;
        this.size = part.size;
        return;
      }
      const all = parts.map(bytes);
      this.size = all.reduce((n, b) => n + b.length, 0);
      this.bytes = new Uint8Array(this.size);
      let at = 0;
      for (const b of all) { this.bytes.set(b, at); at += b.length; }
    }
    slice(start = 0, end = this.size, type = "") {
      const bound = (n) => n < 0 ? Math.max(this.size + Math.trunc(n), 0) : Math.min(Math.trunc(n), this.size);
      const from = bound(start), size = Math.max(0, bound(end) - from);
      return new Blob([this.bytes ? this.bytes.subarray(from, from + size) : { path: this.path, offset: this.offset + from, size }], { type });
    }
    async arrayBuffer() { return bytes(this).slice().buffer; }
    async text() { return new g.TextDecoder().decode(bytes(this)); }
  }
  g.Blob = Blob;
  g.URL.createObjectURL = (blob) => {
    const url = `blob:${g.location.origin}/${++next}`;
    urls.set(url, blob);
    return url;
  };
  g.URL.revokeObjectURL = (url) => urls.delete(url);
  return urls;
}
