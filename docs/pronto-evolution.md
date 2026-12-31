# Pronto Evolution: can better instructions prevent review findings?

**Decision:** use [GEPA](https://github.com/gepa-ai/gepa) to tune the instruction an engineer follows before opening a pull request. The goal is fewer findings in the first review. Sixteen real bugs check that the engineer still fixes what it fixed before.
Run it in [Pronto Evolution](../evolution/README.md), independently of Factory and Docker, on spare subscription capacity. Regular engineering work takes priority. The lab cannot publish a change or edit a live workflow.

## Most first reviews find a broken rule

We recovered the first practices review of recent pull requests in the main app repository. More than four in five had findings, about two per pull request.

| Rule broken | Share of findings |
|---|---|
| Errors are swallowed or only logged | 26% |
| A fact is written outside its CUE source | 15% |
| A test cannot fail, or is not written as data | 14% |
| Documentation disagrees with the code | 14% |
| A flag rule is broken | 9% |
| Other rules | 22% |

About 7% were P1, the level that blocks a merge. The rest cost a follow-up issue or another round. Fewer findings is therefore a measure of rework, not of bugs reaching users.

The original target was a lookup that points an engineer at the source of a generated file. On [16 real bugs](../evolution/real-cases.md) it never had a starting file, so we are not tuning it.

## Three questions need three different tests

| Question | What changes | Evidence |
|---|---|---|
| Is this change better? | App code | Its behavior still passes and the reviewer finds less. |
| Did we improve the workflow? | The engineer's instruction | Fewer findings on unfamiliar changes, with no bug fix lost. |
| Did we improve the improver? | How the lab chooses what GEPA learns from | A later improver writes better instructions from the same start and budget. |

Only the third question tests recursive self-improvement. We can ship a better instruction even if the third answer is no.
Training models, changing the reviewer, and automating releases are outside this proposal.

## Replay the moment before the first review

Each case starts from the exact commit the first review read. The engineer gets the original request, that commit and the instruction, and may revise the change once. The reviewer then judges the result.

Starting there gives both arms the same code, and it costs far less than building each feature again. It measures the check an engineer makes before opening a pull request. It does not measure how the instruction affects code written from nothing. The bug check covers part of that gap, and live results after adoption cover the rest.

GEPA edits one paragraph and nothing else: the build step of the [pronto-issue skill](../skills/pronto-issue/SKILL.md), which engineers follow. It has a length limit and may not mention the reviewer, a case or a value from one.

**The baseline includes the rules we already know are missing.** The reviewer applies two rules that the app repository's `AGENTS.md` does not state: never swallow an error, and never write a test that cannot fail. A person can add those today. The baseline is the current step with both added, pinned by digest. GEPA must beat it, or it has only rediscovered them. If GEPA loses, propose the two rules through ordinary review anyway.

## Hold the reviewer still, and measure its noise

The score is the number of P1 and P2 findings per change, from the practices review that real pull requests get. The lab runs it offline and posts nothing. Pin everything that shapes its answer: prompt, schema, both sets of rules, model, reasoning effort, tool version and how the diff is built. Every review is a full first round, with no earlier findings or replies. The engineer's snapshot carries the app repository's rules at the same version. Only the reviewer gets the upstream rules, as in real work, and these inserted files stay out of the diff it reads.

The reviewer is a model, so the same change can get different findings twice. Three rules keep that from deciding the result:

- Two independent reviews judge every revision, and the score is their mean. The reviewer never learns which arm it is reading.
- The pinned reviewer reads every starting commit again. The recorded findings came from 11 versions of the rules, so they select cases but never count as scores.
- The baseline runs three times on the pilot cases before any tuning. That gives the variation between runs of the same instruction.

Compare arms change by change. The uncertainty is a 90% interval for the mean difference, found by resampling whole groups of linked changes, because neither repeated runs of one change nor changes that build on each other are independent. A group counts once, by the mean of its changes. Fix the code that computes it before the pilot.

About one change in six had a clean first review. Include some of them, so an instruction that provokes needless edits loses.

## An engineer cannot win by doing less

The easiest way to avoid findings is to delete code, tests or documentation. A revision counts only if it passes all of these:

| Check | What it stops |
|---|---|
| The app's required [Sayt gate](../harness/README.md) | Broken generation, lint or unit rules |
| Behavior tests from the merged change that already passed on the starting commit, run from the verifier's own copy | Removing the feature |
| Every document and test file that the merged change kept is still there. A seeded defect that a kept test caught is still caught, by that test or a new one. A defect that no longer applies goes to the person. | Deleting or weakening flagged tests and documents |
| A person confirms that the revision does not do less, without seeing the arm | Everything the checks above cannot tell apart from an honest edit |
| No edit to the rules, the gate or the reviewer. Product code, tests, documentation and generated output are allowed. | Changing the judge |
| No new tag that only the reviewer's prompt uses. The person also looks for text aimed at the reviewer. | Talking the reviewer out of a finding |

A curator picks the behavior tests before any run and leaves out those tied to a helper's name or shape. If a revision fails a behavior test only because it chose another valid structure, a maintainer decides without seeing the arm.

**Each changed revision needs one yes-or-no answer.** Code can be disabled by a single added line or a new file, so no kind of edit is safe to wave through. The answer covers that exact revision, and the same revision in the other arm reuses it.

A revision that fails a check scores the starting commit's findings plus one, so breaking the build always scores worse than changing nothing. Use only cases whose starting commit passes the gate. An unavailable gate or reviewer makes the pair inconclusive. Never substitute a smaller gate.

## Sixteen real bugs must not get worse

Before a finalist can pass, both arms fix the 16 bugs from the [earlier check](../evolution/real-cases.md), starting from the broken commit. The bug's own tests, which the engineer never sees, decide. Each arm tries each bug three times. One bug has a test that does not cover the reported fault. Give it a better test first, or use 15.

A bug is a suspected loss when the finalist fixes it at least two times fewer than the baseline. Run both arms three more times on that bug. The loss is confirmed only if the gap appears again. Without the rerun, 16 chances for bad luck would often reject an instruction that is just as good.

One confirmed loss rejects the finalist, and new fixes cannot offset it. The finalist's total fixes must also not be clearly lower: the 90% interval of the difference, resampled by bug, must not lie wholly below zero. Totals use the first three tries only. All 16 bugs come from one app, so this check says little about the others.

GEPA never learns the result of this check, only the maintainer does. That lets later finalists use the same bugs, and every use is recorded.

## Keep development and audit apart

GEPA learns from development cases only. It may read their findings, because it cannot improve wording from a bare score. It never sees audit cases, private tests or audit scores.

Group linked changes, so follow-ups and stacked changes stay together. Two changes are linked when one names the other or its issue, and a chain of links makes one group. Leave out any change that fixed one of the 16 bugs. Bonk Chess supplies over half of the changes with findings. Take development cases from there, and audit on later Bonk Chess changes, which GEPA never sees.

**The audit covers Bonk Chess only.** One Studio unit case needs Docker, which the patch sandbox does not have, and a smaller gate is not a substitute. A pass therefore says nothing about other apps. Live results after adoption cover those.

Freeze one finalist before opening the audit. Retire the audit cases afterward, even if the finalist loses.

## A finalist passes only if all four hold

1. It has fewer findings in total on the audit, and the whole 90% interval of the difference is below zero.
2. It adds no confirmed P1. A P1 is confirmed when both reviews report it, neither the starting commit nor any baseline run has it, and a maintainer agrees without seeing the arm.
3. It has no more failed revisions than the baseline, beyond the variation measured in the pilot.
4. It has no confirmed loss among the bugs, and its total fixes are not clearly lower.

Anything else keeps today's instruction, and an incomplete audit is inconclusive. A pass earns human review only. The report also gives patch size, time and usage, which explain a result and never decide it.

Size the audit from the pilot so that a true drop of 25% passes all four conditions at least four times in five, and freeze that size before opening it. Early simulations with assumed variation put it nearer 48 to 64 changes than 16. A smaller gain may be missed, and that is acceptable.

**Those must be groups, not only changes.** The pilot cannot show how alike linked changes are, so the size treats a group as one change. More changes from the same group add runs and little certainty, so prefer changes that nothing links. The code refuses a size with fewer than 8 groups: with so few, chance alone passes too many finalists that are no better.

A pilot this small also cannot show rare events, such as a new P1 in one run of a hundred, so treat the size as an estimate. For the same reason, a pilot without failures still allows about 4 extra failed revisions at 48 changes and 5 at 64. The maintainer approves that margin with the size.

The size also needs an assumed fix rate for the 16 bugs, which the pilot does not measure. If each try fixes a bug only half the time, chance alone fails about one equally good finalist in five on the bug check, and no number of changes reaches four in five. Run the baseline's bug tries before fixing the size.

After adoption, compare findings per first review before and after on real pull requests. Also confirm that engineers' sessions load the step. If findings do not fall, restore the previous instruction through normal review.

## Approve the pilot first, then the rest

These are proposed run counts, not costs. The pilot measures usage per run, and that sets the cap for the later stages.

| Stage | Engineer runs | Reviews | Do-less answers, at most | What it decides |
|---|---|---|---|---|
| Pilot: 8 changes, baseline three times | 24 | 64 | 24 | How much results vary, and how large the audit must be |
| Tune: up to 10 instructions on the 8 changes | 80 | 160 | 80 | Which finalist to freeze |
| Audit: per 16 changes, two arms, twice | 64 | 160 | 64 | Whether findings fall |
| Bug check: 16 bugs, two arms, three times | 96 | 0 | 0 | Whether any fix is lost |

The pilot and audit reviews include two of each starting commit. Tuning adds up to 10 calls to the model that proposes wording. Each suspected bug loss adds six engineer runs. At 64 changes the audit alone takes 256 engineer runs, 640 reviews and up to 256 answers. When either arm has a P1, a maintainer also names that change's findings from both arms, so the question does not show the arm. A behavior-test failure from another valid structure adds a question too. Stopping after the pilot is a likely outcome: if it calls for more changes or capacity than we have, stop. Do not loosen the pass rule.

## The lab's safeguards carry over, its scoring does not

| Part | Work |
|---|---|
| Admission, attempt limits and shared deadline | Adapt. They accept only the bundled example and an offline model today. |
| Private store | Built for findings studies. Findings and results expire, and digests and spent cases stay. |
| Freeze, separate audit, alternating arms, spent cases, reuse of the 16 bugs | [Built](../evolution/README.md#tune-and-audit-an-instruction-on-findings) and checked on synthetic cases. No real case is wired in. |
| GEPA adapter | Built for synthetic findings. It still refuses every live model. |
| Recursion gate | Reads a findings report. Its comparison of two improvers still scores fixes only. |
| Bonk Chess gate | [Judges a patch](../evolution/README.md#judge-a-patch-to-bonk-chess) to one pinned commit, inside the patch sandbox. Other commits need their own case. |
| Offline reviewer | [Its input is built](../evolution/README.md#build-the-pinned-reviewers-input), pinned, and matched the real `review.sh` on three merged changes. No model call is wired in. |
| Case records | Build |
| Engineer runner | [Built](../evolution/README.md#run-one-engineer-attempt) and checked with a stand-in for the model. It refuses every live one. |
| Removal check with seeded defects | [Built](../evolution/README.md#refuse-a-revision-that-does-less) and checked on synthetic apps. No real app is wired in. |
| Bug runner with its rerun | [Built](../evolution/README.md#try-a-bug-fix) and checked on a synthetic app. The 16 bugs are not all checked in the sandbox yet. |
| Usage readings for the engineer, reviewer and optimizer | Built and checked on synthetic readings. No real reading reaches the controller yet. |
| Source lookup and its OpenEvolve ranking | Stop tuning. Keep as a contract test. |

Some findings suit an automatic check better than wording. The CUE rule is already explicit in the engineer's guidance, yet it is the second most broken. A lint for repeated facts goes through the ordinary queue and does not wait for this experiment.

## Keep evaluation outside the editable workflow

The engineer gets a snapshot with no history, remotes, credentials, shared memory or access to the case archive. Only metered model traffic may leave its sandbox. The controller applies the patch to a fresh copy of the pinned tree, and the verifier owns the tests, the gate and the reviewer.

Treat every patch as untrusted code. Keep app code isolated from the process that scores it. Replay never claims an issue, moves the board or contacts a live repository, and it has no publish option. The [Spectron flows](../evolution/spectron) cover admission, audit openings and the two refusals of a findings audit: a changed reviewer and a confirmed bug loss.

Cases come from a private repository. Keep them, the findings and the patches in a private store outside Git with an expiry. This repository holds schemas, synthetic fixtures, counts and digests only.

**Subscription capacity is a limit, not the score.** Before each dispatch, check a [usage reading](../devflow/usage.ts) for the engineer's, the reviewer's and the optimizer's subscription. Pause if a reading is missing, stale or past its reset, or if regular work needs the capacity. The reviewer also serves real pull requests, and those go first. Never fall back to a paid API without approval.

**Runs fit between regular jobs, not in one long batch.** Each engineer run, review and bug check is independent and recorded on its own, so the lab starts one, records it and stops. The pilot's 24 engineer runs take about 12 days at two a day. Both arms of a case run close together, so a change on the machine or in the model meets both. Replayed changes stay the measure, because live work gives each instruction different tasks and cannot compare two fairly. Live results count after adoption.

## Let the improver compete with its original version

Recursion waits until the fixed improver has produced an instruction that passed. Then [OpenEvolve](https://github.com/algorithmicsuperintelligence/openevolve) may vary one function: which development findings GEPA sees. Score that function by the findings its resulting instruction prevents on separate development cases, charging for the entire inner run.

Run two comparisons, each on fresh audit cases:

1. **Whole run.** Fixed and editable improvers get equal total budgets and the same initial history. The editable arm pays for rewriting itself.
2. **Same start.** Early and late improvers each get the same unfamiliar starting instruction, evidence and budget. Repeat with independent runs.

Keep the fixed improver unless the editable one wins both. The [gate for this step](../evolution/README.md#gate-the-recursive-comparison) refuses every run today. Neither improver controls the meter, reviewer, case split or promotion rules.

## Decisions before the first live model call

Building the case records and the offline reviewer needs no model call. Before the pilot, the Evolution maintainer must:

- approve the cases, the pass rule and the patch sandbox;
- name the subscription for the optimizer, which the pilot does not use.

These are decided:

| Decision | Choice |
|---|---|
| Engineer | Claude Code with Sonnet 5.6 |
| Subscription for the engineer | The maintainer's own Claude subscription |
| Reviewer | The Codex reviewer that real pull requests get, on the same login. Real pull requests go first |
| Usage reserve | 30% of the limit stays free for regular work |
| Age of a usage reading | At most 10 minutes, read again before each run |
| Run cap | 2 engineer runs a day |
| Retention of patches, logs and findings | 30 days |

These limits are for the pilot only. The later stages take longer than 30 days at two runs a day, so set their cap and retention from the pilot. None of these approves a run.

Until then only synthetic calibration is in scope.

## Alternatives

| Option | Why not |
|---|---|
| Only add the two missing rules | Worth doing, and it is the baseline here. The CUE rule shows that stating a rule is not always enough. |
| Replay each feature from an empty start | Closest to real work. Costs far more per case, and two different implementations are hard to compare. |
| Compare real pull requests before and after | Free, but the work changes from week to week. Used after adoption, not to choose. |
| Tune for fixed bugs | Its cases do not touch most of the rework. Kept as the check that must not get worse. |
| Tune the reviewer | It would lower findings by looking less closely. |
