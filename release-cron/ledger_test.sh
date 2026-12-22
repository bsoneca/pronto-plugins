#!/usr/bin/env bash
# Checks the bisect's verdict ledger (PRONTO-991): bash release-cron/ledger_test.sh (deno, git; no network). bisect/verdicts.v2.jsonl holds a line a verdict; a line that cannot be read
# (an append cut off by a crash, two records run together) used to stop every later bisect, and the next append after a torn tail joined it into one more unreadable line.
#   1. `bisect --dry` over a ledger with a torn line keeps the readable verdict (a commit it says is good is not the culprit), reports the line, and names the culprit.
#   2. The ledger's append starts a line of its own after a tail with no newline, so one torn write damages one line only.
#   3. A damaged runs.jsonl or bisects.jsonl line is skipped too; one after the last release read stops the bisect naming nobody (it may be a newer release), and the failed run stays unrecorded.
#   4. A damaged verdict line after the evidence a culprit rests on names nobody (a lost newer "good" would leave an older "bad" standing).
#   5. A bisect that runs (a stub check, a fake gh) over a torn ledger tail: every append starts its own line, a damaged line is said once and told once through notify.
#   6. A run's own record appended after a torn runs.jsonl tail; unreadable files (chmod 000) are said, and an unreadable verdict ledger stops the bisect.
# Run as an app's copy is, in a scratch repository whose origin is a bare clone, with a fresh mktemp HOME and a stub `mise`: it never reads or writes the real state directory
# (~/.cache/pronto/release-cron), and --dry runs and writes nothing.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN RELEASE_CRON_BISECT_BY
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL $1" >&2; exit 1; }
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
sed "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml
# every check runs the app's `./saytw setup` first (the bisect's checkout is kept): here it does nothing
printf '#!/bin/sh\nexit 0\n' > apps/demo/saytw; chmod +x apps/demo/saytw
c=()
for i in 1 2 3 4 5 6; do echo "$i" > apps/demo/f.txt; git add -A; git -c user.email=t@t -c user.name=t commit -qm "change $i (#$i)"; c+=("$(git rev-parse HEAD)"); done
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin"
# a fake gh: it answers `pr view` and records every other call, so nothing here can comment on a real pull request
cat > "$T/bin/gh" <<'EOS'
#!/bin/sh
echo "$*" >> "$T/gh.log"
case "$*" in *"pr view"*) echo '{"body":"","url":"","title":""}' ;; esac
exit 0
EOS
chmod +x "$T/bin/gh"; export T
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
state=$HOME/.cache/pronto/release-cron/demo
lj() { printf '{"commit":"%s","kind":"release","names":[],"verdict":"%s","at":"%s"}\n' "$1" "$2" "$3"; }
rj() { echo "{\"app\":\"demo\",\"started\":\"$1\",\"outcome\":\"$2\",\"commit\":\"$3\"${4:+,\"why\":\"release@gcp failed (exit 1): nothing live\",\"cause\":\"releaseFailed\"}}"; }
reset() { rm -rf "$state"; mkdir -p "$state/bisect" "$state/runs"; for r in 10 11 12 15; do echo "verify: failed: check-online" > "$state/runs/2026-12-01T$r:00:00-03:00.log"; done; : > "$T/gh.log"; }
bisect() { code=0; (cd apps/demo && env PATH="$T/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo bisect "$@" > "$out" 2>&1) || code=$?; }
out=$T/out
parse() { deno eval --no-config "
import { jsonlParse } from '$here/cron.js';
const r = jsonlParse(Deno.readTextFileSync('$1'), '$2');
console.log(JSON.stringify({ n: r.records.length, damaged: r.damaged.map((d) => d.line), last: r.records.at(-1) ?? null }));
"; }
S1=2026-12-01T10:00:00-03:00; S2=2026-12-01T11:00:00-03:00; S3=2026-12-01T12:00:00-03:00; S4=2026-12-01T13:00:00-03:00; S5=2026-12-01T15:00:00-03:00

# 1. a torn ledger line before the evidence is skipped, the readable verdict kept, the culprit named.
reset
{ rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"
{ printf '{"commit":"%s","kind":"release","names":[],"verdict":"bad","at":"2026-12-01T12:3' "${c[1]}"; echo; lj "${c[1]}" good 2026-12-01T12:30:00.000Z; } > "$state/bisect/verdicts.v2.jsonl"
before=$(cat "$state/bisect/verdicts.v2.jsonl")
bisect --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "1. the bisect with a torn ledger line must go on (exit 0), not exit $code"; }
grep -q "verdicts.v2.jsonl:1 is not a record (not JSON)" "$out" || { cat "$out" >&2; fail "1. the torn line is reported with its number"; }
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "1. the readable verdict (${c[1]:0:8} good) is kept: the culprit is ${c[2]:0:8}"; }
[ "$(cat "$state/bisect/verdicts.v2.jsonl")" = "$before" ] || fail "1. a dry bisect never writes the ledger"
echo "ok 1 a torn ledger line is reported and skipped, the readable verdicts kept"

# 2. the append after a torn tail starts a line of its own.
reset
{ lj "${c[1]}" good 2026-12-01T12:30:00.000Z; printf '{"commit":"%s","kind":"release","names":[],"verdict":"bad","at":"2026-12-01T12:31:00.000Z"' "${c[1]}"; } > "$state/bisect/verdicts.v2.jsonl"
(cd "$T" && deno eval --no-config "import { ledgerAppend } from '$here/cron.js'; ledgerAppend('$state/bisect/verdicts.v2.jsonl', { commit: '${c[2]}', kind: 'release', names: [], verdict: 'bad', at: '2026-12-01T12:40:00.000Z' });")
got=$(parse "$state/bisect/verdicts.v2.jsonl" verdict | tr -d '\n')
case "$got" in '{"n":2,"damaged":[2],"last":{"commit":"'${c[2]}'"'*) ;; *) fail "2. after a torn tail the new verdict is its own line and only the torn line is damaged: got $got" ;; esac
[ "$(tail -c1 "$state/bisect/verdicts.v2.jsonl" | xxd -p)" = 0a ] || fail "2. the file ends a line"
echo "ok 2 an append after a torn tail damages no line but the torn one"

