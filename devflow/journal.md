# devflow journal

Newest first. The plan is in [brief.md](brief.md).

## Sprint 1, 2026-12-05 to 06: metrics, debug and optimize the flow

**Cost:** 7 changes (#769 is 1, #784 2a, #787 2b, #790 3, #796 4a, #804 4b, #806 4c) and 2 bugfixes (#798, #800). Seven, not four, because changes 2 and 4 of the plan were split so that each could be reviewed alone. No release was cut: releases are the lead's, and shipping is sprint 2's first change.

### Ledger

Walked live on 2026-12-06 against pronto, from #806's branch before #801 and #811 were merged into it: FLOW-1 to 7 by 14:30 BRT, FLOW-8 to 15 from 15:47 to 16:11 BRT (at `7142d26`), over 7 days.

| Line | Result | Evidence |
|---|---|---|
| FLOW-1 | pass | 5 merging by themselves and 6 needing someone; `gh pr list` gave 11 open. |
| FLOW-2 | pass | Every row had a state of the machine (draft, conflict, codex-fix) and an actor. |
| FLOW-3 | pass | Ages are time in the state, in BRT. One conflict row gave no duration. |
| FLOW-4 | pass | `why` and `prstate` ended with the same `next:` list for pronto#2260. |
| FLOW-5 | not walkable | No open pull request was held for the gate's files. |
| FLOW-6 | pass, after a fix | `why <KEY>` threw on #806's branch, which had introduced the fault; fixed there before the merge. |
| FLOW-7 | pass | "none idle". |
| FLOW-8 | pass | The role shares add up to 100.0%, the same on the page as in the JSON. |
| FLOW-9 | pass | Release runs, one app at a time: one with no runs, 0 against 0, says "too few to compare"; studio, 9 against 7, gives a delta. Both were checked with the snapshot's functions on live runs, not through the verb. In the full read the pull request and issue comparisons said "partial data: not compared". |
| FLOW-10 | fails in part | A missing source is named, the rest is shown and the exit is 1. But "59 of 146 released" did not say that 49 issues' pull requests were unread, and with no board the verdict said "nothing reached Merged, Live or Done", marked partial, though nothing had been read (PRONTO-3132). |
| FLOW-11 | pass | Markup and control characters put into a live snapshot reached neither the page nor the terminal. |
| FLOW-12 | pass | One verdict on both, "as of 16:01 BRT". |
| FLOW-13 | pass | Rows, and wait, work and unknown, add up to 100.0%; both surfaces rank alike. |
| FLOW-14 | fails | All four what-ifs replay today's policy exactly, but their figures are not the snapshot's: Ready to merge 15.4h (60 issues) against 4.4h (146), PR to merge 1.4h (73) against 46m (188) (PRONTO-3132, PRONTO-3133). |
| FLOW-15 | fails in part | Values out of range, and `--whatif` with `--from`, exit 2. `--from` rendered the what-ifs with no read when given a repository and an absolute path, and failed without a repository or with a relative path (PRONTO-3129). No what-if failed to replay today, so that clause rests on its unit cases. |

### What the sprint review found

Opus's architect and product seats read across the changes. Their findings are the plan of sprint 2, with what reviews left over in PRONTO-3061, 3069, 3109 and 3142. PRONTO-3034 waits for a cue fix, and PRONTO-3133 settles PRONTO-3044.

### Harvest

- **Agreeing with yourself proves little.** `exact: true` compared a replay with events chosen the same way, so it held while the figures disagreed with the snapshot's, and even with nothing to compare. A check needs a second source, or cases worked out by hand.
- **Unread is not empty.** One `null` stood for both, and the verdict stated as fact what nobody had read.
- **Cache what is costly, recompute what is cheap.** One key guarded GitHub's data and what the rules made of it, so a reworded rule threw both away.
- **A budget per process is no budget.** GitHub's and Plane's limits belong to the account. Two `flow` reads at once were followed by Plane's shared breaker opening.
- **Run a verb the way its users do.** `why <KEY>` and `flow --from` passed their cases and failed on their first real call (`why <KEY>` on #806's branch, before it merged): one read a `const` before its line had run, the other never got past the wrapper.
- **cue 0.18:** testing a missing field on an inline disjunction never finishes; bind the unification to a field first (#800).
