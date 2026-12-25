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
