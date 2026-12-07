# factory

The software factory's tools: cost ledger (phase 0), Colima/gVisor VM & spike runner (phase 1), and single-command sandboxed runner `run`/`fix` (phase 2).

It holds no data or personal caps. Ledger rows and job attempts live in a SQLite file outside the repository, `~/.cache/pronto/factory/ledger.sqlite` (`XDG_CACHE_HOME` moves it, `--db <file>` names another; folder 0700, files 0600). Public caps in [`config.cue`](config.cue) are placeholders only; real caps live in `~/.config/pronto/factory.cue`, unified at run time (`run` exits 3 when that file is absent).

## Commands

```
bin/pronto-factory ledger import [--since <date>]
bin/pronto-factory ledger report --from <date> --to <date> [--by day|model|agent|issue|rule] [--json] [--prs [--repo <owner/name>]... [--refresh]]
bin/pronto-factory vm up|down|status|config [--require-gvisor] [--force]
bin/pronto-factory spike [--runtime runsc|runc|both] [--check <name>] [--runs <n>] [--report <results.json>]
bin/pronto-factory run <KEY> [--on <docker-context>] [--cap <usd>] [--dry-admit]
bin/pronto-factory fix <KEY> [--feedback <text>] [--on <docker-context>] [--cap <usd>]
```

- **ledger import** walks `~/.claude/projects/**/*.jsonl`, subagents' `agent-*.jsonl` included. One row per `message.id` (the last streamed record). Re-importing is idempotent.
- **ledger report** prints requests, list value, token totals, share with an issue, and groups. `--by issue` joins the `attempts` table and compares Claude's reported `total_cost_usd` against the ledger's sum per session (5% threshold). `--prs` computes cost per merged pull request.
- **vm** manages the `factory` Colima profile (`vz`, `aarch64`, 4 CPU, 12 GiB, 60 GiB, Docker) from `config.cue`, replacing the default `$HOME` mount with an explicit read-only empty directory and registering gVisor (`runsc` with `--platform=systrap`) under `docker.runtimes`.
- **spike** runs the gVisor vs `runc` checks defined in [`spike/checks.cue`](spike/checks.cue), claims `machine/slot.ts --weight 2`, writes `results.json`, and prints the verdict table.
- **run / fix** executes a Ready issue inside an isolated container (`--cap-drop ALL`, `--security-opt no-new-privileges`, `--dns 0.0.0.0`, internal Docker network whose only peer is the port-443 CONNECT `gateway` sharing `config.cue`'s `egress` list). Repos enter and leave as `git bundle`s with hooks off; `.github/` changes and `gitleaks` findings are refused before push; Opus review runs in a second fresh container; regular `*.jsonl` transcripts are copied out and attempts are recorded in `ledger.sqlite` even on failure.

## Files

- [`prices.cue`](prices.cue) / [`prices.json`](prices.json) — dated list prices (CUE source of truth, verified by unit case).
- [`config.cue`](config.cue) / [`config.json`](config.json) — placeholder caps, VM & job sizes, admit/evict thresholds, egress allow-list, slot weight.
- [`ledger.js`](ledger.js) / [`ledger.ts`](ledger.ts) — pure ledger rules / CLI & SQLite (`requests` + `attempts`).
- [`vm.js`](vm.js) / [`vm.ts`](vm.ts) — pure Colima config & isolation checks / VM lifecycle.
- [`spike/`](spike/) — `checks.cue`, `checks.json`, `spike.js`, `spike.ts`.
- [`run.js`](run.js) / [`run.ts`](run.ts) — pure admission, cap, eviction, Claude JSON & publish checks / 7-step `run` & `fix`.
- [`sandbox/`](sandbox/) — multi-arch `Dockerfile`, `cloudbuild.yaml`, and Deno HTTP CONNECT `gateway/`.

## Tests

`tests/unit/factory_*.cue`, suite `factory`: `deno test --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- factory`.
