#!/usr/bin/env bash
# Checks reviewer.sh on a synthetic app repository whose review.sh stands in for the real one: the engineer's snapshot,
# the input built against the pinned rules, the byte-for-byte match with review.sh run directly, every refusal and the
# sandbox. macOS only; run from the repository root with cue on PATH (verify.nu does).
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
r=$(pwd -P)/evolution/reviewer.sh
# Not a tmp.* folder: the sandbox lets review.sh's own mktemp folders be written, and the escape probe below must not land in one.
root=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)reviewer-check.XXXXXX")
root=$(cd "$root" && pwd -P)
listener=
trap '[ -z "$listener" ] || kill "$listener" 2>/dev/null; rm -rf "$root"' EXIT
fail() { echo "reviewer-check: $*" >&2; exit 1; }
gl=$(gitleaks version)

# The synthetic review.sh: the base's prompt, rules and upstream files, then the diff from the merge base, a secret scan,
# and the wrapper call. A probe line, when given, runs first.
review_sh() {
  cat <<EOF
#!/usr/bin/env bash
set -euo pipefail
reviewer=\$1 base=\$2 head=\$3 out=\$4
here=.github/codex-review
mkdir -p "\$out"
$1
pick() { git show "\$base:\$1"; }
model=demo-model
{
  pick "\$here/\$reviewer.md"
  for f in AGENTS.md docs/flags.md \$(git ls-tree -d --name-only "\$base" apps/ | sed 's|\$|/AGENTS.md|'); do
    git cat-file -e "\$base:\$f" 2>/dev/null || continue
    printf '<local-agents file="%s">\n' "\$f"; pick "\$f"; printf '</local-agents>\n'
  done
  printf '<upstream file="AGENTS.md" commit="%s">\n' "\$(pick "\$here/upstream.sha")"; cat "\$UPSTREAM_DIR/AGENTS.md"; printf '</upstream>\n'
  printf '<diff>\n'; git diff "\$base...\$head"; printf '</diff>\n'
} > "\$out/input.txt"
gitleaks stdin --no-banner --redact --exit-code 1 < "\$out/input.txt" > "\$out/scan.log" 2>&1 || { echo "review: secret-like content: not sent" >&2; exit 1; }
ver=\$(git show "\$base:.github/security/tools.txt" | awk '\$1 == "codex" {print \$2}')
# direct mode: codex exec --model "\$model" -c model_reasoning_effort=medium
{ git show "\$base:\$here/schema.json" | base64 | tr -d '\n'; echo; cat "\$out/input.txt"; } \
  | \${CODEX_REVIEW_SUDO-} "\$CODEX_REVIEW_WRAPPER" --model "\$model" --codex-version "\$ver" > "\$out/review.json"
EOF
}

app=$root/app
git init -q "$app"
put() { mkdir -p "$app/$(dirname "$1")"; printf '%s\n' "$2" > "$app/$1"; }
commit() { git -C "$app" add -A && git -C "$app" -c user.name=t -c user.email=t@invalid commit -q -m "$1" && git -C "$app" rev-parse HEAD; }
put AGENTS.md 'app rules v1'
put docs/flags.md 'flags v1'
put apps/demo/AGENTS.md 'demo rules v1'
put apps/demo/main.js 'export const a = 1;'
put apps/other/main.js 'export const b = 1;'
put .github/codex-review/practices.md 'prompt v1'
put .github/codex-review/security.md 'security prompt'
put .github/codex-review/schema.json '{"type":"object"}'
put .github/codex-review/outbound.sh '# diff builder v1'
put .github/codex-review/upstream.sha 1111111111111111111111111111111111111111
put .github/codex-review/host/codex-review 'codex exec -c model_reasoning_effort=medium'
review_sh '' > "$app/.github/codex-review/review.sh"
put .github/security/pinned.sh '# pins'
put .github/security/tools.txt "gitleaks $gl
codex 0.1.0"
put .github/harness.sh '# lister'
put .github/pins.sh '# pins'
put .gitleaks.toml '[extend]
useDefault = true'
s=$(commit start)
# The pinned commit: newer rules and machinery, an app the start lacks, no docs/flags.md.
put AGENTS.md 'app rules v2'
put apps/demo/AGENTS.md 'demo rules v2'
put apps/other/AGENTS.md 'other rules v2'
put apps/later/AGENTS.md 'later rules v2'
git -C "$app" rm -q docs/flags.md
put .github/codex-review/practices.md 'prompt v2'
put .github/codex-review/outbound.sh '# diff builder v2'
put .github/security/pinned.sh '# pins v2'
put .gitleaks.toml '[extend]
useDefault = true
# v2'
p=$(commit pinned)
git -C "$app" checkout -q "$s"
put apps/demo/main.js 'export const a = 2;'
h=$(commit change)
git -C "$app" checkout -q -
up=$root/upstream
mkdir -p "$up"
echo 'upstream rules' > "$up/AGENTS.md"

