// The content hash of what the controller image bakes in (PRONTO-3374): the Dockerfile and every file it COPYs from the checkout, as `build.sh` tars them. It is the image's label
// `pronto.factory.source-hash` and `controllerJob.sourceHash` in substrate.cue: a unit case and `submit` compare the checkout's hash with the pinned one, so a pinned image is never
// older than the code that submits it. The baked substrate.json holds the pin itself, so its `image`, `sourceHash` and `registryPins` (which lists them) are left out (a re-pin must not change the hash it records).
// Usage: deno run --no-config --allow-read factory/imagehash.ts   (prints the hash)
import { createHash } from "node:crypto";
import { join } from "node:path";

const ROOT = decodeURIComponent(new URL("../", import.meta.url).pathname).replace(/\/+$/, "");
const DOCKERFILE = "factory/sandbox/controller/Dockerfile";
/** The baked file whose own pin is not part of the hash. */
const PIN_HOLDER = "factory/substrate.json";

/** The files the Dockerfile COPYs from the build context (the CLI added in the VM, `--from` copies and the Dockerfile's own are not among them). */
export function bakedFiles(dockerfile: string): string[] {
  const files: string[] = [];
  for (const line of dockerfile.split("\n")) {
    const w = line.trim().split(/\s+/);
    if (w[0] !== "COPY" || w[1].startsWith("-") || w[1] === "kubectl-ate") continue;
    files.push(...w.slice(1, -1));
  }
  return files;
}

/** What of a baked file the hash reads: the pin holder without its own pin, every other file as it is. */
function contentOf(rel: string, bytes: Uint8Array): Uint8Array {
  if (rel !== PIN_HOLDER) return bytes;
  const j = JSON.parse(new TextDecoder().decode(bytes));
  delete j?.controllerJob?.image;
  delete j?.controllerJob?.sourceHash;
  delete j?.registryPins; // lists the controller's own image (and the meter's), so it moves with a re-pin
  return new TextEncoder().encode(JSON.stringify(j));
}

/** The hash of the Dockerfile and its sources under `root`. */
export function sourceHash(root: string = ROOT): string {
  const dockerfile = Deno.readTextFileSync(join(root, DOCKERFILE));
  const files = [...new Set([DOCKERFILE, ...bakedFiles(dockerfile)])].sort();
  const h = createHash("sha256");
  for (const rel of files) {
    const bytes = contentOf(rel, Deno.readFileSync(join(root, rel)));
    h.update(`${rel}\0${createHash("sha256").update(bytes).digest("hex")}\n`);
  }
  return h.digest("hex");
}

if (import.meta.main) console.log(sourceHash());
