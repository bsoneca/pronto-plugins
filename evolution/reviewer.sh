#!/usr/bin/env bash
# The practices reviewer of an app repository, held still (docs/pronto-evolution.md, "Hold the reviewer still, and measure
# its noise"). It builds the exact input that reviewer would get for one change, as a full first round, and stops before
# the model call: the pinned commit's own review.sh runs with a stub in place of the Codex wrapper, under reviewer.sb (no
# keychain, writes only to <out>, its one connection reviewer-proxy.py, which reaches GitHub alone), with an empty environment
# (no token, no memory) and reviewer-gh.sh as its gh (anonymous reads only). Nothing here can post or call a model.
#
#   reviewer.sh pin <repo> <commit> <upstream-dir>                                    the pin of <commit>, as JSON (records.cue #ReviewerPin)
#   reviewer.sh digest <pin.json>                                                     the reviewer's digest: sha256 of the pin's canonical JSON
#   reviewer.sh snapshot <pin.json> <digest> <upstream-dir> <work> <repo> <start>      the engineer's starting commit, made in <work>
#   reviewer.sh input <pin.json> <digest> <upstream-dir> <work> <start> <head> <out>   the reviewer's input for <head>, in <out>
#
# Exit 0 on success, 1 on a refusal (a pinned part changed, or the real builder would not have sent this input), 2 on usage.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
# Our own git calls read no user or system configuration (a gpgsign or a diff setting would change what is made).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

usage() { sed -n 's/^#   reviewer.sh /usage: reviewer.sh /p' "$0" >&2; exit 2; }
refuse() { echo "reviewer: refused: $*" >&2; exit 1; }
sha() { shasum -a 256 | cut -d' ' -f1; }

# The review machinery review.sh reads from its base commit besides the folder it lives in: the diff builder, the tool pins and the secret rules.
review_dir=.github/codex-review
machinery=(.github/security/pinned.sh .github/security/tools.txt .github/harness.sh .github/pins.sh .gitleaks.toml)

# regular <ls-tree entry>: a blob of mode 100644 or 100755 (no symlink, no submodule).
regular() {
  local mode type
  read -r mode type _ <<< "${1%%$'\t'*}"
  [ "$type" = blob ] && { [ "$mode" = 100644 ] || [ "$mode" = 100755 ]; }
}

# rule_paths <repo> <commit>: the local rule files review.sh gives the practices reviewer at <commit>, present or not,
# NUL-terminated: AGENTS.md, docs/flags.md and apps/<name>/AGENTS.md for each app folder <commit> has.
rule_paths() {
  local d
  printf '%s\0' AGENTS.md docs/flags.md
  git -C "$1" ls-tree -z -d --name-only "$2" -- apps/ > "$tmp/apps" || return 1
  while IFS= read -r -d '' d; do
    [[ $d =~ ^apps/[A-Za-z0-9._-]+$ ]] || refuse "unsupported app folder name at $2"
    printf '%s\0' "$d/AGENTS.md"
  done < "$tmp/apps"
}

