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

## Gate the recursive comparison

- REC-1: The editable improver does not start unless a useful change by the fixed improver of live origin and an approved cap are both present. Each missing alone, a synthetic, absent or unknown origin, a wrong improver or experiment, a damaged record, a report that is not a review with a gain and no loss, and a cap that is zero, negative, not a whole number or unsigned all refuse, and nothing starts.
- REC-2: A record cannot call itself live. Nothing today can prove a live origin, so the gate refuses even a well-formed record. Only a witness written by an admitted live run could open it, and none exists.
- REC-3: The decision keeps the fixed process unless the editable one wins the whole run and the same start, the latter with at least two independent repetitions, all won. A tie, a lost fix a gain cannot offset, missing or incomplete evidence, unequal allowances, uncharged inner work or rewrite, unknown usage and overlap between development and audit defects keep it. The fixed process also stays unless the repetitions have distinct string seeds, no defect learned on in one comparison is audited in the other, and each comparison declares its measured noise, which a saving must exceed. Only the work a run declares is checked today: the budgets are not yet taken from the store's reservations.
- REC-4: Each arm's archive holds branches from its own arm only, and an entry has no field for audit data.
- REC-5: This builds the gate and the decision only. OpenEvolve does not yet choose which failures GEPA sees, no comparison has run, and the fixtures are synthetic: a result on them checks the contract and never shows that recursion helps.

## Refuse a revision that does less

- KEPT-1: A revision fails when a planted defect that a kept case caught is caught by neither that case nor a new one, whether the case, its driver or a helper changed. A case that already existed is no replacement, and neither is one that fails on the good program. A defect with no place in the revised program is a question.
- KEPT-2: Edits to the rules, the gate or an unlisted path, a link, a second spelling of a name, a new name outside plain ASCII, and a document or test file that is gone although the merged change kept it each fail. One that moved unchanged within its role, and holds no prompt tag, is a question.
- KEPT-3: Every other change is one question, new files and generated output included. One answer covers one exact revision of one case with the same hints, and never overrides a refusal.
- KEPT-4: A tag that only the reviewer's prompt uses fails in any text file that did not hold it, and in a file name.

## Score review findings

- FIND-1: Intervals match values worked out by hand from every possible resample. A gain that one change, or one family of linked changes, carries keeps today's instruction. So do more findings in total, or a tie. A complete record with a single family is refused. The order of changes does not alter the report. An interval that touches zero is no gain, with any number of runs.
- FIND-2: A failed revision scores the starting commit's findings plus one. More failures than the margin allows keep today's instruction, whatever the score.
- FIND-3: A P1 counts only when both reviews of one run call the same defect P1 and no baseline review of that change reports it, even as a P2. In a change with a P1, any finding without a ruling is inconclusive, in either arm, and the report then names no defect. A ruling never carries over to another finding, starting review or experiment.
- FIND-4: A gap of two fixes in three tries asks for a rerun. Only a second gap is a loss. Many small losses fail on the total, and extra fixes never count against the candidate.
- FIND-5: A planned case that is absent, a revision without a gate or reviewer and a bug try that could not run are inconclusive.
- FIND-6: More cases than planned, a changed reviewer, a wrong number of runs, a repeated case, a ruling on an unknown finding and an open record are refused.

## Tune and audit an instruction on findings

- FAUD-1: `evaluate` serves development cases only, with their findings. An audit case, an unknown case, another baseline, a frozen study and a spent cap are refused. An instruction that is too long, hides characters, or names the reviewer, a case or a value from a finding never reaches the engineer and is charged.
- FAUD-2: The size is the first whose simulated finalist passes the whole rule often enough. If none does, nothing freezes. A pilot without failures still allows for some, the drop in findings is judged on two thirds of the families and every other condition on all the changes. A size with fewer than 8 families is refused, and so is a stored one. Fewer families than the size asks for never freeze or open. A pilot with a missing case, another reviewer, an unavailable run, fewer than three reservations a case or an unnamed finding beside a P1 is refused.
- FAUD-3: A changed reviewer, size, finalist, study or judge refuses the opening and spends nothing. After the opening, `judge` closes the audit for good when the study, size, judge or a stored review changed. `record` refuses a result from another reviewer and leaves the audit open.
- FAUD-4: Development, audit and bug cases share no family. A spent audit family never judges a second finalist, in any study of the store. Bugs may, and the report counts each use. Once frozen, a bug never tunes an instruction or becomes an audit case, and a tuned case never becomes a bug.
- FAUD-5: Each result is recorded once and only for a planned case. Missing evidence and missing reservations wait. The report counts reserved runs that were never recorded. A stop while writing leaves no half record.
- FAUD-6: One confirmed bug loss keeps today's instruction, whatever the findings say.
- FAUD-7: A question to the maintainer shows the finding and the start's findings, never the arm, the run or the priority.
- FAUD-8: An expired study loses its findings and results and stays shut if the clock goes back. A damaged study does not stop the others from expiring. Its digests, spent families and report stay.
- FAUD-9: Spectron accepts the recorded openings and verdicts, and rejects a bug loss passed as a review, a changed reviewer admitted and a changed size judged.
- FAUD-10: The recursion gate reads a findings verdict only when it earned review with every condition met. It still refuses every run, because nothing can prove a live origin.

## Run one engineer attempt

- ENG-1: An edit comes back as a patch that applies to the start. No edit, or only an ignored file, is `unchanged`. A crash, a deadline, a process left behind or a spent cap is `stopped`, without a patch.
- ENG-2: The engineer sees one commit, no remote and no file of the owner. It reaches the proxy and no other address, and the owner's credential appears in nothing it sees or returns.
- ENG-3: The proxy passes only a streamed message to the pinned model. Another model, path or token, an unknown field, a tool on the model's side, a context edit that runs the model again and content behind an address are refused before anything is sent. So are a body over the limit and a fifth call at once. Every upstream outside the Mac is refused.
- ENG-4: Tokens add up from the model's own answers. The call after the cap is refused. Unknown use, which includes any extra pass of the model, is never counted as zero, and ends the calls. An attempt that breaks still reports what it used.
- ENG-5: Nothing the engineer does to its Git data or home folder changes the patch. A link, a nested repository, a binary file, hidden characters and a patch over 1 MiB are refused.
- ENG-6: The real Claude Code edits a file under the sandbox, with the request, the instruction and the app's written rules in its first call, and no hook or MCP server of the app runs.
