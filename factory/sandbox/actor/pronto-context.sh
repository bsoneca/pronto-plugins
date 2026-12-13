#!/usr/bin/env bash
# Makes the trimmed pronto build context the actor image's warm step needs (BuildKit `--build-context pronto=<out>`).
#   usage: pronto-context.sh <pronto-checkout> <out-dir>
# It exports refs/remotes/origin/main of the checkout with `git archive`, never the working tree, so no .git, no
# uncommitted file, no .env*, key, .claude, .omc or .codex folder can come along. The app's folder and the small
# folders its gate reads are kept (apps/studio too: a unit suite runs its release-cron; apps/coach: its gate is warmed too, PRONTO-3816); the rest of the repository (parked/, forks/ and the other apps) is not sent.
# Sops-encrypted secrets files are left out too: the gate never decrypts them.
# After it: build with `-t localhost:5000/pronto-factory-actor:local`, run
#   kubectl -n pronto-factory-registry port-forward svc/factory-registry 5000:5000   (in the VM)
# and `docker push` that tag to the in-cluster registry; nodes pull localhost:30500/pronto-factory-actor@sha256:<digest> (factory/README.md).
set -euo pipefail

checkout=${1:?usage: pronto-context.sh <pronto-checkout> <out-dir>}
out=${2:?usage: pronto-context.sh <pronto-checkout> <out-dir>}
ref=${PRONTO_CONTEXT_REF:-refs/remotes/origin/main}

case "$out" in
  /*) ;;
  *) echo "pronto-context.sh: out-dir must be an absolute path" >&2; exit 2 ;;
esac
if [ -e "$out" ] && [ -n "$(ls -A "$out")" ]; then
  echo "pronto-context.sh: $out exists and is not empty" >&2
  exit 2
fi
mkdir -p "$out"

git -C "$checkout" rev-parse --verify --quiet "$ref^{commit}" >/dev/null \
  || { echo "pronto-context.sh: $ref not found in $checkout (git fetch origin main)" >&2; exit 2; }

git -C "$checkout" archive "$ref" -- \
  apps/brawl-chess apps/studio apps/coach tools docs services infra devflow \
  .gitattributes .gitignore .gitleaks.toml AGENTS.md CLAUDE.md README.md \
  ':(exclude,glob)**/.claude/**' ':(exclude,glob)**/.omc/**' ':(exclude,glob)**/.codex/**' \
  ':(exclude,glob)**/.env' ':(exclude,glob)**/.env.*' ':(exclude,glob)**/*.enc.yaml' \
  ':(exclude,glob)**/*.key' ':(exclude,glob)**/*.pem' ':(exclude,glob)**/*.p12' ':(exclude,glob)**/*.age' \
  | tar -x -C "$out"

# Belt and braces: fail rather than send anything that looks like a secret or a git dir.
bad=$(find "$out" \( -name .git -o -name '.git*' -a -type d -o -name '.env' -o -name '.env.*' -o -name '*.key' \
  -o -name '*.pem' -o -name '*.p12' -o -name '*.age' -o -name .claude -o -name .omc -o -name .codex \
  -o -name 'id_rsa*' -o -name 'id_ed25519*' -o -name .netrc -o -name .npmrc -o -name '*.enc.yaml' \) -print | head -20)
if [ -n "$bad" ]; then
  echo "pronto-context.sh: refusing, secret-looking paths in the context:" >&2
  echo "$bad" >&2
  exit 1
fi

git -C "$checkout" rev-parse "$ref" > "$out/.pronto-context-commit"
echo "pronto context: $(cat "$out/.pronto-context-commit") -> $out ($(du -sh "$out" | cut -f1))"
echo "next: docker build ... -t localhost:5000/pronto-factory-actor:local ., then docker push it through the registry port-forward (factory/sandbox/actor/Dockerfile)"