# pin <repo> <commit> <upstream-dir>: what shapes the review at <commit>, each file by sha256.
pin() {
  local repo=$1 c=$2 up=$3 e f model effort codex gitleaks upc lines=$tmp/pin.lines
  c=$(git -C "$repo" rev-parse --verify --quiet "$c^{commit}") || refuse "$2 is not a commit of $repo"
  [ -d "$up" ] || refuse "$up is not a directory"
  : > "$lines"
  git -C "$repo" ls-tree -r -z "$c" -- "$review_dir/" > "$tmp/review.tree"
  while IFS= read -r -d '' e; do
    f=${e#*$'\t'}
    regular "$e" || refuse "$f at $c is not a regular file"
    case $f in
      "$review_dir/practices.md") printf 'prompt\t-\t' ;;
      "$review_dir/schema.json") printf 'schema\t-\t' ;;
      *) printf 'builder\t%s\t' "$f" ;;
    esac >> "$lines"
    git -C "$repo" cat-file blob "$c:$f" | sha >> "$lines"
  done < "$tmp/review.tree"
  for f in "${machinery[@]}"; do
    e=$(git -C "$repo" ls-tree "$c" -- "$f")
    [ -n "$e" ] && regular "$e" || refuse "$f is not a regular file at $c"
    printf 'builder\t%s\t%s\n' "$f" "$(git -C "$repo" cat-file blob "$c:$f" | sha)" >> "$lines"
  done
  rule_paths "$repo" "$c" > "$tmp/rules.z"
  while IFS= read -r -d '' f; do
    e=$(git -C "$repo" ls-tree "$c" -- "$f")
    [ -n "$e" ] || { [ "$f" != AGENTS.md ] || refuse "AGENTS.md is missing at $c"; continue; }
    regular "$e" || refuse "$f at $c is not a regular file"
    printf 'rules\t%s\t%s\n' "$f" "$(git -C "$repo" cat-file blob "$c:$f" | sha)" >> "$lines"
  done < "$tmp/rules.z"
  [ -z "$(find "$up" ! -type f ! -type d)" ] || refuse "$up holds something that is not a regular file"
  (cd "$up" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) > "$tmp/up.list"
  while IFS= read -r f; do
    [[ $f =~ ^[A-Za-z0-9._/-]+$ ]] || refuse "unsupported upstream file name in $up"
    printf 'upstream\t%s\t%s\n' "$f" "$(sha < "$up/$f")" >> "$lines"
  done < "$tmp/up.list"
  upc=$(git -C "$repo" cat-file blob "$c:$review_dir/upstream.sha" | tr -d '\n')
  git -C "$repo" cat-file blob "$c:$review_dir/review.sh" > "$tmp/review.sh"
  model=$(sed -n 's/^model=//p' "$tmp/review.sh")
  [[ $model =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || refuse "review.sh at $c names no single model"
  # The effort is a flag of the Codex call, in review.sh and in the wrapper that holds the call on the runner: one value everywhere.
  for f in "$review_dir/review.sh" $(git -C "$repo" ls-tree -r --name-only "$c" -- "$review_dir/host/"); do
    git -C "$repo" cat-file blob "$c:$f" | { grep -o 'model_reasoning_effort=[a-z]*' || true; }
  done | LC_ALL=C sort -u > "$tmp/effort"
  [ "$(wc -l < "$tmp/effort")" -eq 1 ] || refuse "review.sh and its wrapper at $c do not name one reasoning effort"
  effort=$(sed 's/.*=//' "$tmp/effort")
  git -C "$repo" cat-file blob "$c:.github/security/tools.txt" > "$tmp/tools.txt"
  codex=$(awk '$1 == "codex" {print $2}' "$tmp/tools.txt")
  gitleaks=$(awk '$1 == "gitleaks" {print $2}' "$tmp/tools.txt")
  # tools.txt pins neither: git makes the diff and python3 cuts it, so the ones installed here are held too.
  jq -S -R -s --arg commit "$c" --arg upc "$upc" --arg model "$model" --arg effort "$effort" --arg codex "$codex" --arg gitleaks "$gitleaks" \
    --arg git "$(git --version)" --arg python "$(python3 --version)" '
    def part($l; $s): [$l[] | select(.[0] == $s) | {key: .[1], value: .[2]}] | from_entries;
    [split("\n")[] | select(length > 0) | split("\t")] as $l
    | {commit: $commit, prompt: part($l; "prompt")["-"], schema: part($l; "schema")["-"], builder: part($l; "builder"),
       rules: part($l; "rules"), upstream: {commit: $upc, files: part($l; "upstream")},
       model: $model, effort: $effort, codex: $codex, gitleaks: $gitleaks, git: $git, python: $python}' "$lines"
}

digest() { jq -S -c . "$1" | sha; }

# check <pin.json> <digest> <upstream-dir> <repo>: refuses unless the pin is the frozen one (its digest), is a closed #ReviewerPin,
# matches every file it names at its commit and in <upstream-dir>, and the installed gitleaks is the one it names.
check() {
  local p=$1 want=$2 up=$3 repo=$4 got have
  [[ $want =~ ^[0-9a-f]{64}$ ]] || refuse "the digest is not 64 hex characters"
  got=$(digest "$p") || refuse "$p is not JSON"
  [ "$got" = "$want" ] || refuse "the pin's digest is $got, not $want: the pin was changed"
  cue vet -c -d '#ReviewerPin' "$here/records.cue" "$p" > "$tmp/vet.log" 2>&1 || { cat "$tmp/vet.log" >&2; refuse "the pin is not a #ReviewerPin"; }
  pin "$repo" "$(jq -r .commit "$p")" "$up" > "$tmp/fresh.json"
  jq -n -r --slurpfile a "$p" --slurpfile b "$tmp/fresh.json" '
    ([$a[0] | paths(scalars)] + [$b[0] | paths(scalars)] | unique)[] as $k
    | select(($a[0] | getpath($k)) != ($b[0] | getpath($k))) | $k | map(tostring) | join(".")' > "$tmp/changed"
  [ ! -s "$tmp/changed" ] || refuse "these pinned parts changed: $(paste -sd ' ' "$tmp/changed")"
  have=$(gitleaks version 2>/dev/null) || have=none
  [ "$have" = "$(jq -r .gitleaks "$p")" ] || refuse "the installed gitleaks is $have, the pin names $(jq -r .gitleaks "$p")"
}

# overlay <work> <onto> <pinned commit> rules|builder: <onto>'s tree with the files of that kind set to the pinned commit's, and
# removed where it has none: as a commit on <onto> (fixed author, date and message, so the same input always makes the same
# commit), or <onto> itself when nothing changes.
overlay() {
  local work=$1 onto=$2 c=$3 kind=$4 f e tree
  export GIT_INDEX_FILE=$tmp/index
  rm -f "$GIT_INDEX_FILE"
  git -C "$work" read-tree "$onto"
  if [ "$kind" = rules ]; then
    rule_paths "$work" "$onto" > "$tmp/paths.z"
  else
    git -C "$work" ls-files -z -- "$review_dir/" | while IFS= read -r -d '' f; do printf '0 %040d\t%s\0' 0 "$f"; done \
      | git -C "$work" update-index -z --index-info
    git -C "$work" ls-tree -r -z "$c" -- "$review_dir/" | git -C "$work" update-index -z --index-info
    printf '%s\0' "${machinery[@]}" > "$tmp/paths.z"
  fi
  while IFS= read -r -d '' f; do
    e=$(git -C "$work" ls-tree "$c" -- "$f")
    if [ -n "$e" ]; then printf '%s\0' "$e" | git -C "$work" update-index -z --index-info
    else git -C "$work" update-index --force-remove -- "$f"; fi
  done < "$tmp/paths.z"
  tree=$(git -C "$work" write-tree)
  unset GIT_INDEX_FILE
  if [ "$tree" = "$(git -C "$work" rev-parse "$onto^{tree}")" ]; then echo "$onto"; return; fi
  GIT_AUTHOR_NAME=pronto-evolution GIT_AUTHOR_EMAIL=evolution@invalid GIT_AUTHOR_DATE='@0 +0000' \
    GIT_COMMITTER_NAME=pronto-evolution GIT_COMMITTER_EMAIL=evolution@invalid GIT_COMMITTER_DATE='@0 +0000' \
    git -C "$work" commit-tree "$tree" -p "$onto" -m "pinned $kind"
}

commit_of() { git -C "$1" rev-parse --verify --quiet "$2^{commit}" || refuse "$2 is not a commit of $1"; }

case ${1:-} in
  pin)
    [ $# -eq 4 ] || usage
    pin "$2" "$3" "$4" ;;
  digest)
    [ $# -eq 2 ] || usage
    digest "$2" ;;
  snapshot)
    [ $# -eq 7 ] || usage
    p=$2 want=$3 up=$4 work=$5 repo=$6
    git -C "$repo" rev-parse --git-dir > /dev/null 2>&1 || refuse "$repo is not a git repository"
    if [ ! -e "$work" ]; then
      mkdir -p "$(dirname "$work")" && mkdir -m 700 "$work"
      git init -q "$work"
      echo "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)/objects" > "$work/.git/objects/info/alternates"
    fi
    check "$p" "$want" "$up" "$work"
    start=$(commit_of "$work" "$7")
    overlay "$work" "$start" "$(jq -r .commit "$p")" rules ;;
  input)
    [ $# -eq 8 ] || usage
    [ "$(uname -s)" = Darwin ] || refuse "the sandbox needs macOS (sandbox-exec)"
    p=$2 want=$3 up=$(cd "$4" && pwd -P) work=$(cd "$5" && pwd -P) out=$8
    check "$p" "$want" "$up" "$work"
    c=$(jq -r .commit "$p")
    start=$(commit_of "$work" "$6") head=$(commit_of "$work" "$7")
    # The engineer's snapshot carries the pinned rules; the review's base adds the pinned machinery on top, so neither reaches the
    # diff, which review.sh takes from the merge base.
    snap=$(overlay "$work" "$start" "$c" rules)
    base=$(overlay "$work" "$snap" "$c" builder)
    git -C "$work" merge-base "$base" "$head" > /dev/null || refuse "$7 shares no history with $6"
    [ ! -e "$out" ] || refuse "$out exists"
    mkdir -p "$(dirname "$out")" && mkdir -m 700 "$out"
    out=$(cd "$out" && pwd -P)
    mkdir "$out/home" "$out/tmp" "$out/bin"
    # The wrapper's place: it records what review.sh would send to Codex and stops.
    printf '#!/bin/sh\nd=$(cd "$(dirname "$0")/.." && pwd -P)\nprintf "%%s\\n" "$@" > "$d/call.args"\ncat > "$d/payload"\nexit 97\n' > "$out/bin/codex-review"
    chmod 755 "$out/bin/codex-review"
    ln -s "$here/reviewer-gh.sh" "$out/bin/gh"
    : > "$out/ready"
    git -C "$work" cat-file blob "$base:$review_dir/review.sh" > "$out/review.sh"
    # The pinned-copy list asks GitHub about pronto-plugins' main: its only way out is this proxy, to GitHub alone.
    python3 -I "$here/reviewer-proxy.py" "$out/proxy.port" "$out/proxy.log" &
    proxy=$!
    trap 'kill "$proxy" 2> /dev/null; rm -rf "$tmp"' EXIT
    for _ in $(seq 50); do [ -s "$out/proxy.port" ] && break; sleep 0.1; done
    port=$(cat "$out/proxy.port")
    rc=0
    (cd "$work" && /usr/bin/env -i PATH="$out/bin:$PATH" HOME="$out/home" TMPDIR="$out/tmp" UPSTREAM_DIR="$up" REVIEWER_GH_FAILED="$out/gh.failed" \
      https_proxy="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" \
      CODEX_REVIEW_WRAPPER="$out/bin/codex-review" CODEX_REVIEW_READY="$out/ready" CODEX_REVIEW_SUDO='' \
      /usr/bin/sandbox-exec -D "SCRATCH=$out" -D "PROXY_PORT=$port" -f "$here/reviewer.sb" \
      bash "$out/review.sh" practices "$base" "$head" "$out/review") > "$out/review.log" 2>&1 || rc=$?
    # A refusal after the run leaves no payload or input behind.
    drop() { rm -f "$out/payload" "$out/review/input.txt" "$out/call.args"; refuse "$@"; }
    # Without the pinned-copy list, or with a GitHub answer missing from it, review.sh sends copies the real reviewer may leave out.
    if [ -s "$out/gh.failed" ] || grep -q -e '^review: no pinned-copy list' -e '^review: harness.sh listed a path outside' -e '^pin: .*could not say' "$out/review.log"; then
      drop "the pinned-copy list could not be made whole, so this input may differ from the real one ($out/review.log)"
    fi
    # harness.sh looks for a pin move's merges among pronto-plugins' newest closed pull requests, so a move it vouches for today it may
    # refuse later, and the same case would get another input. Its one line does not say which refusals last, so all are refused.
    if grep -q '^harness: .* reviewed in full$' "$out/review.log"; then
      drop "a pin move could not be confirmed, so this input may change as pronto-plugins grows ($out/review.log)"
    fi
    [ "$rc" -eq 97 ] && [ -f "$out/call.args" ] || drop "the pinned review.sh stopped before the model call (exit $rc): $out/review.log"
    printf -- '--model\n%s\n--codex-version\n%s\n' "$(jq -r .model "$p")" "$(jq -r .codex "$p")" | cmp -s - "$out/call.args" \
      || drop "review.sh asked for another model or Codex version than the pin: $out/call.args"
    { git -C "$work" cat-file blob "$base:$review_dir/schema.json" | base64 | tr -d '\n'; echo; cat "$out/review/input.txt"; } | cmp -s - "$out/payload" \
      || drop "the payload is not the schema and the input review.sh built"
    cp "$out/review/input.txt" "$out/input.txt"
    jq -n -S --arg reviewer "$want" --arg pinned "$c" --arg snapshot "$snap" --arg base "$base" --arg head "$head" \
      --arg input "$(sha < "$out/input.txt")" --argjson bytes "$(wc -c < "$out/input.txt")" --slurpfile pin "$p" \
      '{reviewer: $reviewer, pinned: $pinned, snapshot: $snapshot, base: $base, head: $head, input: $input, bytes: $bytes,
        model: $pin[0].model, effort: $pin[0].effort, codex: $pin[0].codex}' > "$out/call.json"
    cat "$out/call.json" ;;
  *) usage ;;
esac
