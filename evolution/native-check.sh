#!/bin/sh
# Test the OS policy independently of Deno's own permission checks.
set -eu
profile=$(cd "$(dirname "$0")" && pwd -P)/native.sb
deno=$(command -v deno)
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
trap 'rm -rf "$root"' EXIT
mkdir "$root/src" "$root/tmp"
echo inside > "$root/src/input"
echo outside > "$root/other"
ln -s "$root/other" "$root/tmp/link"
cd "$root/tmp"
env -i HOME="$PWD" DENO_DIR="$PWD/cache" DENO_NO_UPDATE_CHECK=1 \
  /usr/bin/sandbox-exec -D "DENO=$deno" -D "SOURCE=$root/src" -D "SCRATCH=$PWD" -f "$profile" \
  "$deno" eval --no-config '
    async function denied(action) {
      try { await action(); } catch (error) {
        if (error instanceof Deno.errors.PermissionDenied) return;
        throw error;
      }
      throw new Error(`Unexpected sandbox access: ${action}`);
    }
    if (Deno.readTextFileSync("../src/input").trim() !== "inside") throw new Error("Missing input");
    Deno.writeTextFileSync("output", "ok");
    await denied(() => Deno.readTextFileSync("../other"));
    await denied(() => Deno.readTextFileSync("link"));
    await denied(() => Deno.writeTextFileSync("../src/input", "changed"));
    await denied(() => Deno.writeTextFileSync("../other", "changed"));
    await denied(() => Deno.connect({hostname: "127.0.0.1", port: 1}));
    await denied(() => new Deno.Command("/bin/sh", {args: ["-c", "exit 0"]}).output());
  '
test "$(cat output)" = ok
