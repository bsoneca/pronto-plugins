# devflow brief

## What devflow is today

devflow is the team's working flow, written as CUE state machines and run by one CLI, `bin/pronto-devflow`:
- `workflow.cue` covers issues, the Ready queue and lanes.
- `workflow_pr.cue` covers pull requests: their states, next steps, who acts next and what must be settled before merge.
- `workflow_release.cue` covers release-cron runs.
- `workflow_notify.cue` and `workflow_alerts.cue` cover owner asks, alerts and prod-watch fingerprints.

Every rule quotes its source: a file, or the owner's dated words.

**What it answers** (sprint 1, 2026-12-05 and 06; the results are in [journal.md](journal.md)):
- `now`: what blocks merges, and whose move it is.
- `why <owner/repo#n | KEY>`: why a pull request is held or an issue stuck, with its history.
- `events`: every move between states, for pull requests, issues and release runs.
- `flow`: how long each state takes, the lead time in stages, the bottlenecks, and this window against the last, on the terminal, as JSON or as a page.
- `flow --whatif`: what one change of policy would have done.
- `mcp-flow`: `now`, `why`, `stats` and `whatif` as a read-only MCP server.

**What is not true yet:**
- `mcp-flow` is in no repository's `.mcp.json`.
- A source read in part can give figures that disagree (PRONTO-3214): when one repository's pull request list fails and the other's is read, the release stages say unread while the bottlenecks and the what-ifs still count what was read; and when one app's `runs.jsonl` cannot be read and another's can, the first app's issues count as having no release run to wait for.

