# Pronto maintainers can see which bugs a workflow change fixes and which it breaks

Draft for the first Pronto Evolution release. Target: January 2027, subject to review. Both quotes are illustrative.

**Try a change to the way your agent works before giving it the next issue.**

An agent edits a generated file. The next build overwrites its fix. You give the agent a way to find the source and it solves the bug. Should every engineer use that lookup now? One successful fix tells you little about the next bug, especially when the right edit really is in JavaScript.

Pronto Evolution replays the same bugs with today’s workflow and a proposed change. It lists every fix gained and lost. If both workflows fix the same bugs, it shows which one finishes sooner. When the evidence is too noisy, it says so.

> “If the new workflow fixes two more bugs but loses one we already knew how to fix, I want to see that one first.” — Maintainer, draft quote

Start with the included example. Run it locally and open the comparison. One candidate repairs the bug. Another changes only the test. See why the second patch fails even though its own test passes. No model account is needed for the example.

> “I could see exactly when the lookup helped and when it sent the engineer to the wrong file.” — Developer, draft quote

Try the example before proposing your next workflow change. Keep the current workflow unless the evidence supports switching.

## Developer questions

**Can it suggest an improvement?** Yes. Start with how the lookup ranks likely source files. Then keep that ranking fixed and try a change to when the engineer uses it. The report separates the effects.

**Can it change my app or merge a patch?** No. Replay works on disposable copies. It cannot claim an issue, publish a patch or change an installed skill. A maintainer decides what goes through normal review.

**Where does it run and what does it use?** Run it on a Mac with the pinned Sayt tools. Live experiments use spare subscription capacity and yield to regular work. If the lab cannot confirm coverage or available capacity, it stops. It never switches to a paid API on its own.

**What leaves the machine?** Live runs send the task and relevant source context to the approved model provider. The lab keeps private checks out of model requests. It stores results outside Git with an expiry and excludes transcripts, credentials and customer data.

## Maintainer questions

**Why start with bugs?** We can show that a private check fails before the repair and passes afterward. We can also accept a different correct patch. A historical diff alone cannot tell us that.

**What makes this recursive?** OpenEvolve first revises a tool and GEPA revises a skill. The recursive experiment lets OpenEvolve change which failures GEPA learns from. We judge the resulting skill on separate bugs. The release promises a verdict, not a win.

**What must work before live runs?** Synthetic calibration must distinguish a genuine repair, a test-only bypass and an unavailable verifier. The last result must be inconclusive. Confirm subscription coverage for both optimizers, reserve capacity for normal work and agree on private cases and retention before enabling model calls.

**What counts as shipped?** A maintainer can reproduce a report from pinned inputs, identify lost fixes, and reject an inconclusive result. The recursive comparison accounts for the full search under the same limits as the fixed process. Neither process can change the checks or approve itself.

**What stays out?** Model training, automatic adoption, production changes and a competition between optimizers. The [design](../docs/pronto-evolution.md) defines the evaluation rules.
