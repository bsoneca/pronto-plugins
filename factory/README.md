# factory

The software factory's tools: cost ledger (phase 0), Colima/gVisor VM & spike runner (phase 1), single-command sandboxed runner `run`/`fix` (phase 2), and multi-node Agent Substrate (`ate.dev`) orchestrator (`substrate`).

It holds no data or personal caps. Ledger rows and job attempts live in a SQLite file outside the repository, `~/.cache/pronto/factory/ledger.sqlite` (`XDG_CACHE_HOME` moves it, `--db <file>` names another; folder 0700, files 0600). Caps in [`config.cue`](config.cue) are $10 per attempt, $20 per issue and $50 per week at list price, counting only the factory's own attempt sessions (not interactive transcripts); an override lives in `~/.config/pronto/factory.cue`, unified at run time (`run` exits 3 when that file is absent).

## Commands

```
bin/pronto-factory ledger import [--since <date>]
bin/pronto-factory ledger report --from <date> --to <date> [--by day|model|agent|issue|rule] [--json] [--prs [--repo <owner/name>]... [--refresh]]
bin/pronto-factory vm up|down|status|config [--require-gvisor] [--force]
bin/pronto-factory spike [--runtime runsc|runc|both] [--check <name>] [--runs <n>] [--report <results.json>]
bin/pronto-factory run <KEY> [--on <docker-context>] [--cap <usd>] [--dry-admit]
bin/pronto-factory fix <KEY> [--feedback <text>] [--on <docker-context>] [--cap <usd>]
bin/pronto-factory substrate status
bin/pronto-factory substrate up
bin/pronto-factory substrate provision-secret
bin/pronto-factory substrate verify-isolation
bin/pronto-factory substrate run <KEY> [--repo <path>] [--cap <usd>] [--ledger-db <path>] [--projects-dir <path>] [--title <title>] [--description <desc>] [--dry-admit] [--timeout-min <n>] [--verify-timeout-min <n>] [--no-publish]
```

- **ledger import** walks `~/.claude/projects/**/*.jsonl`, subagents' `agent-*.jsonl` included. One row per `message.id` (the last streamed record). Re-importing is idempotent.
- **ledger report** prints requests, list value, token totals, share with an issue, and groups. `--by issue` joins the `attempts` table and compares Claude's reported `total_cost_usd` against the ledger's sum per session (5% threshold). `--prs` computes cost per merged pull request.
- **vm** manages the `factory` Colima profile (`vz`, `aarch64`, 4 CPU, 12 GiB, 60 GiB, Docker) from `config.cue`, replacing the default `$HOME` mount with an explicit read-only empty directory and registering gVisor (`runsc` with `--platform=systrap`) under `docker.runtimes`.
- **spike** runs the gVisor vs `runc` checks defined in [`spike/checks.cue`](spike/checks.cue), claims `machine/slot.ts --weight 2`, writes `results.json`, and prints the verdict table.
- **run / fix** executes a Ready issue inside an isolated container (`--cap-drop ALL`, `--security-opt no-new-privileges`, `--dns 0.0.0.0`, internal Docker network whose only peer is the port-443 CONNECT `gateway` sharing `config.cue`'s `egress` list). Repos enter and leave as `git bundle`s with hooks off; `.github/` changes, scanner config (`.gitleaks*`), the factory's own gate (`tools/factory/*.cue`, `cue.mod/`, `config.json`, `target.ts|js`, `saytw`, `.say.*`, mise config, `.tool-versions`, the repo-root mise config, and each app's launcher and toolchain: `apps/<app>/saytw`, `saytw.ps1`, `.say.*`, mise config and locks, `.tool-versions`, `cue.mod/`) and `gitleaks` findings are refused before push; Opus review runs in a second fresh container; regular `*.jsonl` transcripts are copied out and attempts are recorded in `ledger.sqlite` even on failure.
- **substrate** orchestrates two-node gVisor actor execution on Agent Substrate (`ate.dev`) inside Colima (`factory-spike` profile, 3-node `kind` cluster):
  - Actor 1 (`factory-actor-a`, pinned to `kind-worker` via `pronto.dev/node-slot=worker-a`) runs `claude -p` with `CLAUDE_CODE_OAUTH_TOKEN=placeholder-do-not-use`; `atenet-egress` injects the real Keychain-sourced Secret via `k8s-credential-provider` (`ate-secret://k8s.io/default/pronto-factory/claude-oauth/oauth-token`) only for `api.anthropic.com:443`.
  - Exported bundles are sanitized on the controller (`-c core.hooksPath=/dev/null`, `.github/`, `.gitleaks*` & `tools/factory/` gate-file refusal, literal token scan, `gitleaks`) before forwarding to Actor 2.
  - Actor 2 (`factory-actor-b`, pinned to `kind-worker2` via `pronto.dev/node-slot=worker-b`) runs Pronto mechanical gates and fail-closed isolation probes with **no** OAuth `replaceHeaders` injection.
  - Deadlines: `--timeout-min` (default 45) covers Claude in Actor 1 only and stops counting when Claude returns; transcript extraction, import, bundle export, gitleaks and Actor 1's teardown get their own 15 min. Each phase has its own abort, so a fired deadline never dooms the next; eviction and signals abort whichever is live. The verify deadline starts when Actor 2 is created and is the larger of `--verify-timeout-min` (when given) and the sum of the steps' timeouts plus 10 min. Each Actor 2 step has its target's `timeoutSec` (default 600) and `env` from the trusted base `tools/factory/config.json`, and its duration is recorded; a last step checks that Actor 2's `git rev-parse HEAD` is the verified head.
  - Publish (controller, outside the sandbox, after verify passes; `--no-publish` skips it): pushes the verified branch `<key>/…` from the controller's verify clone to the `--repo` origin with `--force-with-lease=<expected>` only (never `--force`, a `+` refspec or `main`), refusing a branch origin has at a head the factory never pushed (`pushed_head` in the ledger). Opens a DRAFT PR (`--draft --base main --label no-automerge`; never `--auto`, never a merge) whose body lists each gate step Actor 2 reported, with exit and duration, and the head. Held: draft + `no-automerge`; a reviewer marks it ready only after reading the diff, because pronto's gate.yml runs a ready PR's `./saytw generate/lint/test` on the self-hosted runners (the owner's account: gh, gcloud, the age key), which would move Actor 1's code out of gVisor; drafts skip gate, the Codex review and automerge. An existing own PR is re-held before the push (`gh pr merge --disable-auto`, `--add-label no-automerge`, `gh pr ready --undo`), then its body is edited; after create or edit the PR is read back (`isDraft`, `labels`, `autoMergeRequest`) and anything but a labelled draft with no auto-merge request fails the run with exit 8. git and gh get only the allow-listed environment, with inherited credential helpers cleared. `--from-head` implies `--no-publish`: nothing is pushed and no PR opened. Credentials: Keychain `pronto-factory-gh-<owner>-<repo>` when it exists, else `gh auth git-credential`. A publish failure exits 8 with `publish: …`; the JSON gains `pr`, `pushedHead`, `published` and `steps`. Pure logic: [`publish.js`](publish.js); effects: [`publish.ts`](publish.ts).
  - Actor image build (from repo root, BuildKit; the context filter is `factory/sandbox/actor/Dockerfile.dockerignore`): `factory/sandbox/actor/pronto-context.sh <pronto-checkout> <ctx-dir>` exports a trimmed `git archive` of the checkout's `origin/main` (never the working tree: no `.git`, `.env*`, keys, `.claude`), then `docker build -f factory/sandbox/actor/Dockerfile --build-context pronto=<ctx-dir> -t localhost:5001/pronto-factory-actor:local .`. The build runs the real `apps/brawl-chess` gate (`./saytw generate`, `lint`, `UNIT_ALL=1 ./saytw test`) once with network on a throwaway copy of that context to warm the caches (mise installs of the ten gate tools from the app's `mise.lock`, the sayt cache, `DENO_DIR`, the cue cache), then again under `RUN --network=none` and fails if anything needs the network. The sayt binary and sayt's mise v2026.12.0 are checksum-pinned in the Dockerfile; the image has one mise. The final `ENV` turns mise auto-install off, sets `MISE_OFFLINE=1` and `MISE_TRUSTED_CONFIG_PATHS=/work/repo`. `MISE_DISABLE_TOOLS` drops the app's tools that cannot install here and that generate, lint and test never run (its aqua-backend tools and pronto-csharp); `vector`, the one aqua tool lint runs, is installed from the lock's checksums. Built in the `factory-spike` VM (`colima ssh -p factory-spike -- docker build …`), the contexts are copied in with `COPYFILE_DISABLE=1 tar --no-xattrs`: macOS tar otherwise adds AppleDouble `._*.sql` files that the app's SQL lint reads as invalid UTF-8. Rebuild when the app's `mise.lock`, its sayt version or its cue dependencies move. Still unpinned: apt packages, the app scripts' npm/jsr dependencies, the `deno cache` and `cue mod get` fetches, and sayt's tool stubs other than nu and task.

