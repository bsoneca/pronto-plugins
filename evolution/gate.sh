#!/bin/bash
# Trusted Pronto cases only. The app, tools and machine scheduler travel together.
set -euo pipefail
umask 077
fail() { echo "gate: $*" >&2; exit 1; }
[[ $(uname -sm) == 'Darwin arm64' ]] || fail 'requires an Apple Silicon Mac'
[[ $# == 1 && $1 =~ ^[a-z][a-z0-9-]*$ && -f evolution/cases/$1.json ]] || fail 'unknown case'
spec=$PWD/evolution/cases/$1.json
app=$(jq -er .app "$spec")
revision=$(jq -er .revision "$spec")
manifest=$(jq -er .pglite.manifest "$spec")
pg=mecha-pglite-${manifest:0:16}
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
cache=$HOME/Library/Caches/pronto-evolution
source evolution/gate-lib.sh
key=$(cache_key "$spec")
bundle=$cache/$key
control=$(mktemp -d /private/tmp/evolution.XXXXXXXX)
root=$control/work
mkdir "$root"
repo=$root/repo
home=$root/setup
state=empty
exec 3>&2
mem_file=${PRONTO_CUE_MEM_FILE:-$HOME/.config/pronto/cue-mem-gb}
step() {
  printf 'gate: {"machine":"gate","key":1,"from":"%s","to":"%s","at":0,"event":"%s"%s}\n' "$state" "$2" "$1" "${3:-}" >&3
  state=$2
}
cleanup() {
  print_log "$control/gate.log"
  if [[ $state != passed && $state != refused ]]; then step fail refused; fi
  # CUE makes extracted modules read-only.
  find "$root" -type d ! -perm -u+w -exec chmod u+w {} +
  rm -rf "$control"
}
trap cleanup EXIT
if [[ -d $bundle ]]; then
  step hit staged
else
  step miss preparing
  bundle=$root/bundle
  mkdir "$bundle"
  run_setup /bin/bash evolution/materialize.sh "$spec" "$bundle"
  step prepared staged
fi

# Verify the disposable copy on both paths, before running even the scheduler.
cp -cR "$bundle/source" "$repo"
[[ -d $repo && ! -L $repo && ! -e $repo/.git && ! -L $repo/.git ]] || fail 'invalid source directory'
git -C "$repo" init -q --template=
git -C "$repo" -c core.attributesFile=/dev/null add -f .
source_ok=false
runtime_ok=false
if [[ $(git -C "$repo" write-tree) == "$(jq -er .tree "$spec")" ]]; then source_ok=true; fi
cp -cR "$bundle/runtime" "$root/$pg"
if [[ -d $root/$pg && -z $(find "$root/$pg" ! -type d ! -type f -print -quit) ]]; then
  digest=$(cd "$root/$pg" && export LC_ALL=C && find . -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256)
  if [[ ${digest%% *} == "$(jq -er .pglite.files "$spec")" ]]; then runtime_ok=true; fi
fi
payload=",\"payload\":{\"source\":$source_ok,\"runtime\":$runtime_ok}"
if [[ $source_ok != true || $runtime_ok != true ]]; then
  step verify refused "$payload"
  fail "input mismatch in $bundle"
fi
step verify verified "$payload"
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Pinned calibration'
mkdir -p "$repo/$app/.pronto/development" "$root/tmp"
mv "$root/$pg" "$repo/$app/.pronto/development/"
# The shared scheduler reads memory pressure with /usr/sbin/sysctl.
system_path=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin
path=/Library/Developer/CommandLineTools/usr/bin:$system_path
if [[ $bundle == "$root/bundle" ]]; then
  mkdir "$home"
  prepare=$PWD/evolution/prepare.sh
  # Use Apple's compiler shims during setup so xcrun selects the active SDK.
  setup=(env -i HOME="$home" PRONTO_CUE_MEM_FILE="$mem_file" PATH="$system_path" MISE_TRUSTED_CONFIG_PATHS="$repo/$app" DENO_NO_UPDATE_CHECK=1)
  pushd "$repo/$app" >/dev/null
  run_setup "${setup[@]}" ./saytw --script tools.nu mise install github:denoland/deno
  run_slot "${setup[@]}" "$home/.local/share/mise/installs/github-denoland-deno/2.9.7/deno" run -A --no-config --cached-only tests/slot.ts \
    --weight 2 --mem 4 --what "$1 native setup" -- /bin/bash "$prepare" "$spec"
  popd >/dev/null
  # Cache only dependencies. No project, credentials, gate results or build outputs.
  tar -cf "$bundle/tools.tar" -C "$home" .cache/sayt .local/share/mise/installs Library/Caches/{sayt,cue,deno}
  (cd "$bundle" && gsha256sum tools.tar > tools.sha256)
  find "$home" -type d ! -perm -u+w -exec chmod u+w {} +
  rm -rf "$home"
  mkdir -p "$cache"
  gmv -nT "$bundle" "$cache/$key"
  bundle=$cache/$key
fi
(cd "$bundle" && gsha256sum -c tools.sha256)
# Keep the module cache lexically before the app, as in the pinned generation.
home=$root/home
mkdir "$home"
tar -xf "$bundle/tools.tar" -C "$home"
mkdir -p "$home/bin"
# The host lock provides Vector on macOS, where the default aqua backend is disabled.
ln -s "$home/.local/share/mise/installs/http-vector/latest/bin/vector" "$home/bin/vector"
cp /bin/ps "$home/bin/ps"
chmod 755 "$home/bin/ps"
codesign --force --sign - "$home/bin/ps"
ln -s /opt/homebrew/bin/openssl "$home/bin/openssl"
cp /opt/homebrew/etc/openssl@4/openssl.cnf "$home/openssl.cnf"
cp evolution/bonk-mktemp.sh "$home/bin/mktemp"
chmod 755 "$home/bin/mktemp"
touch "$root/.squawk.toml"

# The inner pool cannot report to the Mac. Reserve memory for the whole tree
# outside the sandbox. slot.ts samples descendants only for heavy jobs, not
# with --mem-learn (which measures just the timeout process).
mem=12
if [[ -f $bundle/peak ]]; then
  mem=$(awk -v floor="$mem" 'NR == 1 {print ($1+0 > floor ? int($1)+1 : floor)}' "$bundle/peak")
fi
deno=$home/.local/share/mise/installs/github-denoland-deno/2.9.7/deno
unused=$(jq -er '.unusedTools | join(",")' "$spec")
result=0
# shellcheck disable=SC2016
run_slot /usr/bin/env -i HOME="$control/scheduler" PRONTO_CUE_MEM_FILE="$mem_file" PATH="$path" STACK_MEM_MIN_WEIGHT=2 DENO_NO_UPDATE_CHECK=1 "$deno" run -A --no-config --cached-only "$repo/$app/tests/slot.ts" --weight 2 --mem "$mem" --what "$1 native gate" -- gtimeout -k 10 1800 \
  /bin/bash -o pipefail -c 'log=$1; shift; "$@" 2>&1 | /bin/cat > "$log"' capture "$control/gate.log" \
  /usr/bin/env -i HOME="$home" TMPDIR="$root/tmp/" OPENSSL_CONF="$home/openssl.cnf" \
  STACK_POOL="$home/units" STACK_BUDGET=2 UNIT_ALL=1 GIT_CONFIG_NOSYSTEM=1 GOMEMLIMIT=3000MiB \
  MISE_DISABLE_TOOLS="$unused" \
  MISE_OFFLINE=1 MISE_TRUSTED_CONFIG_PATHS="$repo/$app" DENO_NO_UPDATE_CHECK=1 PATH="$home/bin:$path" \
  /usr/bin/sandbox-exec -D "ROOT=$root" -D "TOOLS=$home/.local/share/mise" -f "$PWD/evolution/bonk.sb" /bin/sh -ec '
    cd "$1"
    touch "$HOME/admitted"
    ./saytw --script bayt-task.nu generate
    changes=$(git status --porcelain --untracked-files=all -- :/)
    if [ -n "$changes" ]; then
      echo "$changes" >&2
      git diff --no-ext-diff -- :/ >&2
      exit 1
    fi
    ./saytw --script bayt-task.nu lint --generate
    ./saytw --script bayt-task.nu test --generate
  ' gate "$repo/$app" || result=$?
complete=false
if [[ -f $home/admitted ]]; then
  step sandbox running
  if [[ $result == 0 ]] && check_rules "$spec" "$control/gate.log" "$control"; then complete=true; fi
fi
for peak in "$control/scheduler"/.cache/pronto/slot-mem/*; do
  [[ -f $peak ]] || continue
  read -r gb label < "$peak"
  [[ $label == "$1 native gate" ]] || continue
  echo "gate: reserved $mem GiB, sampled tree peak $gb GiB" >&2
  if [[ $complete == false && -f $bundle/peak ]] && awk -v gb="$gb" 'NR == 1 {exit !(gb <= $1)}' "$bundle/peak"; then continue; fi
  cp "$peak" "$bundle/peak.$$"
  mv "$bundle/peak.$$" "$bundle/peak"
done
[[ -f $home/admitted ]] || fail 'sandbox did not start'
[[ $result == 0 ]] || exit "$result"
[[ $complete == true ]] || fail 'incomplete Sayt rule evidence'
print_log "$control/gate.log"
step pass passed
echo "OK: $1 $revision generated cleanly, lint and tests passed"
