# Developers can see which integration scenarios their change affects

Draft for the next harness release, December 2026

Run the usual local integration command. When a shared browser file changes, every scenario that loaded it runs again. When the file stays the same, unrelated scenarios can keep their last passing result. The output says what ran and why.

A developer used to have to decide whether a change reached a browser through generated files. The runner now checks the files the local app actually serves. If it cannot verify a dependency, it runs the affected scenarios.

## Developer questions

**How do I start?** Run `INTEGRATE_LOCAL_DRIVERS=all ./saytw integrate@local` in an app with the updated harness. The first run establishes local results. Add `SCENARIOS_ALL=1` to run every scenario.

**What gets shared?** The local gate uses the existing local scenario records. No new service, account or upload is required.

**Does this change release checks?** No. A graph prediction cannot replace a required release check.

## Maintainer questions

**What problem are we fixing?** A passing result could survive a change in served bytes even when the source tree matched. A missing or changed response must send its consumers back to the queue.

**What does it cost?** One verification per distinct recorded asset path among candidates for reuse. Existing rules for changes to SQL, migrations, fixtures and the runner still apply.

**What counts as shipped?** The shared harness must reach the apps through their normal pin update. Exercise changed, unchanged, missing and shared assets through the local queue, including a real browser run. Keep forced checks intact. No performance claims or benchmark are part of this launch.