## Files

- [`prices.cue`](prices.cue) / [`prices.json`](prices.json) — dated list prices (CUE source of truth, verified by unit case).
- [`config.cue`](config.cue) / [`config.json`](config.json) — spend caps, VM & job sizes, admit/evict thresholds, egress allow-list, slot weight.
- [`substrate.cue`](substrate.cue) / [`substrate.json`](substrate.json) — multi-node `kind` cluster, `WorkerPool`, `ActorTemplate`, least-privilege `EgressPolicy`, and isolation thresholds.
- [`substrate.js`](substrate.js) / [`substrate.ts`](substrate.ts) — pure manifest/placement/isolation logic & effectful multi-node CLI (`status`, `up`, `provision-secret`, `verify-isolation`, `run`).
- [`publish.js`](publish.js) / [`publish.ts`](publish.ts) — publish plan, push/PR arguments and PR body / their effects.
- [`ledger.js`](ledger.js) / [`ledger.ts`](ledger.ts) — pure ledger rules / CLI & SQLite (`requests` + `attempts`).
- [`vm.js`](vm.js) / [`vm.ts`](vm.ts) — pure Colima config & isolation checks / VM lifecycle.
- [`spike/`](spike/) — `checks.cue`, `checks.json`, `spike.js`, `spike.ts`.
- [`run.js`](run.js) / [`run.ts`](run.ts) — pure admission, cap, eviction, Claude JSON & publish checks / 7-step `run` & `fix`.
- [`sandbox/`](sandbox/) — multi-arch `Dockerfile`, `cloudbuild.yaml`, Deno HTTP CONNECT `gateway/`, and `actor/` (`runner.ts` + `Dockerfile` with pre-warmed `DENO_DIR`).
- [`workload/`](workload/) — Pronto-expressed factory workload app (`brief.md`, `acceptance.md`, `DESIGN.md`, `ir.html`, `program.cue`, `messages/en.json`, `.say.yaml`).

## Tests

`tests/unit/factory_*.cue`, suite `factory`: `deno test --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- factory`.