# 3. a damaged runs.jsonl or bisects.jsonl line before the last release is skipped (the runs around it kept, a settled run stays settled).
reset
{ echo '{"app":"demo","started":"2026-12-01T09:00:00-03:00","outcom'; rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"
bisect --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "3. a torn line in runs.jsonl before the last release must not stop the bisect (exit $code)"; }
grep -q "runs.jsonl:1 is not a record (not JSON)" "$out" || { cat "$out" >&2; fail "3. the torn runs.jsonl line is reported with its number"; }
grep -q "failed on ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "3. the failed run after the torn line is still found"; }
printf '{"of":"%s","kind":"release","names":[],"green":"x","failing":"y","ran":0,"fromRecords":0,"why":"settled"}\n{"of":"2026-12-01T12:5' "$S3" > "$state/bisect/bisects.jsonl"
bisect --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "3. a torn line in bisects.jsonl must not stop the bisect (exit $code)"; }
grep -q "bisects.jsonl:2 is not a record (not JSON)" "$out" || { cat "$out" >&2; fail "3. the torn bisects.jsonl line is reported"; }
grep -q "no failed run unbisected" "$out" || { cat "$out" >&2; fail "3. the run its readable record settled stays settled"; }
echo "ok 3 a damaged runs.jsonl / bisects.jsonl line is reported and skipped, the readable records kept"

