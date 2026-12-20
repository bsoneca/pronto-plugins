# Select tests by the inputs they consume

**Local integration uses the graph.** The [scenario gate](../harness/README.md) checks recorded assets, backend inputs and SQL dependencies before it reuses a passing result. The broader proposal below covers prediction and verification for additional gates. It does not change release policy.

## A shared file makes unrelated tests look related

The [repository graph](../graph/README.md) already finds affected apps. Inside an app, the [harness](../harness/README.md) picks unit chunks, fingerprints suites and records what scenarios exercised. A change to a shared file can reach every chunk. Adding a list of exceptions to each app makes the next shared file somebody's maintenance job.

Use one rule across apps: **reuse a passing result only when every input the test could observe is accounted for and still has the same value.** The graph tells us which inputs to check. A missing edge can hide a failure, so the absence of a path alone never justifies a skip.

## A price change should reach the shop, not the board

Suppose one CUE package emits an upgrade price and a board size. Three suites consume it in different ways. Change only the price.

| Consumer | What reaches it | Prediction and reason |
| --- | --- | --- |
| Purchase suite | Evaluated price through a tracked accessor | Run: the price changed. |
| Movement suite | Evaluated board size through a tracked accessor | Skip if all other inputs match: the size stayed the same. |
| Source validation suite | Original CUE bytes | Run: it reads the file directly. |
| Scenario loading a single generated bundle | Served bundle bytes | Run if the bundle changed. A page load tells us nothing about which fields it used. |

A comment edit still reaches source validation. A new constraint that makes evaluation fail still fails generation. Neither outcome can disappear behind an unchanged exported value.

The narrow edges in this example require an interface that actually restricts what the consumer can observe. Start with whole exports. Split them only where the framework can account for every read. An ordinary import of a generated JavaScript object keeps the module edge. A trace of one property access cannot erase it.

## Keep one graph per verified snapshot

Use the direction already familiar to the repository graph: a consumer points to its inputs. Index the same edges in reverse to walk from a changed input to its consumers. Keep the repository graph as the outer boundary. Build the finer graph in the shared harness, so individual apps need no new test maps.

Each node has a stable identity within a project, a kind and a content digest. A suite or scenario also has a result, an execution mode and a record of how completely the harness captured its inputs. Each edge names its evidence, such as an import, a read or an evaluated output. That lets CI explain a decision with one path.

| Source of evidence | Reuse | When precision runs out |
| --- | --- | --- |
| [Unit selector](../harness/files/tests/unit/select.js) | Exported cases, reachable modules, files, directory listings, missing paths, environment and tool fingerprints | Keep static imports even if the last run did not exercise them. An opaque child process needs a complete input boundary or its suite runs. |
| [Scenario selector](../harness/files/tests/scenarios/select.ts) | Exported steps, runner mode, served assets, requests and SQL dependencies | Follow dependencies through functions and triggers. An unresolved route, dynamic SQL or unknown database state widens the affected scope. |
| Generator | Complete source package, imports, evaluator, options and emitted values | If key enumeration, order, missing values or raw bytes are observable, include them. Otherwise retain the whole artifact when in doubt. |
| [Chunk planner](../harness/files/tests/unit/pick.ts) | Existing declarations and conservative defaults | Preserve broader edges until a collector can establish an equivalent boundary. Keep scheduling separate from dependency discovery. |

Hash typed, length-delimited values with SHA-256. Include the collector version and distinguish absence from null. A directory lookup depends on membership, including files added later. A conditional read depends on the condition itself. If a flag switches branches, rerun the consumer and record the new reads. Uncontrolled time, randomness or external state makes a result ineligible for reuse.

## Walk backwards, stopping only at verified outputs

Start from the exact trusted passing snapshot for each test, not a convenient branch tip. Group tests with the same baseline to share work. Compare the current working inputs with that snapshot, including additions, deletions, renames and relevant untracked files. A Git diff alone misses environment and tool changes.