"$r" pin "$app" "$p" "$up" > "$root/pin.json"
d=$("$r" digest "$root/pin.json")

# The engineer's snapshot: the pinned app rules, for the apps the start has, and nothing else of the pin.
work=$root/work
e=$("$r" snapshot "$root/pin.json" "$d" "$up" "$work" "$app" "$s")
[ "$("$r" snapshot "$root/pin.json" "$d" "$up" "$work" "$app" "$s")" = "$e" ] || fail "the snapshot is not reproducible"
w() { git -C "$work" "$@"; }
[ "$(w show "$e:AGENTS.md")" = 'app rules v2' ] && [ "$(w show "$e:apps/demo/AGENTS.md")" = 'demo rules v2' ] \
  && [ "$(w show "$e:apps/other/AGENTS.md")" = 'other rules v2' ] || fail "the snapshot lacks the pinned rules"
! w cat-file -e "$e:docs/flags.md" 2>/dev/null && ! w cat-file -e "$e:apps/later" 2>/dev/null || fail "the snapshot keeps a rule file the pin lacks, or adds an app"
[ "$(w show "$e:.github/codex-review/practices.md")" = 'prompt v1' ] || fail "the snapshot carries the reviewer's prompt"
! w grep -q 'upstream rules' "$e" || fail "the snapshot carries upstream rules"
[ "$(w diff --name-only "$s" "$e" | paste -sd ' ' -)" = 'AGENTS.md apps/demo/AGENTS.md apps/other/AGENTS.md docs/flags.md' ] || fail "the snapshot changes more than the rules"

# The engineer's revision, then the reviewer's input: the pinned prompt and rules, upstream's, and only the engineer's diff.
idx=$root/idx
GIT_INDEX_FILE=$idx w read-tree "$e"
blob=$(echo 'export const a = 3;' | w hash-object -w --stdin)
GIT_INDEX_FILE=$idx w update-index --cacheinfo "100644,$blob,apps/demo/main.js"
rev=$(w commit-tree "$(GIT_INDEX_FILE=$idx w write-tree)" -p "$e" -m revision)
"$r" input "$root/pin.json" "$d" "$up" "$work" "$s" "$rev" "$root/out1" > /dev/null
in=$root/out1/input.txt
head -1 "$in" | grep -qx 'prompt v2' || fail "the input's prompt is not the pinned one"
grep -qx 'app rules v2' "$in" && grep -qx 'demo rules v2' "$in" && grep -qx 'upstream rules' "$in" || fail "the input lacks the pinned rules"
! grep -q -e 'rules v1' -e 'flags v1' -e 'later rules' "$in" || fail "the input holds rules the pin does not give"
[ "$(grep '^diff --git' "$in")" = 'diff --git a/apps/demo/main.js b/apps/demo/main.js' ] || fail "the diff holds more than the engineer's change"
jq -e --arg d "$d" '.reviewer == $d and .model == "demo-model" and .effort == "medium" and .codex == "0.1.0"' "$root/out1/call.json" > /dev/null || fail "call.json"
# The review ran against the pinned machinery, every file of it, and the start's own machinery stays in the engineer's snapshot.
b=$(jq -r .base "$root/out1/call.json")
jq -r '.builder | to_entries[] | "\(.key) \(.value)"' "$root/pin.json" | while read -r f want; do
  [ "$(w cat-file blob "$b:$f" | shasum -a 256 | cut -d' ' -f1)" = "$want" ] || fail "the review's base has another $f than the pin"
done
[ "$(w show "$e:.github/security/pinned.sh")" = '# pins' ] || fail "the snapshot carries the pinned machinery"
"$r" input "$root/pin.json" "$d" "$up" "$work" "$s" "$rev" "$root/out2" > /dev/null
cmp -s "$in" "$root/out2/input.txt" && cmp -s "$root/out1/payload" "$root/out2/payload" || fail "the input is not reproducible"

