#!/usr/bin/env bash
# Checks the bisect's verdict ledger (PRONTO-991): bash release-cron/ledger_test.sh (deno, git; no network). bisect/verdicts.v3.jsonl holds a line a verdict; a line that cannot be read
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
# the load the machine happens to carry is not what these cases decide: the copy reads none
sed -e "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" -e 's|Deno.loadavg()\[0\]|0|' "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
grep -q "undecidable(sig, text, specs, 0," apps/demo/release-cron/release-cron.ts || { echo "FAIL the load reading is not replaced: it moved" >&2; exit 1; }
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
{ printf '{"commit":"%s","kind":"release","names":[],"verdict":"bad","at":"2026-12-01T12:3' "${c[1]}"; echo; lj "${c[1]}" good 2026-12-01T12:30:00.000Z; } > "$state/bisect/verdicts.v3.jsonl"
before=$(cat "$state/bisect/verdicts.v3.jsonl")
bisect --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "1. the bisect with a torn ledger line must go on (exit 0), not exit $code"; }
grep -q "verdicts.v3.jsonl:1 is not a record (not JSON)" "$out" || { cat "$out" >&2; fail "1. the torn line is reported with its number"; }
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "1. the readable verdict (${c[1]:0:8} good) is kept: the culprit is ${c[2]:0:8}"; }
[ "$(cat "$state/bisect/verdicts.v3.jsonl")" = "$before" ] || fail "1. a dry bisect never writes the ledger"
echo "ok 1 a torn ledger line is reported and skipped, the readable verdicts kept"

# 2. the append after a torn tail starts a line of its own.
reset
{ lj "${c[1]}" good 2026-12-01T12:30:00.000Z; printf '{"commit":"%s","kind":"release","names":[],"verdict":"bad","at":"2026-12-01T12:31:00.000Z"' "${c[1]}"; } > "$state/bisect/verdicts.v3.jsonl"
(cd "$T" && deno eval --no-config "import { ledgerAppend } from '$here/cron.js'; ledgerAppend('$state/bisect/verdicts.v3.jsonl', { commit: '${c[2]}', kind: 'release', names: [], verdict: 'bad', at: '2026-12-01T12:40:00.000Z' });")
got=$(parse "$state/bisect/verdicts.v3.jsonl" verdict | tr -d '\n')
case "$got" in '{"n":2,"damaged":[2],"last":{"commit":"'${c[2]}'"'*) ;; *) fail "2. after a torn tail the new verdict is its own line and only the torn line is damaged: got $got" ;; esac
[ "$(tail -c1 "$state/bisect/verdicts.v3.jsonl" | xxd -p)" = 0a ] || fail "2. the file ends a line"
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
  { lj "${c[1]}" bad 2026-12-01T14:30:00.000Z; lj "${c[4]}" good 2026-12-01T18:30:00.000Z; } > "$state/bisect/verdicts.v3.jsonl"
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
{ lj "${c[1]}" bad 2026-12-01T12:30:00.000Z; printf '{"commit":"%s","kind":"release","names":[],"verdict":"good","at":"2026-12-01T12:3\n' "${c[1]}"; } > "$state/bisect/verdicts.v3.jsonl"
bisect --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "4. exit $code"; }
! grep -q "^bisect: culprit" "$out" || { cat "$out" >&2; fail "4. a torn verdict line after the evidence names nobody"; }
grep -q "sits after verdicts this result rests on" "$out" || { cat "$out" >&2; fail "4. it says why nobody is named"; }
{ lj "${c[1]}" bad 2026-12-01T12:30:00.000Z; lj "${c[1]}" good 2026-12-01T12:31:00.000Z; } > "$state/bisect/verdicts.v3.jsonl"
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
{ lj "${c[0]}" good 2026-12-01T09:30:00.000Z; printf '{"commit":"%s","kind":"release","names":[],"verdict":"ba' "${c[4]}"; } > "$state/bisect/verdicts.v3.jsonl"
printf '{"of":"2026-11-30T12:00:00-03:00","why":"older"}\n{"of":"2026-11-30T13:0' > "$state/bisect/bisects.jsonl"
bisect
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "5. the bisect ran to its end (exit $code)"; }
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "5. the stub check names ${c[2]:0:8}"; }
got=$(parse "$state/bisect/verdicts.v3.jsonl" verdict | tr -d '\n')
case "$got" in '{"n":3,"damaged":[2],"last":'*) ;; *) fail "5. each verdict the check wrote is its own line, only the torn one damaged: got $got" ;; esac
got=$(parse "$state/bisect/bisects.jsonl" bisects | tr -d '\n')
case "$got" in '{"n":2,"damaged":[2],"last":{"of":"'$S3'"'*) ;; *) fail "5. the bisect's record is its own line after the torn tail: got $got" ;; esac
got=$(parse "$state/runs.jsonl" runs | tr -d '\n')
case "$got" in '{"n":3,"damaged":[1],"last":{"app":"demo"'*'"outcome":"bisect"'*) ;; *) fail "5. the bisect's runs.jsonl record: got $got" ;; esac
[ "$(grep -c "runs.jsonl:1 is not a record" "$out")" = 1 ] || { cat "$out" >&2; fail "5. the damaged runs.jsonl line is said once (it is read at every check)"; }
[ "$(grep -c "verdicts.v3.jsonl:2 is not a record" "$out")" = 1 ] || fail "5. the damaged ledger line is said once"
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
lj "${c[1]}" good 2026-12-01T12:30:00.000Z > "$state/bisect/verdicts.v3.jsonl"; chmod 000 "$state/bisect/verdicts.v3.jsonl"
bisect --dry
chmod 600 "$state/bisect/verdicts.v3.jsonl"
[ "$code" -eq 1 ] || { cat "$out" >&2; fail "6. an unreadable verdict ledger stops the bisect (exit 1), not an empty one (exit $code)"; }
grep -q "verdicts.v3.jsonl could not be read" "$out" || fail "6. it says so"
# an append to a file it cannot read still appends, on a line of its own (write-only: the tail cannot be read)
printf 'torn' > "$T/wo.jsonl"; chmod 200 "$T/wo.jsonl"
(cd "$T" && deno eval --no-config "import { ledgerAppend } from '$here/cron.js'; ledgerAppend('$T/wo.jsonl', { commit: 'x', kind: 'release', verdict: 'good' });")
chmod 600 "$T/wo.jsonl"; [ "$(cat "$T/wo.jsonl" | head -c 5 | tr '\n' '|')" = 'torn|' ] || fail "6. an append to a file whose tail cannot be read starts its own line: $(cat "$T/wo.jsonl")"
echo "ok 6b unreadable files are said once, an unreadable ledger stops the bisect, an append still appends"

