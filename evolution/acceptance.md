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