# A historical change under its own base's rules: the input is the one review.sh run directly builds, byte for byte.
"$r" pin "$app" "$s" "$up" > "$root/pin0.json"
d0=$("$r" digest "$root/pin0.json")
"$r" input "$root/pin0.json" "$d0" "$up" "$work" "$s" "$h" "$root/ours" > /dev/null
mkdir -p "$root/real/home" "$root/real/tmp"
printf '#!/bin/sh\ncat > "%s"\nexit 97\n' "$root/real/payload" > "$root/real/stub"
chmod 755 "$root/real/stub"
git -C "$app" show "$s:.github/codex-review/review.sh" > "$root/real/review.sh"
(cd "$app" && env -i PATH="$PATH" HOME="$root/real/home" TMPDIR="$root/real/tmp" UPSTREAM_DIR="$up" CODEX_REVIEW_WRAPPER="$root/real/stub" CODEX_REVIEW_SUDO='' \
  bash "$root/real/review.sh" practices "$s" "$h" "$root/real/out") 2> /dev/null && fail "the stub did not stop the direct run" || true
cmp -s "$root/ours/input.txt" "$root/real/out/input.txt" && cmp -s "$root/ours/payload" "$root/real/payload" || fail "the input differs from review.sh's own"

# Each pinned part, changed in the pin, is refused, and so is a pin whose digest is not the frozen one.
refused() {
  local what=$1 out=$root/refused; shift
  rm -rf "$out"
  if "$@" "$out" > /dev/null 2> "$root/refusal"; then fail "accepted: $what"; fi
  grep -qF -- "$what" "$root/refusal" || { cat "$root/refusal" >&2; fail "refused, but not for $what"; }
  [ ! -e "$out/payload" ] && [ ! -e "$out/review/input.txt" ] || fail "an input was left behind: $what"
}
z=0000000000000000000000000000000000000000000000000000000000000000
for change in ".prompt = \"$z\"|prompt" ".schema = \"$z\"|schema" ".rules[\"AGENTS.md\"] = \"$z\"|rules.AGENTS.md" \
  ".rules[\"apps/demo/AGENTS.md\"] = \"$z\"|rules.apps/demo/AGENTS.md" ".builder[\".github/codex-review/outbound.sh\"] = \"$z\"|builder..github/codex-review/outbound.sh" \
  ".builder[\".github/codex-review/review.sh\"] = \"$z\"|builder..github/codex-review/review.sh" \
  ".upstream.commit = \"2222222222222222222222222222222222222222\"|upstream.commit" ".upstream.files[\"AGENTS.md\"] = \"$z\"|upstream.files.AGENTS.md" \
  '.model = "other-model"|model' '.effort = "high"|effort' '.codex = "9.9.9"|codex' '.gitleaks = "9.9.9"|gitleaks' \
  '.git = "git version 0"|git' '.python = "Python 0"|python'; do
  jq "${change%|*}" "$root/pin.json" > "$root/changed.json"
  refused 'the pin was changed' "$r" input "$root/changed.json" "$d" "$up" "$work" "$s" "$rev"
  refused "pinned parts changed: ${change#*|}" "$r" input "$root/changed.json" "$("$r" digest "$root/changed.json")" "$up" "$work" "$s" "$rev"
done
jq '.extra = 1' "$root/pin.json" > "$root/changed.json"
refused 'not a #ReviewerPin' "$r" input "$root/changed.json" "$("$r" digest "$root/changed.json")" "$up" "$work" "$s" "$rev"
# A newer pinned commit is another reviewer: the frozen digest refuses it.
put .github/codex-review/practices.md 'prompt v3'
p3=$(commit 'prompt v3')
"$r" pin "$app" "$p3" "$up" > "$root/pin3.json"
refused 'the pin was changed' "$r" input "$root/pin3.json" "$d" "$up" "$work" "$s" "$rev"
# The sources drift under an unchanged pin: an upstream file, the installed gitleaks.
cp -R "$up" "$root/up2"
echo 'upstream rules, edited' > "$root/up2/AGENTS.md"
refused 'pinned parts changed: upstream.files.AGENTS.md' "$r" input "$root/pin.json" "$d" "$root/up2" "$work" "$s" "$rev"
mkdir "$root/fake"
printf '#!/bin/sh\necho 0.0.1\n' > "$root/fake/gitleaks"
chmod 755 "$root/fake/gitleaks"
refused 'the installed gitleaks is 0.0.1' env PATH="$root/fake:$PATH" "$r" input "$root/pin.json" "$d" "$up" "$work" "$s" "$rev"

# The secret scan still stops the input before the wrapper.
GIT_INDEX_FILE=$idx w read-tree "$e"
blob=$(printf 'export const token = "ghp_%s";\n' "$(openssl rand -hex 18)" | w hash-object -w --stdin)
GIT_INDEX_FILE=$idx w update-index --cacheinfo "100644,$blob,apps/demo/main.js"
leak=$(w commit-tree "$(GIT_INDEX_FILE=$idx w write-tree)" -p "$e" -m leak)
refused 'stopped before the model call' "$r" input "$root/pin.json" "$d" "$up" "$work" "$s" "$leak"

