# The journey of a piece of work

<!-- Generated from pronto-plugins devflow/workflow.json by `pronto-devflow workflow --journey` (deno run -A devflow/workflow_cli.ts --journey > devflow/journey.md). Not edited by hand. -->

From an issue's creation to production, drawn as one state machine. The issue's own states run top to bottom; the lane, the pull request, the release and the flag flip are states it enters and leaves; an issue ends in one of three ways, each a transition into `done`. Every state, transition and label comes from `workflow.json` (the CUE export of `workflow*.cue`); only the layout is code. The pull request machine is in detail in [pr-machine.md](pr-machine.md).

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
  i_merged --> i_done: merged (merge) / released (release) / flipped
  i_merged --> i_live: released (flip, merge)
  i_live --> i_done: merged (merge) / released (release) / flipped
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
  state "Pull request" as PullRequest
  note right of PullRequest
    guards, first that holds: merged, closed, draft, labelled, stacked, conflict, checking, codex-strict, codex-triage, codex-fix, red, held, automerge-stuck, green
    detail: pr-machine.md
  end note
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
  state "Flag flip" as Flip
  i_ready --> Lane: the session pulls the issue
  Lane --> i_review: pull request opened
  i_review --> PullRequest: checks and automerge
  PullRequest --> i_merged: merged
  i_merged --> Release: release-cron
  Release --> i_live: released
  i_live --> Flip: flag turned on
  Flip --> i_done: on for everyone
  i_review --> i_implementing: closed
  note right of i_done
    rolledback: back to live
  end note
  i_done --> [*]
```
