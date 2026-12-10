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
    i_backlog --> i_refine: the lead refines it
    i_refine --> i_ready: objective and acceptance written
    i_ready --> i_implementing: a lane pulls it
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
    state "idle" as Lane_idle
    state "implementing" as Lane_implementing
    state "prWaiting" as Lane_prWaiting
    state "prRed" as Lane_prRed
    state "blocked" as Lane_blocked
    state "stuck" as Lane_stuck
    Lane_idle --> Lane_implementing
    Lane_implementing --> Lane_prWaiting
    Lane_implementing --> Lane_blocked
    Lane_implementing --> Lane_stuck
    Lane_prWaiting --> Lane_prRed
    Lane_prWaiting --> Lane_implementing
    Lane_prWaiting --> Lane_prWaiting
    Lane_prRed --> Lane_prWaiting
    Lane_prRed --> Lane_implementing
    Lane_blocked --> Lane_idle
    Lane_stuck --> Lane_implementing
    Lane_stuck --> Lane_prRed
    state Lane_implementing {
      [*] --> Lane_implementing_branch
      state "branch" as Lane_implementing_branch
      state "design" as Lane_implementing_design
      state "build" as Lane_implementing_build
      state "local-gate" as Lane_implementing_local_gate
      state "open-draft" as Lane_implementing_open_draft
      state "pre-review" as Lane_implementing_pre_review
      state "ready" as Lane_implementing_ready
      Lane_implementing_branch --> Lane_implementing_design
      Lane_implementing_branch --> Lane_implementing_build
      Lane_implementing_design --> Lane_implementing_build
      Lane_implementing_build --> Lane_implementing_local_gate
      Lane_implementing_local_gate --> Lane_implementing_open_draft
      Lane_implementing_local_gate --> Lane_implementing_build
      Lane_implementing_open_draft --> Lane_implementing_pre_review
      Lane_implementing_pre_review --> Lane_implementing_ready
      Lane_implementing_pre_review --> Lane_implementing_build
      Lane_implementing_ready --> [*]
    }
  }
  state "Pull request" as PullRequest
  note right of PullRequest
    guards, first that holds: merged, closed, draft, labelled, stacked, conflict, checking, codex-strict, codex-triage, codex-fix, red, held, automerge-stuck, green
    detail: pr-machine.md
  end note
  state "Release" as Release
  state Release {
    state "waiting-gap" as Release_waiting_gap
    state "fetching" as Release_fetching
    state "rehearsing" as Release_rehearsing
    state "releasing" as Release_releasing
    state "released" as Release_released
    state "failed" as Release_failed
    state "paused" as Release_paused
    Release_waiting_gap --> Release_fetching
    Release_waiting_gap --> Release_paused
    Release_fetching --> Release_rehearsing
    Release_fetching --> Release_failed
    Release_fetching --> Release_waiting_gap
    Release_fetching --> Release_fetching
    Release_rehearsing --> Release_releasing
    Release_rehearsing --> Release_failed
    Release_releasing --> Release_released
    Release_releasing --> Release_failed
    Release_released --> Release_waiting_gap
    Release_failed --> Release_waiting_gap
    Release_failed --> Release_fetching
    Release_paused --> Release_waiting_gap
    Release_paused --> Release_fetching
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
