# Pronto Evolution: can the workflow learn to improve itself?

**Decision:** use GEPA for skill instructions and OpenEvolve for executable tools in the proposed `factory` replay lab.
Start with OpenEvolve on a source lookup. Once the lookup is fixed, use GEPA to improve when the engineer calls it.
Approve a capped experiment separately before spending model calls. The lab has no path to publish a fix or change a live workflow.

## We can measure a delay without knowing how to remove it

[Dev-flow](../devflow/README.md) reconstructs issue, pull request and release histories.
Its [what-if model](../devflow/whatif.js) can move a queue slot while keeping observed work durations fixed.
It cannot tell us whether a different skill would have helped an engineer finish the work sooner.
That requires running the engineer again.

[Factory](../factory/README.md) already separates implementation from verification on its substrate and accounts for model usage.
The missing experiment is to give two workflows the same unsolved bug, then judge both patches independently.
Bug fixes come first because we can often demonstrate the failure on the parent revision and the repair on a known good revision.

## Three questions need three different tests

| Question | What changes | Evidence |
|---|---|---|
| Did the engineer fix the bug? | App code | The original failure disappears and the app still passes its gate. |
| Did we improve the workflow? | A skill, tool or choice of context | The new workflow fixes unfamiliar bugs at lower cost without losing fixes. |
| Did we improve the improver? | How the lab chooses and designs experiments | A later improver produces better workflows from the same starting point and budget. |

Only the third question tests recursive self-improvement (RSI). We can ship a useful workflow change even if the third answer is no.
Training model weights, changing board policy and automating releases are outside this proposal.

## Use existing search engines and keep the verdict in Factory

Choose the engine by what it edits. We won't benchmark optimizers against each other or build our own search engine.
The evidence comes from users working on similar tasks. Their results don't predict savings for Pronto.