1. Discover the current test inventory independently. Always run new, changed, previously failing and mandatory tests. A missing or incompatible snapshot means run.
2. Refresh static dependencies. Walk the union of old and new edges so deleting an import or moving a file cannot disconnect its old consumers before they are checked. Treat changed dependency definitions as inputs in their own right.
3. Seed a work queue with changed inputs. Follow the reverse index to mark affected consumers. Group cycles into strongly connected components and process the resulting graph inputs first. Invalidate an opaque cycle as a unit.
4. At a deterministic generator, recompute once after all dirty inputs settle. Compare each observable output with its previous digest. Stop only along edges consuming an equal output. Continue along every independent path, including raw source reads. If recomputation fails, surface the failure and never publish a hit.
5. Predict a skip only for a test with a complete matching record and no remaining dirty input. For an unknown change, run every test in the smallest scope we can prove contains its consumers. If that scope is unknown, run everything.

The reverse walk visits each affected node and edge at most once per snapshot after indexing. Building the index and grouping cycles can require the whole graph. Measure those costs, hashing and generator work separately. A cheap traversal can still be a poor trade if it repeats generation for every suite.

After a real pass, atomically replace the test's observations only if its inputs stayed stable throughout the run. A failure invalidates the result. A prediction never refreshes a record. Reuse the [unit shadow store's](../harness/files/tests/unit/shadow.js) trusted writer, expiry and quarantine rules. Share scoped digests only. Never accept paths or commands from another checkout, publish raw environment values or let a PR overwrite trusted baselines.

## Prove that fewer tests means faster feedback

First compare against the existing selector using exactly the same observations. A normalized reverse index alone should give the same decisions as checking each record. Measure that control before adding output-level cutoffs. This separates faster lookup from fewer invalidations.

Then exercise a modular app and an app without chunks. Make predictions before reading the candidate results. Run the full inventory on the same revision, including suites the normal chunk plan would omit. Keep `UNIT_ALL=1`, `SCENARIOS_ALL=1`, forced runs and full release coverage intact. Main and releases always run the full inventory. On a pull request into main, the ordinary unit step may skip a suite only when both the last successful main attempt's own verdicts and main's rolling snapshot match every input it observed; anything opaque or missing runs it (see the [harness README](../harness/README.md)). The graph's plan itself never supplies a gate stamp or a release verdict.

| Challenge | Expected result |
| --- | --- |
| Change one exported value, then edit only a comment | Select the value's consumers on the first edit and raw readers on both. |
| Add a previously absent file, change a branch condition, remove an import or change a trigger | Select every affected consumer, including those reachable only through old edges. |
| Change a tool pin, corrupt a record or interrupt a writer | Run the uncertain scope. Never reuse a partial record. |
| Seed a regression behind a shared helper or an indirect SQL call | The full run must first demonstrate the failure. The prediction must select that failing test. |

Replay historical changes in order, using only records available before each change. Count a predicted skip followed by a failure as a miss, even if the next attempt passes. Report a changed input trace on a predicted hit as a separate disagreement. Missing historical results are **unknown**, never passes. Run fresh paired checks where history lacks observations.

Report per app and change class: full inventory, selected tests, predicted skips, unknowns, misses, disagreements, fallback reasons and selector overhead. Show mean and p90 wall time, queue time and total runner-seconds separately. Shadow runs measure prediction cost and accuracy. To measure savings, run an isolated selected plan beside a full control on matched revisions and comparable runners, alternating order. Do not infer wall time from skipped test counts.

## When to take this upstream

Propose upstream review only after a predefined holdout of at least 30 full change pairs per app, with all challenge cases exercised. Require zero missed failures, zero unexplained disagreements, complete outcomes for predicted skips, selector overhead below 5% of full execution and at least 20% lower mean execution time with no p90 regression in each app. These are proposed acceptance criteria, not results. Publish cold and warm runs separately and include broad changes in the sample.

Any miss blocks promotion. Quarantine the affected records, restore the broader edge and add the counterexample to the shared harness cases. Repeat on fresh holdout changes. If the graph costs more than it saves, keep the existing selectors. Disabling the experiment discards its index without changing any required check. The required PR unit step's reuse of main's verified results is that separate decision, made by the owner; `UNIT_REUSE=off` turns it off.

## Why not rely on coverage alone?

Yesterday's trace cannot show a new file or an untaken branch. Static reachability alone keeps every consumer of a shared bundle connected. Combining the two gives a conservative starting point. The only reason to narrow a shared edge is a boundary the framework can verify across apps.