# 3b. a runs.jsonl line damaged AFTER the last release read: it may be a newer release, so nobody is named (the older release would put the blame on a commit a later release fixed).
# #1 released; #2 failed and was bisected (culprit #2); #4 released with its line torn; #5 good; #6 fails. With the line whole, #6 is the culprit; torn, nobody.
for shape in whole torn unsettled; do
  reset
  r4=$(rj $S4 released "${c[3]}"); [ "$shape" != whole ] && r4=${r4:0:60}
  { rj $S1 released "${c[0]}"; rj $S2 failed "${c[1]}" x; echo "$r4"; rj $S5 failed "${c[5]}" x; } > "$state/runs.jsonl"
  [ "$shape" = unsettled ] || echo "{\"of\":\"$S2\",\"culprit\":\"${c[1]}\"}" > "$state/bisect/bisects.jsonl"
  { lj "${c[1]}" bad 2026-12-01T14:30:00.000Z; lj "${c[4]}" good 2026-12-01T18:30:00.000Z; } > "$state/bisect/verdicts.v2.jsonl"
  bisect --dry
  [ "$code" -eq 0 ] || { cat "$out" >&2; fail "3b ($shape): exit $code"; }
  case $shape in
    whole) grep -q "culprit ${c[5]:0:8}" "$out" || { cat "$out" >&2; fail "3b: with the release line whole the culprit is #6"; } ;;
    *) ! grep -q "culprit" "$out" || { cat "$out" >&2; fail "3b ($shape): a torn release line must name nobody"; }
       grep -q "damaged after the last release read" "$out" || { cat "$out" >&2; fail "3b ($shape): it says why nobody is named"; }
       ! grep -qE "records cover|narrowed|running " "$out" || fail "3b ($shape): no failed run before the torn release is bisected either" ;;
  esac
done
# non-dry: the run stays unrecorded and nothing is checked
reset
{ rj $S1 released "${c[0]}"; rj $S2 failed "${c[1]}" x; rj $S4 released "${c[3]}" | cut -c1-60; rj $S5 failed "${c[5]}" x; } > "$state/runs.jsonl"
cp "$state/runs.jsonl" "$T/runs.before"
bisect
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "3b: non-dry exit $code"; }
[ ! -s "$state/bisect/bisects.jsonl" ] || fail "3b: the run is left unrecorded"
cmp -s "$state/runs.jsonl" "$T/runs.before" || fail "3b: nothing is written to runs.jsonl"
echo "ok 3b a damaged line after the last release read names nobody and records nothing"

# 4. a damaged verdict line after the evidence a culprit rests on: an older "bad" must not name one when a lost newer "good" may have cleared it.
reset
{ rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"
{ lj "${c[1]}" bad 2026-12-01T12:30:00.000Z; printf '{"commit":"%s","kind":"release","names":[],"verdict":"good","at":"2026-12-01T12:3\n' "${c[1]}"; } > "$state/bisect/verdicts.v2.jsonl"
bisect --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "4. exit $code"; }
! grep -q "^bisect: culprit" "$out" || { cat "$out" >&2; fail "4. a torn verdict line after the evidence names nobody"; }
grep -q "sits after verdicts this result rests on" "$out" || { cat "$out" >&2; fail "4. it says why nobody is named"; }
{ lj "${c[1]}" bad 2026-12-01T12:30:00.000Z; lj "${c[1]}" good 2026-12-01T12:31:00.000Z; } > "$state/bisect/verdicts.v2.jsonl"
bisect --dry
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "4. with the newer good whole the culprit is ${c[2]:0:8}"; }
echo "ok 4 a damaged verdict line after the evidence names nobody"

# 5. a bisect that runs: a stub check (good below 3), a fake gh, a torn ledger tail and a torn first line in runs.jsonl (before the last release, so allowed).
reset
cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["true"], "serving": ["true"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "test \$(cat f.txt) -lt 3"}, "probes": {}}}
EOJ
{ echo '{"app":"demo","started":"2026-12-01T09:00:00-03:00","outcom'; rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"
{ lj "${c[0]}" good 2026-12-01T09:30:00.000Z; printf '{"commit":"%s","kind":"release","names":[],"verdict":"ba' "${c[4]}"; } > "$state/bisect/verdicts.v2.jsonl"
printf '{"of":"2026-11-30T12:00:00-03:00","why":"older"}\n{"of":"2026-11-30T13:0' > "$state/bisect/bisects.jsonl"
bisect
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "5. the bisect ran to its end (exit $code)"; }
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "5. the stub check names ${c[2]:0:8}"; }
got=$(parse "$state/bisect/verdicts.v2.jsonl" verdict | tr -d '\n')
case "$got" in '{"n":3,"damaged":[2],"last":'*) ;; *) fail "5. each verdict the check wrote is its own line, only the torn one damaged: got $got" ;; esac
got=$(parse "$state/bisect/bisects.jsonl" bisects | tr -d '\n')
case "$got" in '{"n":2,"damaged":[2],"last":{"of":"'$S3'"'*) ;; *) fail "5. the bisect's record is its own line after the torn tail: got $got" ;; esac
got=$(parse "$state/runs.jsonl" runs | tr -d '\n')
case "$got" in '{"n":3,"damaged":[1],"last":{"app":"demo"'*'"outcome":"bisect"'*) ;; *) fail "5. the bisect's runs.jsonl record: got $got" ;; esac
[ "$(grep -c "runs.jsonl:1 is not a record" "$out")" = 1 ] || { cat "$out" >&2; fail "5. the damaged runs.jsonl line is said once (it is read at every check)"; }
[ "$(grep -c "verdicts.v2.jsonl:2 is not a record" "$out")" = 1 ] || fail "5. the damaged ledger line is said once"
[ "$(grep -c "damaged line(s) were skipped" "$out")" = 1 ] || { cat "$out" >&2; fail "5. the damage is told through notify once"; }
! grep -q comment "$T/gh.log" || fail "5. the fake gh was asked to comment"
# the same failed run bisected again over the same damage: told no second time
bisect "$S3"
[ "$(grep -c "damaged line(s) were skipped" "$out")" = 0 ] || { cat "$out" >&2; fail "5. the same set of damaged lines is not told twice"; }
echo "ok 5 a bisect over a torn tail appends on lines of its own, says each damaged line once and tells it once"

