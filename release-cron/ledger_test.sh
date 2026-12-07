#!/usr/bin/env bash
# Checks the bisect's verdict ledger (PRONTO-991): bash release-cron/ledger_test.sh (deno, git; no network). bisect/verdicts.v2.jsonl holds a line a verdict; a line that cannot be read
# (an append cut off by a crash, two records run together) used to stop every later bisect, and the next append after a torn tail joined it into one more unreadable line.
#   1. `bisect --dry` over a ledger with a torn line keeps the readable verdict (a commit it says is good is not the culprit), reports the line, and names the culprit.
#   2. The ledger's append starts a line of its own after a tail with no newline, so one torn write damages one line only.
# Run as an app's copy is, in a scratch repository whose origin is a bare clone, with a fresh mktemp HOME and a stub `mise`: it never reads or writes the real state directory
# (~/.cache/pronto/release-cron), and --dry runs and writes nothing.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN RELEASE_CRON_BISECT_BY
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL $1" >&2; exit 1; }
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
sed "s|^const latchDir = \"/Library/pronto-cd/pause\";|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml
c=()
for i in 1 2 3; do echo "$i" > apps/demo/f.txt; git add -A; git -c user.email=t@t -c user.name=t commit -qm "change $i (#$i)"; c+=("$(git rev-parse HEAD)"); done
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin"
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
case "$*" in *"cue export"*) cat "$CONFIG" ;; *) exit 1 ;; esac
EOS
chmod +x "$T/bin/mise"
export HOME=$T/home CONFIG=$T/config
mkdir -p "$HOME"
cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["true"], "serving": ["true"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}}}
EOJ
state=$HOME/.cache/pronto/release-cron/demo; mkdir -p "$state/bisect" "$state/runs"
# main released c1, then failed on c3 (the merges between: c2 and c3).
{
  echo "{\"app\":\"demo\",\"started\":\"2026-12-01T10:00:00-03:00\",\"outcome\":\"released\",\"commit\":\"${c[0]}\"}"
  echo "{\"app\":\"demo\",\"started\":\"2026-12-01T12:00:00-03:00\",\"outcome\":\"failed\",\"commit\":\"${c[2]}\",\"why\":\"release@gcp failed (exit 1): nothing live\",\"cause\":\"releaseFailed\"}"
} > "$state/runs.jsonl"
# An earlier bisect found c2 good for this failure; a later append was cut off mid-line (no closing brace, no newline).
{
  printf '{"commit":"%s","kind":"release","names":[],"verdict":"good","at":"2026-12-01T12:30:00.000Z"}\n' "${c[1]}"
  printf '{"commit":"%s","kind":"release","names":[],"verdict":"bad","at":"2026-12-01T12:31:00.000Z"' "${c[1]}"
} > "$state/bisect/verdicts.v2.jsonl"
mkdir -p "$state/runs"; echo "verify: failed: check-online" > "$state/runs/2026-12-01T12:00:00-03:00.log"   # a release failure whose check a local run can retry (the machine's load decides a rehearsal's, so the case uses a release)
before=$(cat "$state/bisect/verdicts.v2.jsonl")
out=$T/out; code=0
(cd apps/demo && env PATH="$T/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo bisect --dry > "$out" 2>&1) || code=$?
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "1. the bisect with a torn ledger line must go on (exit 0), not exit $code"; }
grep -q "verdicts.v2.jsonl:2 is not a verdict (not JSON)" "$out" || { cat "$out" >&2; fail "1. the torn line is reported with its number"; }
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "1. the readable verdict (${c[1]:0:8} good) is kept: the culprit is ${c[2]:0:8}"; }
[ "$(cat "$state/bisect/verdicts.v2.jsonl")" = "$before" ] || fail "1. a dry bisect never writes the ledger"
echo "ok 1 a torn ledger line is reported and skipped, the readable verdicts kept"
# 2. the append after the torn tail.
parsed=$(cd "$T" && deno eval --no-config "
import { ledgerAppend, ledgerParse } from '$here/cron.js';
const f = '$state/bisect/verdicts.v2.jsonl';
ledgerAppend(f, { commit: '${c[2]}', kind: 'release', names: [], verdict: 'bad', at: '2026-12-01T12:40:00.000Z' });
const r = ledgerParse(Deno.readTextFileSync(f));
console.log(JSON.stringify({ good: r.verdicts.map((v) => v.commit.slice(0, 8) + ':' + v.verdict), damaged: r.damaged.map((d) => d.line) }));
")
want="{\"good\":[\"${c[1]:0:8}:good\",\"${c[2]:0:8}:bad\"],\"damaged\":[2]}"
[ "$parsed" = "$want" ] || fail "2. after a torn tail the new verdict is its own line and only the torn line is damaged: got $parsed, want $want"
[ "$(wc -l < "$state/bisect/verdicts.v2.jsonl" | tr -d ' ')" = 3 ] || fail "2. the file has three lines"
[ "$(tail -c1 "$state/bisect/verdicts.v2.jsonl" | xxd -p)" = 0a ] || fail "2. the file ends a line"
echo "ok 2 an append after a torn tail damages no line but the torn one"
# 3. runs.jsonl and bisects.jsonl with a damaged line: the runs around it still read (the failed run is found and bisected), and a run a readable record settled stays settled.
# (On main one bad line made both files read as empty: no failed run to bisect, or a settled one bisected and told again.)
state=$HOME/.cache/pronto/release-cron/demo
cp "$state/runs.jsonl" "$T/runs.good"
{ echo '{"app":"demo","started":"2026-12-01T09:00:00-03:00","outcom'; cat "$T/runs.good"; } > "$state/runs.jsonl"
rm -f "$state/bisect/verdicts.v2.jsonl"
code=0; (cd apps/demo && env PATH="$T/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo bisect --dry > "$out" 2>&1) || code=$?
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "3. a torn line in runs.jsonl must not stop the bisect (exit $code)"; }
grep -q "runs.jsonl:1 is not a record (not JSON)" "$out" || { cat "$out" >&2; fail "3. the torn runs.jsonl line is reported with its number"; }
[ "$(grep -c 'runs.jsonl:1 is not a record' "$out")" = 1 ] || fail "3. the line is reported once"
grep -q "failed on ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "3. the failed run after the torn line is still found"; }
echo "ok 3 a torn runs.jsonl line is reported and skipped, the runs around it kept"
printf '{"of":"2026-12-01T12:00:00-03:00","kind":"release","names":[],"green":"x","failing":"y","ran":0,"fromRecords":0,"why":"settled"}\n{"of":"2026-12-01T12:5' > "$state/bisect/bisects.jsonl"
code=0; (cd apps/demo && env PATH="$T/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo bisect --dry > "$out" 2>&1) || code=$?
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "4. a torn line in bisects.jsonl must not stop the bisect (exit $code)"; }
grep -q "bisects.jsonl:2 is not a record (not JSON)" "$out" || { cat "$out" >&2; fail "4. the torn bisects.jsonl line is reported"; }
grep -q "no failed run unbisected" "$out" || { cat "$out" >&2; fail "4. the run its readable record settled stays settled"; }
echo "ok 4 a torn bisects.jsonl line is reported and skipped, the settled runs stay settled"