# 7. PRONTO-1732: a commit is good only when the named scenarios ran and passed on it; a tree where they cannot run is a skip, never good.
# 7a. the rules alone (cron.js).
cat > "$T/rules7.js" <<EOJ
import { planCheck, judge, next, addedBy, bisectLine, unreproduced, verdict, jsonlParse } from '$here/cron.js';
const eq = (name, got, want) => { if (JSON.stringify(got) !== JSON.stringify(want)) { console.error('FAIL 7a ' + name + ': got ' + JSON.stringify(got) + ', want ' + JSON.stringify(want)); Deno.exit(1); } };
const sig = { kind: 'rehearsal', names: ['boom', 'extra'] };
eq('planCheck: all present', planCheck({ ids: ['boom', 'extra', 'x'], writesVerdict: true }, sig), { only: ['boom', 'extra'] });
eq('planCheck: partly absent runs the present ids', planCheck({ ids: ['extra', 'x'], writesVerdict: true }, sig), { only: ['extra'] });
eq('planCheck: all absent', typeof planCheck({ ids: ['x'], writesVerdict: true }, sig).skip, 'string');
eq('planCheck: no verdict.ts, whatever else', typeof planCheck({ ids: ['boom'], writesVerdict: false }, sig).skip, 'string');
eq('planCheck: an export that holds no scenarios (a fact of the tree)', typeof planCheck({ ids: null, writesVerdict: true }, sig).skip, 'string');
eq('planCheck: a failed export is the run\'s doubt, never a skip', Object.keys(planCheck({ ids: null, writesVerdict: true, unsure: 'cue: cannot find module' }, sig)), ['inconclusive']);
const v = (o) => ({ passed: 2, cached: 0, byOtherLane: 0, skipped: 0, failed: 0, failedIds: [], knownGaps: [], ...o });
const only = ['boom', 'extra'];
eq('judge: a named scenario failed', judge({ verdict: v({ passed: 1, failed: 1, failedIds: ['boom'] }), unread: '', code: 1, only }), 'bad');
eq('judge: a partly absent tree says bad when a scenario it has fails', judge({ verdict: v({ passed: 0, failed: 1, failedIds: ['extra'] }), unread: '', code: 1, only: ['extra'] }), 'bad');
eq('judge: all passed', judge({ verdict: v({}), unread: '', code: 0, only }), 'good');
eq('judge: all passed, though the command exited 1 (Premium failed)', judge({ verdict: v({}), unread: '', code: 1, only }), 'good');
for (const k of ['skipped', 'cached', 'byOtherLane']) eq('judge: ' + k + ' is not a pass', judge({ verdict: v({ [k]: 1 }), unread: '', code: 0, only }), 'inconclusive');
eq('judge: fewer passed than named', judge({ verdict: v({ passed: 1 }), unread: '', code: 0, only }), 'inconclusive');
eq('judge: another scenario failed, the named did not run to an end', judge({ verdict: v({ passed: 1, failed: 1, failedIds: ['other'] }), unread: '', code: 1, only }), 'inconclusive');
eq('judge: no verdict', judge({ verdict: undefined, unread: '', code: 0, only }), 'inconclusive');
eq('judge: unreadable verdict', judge({ verdict: v({}), unread: 'bad json', code: 0, only }), 'inconclusive');
eq('judge: unnamed, exit 0', judge({ unread: '', code: 0, only: [] }), 'good');
eq('judge: unnamed, exit 1', judge({ unread: '', code: 1, only: [] }), 'bad');
eq('judge: unnamed, exit 3', judge({ unread: '', code: 3, only: [] }), 'inconclusive');
const cs = (s) => [...s].map((x) => ({ sha: x }));
eq('next: a skip at the start is never tested, the search goes on', next(cs('abcde'), { a: 'skip', e: 'bad' }), { test: { sha: 'c' } });
eq('next: a skip before a good one does not stop adjacency', next(cs('abc'), { a: 'skip', b: 'good', c: 'bad' }), { culprit: { sha: 'c' } });
eq('next: past a skip in the middle', next(cs('abcde'), { a: 'unknown', b: 'skip', e: 'bad' }), { test: { sha: 'c' } });
eq('next: a skip between good and bad is a range, not a culprit', next(cs('abc'), { a: 'good', b: 'skip', c: 'bad' }), { range: cs('bc') });
eq('next: a skip next to the bad commit', next(cs('abcd'), { a: 'good', b: 'good', c: 'skip', d: 'bad' }), { range: cs('cd') });
eq('next: all skipped', next(cs('abc'), { a: 'skip', b: 'skip', c: 'bad' }), { range: cs('abc') });
eq('next: no skip, adjacent', next(cs('abc'), { a: 'good', b: 'bad', c: 'bad' }), { culprit: { sha: 'b' } });
const has = { c: { boom: false, extra: false }, d: { boom: true, extra: true } };
const before = { boom: false, extra: false };
eq('addedBy: skips, then the commit that added the scenarios', addedBy(cs('cd'), { c: 'skip', d: 'bad' }, ['boom', 'extra'], has, before), [{ sha: 'd', scenario: 'boom' }, { sha: 'd', scenario: 'extra' }]);
eq('addedBy: one commit after a release without the scenario', addedBy(cs('d'), { d: 'bad' }, ['boom'], has, before), [{ sha: 'd', scenario: 'boom' }]);
eq('addedBy: a range with a commit that was run says nothing', addedBy(cs('cd'), { c: 'unknown', d: 'bad' }, ['boom'], has, before), []);
eq('addedBy: the release has it already', addedBy(cs('cd'), { c: 'skip', d: 'bad' }, ['boom'], has, { boom: true }), []);
eq('addedBy: an export that could not be read says nothing', [addedBy(cs('cd'), { c: 'skip', d: 'bad' }, ['boom'], { c: undefined, d: has.d }, before), addedBy(cs('cd'), { c: 'skip', d: 'bad' }, ['boom'], has, undefined)], [[], []]);
eq('addedBy: a skipped commit that has the id (no verdict.ts) did not lack it', addedBy(cs('cd'), { c: 'skip', d: 'bad' }, ['boom'], { c: { boom: true }, d: has.d }, before), []);
eq('bisectLine: the note sits beside the range', bisectLine({ of: 'r', range: ['cc', 'dd'], added: [{ sha: 'dd', scenario: 'boom' }], ran: 1, fromRecords: 0 }), 'r: narrowed to cc dd; dd added boom, which fails there; earlier commits cannot run it; checks run 1, from records 0');
eq('unreproduced: a skip on the failing commit is not bisected', /^the failing commit could not run every named scenario/.test(unreproduced('rehearsal', 'skip')), true);
eq('verdict: a saved skip is known', verdict('c1', { kind: 'rehearsal', names: ['boom'] }, { ledger: [{ commit: 'c1', kind: 'rehearsal', names: ['boom'], verdict: 'skip', at: '1' }] }), 'skip');
const parsed = jsonlParse('{"commit":"c1","kind":"rehearsal","verdict":"skip"}\n{"commit":"c1","kind":"rehearsal","verdict":"maybe"}\n', 'verdict');
eq('ledger: skip is a record, another word is a damaged line', [parsed.records.length, parsed.damaged.map((d) => d.line)], [1, [2]]);
EOJ
(cd "$T" && deno run --no-config -A "$T/rules7.js") || fail "7a. the rules"
echo "ok 7a planCheck, judge, next with skips, addedBy and the report line"

