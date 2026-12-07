# factory

The software factory's tools. The first is the cost ledger: every Claude request in Claude Code's transcripts on a Mac, one row each, with what it would cost at list price and the issue it belongs to, or the named reason it has none.

It holds no data. The rows live in a SQLite file outside the repository, `~/.cache/pronto/factory/ledger.sqlite` (`XDG_CACHE_HOME` moves it, `--db <file>` names another). Delete the file to start again. The folder is made 0700 and the database, its `-wal` and `-shm` files and the PR cache 0600: they hold branch names and working folders. `bin/pronto-factory` runs Deno with write access to that cache folder only (read, env and `gh` besides), so `--db` must be inside it; run `deno run -A factory/ledger.ts` for another place.

## Commands

```
bin/pronto-factory ledger import [--since <date>]
bin/pronto-factory ledger report --from <date> --to <date> [--by day|model|agent|issue|rule] [--json] [--prs [--repo <owner/name>]... [--refresh]]
```

- **import** walks `~/.claude/projects/**/*.jsonl`, subagents' `agent-*.jsonl` included (the agent's type comes from the `.meta.json` beside it, else `agent`; a session's own file is `main`). It streams each file and skips one whose size and mtime are as at its last import, so a second import reads only what grew. Importing twice gives the same totals: a row's key is the message id, and a request written to two files is kept once (the one with more output, then the later path). `--since` leaves out files last written before the date and requests of earlier days; the `since` each file was read with is kept, so a later import with an earlier or no `since` reads the file again. When `ledger.js` or `prices.json` changes, the next import reads every file again; rows of a transcript that was deleted or shrunk since keep the rules and prices they were imported under (delete the database to start again). A transcript line over 64 MiB is skipped and counted. Two imports at once wait for each other (30 s).
- **report** prints the requests, list value, token totals, the share of list value that has an issue, and the groups (default by day); with `--by issue` every issue, otherwise the ten dearest. Days are America/Sao_Paulo, both ends included. `--json` prints the same as data. `--prs` also prints the cost per merged pull request: all list value in the window, failed, cancelled and unattributed work included, over the pull requests merged in it. A second line gives the narrower figure, the list value of the issues that have a merged pull request over the same count. It reads `gh` (a warning goes to stderr if it returns its 1000-PR limit) (the repositories named by `--repo`, else `PRONTO_FACTORY_REPOS`, else the repository of the checkout), takes the issue from a pull request's title or branch, and caches the answer for an hour in a file beside the database.

## What a row is

- One row per `message.id`. Claude Code writes a streamed message again as it grows, so the last record of an id is the request. Rows are never built from running totals.
- Tokens: input, output, cache read, and cache writes split in 5-minute and 1-hour by `usage.cache_creation` (all 5-minute when it is absent).
- `usage.iterations`: on a normal turn (`message`), the top-level usage already covers it so no extra row is added. When a `fallback_message` ran, the top-level row is priced on the fallback's model and any billed declined `message` iteration (mid-output or billed refusal category) becomes its own row on its own model. Other iteration types (`advisor_message` on its own model, `compaction` inheriting the parent message's model) become their own rows.
- List value: dollars at the price in force on the row's day, from [`prices.cue`](prices.cue) (written once in CUE, emitted to `prices.json`, held equal by the `factory` unit suite). Cache writes are 1.25x the input price for 5 minutes and 2x for 1 hour. Haiku 5.5 pays more for a prompt over 100,000 tokens, counting input, cache reads and cache writes. List value is what the same tokens cost on an API key; it is not a bill. Fast mode and US-only inference carry surcharges that are not modelled (no transcript here uses either).
- A model with no price (`<synthetic>`, local models) keeps its row and tokens with list value 0 and the rule `unpriced`.
- A request with no timestamp has no day, so no price and no report window holds it: it is kept, counted, and reported as `undated` (also under `--since`).

## Which issue

Each row names the rule that placed it; it has an issue when the rule is `branch` or `prompt`, a reason (the rule's name) otherwise.

| Rule | When |
| --- | --- |
| `unpriced` | the model has no price |
| `branch` | the row's git branch holds one `PRONTO-n` as a whole word, any case (`pronto-123/slug`, `fix/PRONTO-123-slug`) |
| `prompt` | else the transcript's first prompt names exactly one `PRONTO-n` |
| `several keys` | the branch, or else that prompt, names more than one |
| `home folder` | the working directory is the home folder itself |
| `shared checkout` | the branch is `main` or `master` |
| `no branch` | no branch, or a detached `HEAD` |
| `no key` | a branch with no key, and a prompt with none |

A bare number is no key: `pr412` is a pull request, `fix/ports-4821` may be anything. Only the keys of the first prompt are kept, never its text.

## Tests

`tests/unit/factory_ledger.cue`, suite `factory`: `deno test --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- factory`.