# 6. a run's own record after a torn runs.jsonl tail (end() appends it), and unreadable files.
reset
cat > "$T/bin/serving.sh" <<'EOS'
#!/bin/sh
cat "$SERVED" 2>/dev/null || echo 0000000000000000000000000000000000000000
EOS
printf '#!/bin/sh\necho "$HEAD_SHA" > "$SERVED"\n' > "$T/bin/release.sh"; chmod +x "$T/bin/serving.sh" "$T/bin/release.sh"
export SERVED=$T/served HEAD_SHA=${c[5]}
cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["$T/bin/release.sh"], "serving": ["$T/bin/serving.sh"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}}}
EOJ
printf '{"app":"demo","started":"2026-12-01T09:00:00-03:00","outcom' > "$state/runs.jsonl"
code=0; (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$out" 2>&1) || code=$?
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "6. the run must end (exit $code)"; }
got=$(parse "$state/runs.jsonl" runs | tr -d '\n')
case "$got" in '{"n":1,"damaged":[1],"last":{"app":"demo"'*'"outcome":"released"'*) ;; *) cat "$state/runs.jsonl" >&2; fail "6. the run's record is its own line after the torn tail: got $got" ;; esac
echo "ok 6a a run's record after a torn runs.jsonl tail is its own line"
reset
{ rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"
chmod 000 "$state/runs.jsonl"
bisect --dry
chmod 600 "$state/runs.jsonl"
[ "$(grep -c "runs.jsonl could not be read" "$out")" = 1 ] || { cat "$out" >&2; fail "6. an unreadable runs.jsonl is said, once"; }
reset
{ rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"
lj "${c[1]}" good 2026-12-01T12:30:00.000Z > "$state/bisect/verdicts.v2.jsonl"; chmod 000 "$state/bisect/verdicts.v2.jsonl"
bisect --dry
chmod 600 "$state/bisect/verdicts.v2.jsonl"
[ "$code" -eq 1 ] || { cat "$out" >&2; fail "6. an unreadable verdict ledger stops the bisect (exit 1), not an empty one (exit $code)"; }
grep -q "verdicts.v2.jsonl could not be read" "$out" || fail "6. it says so"
# an append to a file it cannot read still appends, on a line of its own (write-only: the tail cannot be read)
printf 'torn' > "$T/wo.jsonl"; chmod 200 "$T/wo.jsonl"
(cd "$T" && deno eval --no-config "import { ledgerAppend } from '$here/cron.js'; ledgerAppend('$T/wo.jsonl', { commit: 'x', kind: 'release', verdict: 'good' });")
chmod 600 "$T/wo.jsonl"; [ "$(cat "$T/wo.jsonl" | head -c 5 | tr '\n' '|')" = 'torn|' ] || fail "6. an append to a file whose tail cannot be read starts its own line: $(cat "$T/wo.jsonl")"
echo "ok 6b unreadable files are said once, an unreadable ledger stops the bisect, an append still appends"