# 7b. a bisect over trees where the named scenarios do and do not run: a scratch repository of its own, whose commits c0..c5 each get a tree by a word:
#   has (the scenarios and a verdict.ts), hasx (also "extra"), onlyx (only "extra"), abs (verdict.ts, none of the named), nov (no verdict.ts), nosc (its export runs to its end and holds no scenarios), boomer (only a scenario named boomerang), cut (an export cut short that exits 0), dirfile (tests/scenarios is a file), mod (its export fails on a module that is not fetched, cue's own exit 1), kil (its export is killed: exit 137).
# The stub check writes a verdict by f.txt (bad from K on, naming "boom"), or one with a skipped scenario when UNFINISHED is set, and records its ONLY in CALLS7.
R=$T/r7; B7=$T/bin7; mkdir -p "$B7"; export CALLS7=$T/calls7
cp "$T/bin/gh" "$B7/gh"
cat > "$B7/mise" <<'EOS'
#!/bin/sh
case "$*" in
  *tests/scenarios/*) [ ! -f tests/scenarios/killed ] || exit 137; [ ! -f tests/scenarios/ids.json ] || { cat tests/scenarios/ids.json; exit 0; }; echo "err: cannot find module example.com/dep: not fetched" >&2; exit 1 ;;
  *"cue export"*) cat "$CONFIG" ;;
  *) exit 1 ;;
esac
EOS
cat > "$T/check7.sh" <<'EOS'
printf 'ONLY=%s\n' "$ONLY" >> "$CALLS7"
n=$(echo "$ONLY" | tr , '\n' | wc -l | tr -d ' ')
if [ -n "${UNFINISHED:-}" ]; then printf '{"passed":0,"cached":0,"byOtherLane":0,"skipped":1,"failed":0,"failedIds":[],"knownGaps":[]}' > "$SCENARIOS_VERDICT"
elif [ "$(cat f.txt)" -ge "$K" ]; then printf '{"passed":0,"cached":0,"byOtherLane":0,"skipped":0,"failed":1,"failedIds":["boom"],"knownGaps":[]}' > "$SCENARIOS_VERDICT"
else printf '{"passed":%s,"cached":0,"byOtherLane":0,"skipped":0,"failed":0,"failedIds":[],"knownGaps":[]}' "$n" > "$SCENARIOS_VERDICT"; fi
exit 1
EOS
chmod +x "$B7/mise"
tree7() { # <word>, in apps/demo
  [ ! -f tests/scenarios ] || rm -f tests/scenarios
  mkdir -p tests/scenarios
  rm -f tests/scenarios/ids.json tests/scenarios/killed tests/scenarios/verdict.ts
  printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > tests/scenarios/select.ts
  echo 'x: 1' > tests/scenarios/s.cue
  case "$1" in
    nov) echo '{"scenarios":{"boom":{},"other":{}}}' > tests/scenarios/ids.json ;;
    *) cp "$here/../harness/files/tests/scenarios/verdict.ts" tests/scenarios/verdict.ts ;;
  esac
  case "$1" in
    has) echo '{"scenarios":{"boom":{},"other":{}}}' > tests/scenarios/ids.json ;;
    hasx) echo '{"scenarios":{"boom":{},"extra":{},"other":{}}}' > tests/scenarios/ids.json ;;
    onlyx) echo '{"scenarios":{"extra":{},"other":{}}}' > tests/scenarios/ids.json ;;
    abs) echo '{"scenarios":{"other":{}}}' > tests/scenarios/ids.json ;;
    nosc) echo '{"other":{}}' > tests/scenarios/ids.json ;;
    boomer) echo '{"scenarios":{"boomerang":{},"other":{}}}' > tests/scenarios/ids.json ;;
    cut) printf '{"scenarios":{"boom"' > tests/scenarios/ids.json ;;
    dirfile) rm -rf tests/scenarios; echo 'not a folder' > tests/scenarios ;;
    kil) : > tests/scenarios/killed ;;
  esac
}
mk7() { # the words of c0..c5
  rm -rf "$R" "$T/origin7.git"; git init -q -b main "$R"; cd "$R"; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios; cd apps/demo
  cp "$here/causes.js" "$here/cron.js" release-cron/
  sed -e "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" -e 's|Deno.loadavg()\[0\]|0|' "$here/release-cron.ts" > release-cron/release-cron.ts
  printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > tests/scenarios/select.ts
  printf '[env]\nX = "1"\n' > .mise.toml; printf '#!/bin/sh\nexit 0\n' > saytw; chmod +x saytw
  c7=(); local i=0 w
  for w in "$@"; do
    tree7 "$w"; echo "$i" > f.txt
    git add -A f.txt saytw .mise.toml tests; git -c user.email=t@t -c user.name=t commit -qm "change $i (#$i)"; c7+=("$(git rev-parse HEAD)"); i=$((i + 1))
  done
  cp "$here/../harness/files/tests/scenarios/verdict.ts" tests/scenarios/verdict.ts   # the run's own copy, untracked: what a commit's tree has is decided by the commit
  cd "$R"; git clone -q --bare . "$T/origin7.git"; git remote add origin "$T/origin7.git"
}
run7() { # <K> <the names the failed run's log marks>
  export HOME=$T/home7; rm -rf "$HOME"; mkdir -p "$HOME"; state=$HOME/.cache/pronto/release-cron/demo; mkdir -p "$state/bisect" "$state/runs"; : > "$CALLS7"
  cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["true"], "serving": ["true"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "sh $T/check7.sh"}, "probes": {}}}
EOJ
  export K=$1
  for n in $2; do echo "✗ $n (3s) at step 2"; done > "$state/runs/$S3.log"
  { echo "{\"app\":\"demo\",\"started\":\"$S1\",\"outcome\":\"released\",\"commit\":\"${c7[0]}\"}"; echo "{\"app\":\"demo\",\"started\":\"$S3\",\"outcome\":\"failed\",\"commit\":\"${c7[5]}\",\"why\":\"the rehearsal failed\"}"; } > "$state/runs.jsonl"
}
bisect7() { code=0; (cd "$R/apps/demo" && env PATH="$B7:$PATH" perl -e 'alarm shift; exec @ARGV' 180 deno run -A release-cron/release-cron.ts demo bisect "$@" > "$out" 2>&1) || code=$?; }
last() { tail -1 "$state/bisect/bisects.jsonl" | deno eval --no-config "const r = JSON.parse(await new Response(Deno.stdin.readable).text()); console.log(JSON.stringify(r[Deno.args[0]] ?? null))" "$1"; }
sha8() { echo "${1:0:8}"; }

# 7b. skips the search goes past; the culprit stands where a good commit is adjacent. A verdict the v2 file holds is never read.
for shape in "has nov nov has has has" "has has abs has has has"; do
  mk7 $shape; run7 4 boom
  printf '{"commit":"%s","kind":"rehearsal","names":["boom"],"verdict":"good","at":"2026-12-01T01:00:00.000Z"}\n' "${c7[4]}" > "$state/bisect/verdicts.v2.jsonl"
  bisect7
  [ "$code" -eq 0 ] || { cat "$out" >&2; fail "7b ($shape): exit $code"; }
  grep -q "culprit $(sha8 "${c7[4]}")" "$out" || { cat "$out" >&2; fail "7b ($shape): the culprit is ${c7[4]:0:8} (a good verdict of the v2 file is not read)"; }
  [ "$(grep -c '^ONLY=boom$' "$CALLS7")" = 3 ] || { cat "$out" >&2; fail "7b ($shape): three checks run (the failing commit, a good one, the culprit): $(tr '\n' ' ' < "$CALLS7")"; }
  grep -q '"verdict":"skip"' "$state/bisect/verdicts.v3.jsonl" || fail "7b ($shape): the skip is saved"
  ! grep -q "\"verdict\":\"good\".*\"commit\":\"${c7[2]}\"\|\"commit\":\"${c7[2]}\".*\"verdict\":\"good\"" "$state/bisect/verdicts.v3.jsonl" || fail "7b ($shape): a skipped commit is never saved as good"
  : > "$CALLS7"; bisect7 "$S3"
  [ ! -s "$CALLS7" ] && grep -q "culprit $(sha8 "${c7[4]}")" "$out" || { cat "$out" >&2; fail "7b ($shape): a second bisect settles on the ledger, the saved skip is not checked again: $(tr '\n' ' ' < "$CALLS7")"; }
done
echo "ok 7b a skip is never tested, the search goes past it and the culprit stands beside a good commit"

# 7c. a range that holds skips names no culprit, says which commits were not tested, and the commit that added the scenarios is a note.
mk7 abs has has abs abs has; run7 5 boom; bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7c: exit $code"; }
! grep -q "^bisect: culprit" "$out" || { cat "$out" >&2; fail "7c: a range with a skip names no culprit"; }
[ "$(last culprit)" = null ] || fail "7c: no culprit is recorded"
[ "$(last range)" = "[\"${c7[3]}\",\"${c7[4]}\",\"${c7[5]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7c: the range is the skips and the bad commit: $(last range)"; }
[ "$(last skipped)" = "[\"${c7[3]}\",\"${c7[4]}\"]" ] || fail "7c: the report says which commits were not tested: $(last skipped)"
! grep -q "added boom" "$out" || { cat "$out" >&2; fail "7c: no note after a good commit: c1 and c2 had boom and passed it, c5 has it back"; }
grep -q "^release-cron: .*Not tested, the named scenarios cannot run there: " "$out" || { cat "$out" >&2; fail "7c: the told note says which commits were not tested"; }
echo "ok 7c a range after a good commit names no culprit, lists the untested commits, and makes no note"
mk7 has nov abs nosc abs has; run7 5 boom; bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7d: exit $code"; }
[ "$(last culprit)" = null ] && [ "$(last range)" = "$(printf '["%s","%s","%s","%s","%s"]' "${c7[1]}" "${c7[2]}" "${c7[3]}" "${c7[4]}" "${c7[5]}")" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7d: every commit before the bad one is a skip: no culprit, the whole range"; }
! grep -q "added boom" "$out" || { cat "$out" >&2; fail "7d: no note: c1 has boom (no verdict.ts) and was never run, so it did not just lack it"; }
[ "$(last ran)" = 2 ] || fail "7d: ran counts the checks that ran, not the skips: $(last ran)"
[ "$(grep -c '^ONLY=' "$CALLS7")" = 2 ] || fail "7d: only the failing commit and the last release (which the range starts on) ran a check: two checks, not one: $(tr '\n' ' ' < "$CALLS7")"
echo "ok 7d all skipped: no culprit, the failing commit and the release checked"

# 7e. a partly absent set runs the present ids alone; when they pass the tree is a skip, never good (nothing says the others would have passed), so no culprit rests on it.
mk7 hasx hasx hasx onlyx hasx hasx; run7 4 "boom extra"; bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7e: exit $code"; }
grep -qx 'ONLY=extra' "$CALLS7" || fail "7e: the tree with one of the two runs that one: $(tr '\n' ' ' < "$CALLS7")"
grep -qx 'ONLY=boom,extra' "$CALLS7" || fail "7e: the others run both"
! grep -q "^bisect: culprit" "$out" && [ "$(last culprit)" = null ] || { cat "$out" >&2; fail "7e: a pass of one scenario of two is no good commit: no culprit"; }
[ "$(last range)" = "[\"${c7[3]}\",\"${c7[4]}\"]" ] && [ "$(last skipped)" = "[\"${c7[3]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7e: the range is the skip and the bad commit"; }
echo "ok 7e a partly absent set runs the present ids only, and passing them is a skip, not good"

# 7i. a culprit is named only when the good commit right before it has every named scenario and they ran and passed there. Each history below named the commit that added the test.
# A: the last release lacks the scenario.
mk7 abs has has has has has; run7 0 boom; bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7i-A: exit $code"; }
[ "$(last culprit)" = null ] && [ "$(last range)" = "[\"${c7[1]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7i-A: a release without the scenario is no good commit: a range, no culprit"; }
[ "$(last skipped)" = "[\"${c7[0]}\"]" ] || fail "7i-A: the report says the release's commit was not tested: $(last skipped)"
grep -q "$(sha8 "${c7[1]}") added boom, which fails there; earlier commits cannot run it" "$out" || { cat "$out" >&2; fail "7i-A: the note, the release could not run it"; }
# B: only some of the named scenarios are on the commits before it.
mk7 hasx onlyx onlyx hasx hasx hasx; run7 3 "boom extra"; bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7i-B: exit $code"; }
[ "$(last culprit)" = null ] && [ "$(last range)" = "[\"${c7[1]}\",\"${c7[2]}\",\"${c7[3]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7i-B: commits that pass only some of the names are no good commit: a range, no culprit"; }
# C: a record says a commit passed, but its tree lacks the scenario.
mk7 abs has abs has has has; run7 3 boom
mkdir -p "$HOME/.cache/pronto/rehearsals"; echo "{\"commit\":\"${c7[2]}\",\"queued\":\"2026-12-01T10:00:00\",\"outcome\":\"passed\"}" > "$HOME/.cache/pronto/rehearsals/demo.jsonl"
bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7i-C: exit $code"; }
[ "$(last culprit)" = null ] && [ "$(last range)" = "[\"${c7[2]}\",\"${c7[3]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7i-C: a passed record of a tree without the scenario is no good commit: a range, no culprit"; }
! grep -q "added boom" "$out" || fail "7i-C: no note after a good commit"
# D: a record never makes a commit good for a named failure: the bisect checks that commit itself.
mk7 has has has has has has; run7 3 boom
mkdir -p "$HOME/.cache/pronto/rehearsals"; echo "{\"commit\":\"${c7[2]}\",\"queued\":\"2026-12-01T10:00:00\",\"outcome\":\"passed\"}" > "$HOME/.cache/pronto/rehearsals/demo.jsonl"
bisect7
grep -q "culprit $(sha8 "${c7[3]}")" "$out" || { cat "$out" >&2; fail "7i-D: with the scenarios on the good commit the culprit stands"; }
grep -q "running $(sha8 "${c7[2]}")" "$out" || fail "7i-D: the record's commit is checked, not taken as good"
# E: a range rests on a good commit nobody checked: the record of c2 (no boom there) says passed.
mk7 has abs abs abs has has; run7 4 boom
mkdir -p "$HOME/.cache/pronto/rehearsals"; echo "{\"commit\":\"${c7[2]}\",\"queued\":\"2026-12-01T10:00:00\",\"outcome\":\"passed\"}" > "$HOME/.cache/pronto/rehearsals/demo.jsonl"
bisect7
[ "$(last culprit)" = null ] && [ "$(last range)" = "[\"${c7[1]}\",\"${c7[2]}\",\"${c7[3]}\",\"${c7[4]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7i-E: the record is no good commit, c1 and c2 are in the range"; }
# F: the last release lacks the scenario and the range starts at the first commit: the fault may be older than the release.
mk7 abs abs abs has has has; run7 3 boom; bisect7
[ "$(last culprit)" = null ] && [ "$(last range)" = "[\"${c7[1]}\",\"${c7[2]}\",\"${c7[3]}\"]" ] && [ "$(last olderThanRelease)" = true ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7i-F: a range, and it says the fault may be older than the release"; }
grep -q "may also be older than that release" "$out" && grep -q "or older than the last release" "$out" || { cat "$out" >&2; fail "7i-F: the text says so, in the log and in the told note"; }
[ "$(last skipped)" = "[\"${c7[0]}\",\"${c7[1]}\",\"${c7[2]}\"]" ] || fail "7i-F: the release's commit is listed as not tested: $(last skipped)"
# G: the ledger already says skip for the release: it is not run again, and a damaged line after it counts (verdictDoubt).
lg() { printf '{"commit":"%s","kind":"rehearsal","names":["boom"],"verdict":"%s","at":"2026-12-01T01:00:00.000Z"}\n' "$1" "$2"; }
mk7 abs abs abs has has has; run7 3 boom; lg "${c7[0]}" skip > "$state/bisect/verdicts.v3.jsonl"; bisect7
! grep -q "confirming" "$out" && [ "$(last olderThanRelease)" = true ] || { cat "$out" >&2; fail "7i-G: the ledger's skip of the release is used, not a check"; }
mk7 abs abs abs has has has; run7 3 boom; { lg "${c7[0]}" skip; printf '{"commit":"%s","kind":"rehearsal","names":["boom"],"verdict":"go\n' "${c7[3]}"; } > "$state/bisect/verdicts.v3.jsonl"; bisect7
grep -q "sits after verdicts this result rests on" "$out" && [ ! -s "$state/bisect/bisects.jsonl" ] || { cat "$out" >&2; fail "7i-G: a damaged line after the release's ledger line names nobody and records nothing"; }
# H: the ledger says the release's commit is bad: no commit named.
mk7 has has has has has has; run7 0 boom; lg "${c7[0]}" bad > "$state/bisect/verdicts.v3.jsonl"; bisect7
[ "$(last culprit)" = null ] && [ "$(last range)" = null ] && case "$(last why)" in *"fails boom too"*) true ;; *) false ;; esac || { cat "$out" >&2; fail "7i-H: a bad release commit names nobody"; }
echo "ok 7i a good commit needs every named scenario run and passed by the bisect itself: a release, a partial tree, a record, a range, the ledger of the release"

# 7f. the failing commit itself cannot run them: not bisected, says why, names nobody; the skip is a fact of the commit and is saved.
mk7 has has has has has nov; run7 4 boom; bisect7
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7f: exit $code"; }
[ "$(last culprit)" = null ] && [ "$(last range)" = null ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7f: no culprit and no range"; }
case "$(last why)" in *"could not run every named scenario"*"not bisected"*) ;; *) fail "7f: it says why: $(last why)" ;; esac
[ ! -s "$CALLS7" ] || fail "7f: no check is run"
grep -q "\"commit\":\"${c7[5]}\".*\"verdict\":\"skip\"" "$state/bisect/verdicts.v3.jsonl" || fail "7f: the skip of the failing commit is saved"
echo "ok 7f a failing commit the scenarios cannot run on is not bisected, names nobody"

# 7g. a failed export (cue killed, or exit 1 for a module that is not fetched on this machine) is no fact of the tree: inconclusive, never a saved skip; three tries end the bisect.
for broke in kil mod; do
mk7 has has $broke has has has; run7 4 boom
for r in 1 2 3; do
  bisect7
  if [ "$r" -lt 3 ]; then [ "$code" -eq 1 ] || { cat "$out" >&2; fail "7g $broke.$r: an inconclusive check stops the run unrecorded (exit $code)"; }
  else [ "$code" -eq 0 ] || { cat "$out" >&2; fail "7g.3: the third inconclusive check ends it (exit $code)"; }; fi
  [ "$(wc -l < "$state/bisect/inconclusive.jsonl")" -eq "$r" ] || { cat "$out" "$state/bisect/inconclusive.jsonl" >&2; fail "7g $broke.$r: one try per run"; }
done
[ "$(last culprit)" = null ] && [ "$(last range)" = null ] || fail "7g: no commit named"
grep -q "the third inconclusive check" "$out" || fail "7g: it says the third try ended it"
! grep -q '"skip"' "$state/bisect/verdicts.v3.jsonl" || fail "7g: a failed export is not saved as a skip"
[ "$(grep -c '^ONLY=' "$CALLS7")" = 1 ] || fail "7g: no check is started after the inconclusive one, in any run: $(tr '\n' ' ' < "$CALLS7")"
done
echo "ok 7g a failed export (killed, or a missing module) is inconclusive, three tries end the bisect, no skip is saved"

# 7h. a check that did not run its scenarios to an end (one skipped) is inconclusive the same way: one check a run, three tries, no commit named.
mk7 has has has has has has; run7 4 boom; export UNFINISHED=1
for r in 1 2 3; do
  bisect7
  if [ "$r" -lt 3 ]; then [ "$code" -eq 1 ] || { cat "$out" >&2; fail "7h.$r: exit $code, not a stop"; }; else [ "$code" -eq 0 ] || { cat "$out" >&2; fail "7h.3: exit $code"; }; fi
  [ "$(grep -c '^ONLY=' "$CALLS7")" = "$r" ] || fail "7h.$r: exactly one more check this run: $(tr '\n' ' ' < "$CALLS7")"
done
unset UNFINISHED
[ "$(last culprit)" = null ] && grep -q "the third inconclusive check" "$out" || fail "7h: three unfinished checks end it, no commit named"
[ ! -s "$state/bisect/verdicts.v3.jsonl" ] || fail "7h: no verdict is saved for a check that judged nothing"
echo "ok 7h an unfinished check is inconclusive: one check a run, three tries, then stop"

# 7j. a boomerang is not a boom (the exports decide, never a text search); an export cut short that exits 0, and a scenario folder that is a file, are the run's doubt.
mk7 abs boomer boomer has has has; run7 3 boom; bisect7
[ "$(last culprit)" = null ] && [ "$(last range)" = "[\"${c7[1]}\",\"${c7[2]}\",\"${c7[3]}\"]" ] || { cat "$state/bisect/bisects.jsonl" >&2; fail "7j: a range"; }
grep -q "$(sha8 "${c7[3]}") added boom, which fails there" "$out" && ! grep -q "$(sha8 "${c7[1]}") added" "$out" || { cat "$out" >&2; fail "7j: the commit that added boom is c3, not the first with boomerang"; }
for broke in cut dirfile; do
  mk7 has has $broke has has has; run7 4 boom
  bisect7
  [ "$code" -eq 1 ] || { cat "$out" >&2; fail "7j $broke: exit $code, an inconclusive try"; }
  [ "$(wc -l < "$state/bisect/inconclusive.jsonl")" -eq 1 ] && ! grep -q '"skip"' "$state/bisect/verdicts.v3.jsonl" || { cat "$out" >&2; fail "7j $broke: one try, no skip saved"; }
done
# a failed export on the failing commit is a try too: three runs end it, and nothing is recorded before
mk7 has has has has has kil; run7 4 boom
for r in 1 2 3; do
  bisect7
  if [ "$r" -lt 3 ]; then [ "$code" -eq 1 ] && [ ! -s "$state/bisect/bisects.jsonl" ] || { cat "$out" >&2; fail "7j failing.$r: an inconclusive try, nothing recorded (exit $code)"; }
  else [ "$code" -eq 0 ] && grep -q "the third inconclusive check" "$out" || { cat "$out" >&2; fail "7j failing.3: the third ends it"; }; fi
  [ "$(wc -l < "$state/bisect/inconclusive.jsonl")" -eq "$r" ] || fail "7j failing.$r: one try a run"
done
[ "$(last culprit)" = null ] && [ "$(last range)" = null ] || fail "7j failing: no commit named"
echo "ok 7j ids decide the note, a cut export or a folder that is a file is a try, a failed export on the failing commit is three tries"

# 7k. the same checks, for a RELEASE failure that names scenarios (its specs are not read, so a dry run reaches the note).
asrelease() { sed -i.bak 's|"why":"the rehearsal failed"|"why":"release@gcp failed (exit 1): nothing live"|' "$state/runs.jsonl"; rm -f "$state/runs.jsonl.bak"; }
lg() { printf '{"commit":"%s","kind":"release","names":["boom"],"verdict":"%s","at":"2026-12-01T01:00:00.000Z"}\n' "$1" "$2"; }   # this failure is a release's
wt7=$HOME/pronto-release-cron/demo/bisect-wt
# a dry run leaves the shared checkout where it is, and keeps an untracked file; the release's skip in the ledger makes it a range
mk7 abs abs abs has has has; run7 3 boom; asrelease; bisect7
[ "$code" -eq 0 ] && [ "$(last olderThanRelease)" = true ] || { cat "$out" >&2; fail "7k: a release failure ends as a range older than the release"; }
git -C "$wt7" checkout -q "${c7[2]}"; : > "$wt7/apps/demo/marker"; rm -f "$state/bisect/bisects.jsonl"
before=$(git -C "$wt7" rev-parse HEAD)
bisect7 --dry
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "7k dry: exit $code"; }
[ "$(git -C "$wt7" rev-parse HEAD)" = "$before" ] && [ -f "$wt7/apps/demo/marker" ] || fail "7k dry: the shared checkout was moved or cleaned"
grep -q "narrowed to" "$out" && ! grep -q "added boom" "$out" || { cat "$out" >&2; fail "7k dry: reads the saved skip, makes no note"; }
# a dry run with nothing saved for the release says the result is not final
mk7 has has has has has has; run7 1 boom; asrelease; lg "${c7[1]}" bad > "$state/bisect/verdicts.v3.jsonl"; bisect7 --dry
grep -q "unless the last release.s commit .* fails boom or could not run every one of them" "$out" || { cat "$out" >&2; fail "7k dry: it says a real run checks the release's commit first"; }
# the release's commit fails too: told like any result (the notification and a runs.jsonl line), no commit named
mk7 has has has has has has; run7 1 boom; asrelease; lg "${c7[0]}" bad > "$state/bisect/verdicts.v3.jsonl"; bisect7
[ -s "$state/bisect/bisects.jsonl" ] || { cat "$out" >&2; fail "7k: the result is recorded"; }
[ "$(last culprit)" = null ] && [ "$(last range)" = null ] && grep -q '"outcome":"bisect"' "$state/runs.jsonl" && grep -q "^release-cron: .*fails boom too" "$out" || { cat "$out" >&2; fail "7k: a failing release commit is told and recorded"; }
# a damaged line after that saved bad: nobody is named and nothing is recorded
mk7 has has has has has has; run7 1 boom; asrelease; { lg "${c7[0]}" bad; printf '{"commit":"%s","kind":"release","names":["boom"],"verdict":"go\n' "${c7[1]}"; } > "$state/bisect/verdicts.v3.jsonl"; bisect7
grep -q "sits after verdicts this result rests on" "$out" && [ ! -s "$state/bisect/bisects.jsonl" ] || { cat "$out" >&2; fail "7k: a damaged line after the release's saved bad stops the result"; }
# a git failure while making the note loses nothing: the range is told without it
mk7 abs abs abs has has has; run7 3 boom; asrelease; bisect7
rm -f "$state/bisect/bisects.jsonl"; echo "not a worktree" > "$wt7/.git"
bisect7 "$S3"
[ "$code" -eq 0 ] && [ "$(last olderThanRelease)" = true ] && [ "$(last added)" = null ] || { cat "$out" >&2; fail "7k: a git failure in the note loses the finished result"; }
# a release failure whose failing commit ran only some of the names: said, and the range still told
mk7 has has has has has onlyx; run7 6 "boom extra"; asrelease; bisect7
[ "$(last culprit)" = null ] && [ -n "$(last range | tr -d 'null')" ] && case "$(last why)" in *"could not run every named scenario"*) true ;; *) false ;; esac || { cat "$state/bisect/bisects.jsonl" >&2; fail "7k: the failing commit ran only some names: said, the range told"; }
echo "ok 7k a dry run leaves the checkout alone, a failing release commit is told, a damaged line after it stops the result, a git failure in the note loses nothing"
