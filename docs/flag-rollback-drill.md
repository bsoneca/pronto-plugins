# Flag rollback drill

A flag flip broke a critical journey: the probe caught it and named the flip, and `pronto-flags rollback` brought it back. It was run on one machine, with no production or staging system involved. The pieces it used are the framework's, not the drill's:

- [pronto-probe](../probe/README.md) runs an app's journeys (`probes_spec.cue`) on a schedule and alerts at the N-th failure in a row. The alert lists the flag writes made just before the first failure, each with the `pronto-flags rollback` that undoes it. When the probe passes again, it says how long the journey was down.
- [pronto-flags](../flags/README.md) has three additions:
  - **Flip journal.** Every write (push, restore, rollback) is one JSON line: which flags changed (`changes`: from → to), the version and the one it replaced, who, and which commit. The line is printed and kept in `~/.local/state/pronto-flags/<app>.jsonl`, or wherever `PRONTO_FLAGS_JOURNAL` points. `history --json` gives the same facts per version.
  - **Target guard.** Every write prints its target first. `--expect <url>` or `PRONTO_FLAGS_EXPECT` refuses any other target, and `PRONTO_FLAGS_DRY_RUN` writes nothing. A "dry run" once wrote a production flag; this guard is the answer to that.
  - **Local store.** `flagsLive: {dir}` keeps a versioned store in a directory, with the same generations and preconditions as the bucket. A drill or a local stack can then flip and roll back without any cloud.
- [examples/hello-flags-drill](../examples/hello-flags-drill/README.md) is the stand-in for the app:
  - a shop with three steps: `/`, `/cart`, `/checkout`;
  - a flag, `drill_break_checkout`, that makes checkout answer 500;
  - a probe, `checkout`, that runs every 5 s and alerts at the second failure;
  - flagd, which reads the local store's `flags.json`.

No production or staging flag was written. Every write named its target with `--expect file://…/examples/hello-flags-drill/.flags-live/flags.json`.

## What the drill proves

A bad flip is found and undone with no release and no one hunting for the cause: the probe fails at the flip's own journey, its alert names the flip that came just before, and the one command in the alert undoes it. The first run was driven by hand: one terminal ran the probe, and the responder worked from the alert.

## The steps

| step | what happens | how long |
|---|---|---|
| Setup | `pronto-flags setup` writes the local store's first version with the flag off. flagd, the shop and the probe start. | seconds |
| Green | The probe's `checkout` journey passes on its 5-second runs. | a few runs |
| **Flip** | `pronto-flags push … --untested "drill: the bad flip the probe must catch"` writes a new version. The journal line names the flag, its change (`false` to `true`), the version and the one it replaced, who (the owner), and the commit. flagd logs the file write within a second. | instant |
| **First failure** | `checkout` fails with 500 at step `checkout`. The shop's log shows the flag on for that request. | within a few seconds of the flip |
| **Alert** | The probe raises it at the second failure. Its one suspect is the flip, with `undo: pronto-flags rollback …` back to the version before it. | about 10 s after the flip: two 5-second runs |
| **Diagnosis** | The responder confirms the culprit three ways before acting. (1) `pronto-flags history --json`: the live version is the untested push that turned the flag on. (2) flagd's log: the store's file changed at the flip. (3) The shop's log: the last requests before the flip read the flag false and every 500 after it read it true. Nothing else changed in the window. | about 10 s by hand |
| **Rollback** | `pronto-flags rollback … <version> --expect …` writes a new version. Its journal line says it was rolled back from the bad version to the earlier one, and `changes` goes true to false. | seconds |
| **Recovery** | `checkout` is green again. The probe says `RESOLVED … down <n>s`. | a few seconds after the rollback |

By hand, the journey was down for under a minute: detection is the probe's two 5-second runs, and the fix follows the alert within seconds. After the reviewer's fixes, `drill.sh` ran the same drill unattended twice. Each time the alert named the flip, the rollback went to the version the alert named, and the journey was down for about 10 s.

## What the drill found

- The journal's default path (`~/.local/state/…`) crashed on the first real run. The tests had always set `PRONTO_FLAGS_JOURNAL`; both paths are tested now.
- `bin/pronto-probe run` found no `cue` outside mise. It now runs under the repository's pinned deno and tools, as `bin/pronto-flags` does.
- Review fixes, each now covered by a case:
  - A journal that can't be written warns; it never fails a write that already landed.
  - A targeting-only change, such as widening a rollout, names its flag as a suspect.
  - A flip's undo goes back past its own canary to the version before the flip.
  - The webhook has a 5 s timeout, so a stalled hook can't stop the probe.

## Run it again

From a pronto-plugins clone, with flagd installed by mise (the flags plugin's tests use the same one):

```sh
examples/hello-flags-drill/drill.sh
```

It refuses to start if 8013, 8016 or 8787 is already taken. It prints its timeline, leaves every log in a temporary directory (or `$DRILL_LOGS`), and stops what it started. To drive it by hand as the responder, follow the steps in the [example's README](../examples/hello-flags-drill/README.md).

On a real app, the same three pieces apply:

- `bin/pronto-probe <app>` installs the probe, and the app's journeys go in `probes_spec.cue`.
- `bin/pronto-probe run <app>` watches them.
- Every `pronto-flags push` or `rollback` is journaled. Pass `--expect gs://<bucket>/flags.json` to make each write name the target you meant.

The probe reads the journal on the machine it runs on. A flip pushed from another machine is in `pronto-flags history`, but not in that journal.