**Surface rule:** the terminal verb comes first, and the page and MCP reuse its data, so nothing is built twice. Every screen should open with a verdict (MCP's `why` and `whatif` do not yet), and times shown to people are in BRT.

**Data rule:** the event log is derived and disposable, never a new source of truth, with CUE as its schema. It stores fact values and ids only, never comment bodies or titles. History that can't be recovered is shown as unknown, never guessed.

## Sprint 2: figures to trust, in every session

The owner approved this order on 2026-12-06. One change is one pull request.

1. **Ship it (PRONTO-3130).** Shipped in plugin 0.12.0 and installed on the owner's Mac; after the cue wrapper's reinstall (00:26 BRT on 2026-12-07, PRONTO-3220) `now` and `why` work from the installed plugin. Done when a session in pronto gets both answers without a checkout of pronto-plugins.
2. **A cache that lasts (PRONTO-3131).** Pull request timelines are kept apart from the rules and replayed on each run. Done: a change of rules reads nothing again from GitHub.
3. **The same pull requests everywhere (PRONTO-3132).** Done: the what-ifs and the snapshot count the pull requests finished in the window, an unread source is said to be unread, and a headline on partial data says so. Walked live on 2026-12-06 over 7 days: PR to merge was 60m over 260 pull requests in both (FLOW-14 for pull requests), and the headline said that 21 issues' pull requests were not read; in an earlier run GitHub answered 502 for pronto's list, and the headline, the page and the what-ifs said the pull requests were not read (FLOW-10). An unread board and unread releases rest on their unit cases.
4. **One lead time (PRONTO-3133).** Done: the snapshot, the bottlenecks and the what-ifs use one set of issues (those that reached Merged, Live or Done in the window) and one rule: an issue still waiting for a release counts at its wait so far, marked `≥`, and a zero wait is a sample. A stage is a sample only for an issue that entered it. The raw `lead` fields, the gap and run stages, `bottlenecks.open` and `bottlenecks.byMachine.release` that rest on an unread source are null, not 0. The lead figures of snapshots saved before it are not comparable with new ones. Walked live on 2026-12-06 over 7 days, 5 issues' pull requests not read: every delta was 0 or null for no sample, and the what-ifs' lead figures were the snapshot's: Ready 1.5d (78 issues), Ready to merge 3.1h (150), PR stage 1.1h (143), gap ≥ 1.3d and Ready to release ≥ 3.1d (75, of which 21 waiting), 54 released (FLOW-14). Work and run are in no what-if's output, so their equality rests on the unit cases.
5. **One `why` for issues (PRONTO-3262).** Built: the terminal's and the MCP server's `why <KEY>` are one body ([`why.ts`](why.ts)), and `status`' stuck lines use its rule ([`now.ts`](now.ts) `stuckCause`): the first open pull request of the flow's repositories decides; one of them gh could not read, met before it, leaves the cause `unknown (PR x#n not read)`; with none open, a linked pull request of another repository leaves it `unknown (... is outside the flow's repositories: not read)` and is never asked of gh. `status` says an unknown cause (`stuck: unknown for KEY (...)`) and counts it as a failure. Before, the three disagreed on a pull request outside the flow's repositories and on one gh could not read. Run live on 2026-12-07 for PRONTO-990 and PRONTO-3231: the terminal and the MCP server gave the same cause, and one `status` run printed the same causes; `status` listed no unknown cause, so the unread and outside cases rest on the unit cases (`tests/unit/devflow_why.cue`).

Two bugs were fixed between changes: `flow --from` failed without a repository or with a relative path (PRONTO-3129, FLOW-15; fixed in #812), and a run counted other sessions' GraphQL points as its own (PRONTO-3156).

**Then, coarse:**
- One read budget for every process on the machine (PRONTO-3135). `mcp-flow` goes into pronto's `.mcp.json` only after this: each server may spend about 3000 GraphQL points an hour on `stats` and `whatif`, `now` and `why` are not counted, and the account has 5000.
- One vocabulary on the terminal, the page and MCP (PRONTO-3134).

## Acceptance (walked against live data)

- **FLOW-1:** `now` prints one verdict line first. Its counts match `gh pr list` for both repos at the same moment.
- **FLOW-2:** every row for a pull request that needs someone names a PR-machine state and an actor. No row shows a state the machine does not define.
- **FLOW-3:** a row's age is time in its current state, not the pull request's age. Clock times are in BRT.
- **FLOW-4:** `why <repo>#<n>` ends with exactly the `next:` list that `prstate` prints for the same head.
- **FLOW-5:** for a pull request automerge holds for the gate's files, the actor is the owner while no owner yes is recorded for its head (`ask-owner`). It is the agent once the yes is recorded, or for the owner's own `.github/`-only pull request (`admin-merge`, `admin-merge-yes`, `review-first`).
- **FLOW-6:** for a `stuck` issue, `why` says which cause applies: no PR, no recent commit, or a red or unarmed PR.
- **FLOW-7:** idle sessions appear in the verdict, each with the next Ready key. Otherwise it says "none idle".
- **FLOW-8:** in the time view, the role shares add up to 100% and agree with `flow --json` for the same window.
- **FLOW-9:** below the sample floor, the comparison prints "too few to compare", never a delta.
- **FLOW-10:** when a source is missing (no token, no `gh`, board unreachable), the screen names it, still shows the rest, and exits 1. It never gives a verdict from partial data without saying so: a source that was not read is said to be unread, never shown as empty or as 0.
- **FLOW-11:** all untrusted text goes through the existing escaping, on the terminal and on the page.
- **FLOW-12:** fed one `--json` snapshot, the page shows the same verdict as the verb, with "as of HH:MM BRT".
- **FLOW-13:** in `flow --json`, each stage's bottleneck rows add up to that stage's time in the lead, and the rows' shares add up to exactly 100%, as do wait, work and unknown. The terminal and the page list the same ranking, and the verdict's "biggest wait" is its first wait row. Whether a state is work or wait is read from `workflow.cue` and `workflow_pr.cue`, never decided in JS.
- **FLOW-14:** with today's policy, every what-if says `replays today: yes` (`exact: true` in the JSON), or `not checked (no samples)` (`empty: true`) when no figure has an observed sample to compare. Pull requests: a what-if's PR to merge has the p50 and n of the snapshot's `machines.pr.toMerge` for the same read, with the board read or not. Issues: the what-if's observed Ready stage, work, PR stage, gap, run, Ready to merge and Ready to release (as the probe holds them) have the p50 and n of the snapshot's `lead` for the same read (an empty figure is a null delta), and its observed released count the snapshot's; its release-run figures (release run, waiting gap, restore) are compared only with today's replay. `flow --days 7 --whatif gap=120,slots=engineer:<today>,rounds=none,fixFirst=on --json` has `exact: true` for each and every delta 0 (or null below the sample floor).
- **FLOW-15:** a what-if that does not replay today's policy shows no values, names the figures that differ, and exits 1; `--whatif` with `--from`, or a value out of range, exits 2, and `--from` renders a saved snapshot's what-ifs with no read.

## Left out on purpose

- No per-person league tables: this is flow data, not a performance review.
- No fourth surface until the verb is trusted.
- No published page with titles or comment text.
