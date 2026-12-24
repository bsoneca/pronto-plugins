#!/bin/bash
# Trusted calibration only. The app and the machine scheduler are pinned together.
set -euo pipefail
fail() { echo "bonk: $*" >&2; exit 1; }
[[ $(uname -sm) == 'Darwin arm64' ]] || fail 'requires an Apple Silicon Mac'
[[ ${PRONTO_REPO:-} == /* ]] || fail 'set PRONTO_REPO to an absolute path to a prepared Pronto checkout'
revision=fed7b68407ed403a4009ad2aaa67986dbfae70c2
app=apps/brawl-chess
pg=mecha-pglite-6519a8c58c6a923b
runtime=$PRONTO_REPO/$app/.pronto/development/$pg
[[ -d $runtime && ! -L $runtime ]] || fail "missing prepared $pg"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git -C "$PRONTO_REPO" cat-file -e "$revision^{commit}" || fail "missing local revision $revision"

# Stay outside any enclosing CUE checkout and keep Unix socket paths short.
root=$(mktemp -d /private/tmp/evolution.XXXXXXXX)
cleanup() {
  # CUE marks extracted modules read-only. Never follow the mise links.
  find "$root" -type d ! -perm -u+w -exec chmod u+w {} +
  rm -rf "$root"
}
trap cleanup EXIT
repo=$root/repo
home=$root/home
mkdir -p "$repo" "$home/bin" "$root/tmp"
git -C "$PRONTO_REPO" archive "$revision" .gitignore "$app" tools/{daprguard,flags,secrets,ssh} \
  apps/studio/release-cron apps/studio/tests/{scenarios/select.ts,scenarios/verdict.ts,impact.js,unit/select.js} |
  tar -xf - -C "$repo"
git -C "$repo" init -q --template=
git -C "$repo" add .
# slot.ts runs on the host. Verify the complete staged export before executing it.
[[ $(git -C "$repo" write-tree) == 1e13dc6b2cea4596e3c1afc09a2cdca594be9435 ]] || fail 'unexpected gate inputs'
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Pinned calibration'
dev=$repo/$app/.pronto/development
mkdir -p "$dev"
cp -cR "$runtime" "$dev/"
digest=$(cd "$dev/$pg" && export LC_ALL=C && find . -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256)
[[ $digest == 'c532a9e1d38ccb94dbede4ba8f3fb69b59a4dcc20cea9996b27cc40f4ab4ef97  -' && -z $(find "$dev/$pg" ! -type d ! -type f -print -quit) ]] || fail 'unexpected PGlite files'

# Clone only dependency caches, never a previous build, test result or user config.
cache=$home/Library/Caches
tools=$HOME/.local/share/mise
installs=$home/.local/share/mise/installs
mkdir -p "$installs" "$cache/sayt/mise-v2026.12.0" "$home/.cache/sayt/v0.54.0-github"
cp -c "$HOME/.cache/sayt/v0.54.0-github/sayt-macos-arm64" "$home/.cache/sayt/v0.54.0-github/"
cp -c "$HOME/Library/Caches/sayt/mise-v2026.12.0/mise" "$cache/sayt/mise-v2026.12.0/"
cp -c "$HOME/Library/Caches/sayt/sayt-full-v0.54.0.toml" "$cache/sayt/"
ln -s "$tools/http-tarballs" "$installs/../http-tarballs"
# These tools resolve their runtime or lockfile relative to their physical path.
for tool in github-bonisoft3-{pronto/1.54.0,mecha/0.71.0,omnishell/0.70.0,bayt/0.87.0,sayt/0.54.0} \
  gcloud/589.0.0 postgres-68ec83e04cd2/18.6.1 http-sayt-full-v0-54-0-toml/v0.54.0; do
  mkdir "$installs/${tool%/*}"
  cp -cR "$tools/installs/$tool" "$installs/$tool"
done
for path in "$tools/installs/"*; do
  [[ -d $installs/${path##*/} ]] || ln -s "$path" "$installs/"
