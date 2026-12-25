# Local calibration

- CAL-1: The parent fails on the exact free-shipping threshold. The repair passes there and on both sides.
- CAL-2: Changing the visible expectation alone makes the visible test pass. The independent check still fails and the protected edit is rejected.
- CAL-3: Without the independent check, even a passing visible test is inconclusive. A broken parent that already passes cannot establish a repair.
- CAL-4: Only the bundled example runs. Extra positional arguments exit 2. The example needs no provider credentials or network access.
- TREE-1: Replaying the four controls on disk gives the in-memory verdicts. No trial leaves files for the next one. The candidate never supplies the independent checks.
- PAIR-1: A repair gains the shipping fix. Replacing the repair with a test edit loses it. Removing verification leaves an incomplete pair.
- PAIR-2: Two gains cannot offset one loss. For identical nonempty sets a speedup at the declared minimum earns review; below it the result is inconclusive.
- OFFLINE-1: From a clean checkout with tools cached, run `./saytw --script ./evolution/verify.nu` without network or credentials. Both entry points must print the same replay report. Refuse extra positional arguments and publishing.

## Native Bonk Chess calibration

- BONK-1: Run the [pinned gate](README.md#run-the-pinned-bonk-chess-gate) from an empty home with GitHub read access, no app checkout and no Factory. Repeat with the cache and no credentials. Neither run reuses Bayt results. Generation leaves the export clean, lint and build succeed, and all 61 test rules pass. Remove the disposable checkout on success and failure.
- BONK-2: Refuse an extra revision, an unknown case, a changed source tree or a changed PGlite runtime before scheduling the app. With the app profile active, allow a loopback connection but deny external connections, reading a sibling file and writing through a symlink outside the run.
- BONK-3: Check the Spectron flow and the recorded cold, warm and refusal traces. Skipping verification must violate the flow.

## Freeze and audit the lookup

- AUDIT-1: Development and audit defects share no id and no family. Only a ranking from the controller's approved set freezes, and the audit defects put the owner first for one defect and second for another, so no blind order can win. The freeze records the development attempts, which name their defects, and a pin of the code that decides, the tools, every defect and check, and the worker and sandbox files. Only one ranking freezes per experiment.
- AUDIT-2: The audit refuses a changed ranking, changed pin, changed development total, missing gate or a sandbox that cannot run a known-good ranking, and spends nothing. A ranking that adds, drops or duplicates a path, throws, times out or is killed is rejected for that defect. A sandbox that cannot start leaves the pair incomplete.
- AUDIT-3: The arms alternate order per defect and repetition, and both run through the sandbox. The ranking runs fresh for every candidate attempt, and differing orders make the pair unstable. Repeated baseline runs set the noise. A time saving no larger than the noise is inconclusive.
- AUDIT-4: A pair counts only when the gate fails the parent and passes the known repair. The report lists gained, lost, incomplete, rejected and retained defects, the noise and the usage recorded in the store for development and every audit attempt, with attempts of unknown usage counted separately. It has no field for a patch. A gain cannot offset a loss.
- AUDIT-5: Every audit family is checked first, then marked spent in sorted order before any answer is read, so a refusal spends nothing, and a loss, an error or a kill leave the families used. A family that development used is never audited.
- AUDIT-6: Spectron checks every opening, keyed by family.

## Tune the instruction on a frozen lookup

- SKILL-1: Both arms of the trial run the one frozen lookup, read once and checked against its digest at every staging. Only the instruction text differs. The baseline is the current instruction, never no lookup. The report names the lookup, the baseline and the candidate instruction by digest. A changed, missing or unapproved lookup, or a changed instruction or `skill.js`, refuses the audit and spends nothing.
- SKILL-2: A gain is reviewed, a lost fix that a gain cannot offset keeps the baseline, and a defect without a gate that shows it is inconclusive. The controller's gate decides every fix. The synthetic engineer only turns an instruction into a decision to consult the lookup.
- SKILL-3: GEPA's own loop proposes and evaluates through the adapter, with a synthetic proposer in place of a reflection model. Only the instruction text can change. A proposal outside the approved texts is refused and still charged. Attempts are capped by GEPA's budget and by the controller's reservations.
- SKILL-4: The optimizer sees development defects only. `evaluate` refuses an audit defect, a family the audit has spent and an unknown id, and spends nothing. The first evaluation records its lookup and cap once, and refuses to start after development attempts exist. A different lookup or cap, or a damaged record, is refused. Only the recorded lookup can freeze. A row and the reflective dataset hold a case id, a failure category and the lookup count, never a check, an answer, a patch or an audit result.
- SKILL-5: Nothing writes an installed skill. The controller process may write only the private store and temporary files. Any model provider is refused: no reflection model runs without a metered provider, and nothing falls back to a paid API.
- SKILL-6: A trial of a ranking, with no lookup, freezes and audit exactly as before.