| Engine | What it can change | Why we chose it |
|---|---|---|
| [OpenEvolve](https://github.com/algorithmicsuperintelligence/openevolve) | One function ranking candidate source files from a fixed list of generator inputs | An [Apache Arrow user](https://www.kostasp.net/posts/16-ai-experiments-apache-arrow) reported a 3.1× speedup inside Arrow. A narrower standalone win failed to transfer. Judge the tool inside a real fix. |
| [Standalone GEPA](https://github.com/gepa-ai/gepa) | The skill paragraph explaining when to consult the lookup | A [bug-fixing user](https://tim.waldin.net/blog/2026-04-19-hone-haiku-20pp) reported a mean score of 0.65 to 0.85 on nine unseen bugs over three runs. An [adapted GEPA agent](https://heyalexchoi.com/exo) lost three points on its final test despite validation gains. Keep the audit private. |

Run the pinned Python packages in lab workers only. The Deno controller sends a seed and opaque development case IDs.
The worker submits candidate text for evaluation. Factory returns a per-case verdict, cost and a sanitized failure category.
Route proposal and reflection calls through the same budget as execution. Refuse a run if the provider cannot be metered.

For OpenEvolve, supply a working ranking function inside `EVOLVE-BLOCK` markers. Factory checks the diff independently of those markers.
Never import generated code into the controller. Run it in the disposable actor and reject output that isn't a permutation of the supplied paths.
For GEPA, implement `GEPAAdapter.evaluate` with the same replay request. Build `make_reflective_dataset` from development failures and tool-use counts only.
The lookup stays identical on both sides of the skill trial. Neither optimizer sees audit scores or writes to the installed skill.

Give a failed fix zero and a verified fix one plus the unused fraction of its attempt budget.
This score guides search only. Factory applies the stricter decision rule below to the frozen finalist.

## Run one experiment from observation to decision

Suppose an agent repeatedly edits generated JavaScript before finding the CUE declaration that owns a value.
The app's gate catches the mistake, but each correction costs another turn.
Here's how we would test whether finding the source earlier helps.

1. **Observe.** A controller joins [flow events](../devflow/events.cue) to [factory attempts](../factory/ledger.ts) by repository and issue, retaining distinct attempts.
   Events locate the expensive stage. They cannot identify an editing mistake. A new observation in the sandbox counts generated-file guard failures by attempt.
   Missing observations stay unknown. An ambiguous join cannot support a cost claim.
2. **Propose.** OpenEvolve varies how the read-only lookup ranks a generated file's generator and CUE inputs.
   Its prediction is fewer failed edits. Its counterexample is a behavior bug whose source really is JavaScript.
3. **Replay.** The controller runs the original and revised rankings on the same cases, including behavior bugs.
   It alternates which arm runs first and gives each a clean workspace. Neither sees the other's work.
4. **Judge.** An independent verifier checks both patches. Fewer guard failures explain a result; they cannot compensate for a missed fix.
5. **Keep the evidence.** Record the parent workflow, exact change, predicted effect, observed outcomes and cost, including rejected variants.
   A maintainer can propose the winning change through ordinary review. The lab discards the app patches.

## Reconstruct the task without revealing the fix

A curator prepares a case before a candidate runs. The controller validates three closed CUE records, proposed under `factory/evolution/`.
The repository holds schemas and synthetic fixtures only.

| Record | Contents | Readers |
|---|---|---|
| Case | Opaque id, app, source tree, sanitized original request, pinned dependencies, expected failure and private checks | Controller and verifier. The engineer gets only the request and pre-fix files. |
| Experiment | Case split, baseline and candidate revisions, model, tool versions, allowed edits, repetitions, limits and decision rule | Controller. Each worker gets its own configuration only. |
| Result | Experiment, case, arm, repetition, patch digest, gate exits, failure class, usage, elapsed time and verdict | Controller and reviewer. The improver sees development results only. |

The curator runs the private regression case against both revisions. It must fail for the intended reason before the fix and pass afterward.
Reject a case that needs production data, fails intermittently or cannot reproduce its dependencies. Record exclusions before assigning arms.
The original patch is a calibration aid. Any implementation meeting the same contract can pass.

Split by underlying defect so sibling issues and backports stay together. Reserve an entire app to test transfer when the corpus permits it.
Without that split, report only within-app results. Keep development cases separate from the final audit.
Freeze one finalist before opening the audit. Retire those audit cases after the decision, even if the candidate loses.

## Keep evaluation outside the editable workflow

Add a replay entry point beside [substrate](../factory/substrate.ts). Reuse its isolated actors, [meter](../factory/meter.ts) and bundle checks.
The normal runner can publish after verification. Replay must omit that step entirely, even if a caller supplies publishing options.
It consumes a prepared case without claiming an issue, moving the board or contacting a live repository.

The implementer gets a history-free snapshot with no remotes, shared memory, credentials or access to the archive.
Only metered model traffic may leave its sandbox. The controller rejects changes outside the case's allowed product paths.
It applies the patch to a fresh copy of the pinned tree. The verifier owns the test selection, runner and checks.
Run untrusted app code in isolation from the process that scores it. Never return private test output to the engineer.

Run the app's required [Sayt gate](../harness/README.md), including its integration or rehearsal requirements, plus the private regression case.
If the environment cannot run a required check, mark the pair inconclusive. Never substitute a smaller gate.
A candidate timeout, invalid patch or exhausted budget counts as a failed attempt. An infrastructure outage invalidates the pair and still costs money.

## Decide on verified fixes per budget

Use the same model revision, starting files, tool permissions, context allowance and per-attempt limits in both arms.
Pin the [price table](../factory/prices.cue) for the experiment. Report list-price cost separately from cash spend, machine time and queue wait.

**Cost per verified fix** divides total attempt cost, including failures, by verified successes. With no successes the arm is ineligible.
For example, a baseline costing $40 for eight fixes beats a candidate costing $30 for five: $5 versus $6 per fix.
Report lost and gained fixes separately so easier wins cannot hide regressions.

For the pilot, require no lost baseline successes on paired trials, no protected-file violations and lower cost per fix.
Repeat the unchanged baseline against itself first. If its variation can explain the savings, report an inconclusive result.
Predeclare the sample size, repetitions and minimum worthwhile saving before opening the audit. Group repeated trials by defect when estimating uncertainty.
Missing cost data or an incomplete audit blocks a recommendation. A pass earns human review only.

Charge the full search separately: proposal calls, losing branches, calibration, verification and retries.
Divide that cost by the net saving per comparable fix to estimate how many future fixes repay the experiment.
If the expected workload cannot repay it, keep the finding and stop the rollout.

## Let the improver compete with its original version

Start with a fixed improver that can read prior development results and propose one change at a time.
Keep a branching archive so another candidate can reuse a useful lookup from an otherwise unsuccessful workflow.
Only after this works should OpenEvolve vary the function that selects which development failures GEPA sees during reflection.
Score that function by the verified fixes the resulting skill achieves on separate development cases, charging for the entire inner run.
Keep the final audit outside both loops. This is the first recursive step: the edited code changes how the next skill is learned.
Neither version controls the meter, evaluator, case split, archive history or promotion rules.

Run two comparisons:

1. **Whole run.** Give the fixed and editable improvers equal total budgets and the same initial history. Both retain their discoveries.
   Compare their final workflows on fresh cases, charging the editable arm for rewriting itself.
2. **Same start.** Freeze early and late improvers. Give each the same unfamiliar starting workflow, development evidence and budget.
   Compare the gains their proposed workflows deliver on a separate audit. Repeat with independent runs.

If only the first comparison wins, the archive may explain the gain. If only the second wins, discovery may cost more than it saves.
Keep the fixed improver unless the later one wins both. A single win gives no evidence of sustained acceleration.

## Roll out in reversible steps

| Stage | Exit condition |
|---|---|
| Calibrate | A synthetic defect fails before and passes after repair. A test-only bypass fails. Replay cannot publish or mutate the board. |
| Establish noise | Repeated baseline runs on curated bugs reconcile with the ledger and quantify variation. |
| Test the lookup | A maintainer can reproduce the paired verdict and inspect the losses, savings and payback estimate. |
| Tune the skill | With the chosen lookup frozen, the reviewer can attribute any further change to GEPA's instruction edit. |
| Test recursion | A fixed improver has produced a useful change. Both comparisons above can run under an approved cap. |

The controller refuses to start without a budget and reserves each attempt's maximum before dispatch.
Stop by disabling admission and cancelling remaining actors. Existing dev-flow work continues unchanged.
For an adopted change, restore the previous workflow revision through normal review and retain the failed experiment's record.

Keep results in a private store outside Git with restricted access and an explicit expiry. Retain counts and identifiers, never transcripts, credentials or customer data.
If the controller cannot enforce isolation, retention or spending limits, it admits no work.

## Decisions before the first paid replay

The factory maintainer must set the total spend cap and retention period. The app maintainer must approve the case set and minimum worthwhile saving.
Until then, only synthetic calibration is in scope. The first deliverable is a trustworthy comparison, even if it tells us to keep today's workflow.