# The gh review.sh finds answers repository reads alone: anything else is refused, and so is the input built after it.
for args in 'pr comment 1 -b x' 'api --method POST repos/a/b/issues' 'api -X POST repos/a/b/issues' 'api repos/a/b/issues -f title=x' 'api graphql' 'api repos/a/b --jq' 'api repos/a/b -H' 'api repos/a/b --hostname'; do
  rm -f "$root/ghf"
  # shellcheck disable=SC2086
  if REVIEWER_GH_FAILED=$root/ghf perl -e 'alarm 10; exec @ARGV' evolution/reviewer-gh.sh $args 2> /dev/null; then fail "gh answered: $args"; fi
  [ -s "$root/ghf" ] || fail "gh did not record: $args"
done
review_sh 'gh api -X POST repos/a/b/issues/1/comments > /dev/null 2>&1 || true' > "$app/.github/codex-review/review.sh"
pg=$(commit 'gh write')
"$r" pin "$app" "$pg" "$up" > "$root/ping.json"
refused 'could not be made whole' "$r" input "$root/ping.json" "$("$r" digest "$root/ping.json")" "$up" "$work" "$s" "$rev"
# harness.sh vouches for a pin move from pronto-plugins' newest merged pull requests only, so its refusal of an old move can come with time alone.
review_sh 'echo "harness: .github/harness.pin (abc) is not a forward move on pronto-plugins main (off main, or older): its copies are reviewed in full" >&2' \
  > "$app/.github/codex-review/review.sh"
pm=$(commit 'unconfirmed pin move')
"$r" pin "$app" "$pm" "$up" > "$root/pinm.json"
refused 'a pin move could not be confirmed' "$r" input "$root/pinm.json" "$("$r" digest "$root/pinm.json")" "$up" "$work" "$s" "$rev"

# Nothing leaves the machine: a review.sh that tries to reach a local listener, read a token and write outside its scratch
# does all three when run directly, and none under reviewer.sh.
python3 -c '
import socket, sys
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
while True:
    c, _ = s.accept(); open(sys.argv[2], "a").write("hit\n"); c.recv(4096)
    c.sendall(b"HTTP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n"); c.close()' "$root/port" "$root/hits" &
listener=$!
disown
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$root/port" ] && break; sleep 0.2; done
port=$(cat "$root/port")
probe="probe=\$out/probe; : > \"\$probe\"
[ -z \"\${GH_TOKEN:-}\" ] || echo token >> \"\$probe\"
{ curl -fs --max-time 3 -d x http://127.0.0.1:$port/post || curl -fs --max-time 3 -x \"\${HTTPS_PROXY:-}\" -d x http://127.0.0.1:$port/post \\
  || curl -fs --max-time 3 -k https://127.0.0.1:$port/; } > /dev/null 2>&1 && echo network >> \"\$probe\" || true
(echo x > \"$root/escape\") 2> /dev/null && echo write >> \"\$probe\" || true"
review_sh "$probe" > "$app/.github/codex-review/review.sh"
pp=$(commit probe)
"$r" pin "$app" "$pp" "$up" > "$root/pinp.json"
GH_TOKEN=synthetic "$r" input "$root/pinp.json" "$("$r" digest "$root/pinp.json")" "$up" "$work" "$s" "$rev" "$root/outp" > /dev/null
[ ! -s "$root/outp/review/probe" ] && [ ! -e "$root/hits" ] && [ ! -e "$root/escape" ] || fail "the sandboxed review.sh reached out: $(cat "$root/outp/review/probe")"
grep -qx 'refused POST 127.0.0.1:'"$port" "$root/outp/proxy.log" && grep -qx 'refused CONNECT 127.0.0.1:'"$port" "$root/outp/proxy.log" \
  || fail "the proxy did not refuse the probe: $(cat "$root/outp/proxy.log")"
git -C "$app" show "$pp:.github/codex-review/review.sh" > "$root/probe.sh"
(cd "$app" && GH_TOKEN=synthetic UPSTREAM_DIR="$up" CODEX_REVIEW_WRAPPER="$root/real/stub" CODEX_REVIEW_SUDO='' bash "$root/probe.sh" practices "$s" "$h" "$root/direct") 2> /dev/null || true
[ "$(paste -sd ' ' - < "$root/direct/probe")" = 'token network write' ] && [ -s "$root/hits" ] || fail "the probe's control did not reach out"

echo 'OK: reviewer snapshot, pinned input, byte match with review.sh, refusals, secret scan and sandbox'