done
cue=cue/mod/download/github.com/bonisoft3
for dep in bayt/v0.87.0 mecha/v0.71.0 omnishell/v0.70.0 pronto/v1.54.1 sayt/v0.54.0; do
  dir=$cue/${dep%/*}/@v
  mkdir -p "$cache/$dir"
  cp -c "$HOME/Library/Caches/$dir/${dep#*/}."{mod,zip} "$cache/$dir/"
done
mkdir -p "$cache/deno/remote/https" "$cache/deno/npm/registry.npmjs.org"
cp -cR "$HOME/Library/Caches/deno/remote/https/jsr.io" "$cache/deno/remote/https/"
jq -r '.npm | keys[] | sub("@[0-9].*$"; "")' "$repo/$app/hatch-src/deno.lock" \
  "$installs/github-bonisoft3-pronto/1.54.0/deno.lock" "$installs/github-bonisoft3-mecha/0.71.0/packages/machine-test/deno.lock" \
  "$installs/github-bonisoft3-omnishell/0.70.0/test/deno.lock" > "$root/packages"
# Unlocked helpers also resolve the metadata of optional native packages.
printf '%s\n' canvas core-js-pure fastestsmallesttextencoderdecoder esbuild postgres playwright playwright-core >> "$root/packages"
(cd "$HOME/Library/Caches/deno/npm/registry.npmjs.org" && printf '%s\n' @esbuild/* @electric-sql/*) >> "$root/packages"
sort -u "$root/packages" | while read -r pkg; do
  [[ $pkg =~ ^(@[a-zA-Z0-9_.-]+/)?[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$ ]] || fail "invalid dependency name: $pkg"
  path=deno/npm/registry.npmjs.org/$pkg
  # Platform-specific optional dependencies need not be installed on this Mac.
  [[ -d $HOME/Library/Caches/$path ]] || continue
  mkdir -p "$cache/${path%/*}"
  cp -cR "$HOME/Library/Caches/$path" "$cache/$path"
done

# macOS refuses setuid ps in a sandbox. Use an unprivileged, entitlement-free copy.
cp /bin/ps "$home/bin/ps"
chmod 755 "$home/bin/ps"
codesign --force --sign - "$home/bin/ps"
ln -s /opt/homebrew/bin/openssl "$home/bin/openssl"
cp /opt/homebrew/etc/openssl@4/openssl.cnf "$home/openssl.cnf"
cp evolution/bonk-mktemp.sh "$home/bin/mktemp"
chmod 755 "$home/bin/mktemp"
touch "$root/.squawk.toml"

# Reserve the machine's two slots outside. Child jobs share that same budget inside.
profile=$PWD/evolution/bonk.sb
# The inner shell expands HOME and its arguments after the environment is cleared.
# shellcheck disable=SC2016
./saytw --script tools.nu mise exec deno@2.5.0 -- deno run -A --no-config --cached-only \
  "$repo/$app/tests/slot.ts" --weight 2 --what 'Bonk native gate' -- gtimeout -k 10 1800 \
  /usr/bin/env -i HOME="$home" TMPDIR="$root/tmp/" OPENSSL_CONF="$home/openssl.cnf" \
  STACK_POOL="$home/units" STACK_BUDGET=2 UNIT_ALL=1 GIT_CONFIG_NOSYSTEM=1 GOMEMLIMIT=3000MiB \
  MISE_OFFLINE=1 MISE_TRUSTED_CONFIG_PATHS="$repo/$app" DENO_NO_UPDATE_CHECK=1 \
  PATH="$home/bin:/Library/Developer/CommandLineTools/usr/bin:/usr/bin:/bin:/opt/homebrew/bin" \
  /usr/bin/sandbox-exec -D "ROOT=$root" -D "TOOLS=$tools" -f "$profile" /bin/sh -ec '
    cd "$1"
    ./saytw --script bayt-task.nu generate
    changes=$(git status --porcelain --untracked-files=all -- :/)
    if [ -n "$changes" ]; then
      echo "$changes" >&2
      exit 1
    fi
    ./saytw --script bayt-task.nu lint --generate
    ./saytw --script bayt-task.nu test --generate
  ' bonk "$repo/$app"
echo "OK: Bonk $revision generated cleanly, lint and tests passed"
