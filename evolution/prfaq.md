# Pronto maintainers can see whether a new instruction prevents review findings

Draft for the first Pronto Evolution release. Target date to be set after the pilot. Both quotes are illustrative.

**Try a change to what your agent is told before giving it the next issue.**

An agent opens a pull request. The reviewer finds a swallowed error and a test that can never fail. The agent fixes both, and the next pull request has the same two problems. You could add another sentence to its instructions. Would it help, or would the agent just start deleting the code that gets flagged?

Pronto Evolution goes back to past changes at the moment before their first review. It gives an agent today's instruction or the new one, then has the same reviewer read both results. It counts the findings. It also replays 16 real bugs and rejects an instruction with a confirmed lost fix. When the reviewer's own variation could explain the difference, it says so.

> "Fewer findings is only good news if the feature still works. I want to see that check first." — Maintainer, draft quote

Start with the included example. It runs locally and needs no model account. One candidate repairs a bug and another changes only the test. See why the second fails even though its own test passes.

> "The old instruction already said not to repeat a value. Now I can tell whether saying it differently changes anything." — Developer, draft quote

Keep the current instruction unless the evidence supports switching.

## Developer questions

**Can it suggest an improvement?** Yes. GEPA proposes new wording from the findings on past changes. The final comparison uses changes it never saw.

**Can it change my app or merge a patch?** No. Replay works on disposable copies. It cannot claim an issue, publish a patch or change an installed skill. A maintainer decides what goes through normal review.

**Where does it run and what does it use?** Run it on a Mac with the pinned Sayt tools. Live experiments use spare subscription capacity and yield to regular work, including real reviews. If the lab cannot confirm coverage or available capacity, it stops. It never switches to a paid API on its own.

**What leaves the machine?** Live runs send the task and relevant source context to the approved model providers. The lab keeps private checks out of the engineer's and optimizer's requests. It stores results outside Git with an expiry and excludes transcripts, credentials and customer data.

## Maintainer questions

**Why review findings?** More than four in five first reviews had at least one, and many led to another round. A finding is a sign of rework, not proof of a bug, so the bug check stays separate.

**Can an agent win by doing less?** It should not. A revision must pass the app's gate, keep the original change's behavior, and keep the tests and documents that change kept.

**What makes this recursive?** Nothing in the first experiment. Once an instruction has passed, OpenEvolve may change which findings GEPA learns from. We judge that by the instructions it produces on separate changes. The release promises a verdict, not a win.

**What must work before live runs?** The lab must reject a changed reviewer, a revision that removes behavior and a lost bug fix, all on synthetic cases. Confirm subscription coverage for the engineer, reviewer and optimizer, and approve the cases, limits and retention.

**What counts as shipped?** A maintainer can reproduce a report from pinned inputs, see findings by change, identify confirmed lost fixes and reject an inconclusive result.

**What stays out?** Model training, tuning the reviewer, automatic adoption and production changes. The [design](../docs/pronto-evolution.md) defines the evaluation rules.
