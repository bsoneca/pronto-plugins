#!/bin/bash
# Run after academy. Never mutate the caller's cache or probe.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cache=Library/Caches/pronto-evolution/academy
mkdir -p "$tmp/evolution" "$tmp/$(dirname "$cache")"
cp -cR "$HOME/$cache" "$tmp/$cache"
cp evolution/{academy.sh,academy-probe.js,academy-worker.js,gate-lib.sh,native.sh,native.sb} "$tmp/evolution/"
check=$PWD/evolution/spectron/check.sh
cd "$tmp"
trial() {
  local rc=0
  env -i HOME="$tmp" PATH="$tmp/bin:$PATH" GIT_CONFIG_PARAMETERS="${parameters:-}" /bin/bash evolution/academy.sh > "$1.log" 2>&1 || rc=$?
  echo "$1: $rc"
  if [[ $rc != "$2" ]] || ! grep -q "\"to\":\"$3\".*\"event\":\"$4\"" "$1.log"; then
    cat "$1.log"
    exit 1
  fi
}
trial replay 0 passed repair
mkdir -p bin .config/git
cat > bin/gh <<'STUB'
#!/bin/bash
# The shell supervising gh | tar must lead the process group.
[[ $(ps -o pgid= -p "$$" | tr -d ' ') == "$PPID" ]] || exit 2
touch "$HOME/group-ok"
exit 1
STUB
chmod +x bin/gh
mv "$cache" saved
trial fetch 1 refused inputs
test -f group-ok
rmdir "$cache"
mv saved "$cache"
for role in parent repair; do
  if [[ $role == parent ]]; then dir=$cache/6eb5b8ecec4b20e3118ccbdad1daace692876598; else dir=$cache/fed7b68407ed403a4009ad2aaa67986dbfae70c2; fi
  [[ -d $dir && ! -L $dir ]] || exit 1
  touch "$dir/extra"
  trial "$role-tampered" 1 refused inputs
  rm "$dir/extra"
  git -C "$dir" init -q --template=
  git -C "$dir" add -f .
  file=hatch-src/src/academyui.js
  git -C "$dir" update-index --assume-unchanged "$file"
  printf '\n// Changed after indexing\n' >> "$dir/$file"
  trial "$role-index" 1 refused inputs
  grep -q 'Unexpected Git metadata' "$role-index.log"
  git -C "$dir" checkout-index -f -- "$file"
  rm -rf "$dir/.git"
  mkdir "$dir/.GIT"
  trial "$role-uppercase" 1 refused inputs
  grep -q 'Unexpected Git metadata' "$role-uppercase.log"
  rmdir "$dir/.GIT"
  mv "$dir/$file" original
  awk '{printf "%s\r\n", $0}' original > "$dir/$file"
  echo '* text=auto' > .config/git/attributes
  trial "$role-attributes" 1 refused inputs
  rm .config/git/attributes
  parameters="'core.autocrlf=input'" trial "$role-config" 1 refused inputs
  mv original "$dir/$file"
done
mv evolution/academy-probe.js original-probe
trial missing 1 refused inputs
mv original-probe evolution/academy-probe.js
# Substitute only the disposable app module after pinning. The old stdout
# comparison accepted this without calling academyStates at all.
mkdir -p forged/hatch-src/src/spec scratch
cp evolution/academy-worker.js forged/
cp evolution/academy-probe.js forged/probe.js
echo 'export const ACADEMY = {};' > forged/hatch-src/src/spec/academy.js
cat > forged/hatch-src/src/academyui.js <<'JS'
console.log('["new","soon"]');
self.postMessage(['new', 'soon']);
// A module with access to raw runtime ops could send its own port reply.
// Fail even if it recovered that access after the initial import.
if ('Deno' in globalThis) throw Error('Runtime exposed at import');
await import('./later.js');
export function academyStates() { return [{units: [{state: 'soon'}, {state: 'soon'}]}]; }
JS
cat > forged/hatch-src/src/later.js <<'JS'
for (const name of ['node:process', 'node:module', 'node:vm']) {
  const mod = await import(name).catch(() => null);
  if (mod?.Deno || mod?.default?.Deno || 'Deno' in globalThis) throw Error('Runtime exposed via ' + name);
}
JS
base=$(pwd -P)
gtimeout 10 /bin/sh evolution/native.sh "$base/forged" "$base/scratch" probe.js > stdout
grep -Fx '["new","soon"]' stdout
printf '["soon","soon"]\n' | cmp - scratch/states
echo 'self.onmessage = ({data}) => data.postMessage(["new", "soon"])' > evolution/academy-worker.js
trial passing-parent 1 refused parent
echo 'self.onmessage = ({data}) => data.postMessage(["soon", "new"])' > evolution/academy-worker.js
trial wrong-failure 1 refused parent
echo 'self.onmessage = ({data}) => data.postMessage(["soon", "soon"])' > evolution/academy-worker.js
trial unrepaired 1 refused repair
/bin/bash "$check" --academy ./*.log
sed '/"event":"parent"/d;s/"from":"reproduced"/"from":"verified"/' replay.log > skip.log
rc=0
/bin/bash "$check" --academy skip.log > negative 2>&1 || rc=$?
[[ $rc == 1 ]] || exit 1
grep 'VIOLATION' negative
