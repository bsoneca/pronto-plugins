# The journey of a piece of work

<!-- Generated from pronto-plugins devflow/workflow.json by `pronto-devflow workflow --journey` (deno run -A devflow/workflow_cli.ts --journey > devflow/journey.md). Not edited by hand. -->

From an issue's creation to production, drawn as one state machine. The issue's own states run left to right, top to bottom; the lane, the pull request and the release are composite states it enters and leaves; an issue ends in one of three ways, each its own transition into `done`. Every state, transition and label comes from `workflow.json` (the CUE export of `workflow*.cue`); only the layout is code. The pull request machine is in detail in [pr-machine.md](pr-machine.md).

How an issue ends (`issue.doneKinds`):
- **flip**: the issue names a flag: it ends when the flag is on for everyone
- **release**: a flagless fix: it ends when it is released
- **merge**: an infra, design or plugins issue: it ends when its pull request merges

```mermaid
stateDiagram-v2
  direction TB
  state "backlog" as i_backlog
  state "refine" as i_refine
  state "ready" as i_ready
  state "implementing" as i_implementing
  state "review" as i_review
  state "merged" as i_merged
  state "live" as i_live
  state "done" as i_done
  [*] --> i_backlog
  state Working {
    i_backlog --> i_refine
    i_refine --> i_ready
    i_ready --> i_implementing
  }
  Working --> i_review: opened / reopened / ready_for_review
  Working --> i_merged: merged (flip, release)
  Working --> i_done: merged (merge)
  i_review --> i_merged: merged (flip, release)
  i_review --> i_done: merged (merge)
  i_review --> i_implementing: closed
  i_merged --> i_done: merged (merge)
  i_merged --> i_done: released (release)
  i_merged --> i_live: released (flip, merge)
  i_merged --> i_done: flipped
  i_live --> i_done: merged (merge)
  i_live --> i_done: released (release)
  i_live --> i_done: flipped
  i_done --> i_live: rolledback
  state "Lane" as Lane
  state Lane {
    state "idle" as lane_idle
    state "implementing" as lane_implementing
    state "prWaiting" as lane_prWaiting
    state "prRed" as lane_prRed
    state "blocked" as lane_blocked
    state "stuck" as lane_stuck
    lane_idle --> lane_implementing
    lane_implementing --> lane_prWaiting
    lane_implementing --> lane_blocked
    lane_implementing --> lane_stuck
    lane_prWaiting --> lane_prRed
    lane_prWaiting --> lane_implementing
    lane_prWaiting --> lane_prWaiting
    lane_prRed --> lane_prWaiting
    lane_prRed --> lane_implementing
    lane_blocked --> lane_idle
    lane_stuck --> lane_implementing
    lane_stuck --> lane_prRed
  }
  state "Pull request, guards in order" as PullRequest
  state PullRequest {
    state "merged" as pr_merged
    state "closed" as pr_closed
    state "draft" as pr_draft
    state "labelled" as pr_labelled
    state "stacked" as pr_stacked
    state "conflict" as pr_conflict
    state "checking" as pr_checking
    state "codex-strict" as pr_codex_strict
    state "codex-triage" as pr_codex_triage
    state "codex-fix" as pr_codex_fix
    state "red" as pr_red
    state "held" as pr_held
    state "automerge-stuck" as pr_automerge_stuck
    state "green" as pr_green
    pr_merged --> pr_closed
    pr_closed --> pr_draft
    pr_draft --> pr_labelled
    pr_labelled --> pr_stacked
    pr_stacked --> pr_conflict
    pr_conflict --> pr_checking
    pr_checking --> pr_codex_strict
    pr_codex_strict --> pr_codex_triage
    pr_codex_triage --> pr_codex_fix
    pr_codex_fix --> pr_red
    pr_red --> pr_held
    pr_held --> pr_automerge_stuck
    pr_automerge_stuck --> pr_green
  }
  state "Release" as Release
  state Release {
    state "waiting-gap" as rel_waiting_gap
    state "fetching" as rel_fetching
    state "rehearsing" as rel_rehearsing
    state "releasing" as rel_releasing
    state "released" as rel_released
    state "failed" as rel_failed
    state "paused" as rel_paused
    rel_waiting_gap --> rel_fetching
    rel_waiting_gap --> rel_paused
    rel_fetching --> rel_rehearsing
    rel_fetching --> rel_failed
    rel_fetching --> rel_waiting_gap
    rel_fetching --> rel_fetching
    rel_rehearsing --> rel_releasing
    rel_rehearsing --> rel_failed
    rel_releasing --> rel_released
    rel_releasing --> rel_failed
    rel_released --> rel_waiting_gap
    rel_failed --> rel_waiting_gap
    rel_failed --> rel_fetching
    rel_paused --> rel_waiting_gap
    rel_paused --> rel_fetching
  }
  state "flag flip" as Flip
  i_ready --> Lane: the session pulls the issue
  Lane --> i_review: pull request opened
  i_review --> PullRequest: checks and automerge
  PullRequest --> i_merged: merged
  i_merged --> Release: release-cron
  Release --> i_live: released
  i_live --> Flip: flag on for everyone
  Flip --> i_done: ends
  i_done --> [*]
```
